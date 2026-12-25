import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/floor_table_cache.dart';
import '../data/floor_table_repository.dart';
import '../models/floor_table_model.dart';
import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/pos_service.dart';

enum FloorPlanStatus {
  idle,
  loading,
  ready,
}

/// Shared reactive Floor & Table state backed exclusively by SQLite
/// (`pos_floor_plan.db`) matching POS Front-End's `FloorPlanState`.
class FloorPlanState extends ChangeNotifier {
  FloorPlanState._();
  static final FloorPlanState instance = FloorPlanState._();

  @visibleForTesting
  FloorTableRepository repository = FloorTableRepository.instance;

  @visibleForTesting
  Future<String> Function() resolveBusinessId = () async {
    try {
      final user = await AuthService.instance.getStoredUser();
      return user?.businessId.trim() ?? '';
    } catch (_) {
      return '';
    }
  };

  @visibleForTesting
  Future<int> Function() resolveLocationId = () async {
    try {
      return LocationService.instance.currentLocationId ??
          PosService.instance.terminal?.locationId ??
          (await AuthService.instance.getLocationId()) ??
          0;
    } catch (_) {
      return 0;
    }
  };

  String _businessId = '';
  int _locationId = 0;
  List<FloorModel> _floors = const [];
  List<TableModel> _tables = const [];
  Map<int, List<TableModel>> _tablesByFloor = const {};
  Map<int, TableModel> _tableById = const {};

  FloorPlanStatus _status = FloorPlanStatus.idle;
  bool _isRefreshing = false;
  bool _hasTriggeredLaunchStatusSync = false;
  Future<bool>? _launchStatusSyncFuture;
  Future<bool>? _inFlightStatusSync;
  DateTime? _lastStatusSyncAt;
  String? _lastError;
  bool _lastErrorOffline = false;
  DateTime? _lastSyncedAt;

  List<FloorModel> get floors => _floors;
  List<TableModel> get tables => _tables;
  FloorPlanStatus get status => _status;
  bool get isLoading => _status == FloorPlanStatus.loading;
  bool get isInitialLoading =>
      _status == FloorPlanStatus.loading && _floors.isEmpty;
  bool get isRefreshing => _isRefreshing;
  bool get hasTriggeredLaunchStatusSync => _hasTriggeredLaunchStatusSync;
  DateTime? get lastStatusSyncAt => _lastStatusSyncAt;
  bool get isReady => _status == FloorPlanStatus.ready;
  String? get lastError => _lastError;
  bool get lastErrorOffline => _lastErrorOffline;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String get currentBusinessId => _businessId;
  int get currentLocationId => _locationId;

  List<TableModel> tablesForFloor(int floorId) =>
      _tablesByFloor[floorId] ?? const [];

  TableModel? tableById(int id) => _tableById[id];

  /// Loads cached floors/tables from SQLite (`pos_floor_plan.db`) once,
  /// fetching from API only when SQLite is empty.
  Future<void> ensureLoaded() async {
    if (_status == FloorPlanStatus.loading) return;
    final businessId = await resolveBusinessId();
    final locationId = await resolveLocationId();
    if (_status == FloorPlanStatus.ready &&
        _businessId == businessId &&
        _locationId == locationId &&
        _floors.isNotEmpty) {
      return;
    }

    _status = FloorPlanStatus.loading;
    _businessId = businessId;
    _locationId = locationId;
    _lastError = null;
    notifyListeners();

    final cached = await repository.loadCached(
      businessId,
      locationId: locationId,
    );
    if (cached.isNotEmpty) {
      _apply(cached);
      _status = FloorPlanStatus.ready;
      notifyListeners();
      return;
    }

    final result = await repository.syncAll(
      businessId: businessId,
      locationId: locationId,
    );
    if (result.success) {
      _applyFromSync(result);
      _status = FloorPlanStatus.ready;
      _lastError = null;
    } else {
      _lastError = result.message;
      _lastErrorOffline = result.offline;
      _status = FloorPlanStatus.ready;
    }
    notifyListeners();
  }

  /// Hydrates memory and SQLite directly from Sync Settings API without extra HTTP.
  Future<void> applySyncedFloorPlan({
    required List<FloorModel> floors,
    required List<TableModel> tables,
    DateTime? syncedAt,
  }) async {
    final effectiveSyncedAt = syncedAt ?? DateTime.now();
    final businessId = await resolveBusinessId();
    final locationId = await resolveLocationId();
    _businessId = businessId;
    _locationId = locationId;
    _floors = List.unmodifiable(floors);
    _tables = List.unmodifiable(tables);
    _lastSyncedAt = effectiveSyncedAt;
    _lastError = null;
    _status = FloorPlanStatus.ready;
    _rebuildIndexes();
    notifyListeners();

    if (businessId.isNotEmpty) {
      await persistSyncedFloorPlan(
        businessId: businessId,
        locationId: locationId,
        floors: floors,
        tables: tables,
        syncedAt: effectiveSyncedAt,
      );
    }
  }

  /// Persists floors & tables directly to SQLite without touching network.
  Future<void> persistSyncedFloorPlan({
    String? businessId,
    int? locationId,
    required List<FloorModel> floors,
    required List<TableModel> tables,
    DateTime? syncedAt,
  }) async {
    final resolvedBusinessId =
        (businessId != null && businessId.trim().isNotEmpty)
            ? businessId.trim()
            : await resolveBusinessId();
    if (resolvedBusinessId.isEmpty) return;
    final resolvedLocationId =
        (locationId != null && locationId > 0) ? locationId : await resolveLocationId();

    try {
      await repository.saveFloorPlanLocally(
        businessId: resolvedBusinessId,
        locationId: resolvedLocationId,
        floors: floors,
        tables: tables,
        syncedAt: syncedAt ?? DateTime.now(),
      );
    } catch (e) {
      debugPrint('FloorPlanState.persistSyncedFloorPlan SQLite warning: $e');
    }
  }

  /// Forces a full refresh of floors & tables from API into SQLite.
  Future<bool> refresh() async {
    if (_isRefreshing) return false;

    _isRefreshing = true;
    _lastError = null;
    _lastErrorOffline = false;
    notifyListeners();

    final businessId = await resolveBusinessId();
    final locationId = await resolveLocationId();
    final result = await repository.syncAll(
      businessId: businessId,
      locationId: locationId,
    );

    _isRefreshing = false;

    if (result.success) {
      _commitSyncResult(businessId, locationId, result);
      return true;
    } else {
      _lastError = result.message;
      _lastErrorOffline = result.offline;
      notifyListeners();
      return false;
    }
  }

  /// App-launch lightweight synchronization: reads SQLite first via
  /// [ensureLoaded], then calls `GET /api/floors/statuses` ONCE per launch to
  /// update statuses in SQLite and memory immediately.
  Future<bool> syncTableStatusesOnLaunch() async {
    if (_hasTriggeredLaunchStatusSync) {
      return await (_launchStatusSyncFuture ?? Future<bool>.value(false));
    }
    _hasTriggeredLaunchStatusSync = true;
    final future = _runLaunchStatusSync();
    _launchStatusSyncFuture = future;
    return await future;
  }

  Future<bool> _runLaunchStatusSync() async {
    await ensureLoaded();
    return _performBackgroundStatusSync();
  }

  /// Refreshes floor & table statuses in the background via the existing
  /// `GET /api/floors/statuses` API without showing a loading spinner or
  /// interrupting the active screen. Coalesces concurrent requests and only
  /// notifies listeners when floor or table data actually changed.
  Future<bool> refreshStatusesInBackground({
    bool skipIfRecentlySynced = false,
  }) {
    if (skipIfRecentlySynced) {
      if (_launchStatusSyncFuture != null && _inFlightStatusSync != null) {
        return _inFlightStatusSync!;
      }
      if (_lastStatusSyncAt != null &&
          DateTime.now().difference(_lastStatusSyncAt!) <
              const Duration(seconds: 2)) {
        return Future<bool>.value(true);
      }
    }
    return _performBackgroundStatusSync();
  }

  Future<bool> _performBackgroundStatusSync() {
    if (_inFlightStatusSync != null) {
      return _inFlightStatusSync!;
    }
    final future = _executeBackgroundStatusSync();
    _inFlightStatusSync = future;
    future.whenComplete(() {
      if (identical(_inFlightStatusSync, future)) {
        _inFlightStatusSync = null;
      }
    });
    return future;
  }

  Future<bool> _executeBackgroundStatusSync() async {
    try {
      final businessId =
          _businessId.isNotEmpty ? _businessId : await resolveBusinessId();
      final locationId =
          _locationId > 0 ? _locationId : await resolveLocationId();
      final result = await repository.syncStatuses(
        businessId: businessId,
        locationId: locationId,
      );

      if (result.success) {
        _lastStatusSyncAt = DateTime.now();
        final changed = _hasFloorPlanChanged(result.floors, result.tables);
        _businessId = businessId;
        _locationId = locationId;
        _applyFromSync(result);
        _lastError = null;
        _lastErrorOffline = false;
        if (changed) {
          notifyListeners();
        }
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  bool _hasFloorPlanChanged(
    List<FloorModel> nextFloors,
    List<TableModel> nextTables,
  ) {
    if (_floors.length != nextFloors.length ||
        _tables.length != nextTables.length) {
      return true;
    }
    for (var i = 0; i < _floors.length; i++) {
      final a = _floors[i];
      final b = nextFloors[i];
      if (a.id != b.id || a.name != b.name || a.tableCount != b.tableCount) {
        return true;
      }
    }
    for (var i = 0; i < _tables.length; i++) {
      final a = _tables[i];
      final b = nextTables[i];
      if (a.id != b.id ||
          a.floorId != b.floorId ||
          a.floorName != b.floorName ||
          a.tableName != b.tableName ||
          a.status != b.status ||
          a.pax != b.pax ||
          a.hasActiveOrder != b.hasActiveOrder ||
          a.activeOrderId != b.activeOrderId ||
          a.activeOrderNumber != b.activeOrderNumber) {
        return true;
      }
    }
    return false;
  }

  void _commitSyncResult(
    String businessId,
    int locationId,
    FloorPlanSyncResult result,
  ) {
    _businessId = businessId;
    _locationId = locationId;
    _applyFromSync(result);
    _lastError = null;
    _lastErrorOffline = false;
    notifyListeners();
  }

  Future<void> onTableOrderPlaced({
    required int tableId,
    required int? orderId,
    required String? orderNumber,
  }) async {
    await _mutateTable(
      tableId,
      (t) => t.copyWith(
        status: 'Reserved',
        hasActiveOrder: true,
        activeOrderId: orderId,
        activeOrderNumber: orderNumber,
      ),
    );
    if (_businessId.isEmpty) return;
    await repository.updateTableLocally(
      businessId: _businessId,
      locationId: _locationId,
      tableId: tableId,
      status: 'Reserved',
      hasActiveOrder: true,
      activeOrderId: orderId,
      activeOrderNumber: orderNumber,
    );
  }

  Future<void> onTablePaymentCompleted({required int tableId}) async {
    await _mutateTable(
      tableId,
      (t) => t.copyWith(
        status: 'Completed',
        hasActiveOrder: false,
        clearActiveOrder: true,
      ),
    );
    if (_businessId.isEmpty) return;
    await repository.updateTableLocally(
      businessId: _businessId,
      locationId: _locationId,
      tableId: tableId,
      status: 'Completed',
      hasActiveOrder: false,
    );
  }

  Future<void> onTableReleased({required int tableId}) async {
    await _mutateTable(
      tableId,
      (t) => t.copyWith(
        status: 'Available',
        hasActiveOrder: false,
        clearActiveOrder: true,
      ),
    );
    if (_businessId.isEmpty) return;
    await repository.updateTableLocally(
      businessId: _businessId,
      locationId: _locationId,
      tableId: tableId,
      status: 'Available',
      hasActiveOrder: false,
    );
  }

  Future<void> onTableStatusChanged({
    required int tableId,
    required String status,
  }) async {
    await _mutateTable(tableId, (t) => t.copyWith(status: status));
    if (_businessId.isEmpty) return;
    final existing = _tableById[tableId];
    await repository.updateTableLocally(
      businessId: _businessId,
      locationId: _locationId,
      tableId: tableId,
      status: status,
      hasActiveOrder: existing?.hasActiveOrder ?? false,
      activeOrderId: existing?.activeOrderId,
      activeOrderNumber: existing?.activeOrderNumber,
    );
  }

  void endSession() {
    _floors = const [];
    _tables = const [];
    _tablesByFloor = const {};
    _tableById = const {};
    _businessId = '';
    _locationId = 0;
    _status = FloorPlanStatus.idle;
    _isRefreshing = false;
    _hasTriggeredLaunchStatusSync = false;
    _launchStatusSyncFuture = null;
    _inFlightStatusSync = null;
    _lastStatusSyncAt = null;
    _lastError = null;
    _lastErrorOffline = false;
    _lastSyncedAt = null;
    notifyListeners();
  }

  @visibleForTesting
  Future<void> resetForTests() async {
    endSession();
    await repository.clearAll();
  }

  void _apply(CachedFloorPlan plan) {
    _floors = List.unmodifiable(plan.floors);
    _tables = List.unmodifiable(plan.tables);
    _lastSyncedAt = plan.syncedAt;
    _rebuildIndexes();
  }

  void _applyFromSync(FloorPlanSyncResult result) {
    _floors = List.unmodifiable(result.floors);
    _tables = List.unmodifiable(result.tables);
    _lastSyncedAt = result.syncedAt;
    _rebuildIndexes();
  }

  void _rebuildIndexes() {
    final byFloor = <int, List<TableModel>>{};
    for (final t in _tables) {
      byFloor.putIfAbsent(t.floorId, () => <TableModel>[]).add(t);
    }
    _tablesByFloor = Map<int, List<TableModel>>.unmodifiable(
      byFloor.map((k, v) => MapEntry(k, List<TableModel>.unmodifiable(v))),
    );
    _tableById =
        Map<int, TableModel>.unmodifiable({for (final t in _tables) t.id: t});
  }

  Future<void> _mutateTable(
    int tableId,
    TableModel Function(TableModel) transform,
  ) async {
    final index = _tables.indexWhere((t) => t.id == tableId);
    if (index == -1) return;
    final updated = List<TableModel>.from(_tables);
    updated[index] = transform(updated[index]);
    _tables = List.unmodifiable(updated);
    _rebuildIndexes();
    notifyListeners();
  }
}
