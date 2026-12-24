import 'dart:convert';

/// Active module flags for a business location in the Waiter app, matching
/// `GET /api/account/modules` used by `iq-pos-app`.
class BusinessModuleConfig {
  final String businessId;
  final int locationId;
  final bool moduleDineIn;
  final bool moduleQuickSale; // Always enabled
  final bool moduleFoodDelivery;
  final bool moduleLocationMap;
  final DateTime updatedAt;

  const BusinessModuleConfig({
    required this.businessId,
    this.locationId = 0,
    this.moduleDineIn = true,
    this.moduleQuickSale = true,
    this.moduleFoodDelivery = false,
    this.moduleLocationMap = false,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? const _EpochDateTime();

  bool get isDineInEnabled => moduleDineIn;
  bool get isQuickSaleEnabled => true;
  bool get isFoodDeliveryEnabled => moduleFoodDelivery;
  bool get isLocationMapEnabled => moduleLocationMap;

  factory BusinessModuleConfig.defaultForBusiness(
    String businessId, {
    int locationId = 0,
  }) {
    return BusinessModuleConfig(
      businessId: businessId,
      locationId: locationId,
      moduleDineIn: true,
      moduleQuickSale: true,
      moduleFoodDelivery: false,
      moduleLocationMap: false,
      updatedAt: DateTime.now(),
    );
  }

  static bool _toBool(dynamic val, {bool defaultValue = false}) {
    if (val == null) return defaultValue;
    if (val is bool) return val;
    if (val is num) return val != 0;
    final s = val.toString().trim().toLowerCase();
    if (s == '1' || s == 'true') return true;
    if (s == '0' || s == 'false') return false;
    return defaultValue;
  }

  factory BusinessModuleConfig.fromApi({
    required Map<String, dynamic> businessData,
    Map<String, dynamic>? effectiveModules,
  }) {
    final eff = effectiveModules ??
        (businessData['effective_modules'] is Map<String, dynamic>
            ? businessData['effective_modules'] as Map<String, dynamic>
            : null);

    final bizId = businessData['business_id']?.toString().trim() ?? '';
    final rawLoc = businessData['location_id'] ?? eff?['location_id'];
    final parsedLoc = rawLoc is int
        ? rawLoc
        : (rawLoc is num ? rawLoc.toInt() : int.tryParse('${rawLoc ?? ''}') ?? 0);

    return BusinessModuleConfig(
      businessId: bizId,
      locationId: parsedLoc > 0 ? parsedLoc : 0,
      moduleDineIn: _toBool(
        eff?['module_dine_in'] ?? businessData['module_dine_in'],
        defaultValue: false,
      ),
      moduleQuickSale: true,
      moduleFoodDelivery: _toBool(
        eff?['module_food_delivery'] ?? businessData['module_food_delivery'],
        defaultValue: false,
      ),
      moduleLocationMap: _toBool(
        eff?['module_location_map'] ?? businessData['module_location_map'],
        defaultValue: false,
      ),
      updatedAt: DateTime.now(),
    );
  }

  factory BusinessModuleConfig.fromMap(Map<String, dynamic> map) {
    final rawLoc = map['location_id'];
    final parsedLoc = rawLoc is int
        ? rawLoc
        : (rawLoc is num ? rawLoc.toInt() : int.tryParse('${rawLoc ?? ''}') ?? 0);
    return BusinessModuleConfig(
      businessId: map['business_id']?.toString() ?? '',
      locationId: parsedLoc > 0 ? parsedLoc : 0,
      moduleDineIn: _toBool(map['module_dine_in'], defaultValue: true),
      moduleQuickSale: true,
      moduleFoodDelivery:
          _toBool(map['module_food_delivery'], defaultValue: false),
      moduleLocationMap:
          _toBool(map['module_location_map'], defaultValue: false),
      updatedAt: DateTime.tryParse(map['updated_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toMap() => {
        'business_id': businessId,
        'location_id': locationId,
        'module_dine_in': moduleDineIn ? 1 : 0,
        'module_quick_sale': 1,
        'module_food_delivery': moduleFoodDelivery ? 1 : 0,
        'module_location_map': moduleLocationMap ? 1 : 0,
        'updated_at': updatedAt.toIso8601String(),
      };

  String toJsonString() => jsonEncode(toMap());

  factory BusinessModuleConfig.fromJsonString(String raw) =>
      BusinessModuleConfig.fromMap(jsonDecode(raw) as Map<String, dynamic>);
}

class _EpochDateTime implements DateTime {
  const _EpochDateTime();

  DateTime get _inner => DateTime.fromMillisecondsSinceEpoch(0);

  @override
  dynamic noSuchMethod(Invocation invocation) => _inner.toString();

  @override
  String toIso8601String() => _inner.toIso8601String();
}
