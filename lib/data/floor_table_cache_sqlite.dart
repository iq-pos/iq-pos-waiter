import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import '../models/floor_table_model.dart';
import 'floor_table_cache.dart';

/// Selects the cache this platform can actually use (`InMemoryFloorTableCache`
/// automatically in unit/widget tests unless `SqliteFloorTableCache` is
/// constructed directly with [directoryOverride]).
FloorTableCache createFloorTableCache() {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return InMemoryFloorTableCache();
  }
  return SqliteFloorTableCache();
}

class SqliteFloorTableCache implements FloorTableCache {
  Database? _db;
  bool _opened = false;

  final InMemoryFloorTableCache _fallback = InMemoryFloorTableCache();

  static const String _fileName = 'pos_floor_plan.db';
  static const int _schemaVersion = 4;
  static const int _batchSize = 200;

  static int _effectiveLocationId(int? locationId) =>
      (locationId != null && locationId > 0) ? locationId : 0;

  static String _syncedAtKey(String businessId, int locationId) =>
      '${businessId}_${locationId}_synced_at';

  @visibleForTesting
  static String? directoryOverride;

  @override
  bool get isPersistent => _db != null;

  @override
  Future<void> open() async {
    if (_opened) return;
    _opened = true;

    try {
      final factory = _databaseFactory();
      if (factory == null) return;

      final String directory;
      if (directoryOverride != null) {
        directory = directoryOverride!;
      } else if (Platform.environment.containsKey('FLUTTER_TEST')) {
        directory = Directory.systemTemp.path;
      } else {
        directory = (await getApplicationSupportDirectory()).path;
      }
      final path = p.join(directory, _fileName);

      _db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: _schemaVersion,
          onCreate: (db, version) => _createSchema(db),
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 3) {
              await _dropSchema(db);
              await _createSchema(db);
              return;
            }
            if (oldVersion < 4) {
              await _migrateToV4(db);
            }
          },
        ),
      );

      try {
        await _db?.execute(
          'ALTER TABLE tables ADD COLUMN pax INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
    } catch (error) {
      _db = null;
      debugPrint('FloorTableCache unavailable, running without it: $error');
    }
  }

  static ffi.DatabaseFactory? _databaseFactory() {
    if (Platform.isAndroid || Platform.isIOS) return databaseFactory;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      ffi.sqfliteFfiInit();
      return ffi.databaseFactoryFfi;
    }
    return null;
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS floors (
        id           INTEGER NOT NULL,
        business_id  TEXT    NOT NULL,
        location_id  INTEGER NOT NULL DEFAULT 0,
        name         TEXT    NOT NULL,
        table_count  INTEGER NOT NULL DEFAULT 0,
        payload      TEXT    NOT NULL,
        PRIMARY KEY (business_id, location_id, id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS tables (
        id                  INTEGER NOT NULL,
        business_id         TEXT    NOT NULL,
        location_id         INTEGER NOT NULL DEFAULT 0,
        floor_id            INTEGER NOT NULL,
        floor_name          TEXT,
        table_name          TEXT    NOT NULL,
        status              TEXT    NOT NULL DEFAULT 'Available',
        pax                 INTEGER NOT NULL DEFAULT 0,
        has_active_order    INTEGER NOT NULL DEFAULT 0,
        active_order_id     INTEGER,
        active_order_number TEXT,
        payload             TEXT    NOT NULL,
        PRIMARY KEY (business_id, location_id, id)
      )
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tables_floor ON tables(business_id, location_id, floor_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tables_status ON tables(business_id, location_id, status)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS floor_sync_meta (
        key   TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
  }

  static Future<void> _migrateToV4(Database db) async {
    await db.execute('DROP TABLE IF EXISTS floors_v3_legacy');
    await db.execute('DROP TABLE IF EXISTS tables_v3_legacy');
    try {
      await db.execute('ALTER TABLE floors RENAME TO floors_v3_legacy');
    } catch (_) {}
    try {
      await db.execute('ALTER TABLE tables RENAME TO tables_v3_legacy');
    } catch (_) {}
    await db.execute('DROP INDEX IF EXISTS idx_tables_floor');
    await db.execute('DROP INDEX IF EXISTS idx_tables_status');

    await _createSchema(db);

    try {
      final hasOldFloors = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='floors_v3_legacy'",
      ))
          .isNotEmpty;
      if (hasOldFloors) {
        await db.execute('''
          INSERT OR REPLACE INTO floors (
            id, business_id, location_id, name, table_count, payload
          )
          SELECT id, business_id, 0, name, table_count, payload
            FROM floors_v3_legacy
        ''');
      }
    } catch (_) {}

    try {
      final hasOldTables = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='tables_v3_legacy'",
      ))
          .isNotEmpty;
      if (hasOldTables) {
        await db.execute('''
          INSERT OR REPLACE INTO tables (
            id, business_id, location_id, floor_id, floor_name, table_name,
            status, pax, has_active_order, active_order_id,
            active_order_number, payload
          )
          SELECT id, business_id, 0, floor_id, floor_name, table_name,
                 status, COALESCE(pax, 0), has_active_order, active_order_id,
                 active_order_number, payload
            FROM tables_v3_legacy
        ''');
      }
    } catch (_) {}

    try {
      final metaRows = await db.query('floor_sync_meta');
      for (final row in metaRows) {
        final key = row['key']?.toString() ?? '';
        if (key.endsWith('_synced_at')) {
          final prefix = key.substring(0, key.length - '_synced_at'.length);
          // Skip keys that already carry `<businessId>_<locationId>_synced_at`.
          final parts = prefix.split('_');
          final alreadyScoped = parts.length >= 2 && int.tryParse(parts.last) != null;
          if (!alreadyScoped && prefix.isNotEmpty) {
            await db.insert(
              'floor_sync_meta',
              {
                'key': _syncedAtKey(prefix, 0),
                'value': row['value'],
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            await db.delete(
              'floor_sync_meta',
              where: 'key = ?',
              whereArgs: [key],
            );
          }
        }
      }
    } catch (_) {}

    await db.execute('DROP TABLE IF EXISTS floors_v3_legacy');
    await db.execute('DROP TABLE IF EXISTS tables_v3_legacy');
  }

  static Future<void> _dropSchema(Database db) async {
    await db.execute('DROP TABLE IF EXISTS tables');
    await db.execute('DROP TABLE IF EXISTS floors');
    await db.execute('DROP TABLE IF EXISTS floor_sync_meta');
  }

  Future<void> close() async {
    final db = _db;
    if (db == null) return;
    _db = null;
    _opened = false;
    try {
      await db.close();
    } catch (e) {
      debugPrint('FloorTableCache.close error: $e');
    }
  }

  @override
  Future<CachedFloorPlan> read(String businessId, {int? locationId}) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) return _fallback.read(businessId, locationId: locId);

    try {
      final floorRows = await db.query(
        'floors',
        where: 'business_id = ? AND location_id = ?',
        whereArgs: [businessId, locId],
        orderBy: 'id ASC',
      );
      final tableRows = await db.query(
        'tables',
        where: 'business_id = ? AND location_id = ?',
        whereArgs: [businessId, locId],
        orderBy: 'id ASC',
      );

      if (floorRows.isEmpty && tableRows.isEmpty) {
        return const CachedFloorPlan.empty();
      }

      final floors = floorRows.map((r) {
        final payload =
            jsonDecode(r['payload'] as String) as Map<String, dynamic>;
        return FloorModel.fromJson(payload);
      }).toList();

      final tables = tableRows.map((r) {
        final payload =
            jsonDecode(r['payload'] as String) as Map<String, dynamic>;
        final rawShape = payload['shape'] as String? ?? 'Square';
        final double defaultW = rawShape == 'Rectangle' ? 140.0 : 100.0;
        final double defaultH = rawShape == 'Rectangle' ? 90.0 : 100.0;

        final rawPax = r['pax'] ?? payload['pax'];
        final int paxCount = rawPax is int
            ? rawPax
            : rawPax is num
                ? rawPax.toInt()
                : int.tryParse(rawPax?.toString() ?? '') ?? 0;

        return TableModel(
          id: r['id'] as int,
          floorId: r['floor_id'] as int,
          floorName: r['floor_name'] as String?,
          tableName: r['table_name'] as String,
          status: r['status'] as String,
          pax: paxCount,
          shape: rawShape,
          positionX: (payload['position_x'] as num?)?.toDouble() ?? 0.0,
          positionY: (payload['position_y'] as num?)?.toDouble() ?? 0.0,
          width: (payload['width'] as num?)?.toDouble() ?? defaultW,
          height: (payload['height'] as num?)?.toDouble() ?? defaultH,
          hasActiveOrder: (r['has_active_order'] as int) == 1,
          activeOrderId: r['active_order_id'] as int?,
          activeOrderNumber: r['active_order_number'] as String?,
          qrUrl: payload['qr_url'] as String?,
          qrDataUrl: payload['qr_data_url'] as String?,
          createdAt: payload['created_at'] as String?,
          businessId: businessId,
        );
      }).toList();

      final metaRows = await db.query(
        'floor_sync_meta',
        where: 'key = ?',
        whereArgs: [_syncedAtKey(businessId, locId)],
        limit: 1,
      );
      final syncedAt = metaRows.isNotEmpty
          ? DateTime.tryParse(metaRows.first['value'] as String? ?? '')
          : null;

      return CachedFloorPlan(
        floors: floors,
        tables: tables,
        syncedAt: syncedAt,
      );
    } catch (e) {
      debugPrint('FloorTableCache.read error: $e');
      return _fallback.read(businessId, locationId: locId);
    }
  }

  @override
  Future<void> retainOnly(String businessId, {int? locationId}) async {
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.retainOnly(businessId, locationId: locationId);
      return;
    }
    try {
      if (locationId != null) {
        final locId = _effectiveLocationId(locationId);
        await db.delete(
          'floors',
          where: 'business_id != ? OR location_id != ?',
          whereArgs: [businessId, locId],
        );
        await db.delete(
          'tables',
          where: 'business_id != ? OR location_id != ?',
          whereArgs: [businessId, locId],
        );
        await db.delete(
          'floor_sync_meta',
          where: 'key != ?',
          whereArgs: [_syncedAtKey(businessId, locId)],
        );
      } else {
        await db.delete(
          'floors',
          where: 'business_id != ?',
          whereArgs: [businessId],
        );
        await db.delete(
          'tables',
          where: 'business_id != ?',
          whereArgs: [businessId],
        );
        await db.delete(
          'floor_sync_meta',
          where: 'key NOT LIKE ?',
          whereArgs: ['${businessId}_%'],
        );
      }
      await _fallback.retainOnly(businessId, locationId: locationId);
    } catch (e) {
      debugPrint('FloorTableCache.retainOnly error: $e');
    }
  }

  @override
  Future<void> replaceFloorPlan({
    required String businessId,
    int? locationId,
    required List<FloorModel> floors,
    required List<TableModel> tables,
    required DateTime syncedAt,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.replaceFloorPlan(
        businessId: businessId,
        locationId: locId,
        floors: floors,
        tables: tables,
        syncedAt: syncedAt,
      );
      return;
    }
    try {
      await db.transaction((txn) async {
        await txn.delete('floors',
            where: 'business_id = ? AND location_id = ?',
            whereArgs: [businessId, locId]);
        await txn.delete('tables',
            where: 'business_id = ? AND location_id = ?',
            whereArgs: [businessId, locId]);

        for (var i = 0; i < floors.length; i += _batchSize) {
          final batch = txn.batch();
          for (final f in floors.skip(i).take(_batchSize)) {
            batch.insert(
              'floors',
              {
                'id': f.id,
                'business_id': businessId,
                'location_id': locId,
                'name': f.name,
                'table_count': f.tableCount,
                'payload': jsonEncode(f.toJson()),
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await batch.commit(noResult: true);
        }

        for (var i = 0; i < tables.length; i += _batchSize) {
          final batch = txn.batch();
          for (final t in tables.skip(i).take(_batchSize)) {
            batch.insert(
              'tables',
              _tableRow(businessId, locId, t),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await batch.commit(noResult: true);
        }

        await txn.insert(
          'floor_sync_meta',
          {
            'key': _syncedAtKey(businessId, locId),
            'value': syncedAt.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });

      await _fallback.replaceFloorPlan(
        businessId: businessId,
        locationId: locId,
        floors: floors,
        tables: tables,
        syncedAt: syncedAt,
      );
    } catch (e) {
      debugPrint('FloorTableCache.replaceFloorPlan error: $e');
    }
  }

  @override
  Future<void> updateTableStatus({
    required String businessId,
    int? locationId,
    required int tableId,
    required String status,
    required bool hasActiveOrder,
    int? activeOrderId,
    String? activeOrderNumber,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.updateTableStatus(
        businessId: businessId,
        locationId: locId,
        tableId: tableId,
        status: status,
        hasActiveOrder: hasActiveOrder,
        activeOrderId: activeOrderId,
        activeOrderNumber: activeOrderNumber,
      );
      return;
    }
    try {
      await db.update(
        'tables',
        {
          'status': status,
          'has_active_order': hasActiveOrder ? 1 : 0,
          'active_order_id': hasActiveOrder ? activeOrderId : null,
          'active_order_number': hasActiveOrder ? activeOrderNumber : null,
        },
        where: 'business_id = ? AND location_id = ? AND id = ?',
        whereArgs: [businessId, locId, tableId],
      );
      await _fallback.updateTableStatus(
        businessId: businessId,
        locationId: locId,
        tableId: tableId,
        status: status,
        hasActiveOrder: hasActiveOrder,
        activeOrderId: activeOrderId,
        activeOrderNumber: activeOrderNumber,
      );
    } catch (e) {
      debugPrint('FloorTableCache.updateTableStatus error: $e');
    }
  }

  @override
  Future<void> upsertFloors(
    String businessId,
    List<FloorModel> floors, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.upsertFloors(businessId, floors, locationId: locId);
      return;
    }
    try {
      final batch = db.batch();
      for (final f in floors) {
        batch.insert(
          'floors',
          {
            'id': f.id,
            'business_id': businessId,
            'location_id': locId,
            'name': f.name,
            'table_count': f.tableCount,
            'payload': jsonEncode(f.toJson()),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
      await _fallback.upsertFloors(businessId, floors, locationId: locId);
    } catch (e) {
      debugPrint('FloorTableCache.upsertFloors error: $e');
    }
  }

  @override
  Future<void> removeFloor(
    String businessId,
    int floorId, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.removeFloor(businessId, floorId, locationId: locId);
      return;
    }
    try {
      await db.delete(
        'floors',
        where: 'business_id = ? AND location_id = ? AND id = ?',
        whereArgs: [businessId, locId, floorId],
      );
      await db.delete(
        'tables',
        where: 'business_id = ? AND location_id = ? AND floor_id = ?',
        whereArgs: [businessId, locId, floorId],
      );
      await _fallback.removeFloor(businessId, floorId, locationId: locId);
    } catch (e) {
      debugPrint('FloorTableCache.removeFloor error: $e');
    }
  }

  @override
  Future<void> upsertTables(
    String businessId,
    List<TableModel> tables, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.upsertTables(businessId, tables, locationId: locId);
      return;
    }
    try {
      final batch = db.batch();
      for (final t in tables) {
        batch.insert(
          'tables',
          _tableRow(businessId, locId, t),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
      await _fallback.upsertTables(businessId, tables, locationId: locId);
    } catch (e) {
      debugPrint('FloorTableCache.upsertTables error: $e');
    }
  }

  @override
  Future<void> removeTable(
    String businessId,
    int tableId, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.removeTable(businessId, tableId, locationId: locId);
      return;
    }
    try {
      await db.delete(
        'tables',
        where: 'business_id = ? AND location_id = ? AND id = ?',
        whereArgs: [businessId, locId, tableId],
      );
      await _fallback.removeTable(businessId, tableId, locationId: locId);
    } catch (e) {
      debugPrint('FloorTableCache.removeTable error: $e');
    }
  }

  @override
  Future<void> clear() async {
    await open();
    final db = _db;
    if (db == null) {
      await _fallback.clear();
      return;
    }
    try {
      await db.delete('floors');
      await db.delete('tables');
      await db.delete('floor_sync_meta');
      await _fallback.clear();
    } catch (e) {
      debugPrint('FloorTableCache.clear error: $e');
    }
  }

  static Map<String, dynamic> _tableRow(
    String businessId,
    int locationId,
    TableModel t,
  ) => {
        'id': t.id,
        'business_id': businessId,
        'location_id': locationId,
        'floor_id': t.floorId,
        'floor_name': t.floorName,
        'table_name': t.tableName,
        'status': t.status,
        'pax': t.pax,
        'has_active_order': t.hasActiveOrder ? 1 : 0,
        'active_order_id': t.activeOrderId,
        'active_order_number': t.activeOrderNumber,
        'payload': jsonEncode(t.toJson()),
      };
}
