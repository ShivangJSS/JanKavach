import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._();

  static final AppDatabase instance = AppDatabase._();

  static const String _databaseName = 'jan_kavach.db';
  static const int _databaseVersion = 8;

  Database? _database;

  @visibleForTesting
  void setDatabaseForTest(Database? db) {
    _database = db;
  }

  Future<Database> get database async {
    if (_database != null) return _database!;

    final dbDirectory = await getDatabasesPath();
    final dbPath = p.join(dbDirectory, _databaseName);

    _database = await openDatabase(
      dbPath,
      version: _databaseVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );

    try {
      await _database!.execute(
        'ALTER TABLE beneficiary_records ADD COLUMN user_id TEXT',
      );
    } catch (_) {}

    try {
      await _database!.execute(
        'ALTER TABLE beneficiary_cache ADD COLUMN user_id TEXT',
      );
    } catch (_) {}

    try {
      await _database!.execute(
        'ALTER TABLE sync_queue ADD COLUMN payload TEXT',
      );
    } catch (_) {}

    try {
      await _database!.execute('''
        CREATE TABLE IF NOT EXISTS scheme_catalog (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          catalog_version TEXT NOT NULL,
          checksum TEXT NOT NULL,
          total_schemes INTEGER NOT NULL DEFAULT 0,
          total_rules INTEGER NOT NULL DEFAULT 0,
          schemes_json TEXT NOT NULL,
          attributes_json TEXT NOT NULL,
          lookups_json TEXT NOT NULL,
          is_active INTEGER NOT NULL DEFAULT 1,
          sync_status TEXT NOT NULL DEFAULT 'synced',
          synced_at TEXT NOT NULL
        )
      ''');
    } catch (_) {}

    try {
      await _database!.execute(
        "ALTER TABLE scheme_catalog ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'synced'",
      );
    } catch (_) {}

    try {
      await _database!.execute('''
        CREATE TABLE IF NOT EXISTS beneficiary_members (
          local_id INTEGER PRIMARY KEY AUTOINCREMENT,
          server_id INTEGER,
          beneficiary_id INTEGER NOT NULL,
          name TEXT NOT NULL,
          relation TEXT,
          gender TEXT,
          dob TEXT,
          age INTEGER,
          education_level TEXT,
          occupation TEXT,
          is_disabled INTEGER NOT NULL DEFAULT 0,
          is_student INTEGER NOT NULL DEFAULT 0,
          remarks TEXT,
          sync_state TEXT NOT NULL DEFAULT 'synced',
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');
    } catch (_) {}

    try {
      await _createGeographyTables(_database!);
    } catch (_) {}

    try {
      await _createEligibilityDataTables(_database!);
    } catch (_) {}

    // Self-healing: repair any legacy records where local drafts were fake-stamped with server_id
    try {
      await _database!.execute('''
        UPDATE beneficiary_records
        SET server_id = NULL,
            record_state = CASE WHEN record_state = 'synced' THEN 'pending_sync' ELSE record_state END
        WHERE beneficiary_code LIKE 'LOCAL-%'
           OR beneficiary_code IS NULL
           OR (record_state != 'synced' AND server_id IS NOT NULL)
      ''');
    } catch (_) {}

    return _database!;
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE beneficiary_records (
        local_id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        user_id TEXT,
        beneficiary_code TEXT,
        form_data TEXT NOT NULL,
        current_step INTEGER NOT NULL DEFAULT 0,
        record_state TEXT NOT NULL DEFAULT 'draft',
        sync_error TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        last_synced_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE geography_cache (
        cache_key TEXT PRIMARY KEY,
        data TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_type TEXT NOT NULL,
        entity_local_id INTEGER NOT NULL,
        operation TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        retry_count INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        payload TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_cache (
        server_id INTEGER PRIMARY KEY,
        beneficiary_code TEXT,
        name TEXT,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS scheme_cache (
        scheme_id INTEGER PRIMARY KEY,
        scheme_code TEXT,
        scheme_name TEXT,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS eligibility_cache (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        beneficiary_id INTEGER NOT NULL,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL,
        UNIQUE(beneficiary_id)
      )
    ''');

    await db.execute('''
      CREATE INDEX idx_beneficiary_state
      ON beneficiary_records(record_state)
    ''');

    await db.execute('''
      CREATE INDEX idx_sync_queue_status
      ON sync_queue(status, id)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS scheme_catalog (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        catalog_version TEXT NOT NULL,
        checksum TEXT NOT NULL,
        total_schemes INTEGER NOT NULL DEFAULT 0,
        total_rules INTEGER NOT NULL DEFAULT 0,
        schemes_json TEXT NOT NULL,
        attributes_json TEXT NOT NULL,
        lookups_json TEXT NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        synced_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_members (
        local_id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        beneficiary_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        relation TEXT,
        gender TEXT,
        dob TEXT,
        age INTEGER,
        education_level TEXT,
        occupation TEXT,
        is_disabled INTEGER NOT NULL DEFAULT 0,
        is_student INTEGER NOT NULL DEFAULT 0,
        remarks TEXT,
        sync_state TEXT NOT NULL DEFAULT 'synced',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_eligibility_beneficiary
      ON eligibility_cache(beneficiary_id)
    ''');
    await _createGeographyTables(db);
    await _createEligibilityDataTables(db);
  }

  Future<void> _createEligibilityDataTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_profile_attributes (
        beneficiary_id INTEGER NOT NULL,
        attribute_key TEXT NOT NULL,
        value_text TEXT,
        value_number REAL,
        value_bool INTEGER,
        value_date TEXT,
        source TEXT,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (beneficiary_id, attribute_key)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_bpa_beneficiary
      ON beneficiary_profile_attributes(beneficiary_id)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_documents_cache (
        id INTEGER NOT NULL DEFAULT 0,
        beneficiary_id INTEGER NOT NULL,
        document_type_id INTEGER NOT NULL DEFAULT 0,
        code TEXT,
        document_name TEXT,
        verification_status TEXT NOT NULL DEFAULT 'Pending',
        data TEXT,
        cached_at TEXT NOT NULL,
        PRIMARY KEY (beneficiary_id, document_type_id, id)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_bdc_beneficiary
      ON beneficiary_documents_cache(beneficiary_id)
    ''');
  }

  Future<void> _createGeographyTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_states (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_districts (
        id INTEGER PRIMARY KEY,
        state_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_geo_districts_state
      ON geo_districts(state_id, name)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_blocks (
        id INTEGER PRIMARY KEY,
        district_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_geo_blocks_district
      ON geo_blocks(district_id, name)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_gram_panchayats (
        id INTEGER PRIMARY KEY,
        block_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_geo_gps_block
      ON geo_gram_panchayats(block_id, name)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_villages (
        id INTEGER PRIMARY KEY,
        block_id INTEGER,
        gram_panchayat_id INTEGER,
        name TEXT NOT NULL,
        area_type TEXT,
        pincode TEXT
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_geo_villages_gp
      ON geo_villages(gram_panchayat_id, name)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_geo_villages_block
      ON geo_villages(block_id, name)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_states_staging (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_districts_staging (
        id INTEGER PRIMARY KEY,
        state_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_blocks_staging (
        id INTEGER PRIMARY KEY,
        district_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_gram_panchayats_staging (
        id INTEGER PRIMARY KEY,
        block_id INTEGER NOT NULL,
        name TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_villages_staging (
        id INTEGER PRIMARY KEY,
        block_id INTEGER,
        gram_panchayat_id INTEGER,
        name TEXT NOT NULL,
        area_type TEXT,
        pincode TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS geo_sync_checkpoint (
        entity TEXT PRIMARY KEY,
        next_after_id INTEGER NOT NULL DEFAULT 0,
        downloaded_count INTEGER NOT NULL DEFAULT 0,
        expected_count INTEGER NOT NULL DEFAULT 0,
        chunks_completed INTEGER NOT NULL DEFAULT 0,
        has_more INTEGER NOT NULL DEFAULT 1,
        completed INTEGER NOT NULL DEFAULT 0,
        summary_json TEXT,
        updated_at TEXT NOT NULL
      )
    ''');
  }


  Future<void> _onUpgrade(
      Database db,
      int oldVersion,
      int newVersion,
      ) async {
    if (oldVersion < 8) {
      try {
        await db.execute(
          "ALTER TABLE scheme_catalog ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'synced'",
        );
      } catch (_) {}
      await _createEligibilityDataTables(db);
    }
    if (oldVersion < 7) {
      await _createGeographyTables(db);
    }
    if (oldVersion < 6) {
      try {
        await db.execute('ALTER TABLE sync_queue ADD COLUMN payload TEXT');
      } catch (_) {}

      await db.execute('''
      CREATE TABLE IF NOT EXISTS scheme_catalog (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        catalog_version TEXT NOT NULL,
        checksum TEXT NOT NULL,
        total_schemes INTEGER NOT NULL DEFAULT 0,
        total_rules INTEGER NOT NULL DEFAULT 0,
        schemes_json TEXT NOT NULL,
        attributes_json TEXT NOT NULL,
        lookups_json TEXT NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        synced_at TEXT NOT NULL
      )
    ''');

      await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_members (
        local_id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        beneficiary_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        relation TEXT,
        gender TEXT,
        dob TEXT,
        age INTEGER,
        education_level TEXT,
        occupation TEXT,
        is_disabled INTEGER NOT NULL DEFAULT 0,
        is_student INTEGER NOT NULL DEFAULT 0,
        remarks TEXT,
        sync_state TEXT NOT NULL DEFAULT 'synced',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    }
    if (oldVersion < 2) {
      await db.execute('''
      CREATE TABLE IF NOT EXISTS geography_cache (
        cache_key TEXT PRIMARY KEY,
        data TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    }

    if (oldVersion < 4) {
      await db.execute('''
      CREATE TABLE IF NOT EXISTS beneficiary_cache (
        server_id INTEGER PRIMARY KEY,
        beneficiary_code TEXT,
        name TEXT,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL
      )
    ''');

      await db.execute('''
      CREATE TABLE IF NOT EXISTS scheme_cache (
        scheme_id INTEGER PRIMARY KEY,
        scheme_code TEXT,
        scheme_name TEXT,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL
      )
    ''');

      await db.execute('''
      CREATE TABLE IF NOT EXISTS eligibility_cache (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        beneficiary_id INTEGER NOT NULL,
        data TEXT NOT NULL,
        cached_at TEXT NOT NULL,
        UNIQUE(beneficiary_id)
      )
    ''');

      await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_eligibility_beneficiary
      ON eligibility_cache(beneficiary_id)
    ''');
    }
  }

  Future<void> clearUserScopedData({String? keepUserId}) async {
    try {
      final db = await database;
      await db.transaction((txn) async {
        if (keepUserId != null && keepUserId.isNotEmpty) {
          // Preserve current user's cached beneficiaries and records!
          // Only purge data belonging to OTHER users.
          await txn.delete(
            'beneficiary_cache',
            where: 'user_id IS NOT NULL AND user_id != ?',
            whereArgs: [keepUserId],
          );
          await txn.delete(
            'beneficiary_records',
            where: 'user_id IS NOT NULL AND user_id != ?',
            whereArgs: [keepUserId],
          );
        } else {
          await txn.delete('beneficiary_cache');
          await txn.delete('eligibility_cache');
          await txn.delete(
            'geography_cache',
            where: "cache_key LIKE 'beneficiary_%'",
          );
          await txn.delete('beneficiary_records');
          await txn.delete('beneficiary_profile_attributes');
          await txn.delete('beneficiary_documents_cache');
          await txn.delete('sync_queue');
        }
      });
    } catch (_) {}
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
