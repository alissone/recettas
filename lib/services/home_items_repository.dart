import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/home_item.dart';
import 'local_db.dart';

/// "Casa" (home_items, migration 065), offline-first: the UI reads and
/// writes the local cache, and rows marked dirty are sent when there is a
/// connection. Unlike the todos there is no operation queue: a dirty row
/// is upserted whole, so the last edit wins.
class HomeItemsRepository {
  HomeItemsRepository._();

  static final HomeItemsRepository instance = HomeItemsRepository._();

  static const _table = 'home_items';
  static const _uuid = Uuid();
  static const _retryDelay = Duration(seconds: 30);

  SupabaseClient get _client => Supabase.instance.client;
  String? get _userId => _client.auth.currentUser?.id;

  /// Not removed, newest first; done ones included.
  final ValueNotifier<List<HomeItem>> items = ValueNotifier(const []);

  /// The server answered that the table isn't there (migration 065 not
  /// run). Recording is off meanwhile: the upload would be refused.
  final ValueNotifier<bool> missingTable = ValueNotifier(false);

  RealtimeChannel? _channel;
  String? _watchingUser;
  AppLifecycleListener? _lifecycle;
  Timer? _retryTimer;
  bool _syncing = false;
  bool _syncAgain = false;

  /// Shows the cache, then syncs and keeps listening. Safe to call again
  /// (each time the list is opened, or after a sign-in).
  Future<void> watch() async {
    await _publish();
    final user = _userId;
    if (user != _watchingUser) {
      _channel?.unsubscribe();
      _channel = null;
      _watchingUser = user;
      if (user != null) {
        // No user filter: RLS already limits inserts and updates, and
        // deletes (the PC undoing a recording) can't be filtered.
        _channel = _client
            .channel('home-items-$user')
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: _table,
              callback: (_) => sync(),
            )
            .subscribe();
      }
    }
    _lifecycle ??= AppLifecycleListener(onResume: sync);
    unawaited(sync());
  }

  // --- Writes ---

  Future<void> add({
    required String title,
    required HomeKind kind,
    required List<String> rooms,
    String? category,
  }) async {
    final user = _userId;
    if (user == null) return;
    final now = DateTime.now().toUtc();
    await _save(HomeItem(
      id: _uuid.v4(),
      userId: user,
      title: title,
      kind: kind,
      rooms: rooms,
      category: category,
      createdAt: now,
      updatedAt: now,
    ));
  }

  Future<void> update(HomeItem item) => _save(item);

  Future<void> setDone(HomeItem item, bool done) => _save(item.copyWith(
      doneAt: () => done ? DateTime.now().toUtc() : null));

  Future<void> archive(HomeItem item) =>
      _save(item.copyWith(archivedAt: () => DateTime.now().toUtc()));

  Future<void> unarchive(HomeItem item) =>
      _save(item.copyWith(archivedAt: () => null));

  Future<void> _save(HomeItem item) async {
    final db = await LocalDb.instance;
    final next = item.copyWith(updatedAt: DateTime.now().toUtc());
    await db.insert(_table, next.toDb(dirty: true),
        conflictAlgorithm: ConflictAlgorithm.replace);
    await _publish();
    unawaited(sync());
  }

  Future<void> _publish() async {
    final user = _userId;
    if (user == null) {
      items.value = const [];
      return;
    }
    final db = await LocalDb.instance;
    final rows =
        await db.query(_table, where: 'user_id = ?', whereArgs: [user]);
    items.value = rows
        .map(HomeItem.fromDb)
        .where((i) => i.archivedAt == null)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  // --- Sync ---

  /// Sends what is pending, then replaces the cache with the server's
  /// list. Retries by itself while offline.
  Future<void> sync() async {
    final user = _userId;
    if (user == null) return;
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    _retryTimer?.cancel();
    try {
      await _push(user);
      await _pull(user);
      missingTable.value = false;
      await _publish();
    } catch (e) {
      debugPrint('Home items sync failed: $e');
      missingTable.value = e is PostgrestException &&
          (e.code == 'PGRST205' || e.code == '42P01');
      _retryTimer = Timer(_retryDelay, sync);
    } finally {
      _syncing = false;
      if (_syncAgain) {
        _syncAgain = false;
        unawaited(sync());
      }
    }
  }

  Future<void> _push(String user) async {
    final db = await LocalDb.instance;
    final rows = await db.query(_table,
        where: 'user_id = ? AND dirty = 1', whereArgs: [user]);
    if (rows.isEmpty) return;
    await _client
        .from(_table)
        .upsert([for (final r in rows) HomeItem.fromDb(r).toJson()]);
    for (final r in rows) {
      // Edited again while it was being sent: stays dirty.
      await db.update(_table, {'dirty': 0},
          where: 'id = ? AND updated_at = ?',
          whereArgs: [r['id'], r['updated_at']]);
    }
  }

  Future<void> _pull(String user) async {
    final data = await _client
        .from(_table)
        .select()
        .eq('user_id', user)
        .isFilter('archived_at', null)
        .order('created_at', ascending: false);
    final db = await LocalDb.instance;
    await db.transaction((txn) async {
      await txn.delete(_table,
          where: 'user_id = ? AND dirty = 0', whereArgs: [user]);
      for (final json in data) {
        // ignore: a row edited here meanwhile is newer than the server's.
        await txn.insert(_table, HomeItem.fromJson(json).toDb(dirty: false),
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }
}
