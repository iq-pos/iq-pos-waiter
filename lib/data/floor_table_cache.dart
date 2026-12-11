import '../models/floor_table_model.dart';

/// A floor plan read back out of local storage, for one business.
class CachedFloorPlan {
  final List<FloorModel> floors;
  final List<TableModel> tables;
  final DateTime? syncedAt;

  const CachedFloorPlan({
    this.floors = const [],
    this.tables = const [],
    this.syncedAt,
  });

  const CachedFloorPlan.empty() : this();

  bool get isEmpty => floors.isEmpty && tables.isEmpty;
  bool get isNotEmpty => !isEmpty;

  List<TableModel> tablesForFloor(int floorId) =>
      tables.where((t) => t.floorId == floorId).toList();

  Map<int, TableModel> get tableById =>
      {for (final t in tables) t.id: t};
}

abstract class FloorTableCache {
  Future<void> open();

  bool get isPersistent;

  Future<CachedFloorPlan> read(String businessId, {int? locationId});

  Future<void> retainOnly(String businessId, {int? locationId});

  Future<void> replaceFloorPlan({
    required String businessId,
    int? locationId,
    required List<FloorModel> floors,
    required List<TableModel> tables,
    required DateTime syncedAt,
  });

  Future<void> updateTableStatus({
    required String businessId,
    int? locationId,
    required int tableId,
    required String status,
    required bool hasActiveOrder,
    int? activeOrderId,
    String? activeOrderNumber,
  });

  Future<void> upsertFloors(
    String businessId,
    List<FloorModel> floors, {
    int? locationId,
  });

  Future<void> removeFloor(
    String businessId,
    int floorId, {
    int? locationId,
  });

  Future<void> upsertTables(
    String businessId,
    List<TableModel> tables, {
    int? locationId,
  });

  Future<void> removeTable(
    String businessId,
    int tableId, {
    int? locationId,
  });

  Future<void> clear();
}

/// In-memory cache used on web and during widget tests without disk DB.
class InMemoryFloorTableCache implements FloorTableCache {
  final Map<String, CachedFloorPlan> _byScope = {};

  static int _loc(int? locationId) =>
      (locationId != null && locationId > 0) ? locationId : 0;

  static String _scopeKey(String businessId, int? locationId) =>
      '$businessId::${_loc(locationId)}';

  @override
  bool get isPersistent => false;

  @override
  Future<void> open() async {}

  @override
  Future<CachedFloorPlan> read(String businessId, {int? locationId}) async =>
      _byScope[_scopeKey(businessId, locationId)] ??
      const CachedFloorPlan.empty();

  @override
  Future<void> retainOnly(String businessId, {int? locationId}) async {
    if (locationId != null) {
      final keep = _scopeKey(businessId, locationId);
      _byScope.removeWhere((key, _) => key != keep);
    } else {
      final prefix = '$businessId::';
      _byScope.removeWhere((key, _) => !key.startsWith(prefix));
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
    _byScope[_scopeKey(businessId, locationId)] = CachedFloorPlan(
      floors: List.unmodifiable(floors),
      tables: List.unmodifiable(tables),
      syncedAt: syncedAt,
    );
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
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final updated = current.tables.map((t) {
      if (t.id != tableId) return t;
      return t.copyWith(
        status: status,
        hasActiveOrder: hasActiveOrder,
        activeOrderId:
            hasActiveOrder ? (activeOrderId ?? t.activeOrderId) : null,
        activeOrderNumber:
            hasActiveOrder ? (activeOrderNumber ?? t.activeOrderNumber) : null,
        clearActiveOrder: !hasActiveOrder,
      );
    }).toList();
    _byScope[key] = CachedFloorPlan(
      floors: current.floors,
      tables: List.unmodifiable(updated),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> upsertFloors(
    String businessId,
    List<FloorModel> floors, {
    int? locationId,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final f in current.floors) f.id: f};
    for (final f in floors) {
      byId[f.id] = f;
    }
    _byScope[key] = CachedFloorPlan(
      floors: List.unmodifiable(byId.values),
      tables: current.tables,
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> removeFloor(
    String businessId,
    int floorId, {
    int? locationId,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    _byScope[key] = CachedFloorPlan(
      floors: List.unmodifiable(current.floors.where((f) => f.id != floorId)),
      tables:
          List.unmodifiable(current.tables.where((t) => t.floorId != floorId)),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> upsertTables(
    String businessId,
    List<TableModel> tables, {
    int? locationId,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final t in current.tables) t.id: t};
    for (final t in tables) {
      byId[t.id] = t;
    }
    _byScope[key] = CachedFloorPlan(
      floors: current.floors,
      tables: List.unmodifiable(byId.values),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> removeTable(
    String businessId,
    int tableId, {
    int? locationId,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    _byScope[key] = CachedFloorPlan(
      floors: current.floors,
      tables: List.unmodifiable(current.tables.where((t) => t.id != tableId)),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> clear() async => _byScope.clear();
}
