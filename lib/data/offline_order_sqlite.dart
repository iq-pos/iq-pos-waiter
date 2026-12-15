import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import '../services/app_mode_controller.dart';

/// Dedicated local SQLite store for Sub-Terminal Offline Quick Sale orders
/// (`subterminal_offline_orders.db`) with WAL mode, bounded RAM, and FIFO queue.
class OfflineOrderSqlite {
  OfflineOrderSqlite._();
  static final OfflineOrderSqlite instance = OfflineOrderSqlite._();

  static const String _dbName = 'subterminal_offline_orders.db';
  static const int _dbVersion = 1;

  Database? _db;
  bool _opened = false;
  Future<void>? _openFuture;

  // Fallback in-memory storage when running inside FLUTTER_TEST without native sqlite.
  final Map<String, Map<String, dynamic>> _memOrders = {};
  int _memOrderSeq = 0;
  int _memNegId = 0;

  @visibleForTesting
  static String? directoryOverride;

  Future<void> open() async {
    if (_opened && _db != null) return;
    if (_openFuture != null) return _openFuture;
    _openFuture = _doOpen();
    try {
      await _openFuture;
    } finally {
      _openFuture = null;
    }
  }

  Future<void> _doOpen() async {
    _opened = true;
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        directoryOverride == null) {
      return;
    }

    try {
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        ffi.sqfliteFfiInit();
        databaseFactory = ffi.databaseFactoryFfi;
      }

      final dirPath = directoryOverride ??
          (await getApplicationSupportDirectory()).path;
      final dbPath = p.join(dirPath, _dbName);

      _db = await openDatabase(
        dbPath,
        version: _dbVersion,
        onConfigure: (db) async {
          try {
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.rawQuery('PRAGMA synchronous = NORMAL');
          } catch (_) {}
        },
        onCreate: (db, _) async {
          await _createSchema(db);
        },
        onOpen: (db) async {
          await _createSchema(db);
        },
      );
    } catch (e) {
      debugPrint('SubTerminal OfflineOrderSqlite open error: $e');
    }
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS offline_orders (
        local_id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_order_uuid TEXT NOT NULL UNIQUE,
        business_id TEXT NOT NULL,
        location_id INTEGER NOT NULL DEFAULT 0,
        terminal_id INTEGER NOT NULL DEFAULT 0,
        order_number TEXT NOT NULL,
        order_type TEXT NOT NULL DEFAULT 'QuickSale',
        order_status TEXT NOT NULL DEFAULT 'Pending',
        grand_total REAL NOT NULL DEFAULT 0.0,
        payment_method TEXT DEFAULT 'Cash',
        customer_name TEXT,
        sync_status TEXT NOT NULL DEFAULT 'pending',
        server_order_id INTEGER,
        sync_error TEXT,
        offline_created_at TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sub_off_status_created ON offline_orders(sync_status, offline_created_at, local_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_sub_off_biz_loc ON offline_orders(business_id, location_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS local_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<String> _allocateOrderNumber({
    required String businessId,
    required int terminalId,
  }) async {
    await open();
    final safeTerm = terminalId > 0 ? terminalId : 0;
    final key = 'sub_off_seq_${businessId}_$safeTerm';
    int seq = 0;

    final db = _db;
    if (db != null) {
      await db.transaction((txn) async {
        final rows = await txn.query(
          'local_meta',
          columns: ['value'],
          where: 'key = ?',
          whereArgs: [key],
          limit: 1,
        );
        final prev =
            rows.isNotEmpty ? (int.tryParse(rows.first['value'] as String) ?? 0) : 0;
        seq = prev + 1;
        await txn.insert(
          'local_meta',
          {'key': key, 'value': seq.toString()},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });
    } else {
      seq = ++_memOrderSeq;
    }

    return 'OFF-S$safeTerm-${seq.toString().padLeft(5, '0')}';
  }

  Future<Map<String, dynamic>> saveOfflineQuickSaleOrder(
    Map<String, dynamic> syncPayload,
  ) async {
    await open();
    final bizId = syncPayload['business_id']?.toString() ?? '';
    final locId = _parseInt(syncPayload['location_id']);
    final termId = _parseInt(syncPayload['terminal_id']);
    final uuid =
        (syncPayload['client_order_uuid']?.toString().trim().isNotEmpty ?? false)
            ? syncPayload['client_order_uuid'].toString().trim()
            : AppModeController.generateUuidV4();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final createdAt = syncPayload['offline_created_at']?.toString() ?? nowIso;
    final orderNumber =
        (syncPayload['offline_order_number']?.toString().trim().isNotEmpty ??
                false)
            ? syncPayload['offline_order_number'].toString().trim()
            : await _allocateOrderNumber(
                businessId: bizId,
                terminalId: termId,
              );

    final fullPayload = Map<String, dynamic>.from(syncPayload);
    fullPayload['client_order_uuid'] = uuid;
    fullPayload['client_ticket_uuid'] =
        syncPayload['client_ticket_uuid']?.toString().trim().isNotEmpty == true
            ? syncPayload['client_ticket_uuid']
            : 'kt-$uuid';
    fullPayload['offline_order_number'] = orderNumber;
    fullPayload['order_number'] = orderNumber;
    fullPayload['offline_created_at'] = createdAt;
    fullPayload['created_at'] = createdAt;
    fullPayload['updated_at'] = nowIso;
    fullPayload['revision_number'] = syncPayload['revision_number'] ?? 1;
    fullPayload['sync_status'] = 'pending';

    final db = _db;
    int localId;
    if (db != null) {
      localId = await db.insert(
        'offline_orders',
        {
          'client_order_uuid': uuid,
          'business_id': bizId,
          'location_id': locId,
          'terminal_id': termId,
          'order_number': orderNumber,
          'order_type': fullPayload['order_type']?.toString() ?? 'QuickSale',
          'order_status': fullPayload['order_status']?.toString() ?? 'Pending',
          'grand_total': _parseDouble(fullPayload['grand_total']),
          'payment_method': fullPayload['payment_method']?.toString() ?? 'Cash',
          'customer_name': fullPayload['customer_name']?.toString(),
          'sync_status': 'pending',
          'offline_created_at': createdAt,
          'payload': jsonEncode(fullPayload),
          'updated_at': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      fullPayload['local_id'] = localId;
      fullPayload['id'] = -localId;
    } else {
      localId = ++_memNegId;
      fullPayload['local_id'] = localId;
      fullPayload['id'] = -localId;
      _memOrders[uuid] = fullPayload;
    }

    await refreshQueueCounts(businessId: bizId);
    return fullPayload;
  }

  Future<List<Map<String, dynamic>>> getPendingOrdersForSync({
    String? businessId,
    int limit = 50,
    List<String> statuses = const ['pending'],
  }) async {
    await open();
    final db = _db;
    if (db == null) {
      return _memOrders.values
          .where((o) {
            final ss = o['sync_status']?.toString() ?? 'pending';
            if (!statuses.contains(ss)) return false;
            if (businessId != null &&
                businessId.isNotEmpty &&
                (o['business_id']?.toString() ?? '') != businessId) {
              return false;
            }
            return true;
          })
          .take(limit)
          .toList();
    }

    final ph = List.filled(statuses.length, '?').join(', ');
    final where = <String>['sync_status IN ($ph)'];
    final args = <Object?>[...statuses];
    if (businessId != null && businessId.trim().isNotEmpty) {
      where.add('business_id = ?');
      args.add(businessId.trim());
    }

    final rows = await db.query(
      'offline_orders',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'offline_created_at ASC, local_id ASC',
      limit: limit,
    );

    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        final decoded =
            Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map);
        decoded['client_order_uuid'] ??= r['client_order_uuid'];
        out.add(decoded);
      } catch (_) {}
    }
    return out;
  }

  Future<void> updateOrderSyncOutcome({
    required String clientOrderUuid,
    required String syncStatus,
    int? serverOrderId,
    String? serverOrderNumber,
    String? syncError,
    String? businessId,
  }) async {
    await open();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    if (_memOrders.containsKey(clientOrderUuid)) {
      _memOrders[clientOrderUuid]!['sync_status'] = syncStatus;
      if (serverOrderId != null) {
        _memOrders[clientOrderUuid]!['server_order_id'] = serverOrderId;
      }
      if (syncError != null) {
        _memOrders[clientOrderUuid]!['sync_error'] = syncError;
      } else {
        _memOrders[clientOrderUuid]!.remove('sync_error');
      }
    }

    final db = _db;
    if (db != null) {
      await db.update(
        'offline_orders',
        {
          'sync_status': syncStatus,
          'server_order_id': ?serverOrderId,
          'order_number': ?serverOrderNumber,
          'sync_error': syncError,
          'updated_at': nowIso,
        },
        where: 'client_order_uuid = ?',
        whereArgs: [clientOrderUuid],
      );
    }
    await refreshQueueCounts(businessId: businessId);
  }

  Future<int> removeConfirmedSyncedOrders({
    required List<String> confirmedUuids,
    String? businessId,
  }) async {
    if (confirmedUuids.isEmpty) return 0;
    await open();
    final uuidSet =
        confirmedUuids.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    for (final u in uuidSet) {
      _memOrders.remove(u);
    }

    int removed = 0;
    final db = _db;
    if (db != null) {
      final list = uuidSet.toList();
      const chunk = 400;
      await db.transaction((txn) async {
        for (int i = 0; i < list.length; i += chunk) {
          final slice = list.sublist(i, (i + chunk).clamp(0, list.length));
          final ph = List.filled(slice.length, '?').join(', ');
          removed += await txn.delete(
            'offline_orders',
            where: 'client_order_uuid IN ($ph)',
            whereArgs: slice,
          );
        }
      });
    }
    await refreshQueueCounts(businessId: businessId);
    return removed;
  }

  Future<Map<String, dynamic>> getOfflineOrdersHistory({
    String? businessId,
    int? locationId,
    String? syncStatus,
    String? search,
    int page = 1,
    int limit = 50,
  }) async {
    await open();
    final safePage = page < 1 ? 1 : page;
    final safeLimit = limit.clamp(1, 100);
    final offset = (safePage - 1) * safeLimit;
    final db = _db;

    if (db == null) {
      var list = _memOrders.values.toList();
      if (businessId != null && businessId.isNotEmpty) {
        list = list
            .where((o) => (o['business_id']?.toString() ?? '') == businessId)
            .toList();
      }
      if (syncStatus != null && syncStatus.isNotEmpty && syncStatus != 'All') {
        list = list
            .where((o) => (o['sync_status']?.toString() ?? 'pending') == syncStatus)
            .toList();
      }
      list.sort(
        (a, b) => (b['offline_created_at']?.toString() ?? '')
            .compareTo(a['offline_created_at']?.toString() ?? ''),
      );
      final total = list.length;
      final paged = list.skip(offset).take(safeLimit).toList();
      return {
        'orders': paged,
        'total': total,
        'page': safePage,
        'has_more': offset + paged.length < total,
      };
    }

    final where = <String>['1=1'];
    final args = <Object?>[];
    if (businessId != null && businessId.trim().isNotEmpty) {
      where.add('business_id = ?');
      args.add(businessId.trim());
    }
    if (locationId != null && locationId > 0) {
      where.add('(location_id = ? OR location_id = 0)');
      args.add(locationId);
    }
    if (syncStatus != null && syncStatus.trim().isNotEmpty && syncStatus != 'All') {
      where.add('sync_status = ?');
      args.add(syncStatus.trim());
    }
    if (search != null && search.trim().isNotEmpty) {
      final q = '%${search.trim()}%';
      where.add('(order_number LIKE ? OR customer_name LIKE ?)');
      args.addAll([q, q]);
    }
    final whereSql = where.join(' AND ');

    final cntRows =
        await db.rawQuery('SELECT COUNT(*) AS cnt FROM offline_orders WHERE $whereSql', args);
    final total = (cntRows.first['cnt'] as num?)?.toInt() ?? 0;

    final rows = await db.query(
      'offline_orders',
      where: whereSql,
      whereArgs: args,
      orderBy: 'offline_created_at DESC, local_id DESC',
      limit: safeLimit,
      offset: offset,
    );

    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      Map<String, dynamic> decoded;
      try {
        decoded =
            Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map);
      } catch (_) {
        decoded = Map<String, dynamic>.from(r);
      }
      decoded['sync_status'] = r['sync_status'] ?? 'pending';
      decoded['sync_error'] = r['sync_error'];
      decoded['server_order_id'] = r['server_order_id'];
      decoded['order_number'] = r['order_number'];
      out.add(decoded);
    }

    return {
      'orders': out,
      'total': total,
      'page': safePage,
      'has_more': offset + out.length < total,
    };
  }

  Future<Map<String, int>> refreshQueueCounts({String? businessId}) async {
    await open();
    int pending = 0;
    int failed = 0;

    final db = _db;
    if (db == null) {
      for (final o in _memOrders.values) {
        if (businessId != null &&
            businessId.isNotEmpty &&
            (o['business_id']?.toString() ?? '') != businessId) {
          continue;
        }
        final ss = o['sync_status']?.toString() ?? 'pending';
        if (ss == 'pending' || ss == 'syncing') pending++;
        if (ss == 'failed') failed++;
      }
    } else {
      final hasBiz = businessId != null && businessId.trim().isNotEmpty;
      final rows = await db.rawQuery(
        '''
        SELECT sync_status, COUNT(*) AS cnt
          FROM offline_orders
          ${hasBiz ? 'WHERE business_id = ?' : ''}
         GROUP BY sync_status
        ''',
        hasBiz ? [businessId.trim()] : const <Object?>[],
      );
      for (final r in rows) {
        final s = r['sync_status']?.toString() ?? '';
        final cnt = (r['cnt'] as num?)?.toInt() ?? 0;
        if (s == 'pending' || s == 'syncing') pending += cnt;
        if (s == 'failed') failed += cnt;
      }
    }

    AppModeController.instance.updateQueueCounts(
      pending: pending,
      failed: failed,
    );
    return {'pending': pending, 'failed': failed};
  }

  Future<void> clear() async {
    _memOrders.clear();
    await open();
    final db = _db;
    if (db != null) {
      try {
        await db.delete('offline_orders');
      } catch (_) {}
    }
  }

  Future<void> close() async {
    final db = _db;
    if (db == null) return;
    _db = null;
    _opened = false;
    try {
      await db.close();
    } catch (_) {}
  }

  static int _parseInt(dynamic v, [int fallback = 0]) {
    if (v == null) return fallback;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString()) ?? fallback;
  }

  static double _parseDouble(dynamic v, [double fallback = 0.0]) {
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? fallback;
  }
}
