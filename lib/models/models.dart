import 'dart:convert';
import '../constants/app_constants.dart';
import '../utils/cart_signature.dart';
import '../utils/kitchen_delta.dart';
import '../utils/serving_schedule_helper.dart';
import 'location_model.dart';
import 'modifier_model.dart';

export 'floor_table_model.dart';
export 'location_model.dart';
export 'modifier_model.dart';

/// Data shapes the Mobile POS reads from the backend.
///
/// Kept in one file because the mobile app consumes a much narrower slice of
/// the API than the tablet does — it reads the catalogue and the floor plan and
/// writes orders, and nothing here needs the tablet's inventory-editing fields.

// ── User ────────────────────────────────────────────

class UserModel {
  final int id;
  final String businessId;
  final int? locationId;
  final List<LocationModel> allowedLocations;
  final String username;
  final String email;
  final String role;
  final String status;

  const UserModel({
    required this.id,
    required this.businessId,
    this.locationId,
    this.allowedLocations = const [],
    required this.username,
    required this.email,
    required this.role,
    this.status = 'Active',
  });

  factory UserModel.fromJson(Map<String, dynamic> json) {
    final parsedLocId = json['location_id'] != null
        ? AppConstants.parseInt(json['location_id'])
        : 0;
    final rawAllowed = json['allowed_locations'];
    final allowed = <LocationModel>[];
    if (rawAllowed is List) {
      for (final item in rawAllowed) {
        if (item is Map<String, dynamic>) {
          final parsed = LocationModel.fromJson(item);
          if (parsed.id > 0) allowed.add(parsed);
        }
      }
    }
    return UserModel(
      id: AppConstants.parseInt(json['id']),
      businessId: json['business_id']?.toString() ?? '',
      locationId: parsedLocId > 0 ? parsedLocId : null,
      allowedLocations: List.unmodifiable(allowed),
      username: json['username']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      role: json['role']?.toString() ?? 'Staff',
      status: json['status']?.toString() ?? 'Active',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'business_id': businessId,
        if (locationId != null) 'location_id': locationId,
        if (allowedLocations.isNotEmpty)
          'allowed_locations':
              allowedLocations.map((e) => e.toJson()).toList(growable: false),
        'username': username,
        'email': email,
        'role': role,
        'status': status,
      };

  String toJsonString() => jsonEncode(toJson());

  static UserModel fromJsonString(String source) =>
      UserModel.fromJson(jsonDecode(source) as Map<String, dynamic>);
}

// ── Terminal ────────────────────────────────────────

class TerminalModel {
  final int id;
  final String businessId;
  final int? locationId;
  final String? locationName;
  final String? locationCode;
  final String terminalName;
  final String terminalCode;
  final String terminalType;
  final String status;

  const TerminalModel({
    required this.id,
    required this.businessId,
    this.locationId,
    this.locationName,
    this.locationCode,
    required this.terminalName,
    required this.terminalCode,
    required this.terminalType,
    required this.status,
  });

  static const String typePrimary = 'Primary';
  static const String typeSub = 'Sub';

  bool get isPrimary => terminalType == typePrimary;
  bool get isSub => !isPrimary;

  factory TerminalModel.fromJson(Map<String, dynamic> json) {
    final parsedLocId = json['location_id'] != null
        ? AppConstants.parseInt(json['location_id'])
        : 0;
    return TerminalModel(
      id: AppConstants.parseInt(json['id']),
      businessId: json['business_id']?.toString() ?? '',
      locationId: parsedLocId > 0 ? parsedLocId : null,
      locationName: json['location_name']?.toString(),
      locationCode: json['location_code']?.toString(),
      terminalName: json['terminal_name']?.toString() ?? '',
      terminalCode: json['terminal_code']?.toString() ?? '',
      terminalType: json['terminal_type']?.toString() ?? typeSub,
      status: json['status']?.toString() ?? 'Active',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'business_id': businessId,
        if (locationId != null) 'location_id': locationId,
        if (locationName != null) 'location_name': locationName,
        if (locationCode != null) 'location_code': locationCode,
        'terminal_name': terminalName,
        'terminal_code': terminalCode,
        'terminal_type': terminalType,
        'status': status,
      };

  String toJsonString() => jsonEncode(toJson());

  static TerminalModel fromJsonString(String source) =>
      TerminalModel.fromJson(jsonDecode(source) as Map<String, dynamic>);
}

// ── Catalogue ───────────────────────────────────────

class CategoryModel {
  final int id;
  final String name;
  final String? description;
  final String status;
  final String? createdAt;
  final String? updatedAt;

  const CategoryModel({
    required this.id,
    required this.name,
    this.description,
    this.status = 'Active',
    this.createdAt,
    this.updatedAt,
  });

  factory CategoryModel.fromJson(Map<String, dynamic> json) => CategoryModel(
        id: AppConstants.parseInt(json['id']),
        name: json['name']?.toString() ?? '',
        description: json['description']?.toString(),
        status: json['status']?.toString() ?? 'Active',
        createdAt: json['created_at']?.toString(),
        updatedAt: json['updated_at']?.toString(),
      );

  /// The inverse of [CategoryModel.fromJson], so a category can be written to
  /// the local catalogue and read back as the same object.
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'status': status,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  bool get isActive => status == 'Active';
}

/// One optional extra on a modifier product — "Extra cheese", "Less spicy".
class ProductModifierModel {
  final int? id;
  final int? productId;
  final String name;
  final double price;

  const ProductModifierModel({
    this.id,
    this.productId,
    required this.name,
    required this.price,
  });

  factory ProductModifierModel.fromJson(Map<String, dynamic> json) =>
      ProductModifierModel(
        id: json['id'] == null ? null : AppConstants.parseInt(json['id']),
        productId: json['product_id'] == null
            ? null
            : AppConstants.parseInt(json['product_id']),
        name: json['name']?.toString() ?? '',
        price: AppConstants.parseDouble(json['price']),
      );

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        if (productId != null) 'product_id': productId,
        'name': name,
        'price': price,
      };
}

class ProductModel {
  final int id;
  final String name;
  final String? subtitle;
  final int? categoryId;
  final String? categoryName;

  /// The shop's own code for this product.
  final String? sku;
  final String? barcode;
  final String? brand;

  final double price;
  final String status;

  /// 'InStock' | 'OutOfStock' — availability, toggled from Inventory on the
  /// main POS.
  final String stockStatus;
  final bool trackStock;
  final int? stock;
  final bool labelPrinterEnabled;

  final String? imageUrl;

  /// The local filesystem path where this product's image has been downloaded
  /// and stored during synchronization. Null when absent or not yet synced.
  final String? localImagePath;

  final String productType; // 'normal' | 'modifier' | 'combo'

  /// Extras a modifier product offers. Empty for every other type.
  final List<ProductModifierModel> modifiers;

  /// Centralized Modifier Sets linked to this product.
  final List<ModifierSetModel> modifierSets;

  /// Products bundled inside a combo. Empty for every other type.
  final List<ProductModel> comboItems;

  final String? createdAt;
  final String? updatedAt;
  final String? servingStartDate;
  final String? servingEndDate;
  final String? servingStartTime;
  final String? servingEndTime;
  final String? servingDays;
  final int? servingSequence;

  const ProductModel({
    required this.id,
    required this.name,
    this.subtitle,
    this.categoryId,
    this.categoryName,
    this.sku,
    this.barcode,
    this.brand,
    required this.price,
    this.status = 'Active',
    this.stockStatus = 'InStock',
    this.trackStock = false,
    this.stock,
    this.labelPrinterEnabled = false,
    this.imageUrl,
    this.localImagePath,
    this.productType = 'normal',
    this.modifiers = const [],
    this.modifierSets = const [],
    this.comboItems = const [],
    this.createdAt,
    this.updatedAt,
    this.servingStartDate,
    this.servingEndDate,
    this.servingStartTime,
    this.servingEndTime,
    this.servingDays,
    this.servingSequence,
  });

  factory ProductModel.fromJson(Map<String, dynamic> json) {
    final trackStockVal = json['track_stock'] == true ||
        json['track_stock'] == 1 ||
        json['track_stock'] == '1' ||
        json['track_stock'] == 'true';
    final rawLabelVal = json['label_printer_enabled'];
    final labelPrinterVal = rawLabelVal == true ||
        rawLabelVal == 1 ||
        rawLabelVal == '1' ||
        (rawLabelVal is String &&
            const {'true', '1', 'enable', 'enabled'}
                .contains(rawLabelVal.trim().toLowerCase()));
    final parsedStock = json['stock'] != null
        ? (json['stock'] is int
            ? json['stock'] as int
            : int.tryParse(json['stock'].toString()))
        : null;

    return ProductModel(
      id: AppConstants.parseInt(json['id']),
      name: json['name']?.toString() ?? '',
      subtitle: json['subtitle']?.toString(),
      categoryId: json['category_id'] == null
          ? null
          : AppConstants.parseInt(json['category_id']),
      categoryName: json['category_name']?.toString(),
      sku: json['sku']?.toString(),
      barcode: json['barcode']?.toString(),
      brand: json['brand']?.toString(),
      price: AppConstants.parseDouble(json['price']),
      status: json['status']?.toString() ?? 'Active',
      // Products predating availability come back null; "unknown" reads as
      // sellable rather than silently off the menu.
      stockStatus: json['stock_status']?.toString() ?? 'InStock',
      trackStock: trackStockVal,
      stock: trackStockVal ? (parsedStock ?? 0) : null,
      labelPrinterEnabled: labelPrinterVal,
      imageUrl: json['image_url']?.toString(),
      localImagePath: json['local_image_path']?.toString(),
      productType: json['product_type']?.toString() ?? 'normal',
      modifiers: json['modifiers'] is List
          ? (json['modifiers'] as List)
              .whereType<Map>()
              .map(
                (m) => ProductModifierModel.fromJson(
                  Map<String, dynamic>.from(m),
                ),
              )
              .toList()
          : const [],
      modifierSets: json['modifier_sets'] is List
          ? (json['modifier_sets'] as List)
              .whereType<Map>()
              .map(
                (s) => ModifierSetModel.fromJson(
                  Map<String, dynamic>.from(s),
                ),
              )
              .toList()
          : const [],
      comboItems: json['combo_items'] is List
          ? (json['combo_items'] as List)
              .whereType<Map>()
              .map((c) => ProductModel.fromJson(Map<String, dynamic>.from(c)))
              .toList()
          : const [],
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
      servingStartDate:
          ServingScheduleHelper.normalizeDateYmd(json['serving_start_date']),
      servingEndDate:
          ServingScheduleHelper.normalizeDateYmd(json['serving_end_date']),
      servingStartTime:
          ServingScheduleHelper.normalizeTimeHms(json['serving_start_time']),
      servingEndTime:
          ServingScheduleHelper.normalizeTimeHms(json['serving_end_time']),
      servingDays:
          ServingScheduleHelper.normalizeDaysCsv(json['serving_days']),
      servingSequence:
          ServingScheduleHelper.normalizeSequence(json['serving_sequence']),
    );
  }

  /// The inverse of [ProductModel.fromJson].
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'subtitle': subtitle,
        'category_id': categoryId,
        'category_name': categoryName,
        'sku': sku,
        'barcode': barcode,
        'brand': brand,
        'price': price,
        'status': status,
        'stock_status': stockStatus,
        'track_stock': trackStock ? 1 : 0,
        'stock': stock,
        'label_printer_enabled': labelPrinterEnabled ? 1 : 0,
        'image_url': imageUrl,
        'local_image_path': localImagePath,
        'product_type': productType,
        'modifiers': modifiers.map((m) => m.toJson()).toList(),
        'modifier_sets': modifierSets.map((s) => s.toJson()).toList(),
        'combo_items': comboItems.map((c) => c.toJson()).toList(),
        'created_at': createdAt,
        'updated_at': updatedAt,
        'serving_start_date': servingStartDate,
        'serving_end_date': servingEndDate,
        'serving_start_time': servingStartTime,
        'serving_end_time': servingEndTime,
        'serving_days': servingDays,
        'serving_sequence': servingSequence,
      };

  ProductModel copyWith({
    int? id,
    String? name,
    String? subtitle,
    int? categoryId,
    String? categoryName,
    String? sku,
    String? barcode,
    String? brand,
    double? price,
    String? status,
    String? stockStatus,
    bool? trackStock,
    int? stock,
    bool? labelPrinterEnabled,
    String? imageUrl,
    String? localImagePath,
    String? productType,
    List<ProductModifierModel>? modifiers,
    List<ModifierSetModel>? modifierSets,
    List<ProductModel>? comboItems,
    String? createdAt,
    String? updatedAt,
    String? servingStartDate,
    String? servingEndDate,
    String? servingStartTime,
    String? servingEndTime,
    String? servingDays,
    int? servingSequence,
    bool clearServingSchedule = false,
  }) {
    return ProductModel(
      id: id ?? this.id,
      name: name ?? this.name,
      subtitle: subtitle ?? this.subtitle,
      categoryId: categoryId ?? this.categoryId,
      categoryName: categoryName ?? this.categoryName,
      sku: sku ?? this.sku,
      barcode: barcode ?? this.barcode,
      brand: brand ?? this.brand,
      price: price ?? this.price,
      status: status ?? this.status,
      stockStatus: stockStatus ?? this.stockStatus,
      trackStock: trackStock ?? this.trackStock,
      stock: stock ?? this.stock,
      labelPrinterEnabled: labelPrinterEnabled ?? this.labelPrinterEnabled,
      imageUrl: imageUrl ?? this.imageUrl,
      localImagePath: localImagePath ?? this.localImagePath,
      productType: productType ?? this.productType,
      modifiers: modifiers ?? this.modifiers,
      modifierSets: modifierSets ?? this.modifierSets,
      comboItems: comboItems ?? this.comboItems,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      servingStartDate: clearServingSchedule
          ? null
          : (servingStartDate ?? this.servingStartDate),
      servingEndDate:
          clearServingSchedule ? null : (servingEndDate ?? this.servingEndDate),
      servingStartTime: clearServingSchedule
          ? null
          : (servingStartTime ?? this.servingStartTime),
      servingEndTime: clearServingSchedule
          ? null
          : (servingEndTime ?? this.servingEndTime),
      servingDays:
          clearServingSchedule ? null : (servingDays ?? this.servingDays),
      servingSequence: clearServingSchedule
          ? null
          : (servingSequence ?? this.servingSequence),
    );
  }

  bool get isActive => status == 'Active';
  bool get isOutOfStock =>
      stockStatus == 'OutOfStock' || (trackStock && (stock ?? 0) <= 0);
  bool get isInStock => !isOutOfStock;
  bool get isUnlimited => !trackStock;
  int get availableQuantity => trackStock ? (stock ?? 0) : 999999;

  /// Whether this product may be added to a cart.
  bool get isSellable =>
      isActive && isInStock && (isUnlimited || (stock ?? 0) > 0);

  String? get scanCode {
    final code = sku?.trim();
    if (code != null && code.isNotEmpty) return code;
    final legacy = barcode?.trim();
    if (legacy != null && legacy.isNotEmpty) return legacy;
    return null;
  }

  bool get isScannable => scanCode != null;

  bool get isNormal => productType == 'normal';
  bool get isModifier => productType == 'modifier';
  bool get isCombo => productType == 'combo';

  bool get hasServingSchedule =>
      servingStartDate != null ||
      servingEndDate != null ||
      servingStartTime != null ||
      servingEndTime != null ||
      servingDays != null ||
      servingSequence != null;

  String? get resolvedImageUrl => AppConstants.resolveImageUrl(imageUrl);

  /// Alias preserved for callers/tests referencing [absoluteImageUrl].
  String? get absoluteImageUrl => resolvedImageUrl;
}

// ── Floor plan models exported from floor_table_model.dart ──

// ── Cart ────────────────────────────────────────────

/// One line in a cart. Mutable because quantity changes constantly while an
/// order is being built and rebuilding the list on every tap would be wasteful.
class CartItem {
  final ProductModel product;
  int quantity;

  /// The extras chosen for a legacy modifier product. A modifier picked twice
  /// appears twice, which is how quantity per modifier is represented.
  final List<ProductModifierModel> selectedModifiers;

  /// Centralized Modifier Set entries selected for this line.
  final List<SelectedModifierEntry> modifierEntries;

  /// Combo item configurations & per-item modifiers.
  final List<SelectedComboItemConfig> comboSelections;

  /// Explicit unit price when customizations / historical snapshots apply.
  final double customPrice;

  final bool isHistoricalSnapshot;
  final String? historicalFormattedName;
  final double? explicitBasePrice;

  CartItem({
    required this.product,
    this.quantity = 1,
    double? customPrice,
    List<ProductModifierModel>? selectedModifiers,
    List<SelectedModifierEntry>? modifierEntries,
    List<SelectedComboItemConfig>? comboSelections,
    this.isHistoricalSnapshot = false,
    this.historicalFormattedName,
    this.explicitBasePrice,
  }) : selectedModifiers = selectedModifiers ?? [],
       modifierEntries = modifierEntries ?? const [],
       comboSelections = comboSelections ?? const [],
       customPrice =
           customPrice ??
           (product.isCombo
               ? (product.price +
                   ((comboSelections != null && comboSelections.isNotEmpty)
                       ? comboSelections.fold<double>(
                           0.0,
                           (sum, c) => sum + c.modifiersTotal,
                         )
                       : 0.0))
               : (product.price +
                   ((modifierEntries != null && modifierEntries.isNotEmpty)
                       ? modifierEntries.fold<double>(
                           0.0,
                           (sum, m) => sum + m.totalPerParentUnit,
                         )
                       : (selectedModifiers ?? const []).fold<double>(
                           0.0,
                           (sum, m) => sum + m.price,
                         ))));

  /// Price for one of this line.
  double get unitPrice => customPrice;

  double get basePrice => explicitBasePrice ?? product.price;

  double get lineTotal => unitPrice * quantity;

  /// Identity used to decide whether adding a product tops up an existing line
  /// or starts a new one.
  String get signature {
    final baseSig = cartSignatureV2(
      product: product,
      unitPrice: unitPrice,
      legacyModifiers: selectedModifiers,
      modifierEntries: modifierEntries,
      comboSelections: comboSelections,
    );
    if (isHistoricalSnapshot && historicalFormattedName != null) {
      return '$baseSig|H:$historicalFormattedName';
    }
    return baseSig;
  }

  /// Modifier names collapsed to counts: ["Extra cheese", "Extra cheese"]
  /// becomes {"Extra cheese": 2}, which is how they are shown and printed.
  Map<String, int> get modifierCounts {
    final counts = <String, int>{};
    for (final m in selectedModifiers) {
      counts[m.name] = (counts[m.name] ?? 0) + 1;
    }
    return counts;
  }

  /// The line's name exactly as the orders API stores it.
  String get formattedName {
    if (historicalFormattedName != null &&
        historicalFormattedName!.isNotEmpty) {
      return historicalFormattedName!;
    }

    if (modifierEntries.isNotEmpty || comboSelections.isNotEmpty) {
      return formatOrderItemDisplayName(
        product: product,
        modifierEntries: modifierEntries,
        comboSelections: comboSelections,
        formatPrice: AppConstants.money,
      );
    }

    if (product.isCombo && product.comboItems.isNotEmpty) {
      return '${product.name}\n'
          '${product.comboItems.map((c) => '> ${c.name}').join('\n')}';
    }

    if (selectedModifiers.isNotEmpty) {
      return '${product.name}\n'
          '${modifierCounts.entries.map((e) => e.value > 1 ? '• ${e.key} (x${e.value})' : '• ${e.key}').join('\n')}';
    }

    return product.name;
  }

  /// Identity the kitchen tracks this line by — see [kitchenItemKey].
  String get kitchenKey => kitchenItemKey(product.id, formattedName, unitPrice);

  /// Shape the orders API expects for each line (matching `pos_frontend`).
  Map<String, dynamic> toOrderItem() {
    final modifiersPayload = buildOrderItemModifiersPayload(
      isCombo: product.isCombo,
      modifierEntries: modifierEntries,
      selectedModifiers: selectedModifiers,
    );

    return {
      'product_id': product.id,
      'product_name': formattedName,
      'product_type': product.productType,
      'base_price': basePrice,
      'quantity': quantity,
      'price': unitPrice,
      if (isHistoricalSnapshot) 'preserve_snapshot': true,
      'modifiers': ?modifiersPayload,
      if (product.isCombo && comboSelections.isNotEmpty)
        'combo_selections':
            comboSelections.map((c) => c.toOrderJson()).toList(),
    };
  }
}
