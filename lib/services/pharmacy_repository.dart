import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/pharmacy.dart';
import 'local_db.dart';

/// "Farmácia" (migrations 067, 068), offline-first like
/// HomeItemsRepository: rows marked dirty are upserted whole when there is a
/// connection. The server tables share one local table, pharmacy_rows.
///
/// A pharmacy belongs to one account (user_id on its rows) and may be shared
/// (pharmacy_members). What this user adds goes in the pharmacy they joined,
/// or else in their own. Symptoms and illnesses are never shared.
class PharmacyRepository {
  PharmacyRepository._();

  static final PharmacyRepository instance = PharmacyRepository._();

  static const _local = 'pharmacy_rows';
  static const _members = 'pharmacy_members';
  static const _events = 'health_events';

  /// Parents first: the others point at them.
  static const _tables = [
    'medications',
    'medication_packages',
    'medication_stock_moves',
    'medication_doses',
    _events,
  ];

  /// Kept when removed: old doses and printed labels still name them.
  static const _keepArchived = {'medications', 'medication_packages'};
  static const _uuid = Uuid();
  static const _retryDelay = Duration(seconds: 30);
  static const _pageSize = 1000;

  SupabaseClient get _client => Supabase.instance.client;
  String? get _userId => _client.auth.currentUser?.id;

  final ValueNotifier<PharmacyData> data = ValueNotifier(const PharmacyData());

  /// The server answered that a table isn't there (migration 068 not run).
  final ValueNotifier<bool> missingTable = ValueNotifier(false);

  /// Row id -> the pharmacy (owner's account) it is in.
  Map<String, String> _pharmacyOf = {};

  /// Name -> account, for the people who have one.
  Map<String, String> _accounts = {};

  RealtimeChannel? _channel;
  String? _watchingUser;
  AppLifecycleListener? _lifecycle;
  Timer? _retryTimer;
  bool _syncing = false;
  bool _syncAgain = false;

  static String newId() => _uuid.v4();

  /// Shows the cache, then syncs and keeps listening. Safe to call again.
  Future<void> watch() async {
    await _publish();
    final user = _userId;
    if (user != _watchingUser) {
      _channel?.unsubscribe();
      _channel = null;
      _watchingUser = user;
      if (user != null) {
        // The others in the house and the assistant on the PC write here too.
        final channel = _client.channel('pharmacy-$user');
        for (final table in [_members, ..._tables]) {
          channel.onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: table,
            callback: (_) => sync(),
          );
        }
        _channel = channel.subscribe();
      }
    }
    _lifecycle ??= AppLifecycleListener(onResume: sync);
    unawaited(sync());
  }

  // --- Sharing (needs a connection) ---

  /// Asks to share the pharmacy a scanned package is in: 'accepted' (already
  /// does), 'pending' (its owner has to accept) or 'not_found'.
  Future<String> requestAccess(String packageId) async {
    final status = await _client.rpc('request_pharmacy_access',
        params: {'package': packageId}) as String;
    unawaited(sync());
    return status;
  }

  Future<void> accept(PharmacyMember member) async {
    await _client
        .from(_members)
        .update({'status': 'accepted'}).eq('id', member.id);
    await sync();
  }

  /// Refuses a request, removes someone, or leaves.
  Future<void> removeMember(PharmacyMember member) async {
    await _client.from(_members).delete().eq('id', member.id);
    await sync();
  }

  // --- Writes ---

  /// Adds the row, or replaces the one with its id.
  Future<void> save(PharmacyRow row) => _save(row, archived: false);

  Future<void> archive(PharmacyRow row) => _save(row, archived: true);

  /// [amount] in the stock unit; negative for a recount that found less.
  Future<void> moveStock(MedPackage package, double amount, String reason) =>
      save(StockMove(
        id: newId(),
        packageId: package.id,
        amount: amount,
        reason: reason,
        createdAt: DateTime.now(),
      ));

  Future<void> _save(PharmacyRow row, {required bool archived}) async {
    final user = _userId;
    if (user == null) return;
    final now = DateTime.now().toUtc().toIso8601String();
    final db = await LocalDb.instance;
    final json = {
      ...row.toJson(),
      'user_id': row is HealthEvent ? user : _pharmacyFor(row, user),
      'archived_at': archived ? now : null,
      'updated_at': now,
    };
    if (row is MedDose) {
      final mine = row.person == kMe;
      json['taken_by'] = mine ? user : _accounts[row.person];
      if (mine) json['person'] = _myName(user);
    }
    await db.insert(_local, _toDb(row.table, json, user, dirty: true),
        conflictAlgorithm: ConflictAlgorithm.replace);
    await _publish();
    unawaited(sync());
  }

  /// Where it already is, else its parent's pharmacy, else the user's.
  String _pharmacyFor(PharmacyRow row, String user) =>
      _pharmacyOf[row.id] ??
      _pharmacyOf[row.parentId] ??
      data.value.members
          .where((m) => m.accepted && m.memberId == user)
          .firstOrNull
          ?.ownerId ??
      user;

  /// The name the others see on this user's doses.
  String _myName(String user) {
    for (final m in data.value.members) {
      if (m.memberId == user) return m.memberName;
      if (m.ownerId == user) return m.ownerName;
    }
    final account = _client.auth.currentUser;
    final name = '${account?.userMetadata?['display_name'] ?? ''}'.trim();
    if (name.isNotEmpty) return name;
    final email = (account?.email ?? '').split('@').first;
    return email.isEmpty ? kMe : email;
  }

  /// [viewer]: whose cache this is, not whose pharmacy.
  static Map<String, dynamic> _toDb(
          String table, Map<String, dynamic> json, String viewer,
          {required bool dirty}) =>
      {
        'id': json['id'],
        'tbl': table,
        'user_id': viewer,
        'data': jsonEncode(json),
        'updated_at': json['updated_at'] ?? json['created_at'],
        'dirty': dirty ? 1 : 0,
      };

  Future<void> _publish() async {
    final user = _userId;
    if (user == null) {
      data.value = const PharmacyData();
      _pharmacyOf = {};
      _accounts = {};
      return;
    }
    final db = await LocalDb.instance;
    final rows =
        await db.query(_local, where: 'user_id = ?', whereArgs: [user]);
    final byTable = {
      for (final t in [_members, ..._tables]) t: <Map<String, dynamic>>[]
    };
    final pharmacyOf = <String, String>{};
    final accounts = <String, String>{};
    for (final r in rows) {
      final json = jsonDecode(r['data'] as String) as Map<String, dynamic>;
      final table = r['tbl'] as String;
      if (table != _members) {
        pharmacyOf[json['id'] as String] = json['user_id'] as String;
      }
      if (table == 'medication_doses' && json['taken_by'] != null) {
        if (json['taken_by'] == user) {
          json['person'] = kMe;
        } else {
          accounts[json['person'] as String] = json['taken_by'] as String;
        }
      }
      if (_keepArchived.contains(table) || json['archived_at'] == null) {
        byTable[table]?.add(json);
      }
    }
    final members = byTable[_members]!.map(PharmacyMember.fromJson).toList();
    for (final m in members) {
      if (!m.accepted) continue;
      if (m.memberId == user) {
        accounts[m.ownerName] = m.ownerId;
      } else {
        accounts[m.memberName] = m.memberId;
      }
    }
    _pharmacyOf = pharmacyOf;
    _accounts = accounts;
    data.value = PharmacyData(
      myId: user,
      members: members,
      allMedications: byTable['medications']!.map(Medication.fromJson).toList(),
      allPackages:
          byTable['medication_packages']!.map(MedPackage.fromJson).toList()
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
      moves: byTable['medication_stock_moves']!.map(StockMove.fromJson).toList(),
      doses: byTable['medication_doses']!.map(MedDose.fromJson).toList()
        ..sort((a, b) => b.takenAt.compareTo(a.takenAt)),
      events: byTable[_events]!.map(HealthEvent.fromJson).toList()
        ..sort((a, b) => b.startedAt.compareTo(a.startedAt)),
    );
  }

  // --- Sync ---

  /// Sends what is pending, then replaces the cache with the server's
  /// rows. Retries by itself while offline.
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
      final members = await _client.from(_members).select();
      final pharmacies = {
        user,
        for (final m in members)
          if (m['status'] == 'accepted' && m['member_id'] == user)
            m['owner_id'] as String,
      };
      await _push(user, pharmacies);
      await _pull(user, pharmacies, members);
      missingTable.value = false;
      await _publish();
    } catch (e) {
      debugPrint('Pharmacy sync failed: $e');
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

  Future<void> _push(String user, Set<String> pharmacies) async {
    final db = await LocalDb.instance;
    for (final table in _tables) {
      final rows = await db.query(_local,
          where: 'user_id = ? AND tbl = ? AND dirty = 1',
          whereArgs: [user, table]);
      final send = <Map<String, dynamic>>[];
      for (final r in rows) {
        final json = jsonDecode(r['data'] as String) as Map<String, dynamic>;
        // No longer shares that pharmacy: it would be refused forever.
        if (pharmacies.contains(json['user_id'])) {
          send.add(json);
        } else {
          await db.delete(_local, where: 'id = ?', whereArgs: [r['id']]);
        }
      }
      if (send.isEmpty) continue;
      await _client.from(table).upsert(send);
      for (final r in rows) {
        // Edited again while it was being sent: stays dirty.
        await db.update(_local, {'dirty': 0},
            where: 'id = ? AND updated_at = ?',
            whereArgs: [r['id'], r['updated_at']]);
      }
    }
  }

  Future<void> _pull(String user, Set<String> pharmacies,
      List<Map<String, dynamic>> members) async {
    final pulled = [
      for (final m in members) _toDb(_members, m, user, dirty: false),
    ];
    for (final table in _tables) {
      // In pages: the server caps one answer, and the stock needs every
      // dose ever taken.
      for (var from = 0;; from += _pageSize) {
        var query = _client.from(table).select().inFilter(
            'user_id', table == _events ? [user] : pharmacies.toList());
        if (!_keepArchived.contains(table)) {
          query = query.isFilter('archived_at', null);
        }
        final page =
            await query.order('id').range(from, from + _pageSize - 1);
        pulled.addAll(
            [for (final j in page) _toDb(table, j, user, dirty: false)]);
        if (page.length < _pageSize) break;
      }
    }
    final db = await LocalDb.instance;
    await db.transaction((txn) async {
      await txn.delete(_local,
          where: 'user_id = ? AND dirty = 0', whereArgs: [user]);
      final batch = txn.batch();
      for (final row in pulled) {
        // ignore: a row edited here meanwhile is newer than the server's.
        batch.insert(_local, row, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    });
  }
}
