import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart' as ffi_web;

/// Local SQLite cache. Todos, categories and contacts are mirrored here
/// so the UI reads/writes instantly and offline; pending_ops holds writes
/// that still need to be pushed to Supabase. Gastos + Compras (purchases,
/// shopping items, purchase categories, list owners) work the same way
/// with their own queue, list_pending_ops (see ListsRepository).
///
/// On the web the database lives in memory only: the browser is online
/// anyway, so nothing is persisted there and every visit starts with a
/// fresh pull. The repositories don't know the difference.
class LocalDb {
  LocalDb._();

  static Database? _db;

  /// Must run before any db access. Web needs the wasm-backed factory
  /// (on the main thread: an in-memory db needs no shared worker);
  /// desktop platforms need the ffi factory instead of the mobile plugin.
  static void initPlatform() {
    if (kIsWeb) {
      databaseFactory = ffi_web.databaseFactoryFfiWebNoWebWorker;
    } else if (Platform.isWindows || Platform.isLinux) {
      ffi.sqfliteFfiInit();
      databaseFactory = ffi.databaseFactoryFfi;
    }
  }

  static Future<Database> get instance async {
    if (_db != null) return _db!;
    _db = await openDatabase(
      kIsWeb
          ? inMemoryDatabasePath
          : p.join(await getDatabasesPath(), 'recettas_cache.db'),
      version: 10,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE todos (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            title TEXT NOT NULL,
            is_completed INTEGER NOT NULL DEFAULT 0,
            category_id TEXT,
            sort_order INTEGER NOT NULL DEFAULT 0,
            is_archived INTEGER NOT NULL DEFAULT 0,
            created_at TEXT,
            completed_at TEXT,
            assignee_ids TEXT NOT NULL DEFAULT '[]',
            today_on TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE todo_categories (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            name TEXT NOT NULL,
            color_value INTEGER NOT NULL,
            created_at TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE pending_ops (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            type TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute(_createGpsRecordingsSql);
        await db.execute(_createGpsPointsSql);
        await db.execute(_createGpsPointsIndexSql);
        await db.execute(_createVoiceUploadsSql);
        await db.execute(_createContactsSql);
        await _createListTables(db);
        await db.execute(_createHomeItemsSql);
        await db.execute(_createPharmacyRowsSql);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
              'ALTER TABLE todos ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 3) {
          await db.execute(_createGpsRecordingsSql);
          await db.execute(_createGpsPointsSql);
          await db.execute(_createGpsPointsIndexSql);
        }
        if (oldVersion < 4) {
          await db.execute('ALTER TABLE todos ADD COLUMN completed_at TEXT');
        }
        if (oldVersion < 5) {
          await db.execute(_createVoiceUploadsSql);
        }
        if (oldVersion < 6) {
          await db.execute(
              "ALTER TABLE todos ADD COLUMN assignee_ids TEXT NOT NULL DEFAULT '[]'");
          await db.execute('ALTER TABLE todos ADD COLUMN today_on TEXT');
          await db.execute(_createContactsSql);
        }
        if (oldVersion < 7 && oldVersion >= 5) {
          await db.execute(
              "ALTER TABLE voice_uploads ADD COLUMN language TEXT NOT NULL DEFAULT 'pt'");
        }
        if (oldVersion < 8) {
          await _createListTables(db);
        }
        if (oldVersion < 9) {
          await db.execute(_createHomeItemsSql);
          // Older than 5 just got the table, with the column, above.
          if (oldVersion >= 5) {
            await db.execute('ALTER TABLE voice_uploads ADD COLUMN target TEXT');
          }
        }
        if (oldVersion < 10) {
          await db.execute(_createPharmacyRowsSql);
        }
      },
    );
    return _db!;
  }

  /// Gastos + Compras, mirrored for offline use (ListsRepository).
  static Future<void> _createListTables(Database db) async {
    await db.execute('''
      CREATE TABLE purchases (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        purchase_date TEXT NOT NULL,
        item TEXT NOT NULL,
        valor REAL NOT NULL,
        local TEXT,
        category_id TEXT,
        receipt_job_id TEXT,
        created_at TEXT
      )
    ''');
    await db.execute(
        'CREATE INDEX idx_purchases_date ON purchases(purchase_date)');
    await db.execute('''
      CREATE TABLE shopping_items (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        item TEXT NOT NULL,
        is_purchased INTEGER NOT NULL DEFAULT 0,
        purchase_id TEXT,
        purchased_at TEXT,
        created_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_categories (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        color_value INTEGER NOT NULL,
        created_at TEXT
      )
    ''');
    // Lists the user can write to (own + accepted invites), so new items
    // can still pick their list offline.
    await db.execute('''
      CREATE TABLE list_owners (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        is_mine INTEGER NOT NULL,
        position INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE list_pending_ops (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
  }

  static const _createGpsRecordingsSql = '''
    CREATE TABLE gps_recordings (
      id TEXT PRIMARY KEY,
      started_at TEXT NOT NULL,
      ended_at TEXT,
      interval_seconds INTEGER NOT NULL,
      distance_meters REAL NOT NULL DEFAULT 0,
      point_count INTEGER NOT NULL DEFAULT 0,
      preview_points TEXT,
      created_at TEXT NOT NULL
    )
  ''';

  static const _createGpsPointsSql = '''
    CREATE TABLE gps_points (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      recording_id TEXT NOT NULL,
      sequence INTEGER NOT NULL,
      lat REAL NOT NULL,
      lng REAL NOT NULL,
      altitude REAL,
      timestamp TEXT NOT NULL
    )
  ''';

  /// Voice notes recorded on this device that haven't reached Supabase
  /// yet; the audio file stays on disk until the upload succeeds.
  static const _createVoiceUploadsSql = '''
    CREATE TABLE voice_uploads (
      id TEXT PRIMARY KEY,
      user_id TEXT NOT NULL,
      file_path TEXT NOT NULL,
      duration_seconds INTEGER NOT NULL,
      recorded_at TEXT NOT NULL,
      language TEXT NOT NULL DEFAULT 'pt',
      target TEXT
    )
  ''';

  /// "Farmácia" (PharmacyRepository): the rows of its four server tables
  /// (tbl), as JSON; dirty = 1 still has to be sent.
  static const _createPharmacyRowsSql = '''
    CREATE TABLE pharmacy_rows (
      id TEXT PRIMARY KEY,
      tbl TEXT NOT NULL,
      user_id TEXT NOT NULL,
      data TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      dirty INTEGER NOT NULL DEFAULT 0
    )
  ''';

  /// "Casa" (HomeItemsRepository): each row is the item as JSON; dirty = 1
  /// still has to be sent.
  static const _createHomeItemsSql = '''
    CREATE TABLE home_items (
      id TEXT PRIMARY KEY,
      user_id TEXT NOT NULL,
      data TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      dirty INTEGER NOT NULL DEFAULT 0
    )
  ''';

  /// "Pessoas", needed offline to turn "@nickname" tags into assignees.
  static const _createContactsSql = '''
    CREATE TABLE contacts (
      id TEXT PRIMARY KEY,
      owner_id TEXT NOT NULL,
      email TEXT NOT NULL,
      nickname TEXT NOT NULL,
      contact_user_id TEXT,
      created_at TEXT
    )
  ''';

  static const _createGpsPointsIndexSql =
      'CREATE INDEX idx_gps_points_recording_id ON gps_points(recording_id)';
}
