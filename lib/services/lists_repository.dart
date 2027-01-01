import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/list_invite.dart';
import '../models/purchase.dart';
import '../models/purchase_category.dart';
import '../models/shopping_item.dart';
import '../utils/installments.dart';
import 'local_db.dart';
import 'supabase_service.dart';
import 'todo_repository.dart' show SyncState;

/// Offline-first store for Gastos (purchases), Compras (shopping items),
/// their categories and the lists the user can write to (own + shared).
///
/// Same design as [TodoRepository]: reads come from the local SQLite
/// cache, writes land there first and are queued in list_pending_ops,
/// which is pushed to Supabase in the background (FIFO) and retried
/// while the server is unreachable. Ids are generated here, so a gasto
/// created offline can already be linked from a shopping item.
///
/// Unlike todos, the full purchase history is pulled, so a pull is not
/// done after every write — only on start, sign-in, app resume and when
/// a screen asks for one (open, pull-to-refresh). Local writes are
/// already reflected in the cache.
class ListsRepository {
  ListsRepository._();

  static final ListsRepository instance = ListsRepository._();

  static const _uuid = Uuid();
  static const _retryDelay = Duration(seconds: 12);

  /// PostgREST's default response cap; purchases are paged past it.
  static const _pageSize = 1000;

  final ValueNotifier<SyncState> syncState = ValueNotifier(SyncState.synced);

  final ValueNotifier<int> _revision = ValueNotifier(0);

  /// Fires whenever cached data changes (local write or server pull).
  Listenable get onChange => _revision;

  bool _syncing = false;
  bool _syncAgain = false;
  bool _pullWanted = false;
  Timer? _retryTimer;
  AppLifecycleListener? _lifecycle;

  SupabaseClient get _client => Supabase.instance.client;
  String? get _userId => _client.auth.currentUser?.id;

  Future<void> init() async {
    await LocalDb.instance;
    _client.auth.onAuthStateChange.listen((data) {
      switch (data.event) {
        case AuthChangeEvent.signedIn:
        case AuthChangeEvent.initialSession:
          sync();
        case AuthChangeEvent.signedOut:
          _clearLocal();
        default:
          break;
      }
    }, onError: (_) {});
    // Shared lists change on the other person's phone; coming back to
    // the app is a good moment to catch up.
    _lifecycle ??= AppLifecycleListener(onResume: sync);
    sync();
  }

  void _bump() => _revision.value++;

  // --- Reads (local cache, instant) ---

  /// Newest first; [fromDate] inclusive and [toDateExclusive] exclusive,
  /// both YYYY-MM-DD. Own rows plus every list shared with the user.
  Future<List<Purchase>> getPurchases(
      {String? fromDate, String? toDateExclusive}) async {
    if (_userId == null) return [];
    final db = await LocalDb.instance;
    final where = <String>[];
    final args = <Object>[];
    if (fromDate != null) {
      where.add('purchase_date >= ?');
      args.add(fromDate);
    }
    if (toDateExclusive != null) {
      where.add('purchase_date < ?');
      args.add(toDateExclusive);
    }
    final rows = await db.query(
      'purchases',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args,
      orderBy: 'purchase_date DESC, created_at DESC',
    );
    return rows.map(Purchase.fromDb).toList();
  }

  /// Start of the local day, in UTC as purchased_at is stored.
  static String _todayStartUtc() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day).toUtc().toIso8601String();
  }

  /// Pending items of any date, plus the ones bought today.
  Future<List<ShoppingItem>> getShoppingItems() async {
    if (_userId == null) return [];
    final db = await LocalDb.instance;
    final rows = await db.query(
      'shopping_items',
      // The cache may still hold items bought before today.
      where: 'is_purchased = 0 OR purchased_at >= ?',
      whereArgs: [_todayStartUtc()],
      orderBy: 'is_purchased ASC, created_at DESC',
    );
    return rows.map(ShoppingItem.fromDb).toList();
  }

  /// Categories of every accessible list; filter by userId per list.
  Future<List<PurchaseCategory>> getCategories() async {
    if (_userId == null) return [];
    final db = await LocalDb.instance;
    final rows =
        await db.query('purchase_categories', orderBy: 'created_at ASC');
    return rows.map(PurchaseCategory.fromDb).toList();
  }

  /// The user's own list first, then one per accepted invite. Before the
  /// first successful pull only the own list is known.
  Future<List<ListOwner>> getListOwners() async {
    final uid = _userId;
    if (uid == null) return [];
    final db = await LocalDb.instance;
    final rows = await db.query('list_owners', orderBy: 'position ASC');
    final owners = [
      for (final r in rows)
        ListOwner(
          id: r['id'] as String,
          name: r['name'] as String,
          isMine: r['is_mine'] == 1,
        ),
    ];
    if (!owners.any((o) => o.isMine && o.id == uid)) {
      return [
        ListOwner(id: uid, name: 'Minha lista', isMine: true),
        ...owners.where((o) => !o.isMine),
      ];
    }
    return owners;
  }

  // --- Purchase writes (optimistic: local first, then queued push) ---

  /// Returns the id of the new purchase. [ownerId] targets a shared
  /// list; defaults to the signed-in user's own list.
  Future<String> addPurchase({
    required String purchaseDate,
    required String item,
    required double valor,
    String? local,
    String? categoryId,
    String? ownerId,
    void Function(int count)? onInstallments,
  }) async {
    final uid = _userId!;
    final id = await _insertPurchase(
      ownerId ?? uid, purchaseDate, item, valor, local, categoryId);
    // "Sofá sala 1/10": the rest of the installments, one a month.
    final db = await LocalDb.instance;
    final names = await db.query('purchases',
        columns: ['item'],
        where: 'user_id = ? and item like ?',
        whereArgs: [ownerId ?? uid, '%/%']);
    final next = followingInstallments(
        item, purchaseDate, [for (final r in names) r['item'] as String]);
    for (final (title, date) in next) {
      await _insertPurchase(
          ownerId ?? uid, date, title, valor, local, categoryId);
    }
    if (next.isNotEmpty) onInstallments?.call(next.length);
    return id;
  }

  Future<String> _insertPurchase(String userId, String purchaseDate,
      String item, double valor, String? local, String? categoryId) async {
    final purchase = Purchase(
      id: _uuid.v4(),
      userId: userId,
      purchaseDate: purchaseDate,
      item: item,
      valor: valor,
      local: local,
      categoryId: categoryId,
      createdAt: DateTime.now().toUtc(),
    );
    final db = await LocalDb.instance;
    await db.insert('purchases', purchase.toDb());
    await _enqueue('purchase_insert', {
      'id': purchase.id,
      'user_id': purchase.userId,
      'purchase_date': purchaseDate,
      'item': item,
      'valor': valor,
      'local': local,
      'category_id': categoryId,
    });
    return purchase.id;
  }

  Future<void> updatePurchase(String id, Map<String, dynamic> fields) async {
    if (fields.isEmpty) return;
    final db = await LocalDb.instance;
    await db.update('purchases', _toLocal(fields),
        where: 'id = ?', whereArgs: [id]);
    await _enqueue('purchase_update', {'id': id, 'fields': fields});
  }

  /// Sets the category of several purchases in one request.
  Future<void> updatePurchasesCategory(
      List<String> ids, String categoryId) async {
    if (ids.isEmpty) return;
    final db = await LocalDb.instance;
    await db.update(
      'purchases',
      {'category_id': categoryId},
      where: 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids,
    );
    await _enqueue(
        'purchase_set_category', {'ids': ids, 'category_id': categoryId});
  }

  Future<void> deletePurchase(String id) async {
    final db = await LocalDb.instance;
    await db.delete('purchases', where: 'id = ?', whereArgs: [id]);
    // Mirror the server's "on delete set null" on shopping_items.
    await db.update('shopping_items', {'purchase_id': null},
        where: 'purchase_id = ?', whereArgs: [id]);
    await _enqueue('purchase_delete', {'id': id});
  }

  // --- Shopping list writes ---

  /// [ownerId] targets a shared list; defaults to the user's own.
  Future<void> addShoppingItem(String item, {String? ownerId}) async {
    final uid = _userId;
    if (uid == null) return;
    final row = ShoppingItem(
      id: _uuid.v4(),
      userId: ownerId ?? uid,
      item: item,
      createdAt: DateTime.now().toUtc(),
    );
    final db = await LocalDb.instance;
    await db.insert('shopping_items', row.toDb());
    await _enqueue('shopping_insert', {
      'id': row.id,
      'user_id': row.userId,
      'item': item,
    });
  }

  Future<void> updateShoppingItem(
      String id, Map<String, dynamic> fields) async {
    if (fields.isEmpty) return;
    final db = await LocalDb.instance;
    await db.update('shopping_items', _toLocal(fields),
        where: 'id = ?', whereArgs: [id]);
    await _enqueue('shopping_update', {'id': id, 'fields': fields});
  }

  Future<void> deleteShoppingItem(String id) async {
    final db = await LocalDb.instance;
    await db.delete('shopping_items', where: 'id = ?', whereArgs: [id]);
    await _enqueue('shopping_delete', {'id': id});
  }

  // --- Purchase category writes ---

  /// Returns the id of the new category. [ownerId] targets a shared
  /// list; defaults to the user's own.
  Future<String> addCategory(String name, int colorValue,
      {String? ownerId}) async {
    final uid = _userId!;
    final cat = PurchaseCategory(
      id: _uuid.v4(),
      userId: ownerId ?? uid,
      name: name,
      colorValue: colorValue,
      createdAt: DateTime.now().toUtc(),
    );
    final db = await LocalDb.instance;
    await db.insert('purchase_categories', cat.toDb());
    await _enqueue('pcat_insert', {
      'id': cat.id,
      'user_id': cat.userId,
      'name': name,
      'color_value': colorValue,
    });
    return cat.id;
  }

  Future<void> updateCategory(String id,
      {String? name, int? colorValue}) async {
    final fields = <String, dynamic>{};
    if (name != null) fields['name'] = name;
    if (colorValue != null) fields['color_value'] = colorValue;
    if (fields.isEmpty) return;
    final db = await LocalDb.instance;
    await db.update('purchase_categories', fields,
        where: 'id = ?', whereArgs: [id]);
    await _enqueue('pcat_update', {'id': id, 'fields': fields});
  }

  Future<void> deleteCategory(String id) async {
    final db = await LocalDb.instance;
    await db.delete('purchase_categories', where: 'id = ?', whereArgs: [id]);
    // Mirror the server's "on delete set null" on purchases.category_id.
    await db.update('purchases', {'category_id': null},
        where: 'category_id = ?', whereArgs: [id]);
    await _enqueue('pcat_delete', {'id': id});
  }

  /// SQLite has no booleans: the same field maps the server gets, with
  /// bools stored as 0/1.
  static Map<String, Object?> _toLocal(Map<String, dynamic> fields) => {
        for (final e in fields.entries)
          e.key: e.value is bool ? ((e.value as bool) ? 1 : 0) : e.value,
      };

  // --- Sync engine ---

  Future<void> _enqueue(String type, Map<String, dynamic> payload) async {
    final db = await LocalDb.instance;
    await db.insert('list_pending_ops', {
      'type': type,
      'payload': jsonEncode(payload),
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    _bump();
    sync(pull: false);
  }

  /// Pushes queued writes, then (if [pull]) refreshes the cache from the
  /// server. Safe to call at any time.
  Future<void> sync({bool pull = true}) async {
    if (_userId == null) return;
    if (pull) _pullWanted = true;
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    _retryTimer?.cancel();
    syncState.value = SyncState.syncing;
    try {
      final drained = await _drainOps();
      if (drained) {
        if (_pullWanted) {
          _pullWanted = false;
          try {
            if (!await _pull()) _pullWanted = true;
          } catch (_) {
            _pullWanted = true;
            rethrow;
          }
        }
        syncState.value = SyncState.synced;
      }
    } catch (_) {
      _scheduleRetry();
    } finally {
      _syncing = false;
      if (_syncAgain) {
        _syncAgain = false;
        sync(pull: false);
      }
    }
  }

  void _scheduleRetry() {
    syncState.value = SyncState.offline;
    _retryTimer?.cancel();
    _retryTimer = Timer(_retryDelay, () => sync(pull: false));
  }

  /// Returns true when the queue is empty; false when it stopped early
  /// because the server is unreachable (a retry is already scheduled).
  Future<bool> _drainOps() async {
    final db = await LocalDb.instance;
    while (true) {
      final rows =
          await db.query('list_pending_ops', orderBy: 'id ASC', limit: 1);
      if (rows.isEmpty) return true;
      final op = rows.first;
      try {
        await _execOp(op['type'] as String,
            jsonDecode(op['payload'] as String) as Map<String, dynamic>);
      } on PostgrestException catch (e) {
        // An expired session isn't the op's fault: keep it for later.
        if (_isAuthError(e)) {
          _scheduleRetry();
          return false;
        }
        // Otherwise the server rejected this op (bad data, RLS, already
        // gone...). Retrying would never succeed, so drop it; the next
        // pull restores the server's view of that row.
        _pullWanted = true;
      } catch (_) {
        _scheduleRetry();
        return false;
      }
      await db.delete('list_pending_ops',
          where: 'id = ?', whereArgs: [op['id']]);
    }
  }

  static bool _isAuthError(PostgrestException e) =>
      e.code == 'PGRST301' ||
      e.code == '401' ||
      e.message.toLowerCase().contains('jwt');

  Future<void> _execOp(String type, Map<String, dynamic> p) async {
    switch (type) {
      case 'purchase_insert':
        await _client.from('purchases').insert(p);
      case 'purchase_update':
        await _client.from('purchases').update(p['fields']).eq('id', p['id']);
      case 'purchase_set_category':
        await _client
            .from('purchases')
            .update({'category_id': p['category_id']}).inFilter(
                'id', List<String>.from(p['ids']));
      case 'purchase_delete':
        await _client.from('purchases').delete().eq('id', p['id']);
      case 'shopping_insert':
        await _client.from('shopping_items').insert(p);
      case 'shopping_update':
        await _client
            .from('shopping_items')
            .update(p['fields'])
            .eq('id', p['id']);
      case 'shopping_delete':
        await _client.from('shopping_items').delete().eq('id', p['id']);
      case 'pcat_insert':
        await _client.from('purchase_categories').insert(p);
      case 'pcat_update':
        await _client
            .from('purchase_categories')
            .update(p['fields'])
            .eq('id', p['id']);
      case 'pcat_delete':
        await _client.from('purchase_categories').delete().eq('id', p['id']);
    }
  }

  /// Every purchase the user can see, paging past the response cap.
  Future<List<Map<String, dynamic>>> _fetchAllPurchases() async {
    final all = <Map<String, dynamic>>[];
    for (var from = 0;; from += _pageSize) {
      final page = await _client
          .from('purchases')
          .select()
          .order('id')
          .range(from, from + _pageSize - 1);
      all.addAll(page);
      if (page.length < _pageSize) return all;
    }
  }

  /// Replaces the cache with the server's data. Returns false when it
  /// was skipped because local writes arrived meanwhile.
  Future<bool> _pull() async {
    if (_userId == null) return true;
    final results = await Future.wait<Object>([
      _fetchAllPurchases(),
      // Older bought items stay on the server only.
      _client.from('shopping_items').select().or(
          'is_purchased.eq.false,purchased_at.gte.${_todayStartUtc()}'),
      _client.from('purchase_categories').select().order('created_at'),
      SupabaseService.getListOwners(),
    ]);
    final purchases = results[0] as List<Map<String, dynamic>>;
    final items = results[1] as List<Map<String, dynamic>>;
    final cats = results[2] as List<Map<String, dynamic>>;
    final owners = results[3] as List<ListOwner>;

    final db = await LocalDb.instance;
    // New local writes may have arrived while we were fetching; applying
    // this snapshot would wipe them. Skip — the queued sync runs again.
    final pending = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM list_pending_ops')) ??
        0;
    if (pending > 0) {
      _syncAgain = true;
      return false;
    }

    await db.transaction((txn) async {
      final batch = txn.batch();
      batch.delete('purchases');
      for (final json in purchases) {
        batch.insert('purchases', Purchase.fromJson(json).toDb());
      }
      batch.delete('shopping_items');
      for (final json in items) {
        batch.insert('shopping_items', ShoppingItem.fromJson(json).toDb());
      }
      batch.delete('purchase_categories');
      for (final json in cats) {
        batch.insert(
            'purchase_categories', PurchaseCategory.fromJson(json).toDb());
      }
      batch.delete('list_owners');
      for (var i = 0; i < owners.length; i++) {
        batch.insert('list_owners', {
          'id': owners[i].id,
          'name': owners[i].name,
          'is_mine': owners[i].isMine ? 1 : 0,
          'position': i,
        });
      }
      await batch.commit(noResult: true);
    });
    _bump();
    return true;
  }

  Future<void> _clearLocal() async {
    final db = await LocalDb.instance;
    await db.delete('purchases');
    await db.delete('shopping_items');
    await db.delete('purchase_categories');
    await db.delete('list_owners');
    await db.delete('list_pending_ops');
    syncState.value = SyncState.synced;
    _bump();
  }
}
