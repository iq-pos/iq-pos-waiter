import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/floor_table_model.dart';
import '../services/floor_table_service.dart';
import '../services/location_service.dart';
import '../utils/api_error_helper.dart';
import 'floor_table_cache.dart';
import 'floor_table_cache_unsupported.dart'
    if (dart.library.io) 'floor_table_cache_sqlite.dart';

class FloorPlanSyncResult {
  final bool success;
  final bool offline;
  final String? message;
  final List<FloorModel> floors;
  final List<TableModel> tables;
  final DateTime? syncedAt;

  const FloorPlanSyncResult._({
    required this.success,
    this.offline = false,
    this.message,
    this.floors = const [],
    this.tables = const [],
    this.syncedAt,
  });

  const FloorPlanSyncResult.success({
    required List<FloorModel> floors,
    required List<TableModel> tables,
    required DateTime syncedAt,
  }) : this._(
          success: true,
          floors: floors,
          tables: tables,
          syncedAt: syncedAt,
        );

  const FloorPlanSyncResult.failure(String message, {bool offline = false})
      : this._(success: false, offline: offline, message: message);
}

class FloorTableRepository {
  FloorTableRepository._();

  @visibleForTesting
  FloorTableRepository.forTesting();

  static final FloorTableRepository instance = FloorTableRepository._();

  @visibleForTesting
  FloorTableCache cache = createFloorTableCache();

  static const Duration _cacheTimeout = Duration(seconds: 5);

  FloorTableCache? _openedCache;

  Future<void> _ensureCacheOpen() async {
    if (identical(_openedCache, cache)) return;
    _openedCache = cache;
    await cache.open();
  }

  int _effectiveLocationId([int? locationId]) =>
      (locationId != null && locationId > 0)
          ? locationId
          : (LocationService.instance.currentLocationId ?? 0);

  Future<void> retainLocationContext(
    String businessId, {
    int? locationId,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);
    await _withCacheTimeout(
      () => cache.retainOnly(businessId, locationId: locId),
    );
  }

  Future<CachedFloorPlan> loadCached(
    String businessId, {
    int? locationId,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);
    try {
      return await cache
          .read(businessId, locationId: locId)
          .timeout(_cacheTimeout, onTimeout: () => const CachedFloorPlan.empty());
    } catch (e) {
      debugPrint('FloorTableRepository.loadCached error: $e');
      return const CachedFloorPlan.empty();
    }
  }

  Future<FloorPlanSyncResult> syncAll({
    required String businessId,
    int? locationId,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);

    try {
      final results = await Future.wait([
        FloorTableService.instance.getFloors(forceApi: true),
        FloorTableService.instance.getTables(forceApi: true),
      ]);

      final floorsResult = results[0];
      final tablesResult = results[1];

      if (floorsResult['success'] != true) {
        final offline =
            ApiErrorHelper.classifyResult(floorsResult) == ApiErrorKind.offline;
        return FloorPlanSyncResult.failure(
          floorsResult['message'] as String? ??
              (offline
                  ? ApiErrorHelper.internetUnavailableMessage
                  : ApiErrorHelper.somethingWentWrongMessage),
          offline: offline,
        );
      }

      if (tablesResult['success'] != true) {
        final offline =
            ApiErrorHelper.classifyResult(tablesResult) == ApiErrorKind.offline;
        return FloorPlanSyncResult.failure(
          tablesResult['message'] as String? ??
              (offline
                  ? ApiErrorHelper.internetUnavailableMessage
                  : ApiErrorHelper.somethingWentWrongMessage),
          offline: offline,
        );
      }

      final floors = (floorsResult['floors'] as List<dynamic>).cast<FloorModel>();
      final tables = (tablesResult['tables'] as List<dynamic>).cast<TableModel>();
      final syncedAt = DateTime.now();

      await _withCacheTimeout(
        () => cache.retainOnly(businessId, locationId: locId),
      );
      await _withCacheTimeout(
        () => cache.replaceFloorPlan(
          businessId: businessId,
          locationId: locId,
          floors: floors,
          tables: tables,
          syncedAt: syncedAt,
        ),
      );

      return FloorPlanSyncResult.success(
        floors: floors,
        tables: tables,
        syncedAt: syncedAt,
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return FloorPlanSyncResult.failure(
        err['message'] as String,
        offline: err['offline'] == true,
      );
    }
  }

  /// Lightweight app-launch status synchronization (`GET /api/floors/statuses`),
  /// merging latest statuses onto locally cached floor/table records and
  /// persisting to SQLite (`pos_floor_plan.db`).
  Future<FloorPlanSyncResult> syncStatuses({
    required String businessId,
    int? locationId,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);

    try {
      final statusResult =
          await FloorTableService.instance.getFloorTableStatuses(
        businessIdOverride: businessId,
        locationIdOverride: locId > 0 ? locId : null,
      );
      if (statusResult['success'] != true) {
        final offline =
            ApiErrorHelper.classifyResult(statusResult) == ApiErrorKind.offline;
        return FloorPlanSyncResult.failure(
          statusResult['message'] as String? ??
              (offline
                  ? ApiErrorHelper.internetUnavailableMessage
                  : ApiErrorHelper.somethingWentWrongMessage),
          offline: offline,
        );
      }

      final remoteFloors =
          (statusResult['floors'] as List<dynamic>).cast<FloorModel>();
      final remoteTables =
          (statusResult['tables'] as List<dynamic>).cast<TableModel>();

      final existing = await loadCached(businessId, locationId: locId);
      final prevFloorById = {for (final f in existing.floors) f.id: f};
      final prevTableById = {for (final t in existing.tables) t.id: t};

      final mergedFloors = remoteFloors.map((rf) {
        final prev = prevFloorById[rf.id];
        if (prev == null) return rf;
        return FloorModel(
          id: rf.id,
          name: rf.name,
          tableCount: rf.tableCount,
          canvasWidth: prev.canvasWidth,
          canvasHeight: prev.canvasHeight,
          createdAt: prev.createdAt,
        );
      }).toList(growable: false);

      final mergedTables = remoteTables.map((rt) {
        final prev = prevTableById[rt.id];
        if (prev == null) return rt;
        return prev.copyWith(
          floorId: rt.floorId,
          floorName: rt.floorName ?? prev.floorName,
          tableName: rt.tableName,
          status: rt.status,
          pax: rt.pax,
          hasActiveOrder: rt.hasActiveOrder,
          activeOrderId: rt.activeOrderId,
          activeOrderNumber: rt.activeOrderNumber,
          clearActiveOrder: !rt.hasActiveOrder,
        );
      }).toList(growable: false);

      final syncedAt = DateTime.now();
      await _withCacheTimeout(
        () => cache.retainOnly(businessId, locationId: locId),
      );
      await _withCacheTimeout(
        () => cache.replaceFloorPlan(
          businessId: businessId,
          locationId: locId,
          floors: mergedFloors,
          tables: mergedTables,
          syncedAt: syncedAt,
        ),
      );

      return FloorPlanSyncResult.success(
        floors: mergedFloors,
        tables: mergedTables,
        syncedAt: syncedAt,
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return FloorPlanSyncResult.failure(
        err['message'] as String,
        offline: err['offline'] == true,
      );
    }
  }

  Future<void> saveFloorPlanLocally({
    required String businessId,
    int? locationId,
    required List<FloorModel> floors,
    required List<TableModel> tables,
    DateTime? syncedAt,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);
    final effectiveSyncedAt = syncedAt ?? DateTime.now();
    await _withCacheTimeout(
      () => cache.retainOnly(businessId, locationId: locId),
    );
    await _withCacheTimeout(
      () => cache.replaceFloorPlan(
        businessId: businessId,
        locationId: locId,
        floors: floors,
        tables: tables,
        syncedAt: effectiveSyncedAt,
      ),
    );
  }

  Future<void> updateTableLocally({
    required String businessId,
    int? locationId,
    required int tableId,
    required String status,
    required bool hasActiveOrder,
    int? activeOrderId,
    String? activeOrderNumber,
  }) async {
    await _ensureCacheOpen();
    final locId = _effectiveLocationId(locationId);
    await _withCacheTimeout(
      () => cache.updateTableStatus(
        businessId: businessId,
        locationId: locId,
        tableId: tableId,
        status: status,
        hasActiveOrder: hasActiveOrder,
        activeOrderId: activeOrderId,
        activeOrderNumber: activeOrderNumber,
      ),
    );
  }

  Future<void> clearAll() async {
    await _ensureCacheOpen();
    await _withCacheTimeout(() => cache.clear());
  }

  Future<void> _withCacheTimeout(Future<void> Function() fn) async {
    try {
      await fn().timeout(_cacheTimeout);
    } catch (e) {
      debugPrint('FloorTableRepository cache op error: $e');
    }
  }
}
