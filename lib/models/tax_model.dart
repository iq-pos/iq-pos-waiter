import '../constants/app_constants.dart';

/// Formats a percentage value cleanly for UI and receipts: e.g. `5` -> `5`,
/// `2.5` -> `2.5`, `2.55` -> `2.55`.
String formatTaxPercentLabel(double percentage) {
  if (!percentage.isFinite) return '0';
  final rounded4 = (percentage * 10000).round() / 10000.0;
  if ((rounded4 - rounded4.roundToDouble()).abs() < 0.0001) {
    return rounded4.round().toString();
  }
  final str = rounded4.toStringAsFixed(4);
  return str.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// An individual named tax configured for a business (e.g. CGST 2.5%, SGST 2.5%).
class TaxItemModel {
  final int? id;
  final String name;
  final double percentage;
  final String status;

  const TaxItemModel({
    this.id,
    required this.name,
    required this.percentage,
    this.status = 'Active',
  });

  bool get isActive => status != 'Inactive';

  factory TaxItemModel.fromJson(Map<String, dynamic> json) {
    final parsedId = AppConstants.parseInt(json['id'] ?? json['tax_id'], 0);
    return TaxItemModel(
      id: parsedId > 0 ? parsedId : null,
      name: (json['name'] ?? json['tax_name'] ?? '').toString().trim(),
      percentage: AppConstants.parseDouble(json['percentage'] ?? json['rate']),
      status: (json['status'] ?? 'Active').toString().trim().isEmpty
          ? 'Active'
          : json['status'].toString().trim(),
    );
  }

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'name': name,
        'percentage': percentage,
        'status': status,
      };
}

/// A named cart-level Tax Group composed of one or more individual taxes
/// (e.g. "GST 5%" = CGST 2.5% + SGST 2.5%).
class TaxGroupModel {
  final int id;
  final String name;
  final String? description;
  final String status;
  final double totalPercentage;
  final List<TaxItemModel> taxes;

  const TaxGroupModel({
    required this.id,
    required this.name,
    this.description,
    this.status = 'Active',
    required this.totalPercentage,
    this.taxes = const [],
  });

  bool get isActive => status != 'Inactive';

  double get effectivePercentage {
    if (taxes.isEmpty) return totalPercentage;
    final activeSum = taxes
        .where((t) => t.isActive)
        .fold<double>(0.0, (sum, t) => sum + t.percentage);
    return activeSum > 0 ? activeSum : totalPercentage;
  }

  String get displayLabel => '$name (${formatTaxPercentLabel(effectivePercentage)}%)';

  factory TaxGroupModel.fromJson(Map<String, dynamic> json) {
    final rawTaxes = json['taxes'] as List<dynamic>? ?? const [];
    final parsedTaxes = rawTaxes
        .whereType<Map>()
        .map((t) => TaxItemModel.fromJson(Map<String, dynamic>.from(t)))
        .toList();

    final rawTotal = AppConstants.parseDouble(json['total_percentage'], -1.0);
    final computedTotal = parsedTaxes.isNotEmpty
        ? parsedTaxes.fold<double>(0.0, (s, t) => s + t.percentage)
        : (rawTotal >= 0 ? rawTotal : 0.0);

    return TaxGroupModel(
      id: AppConstants.parseInt(json['id']),
      name: (json['name'] ?? '').toString().trim(),
      description: json['description']?.toString(),
      status: (json['status'] ?? 'Active').toString().trim().isEmpty
          ? 'Active'
          : json['status'].toString().trim(),
      totalPercentage: rawTotal >= 0 ? rawTotal : computedTotal,
      taxes: List.unmodifiable(parsedTaxes),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'status': status,
        'total_percentage': totalPercentage,
        'taxes': taxes.map((t) => t.toJson()).toList(),
      };
}

/// One component tax line persisted on an order's `tax_breakdown`.
class OrderTaxBreakdownItem {
  final int? id;
  final String name;
  final double percentage;
  final double taxAmount;
  final bool isDefault;

  const OrderTaxBreakdownItem({
    this.id,
    required this.name,
    required this.percentage,
    required this.taxAmount,
    this.isDefault = false,
  });

  String get label => '$name (${formatTaxPercentLabel(percentage)}%)';

  String get componentKey {
    if (id != null && id! > 0) return 'id:${id!}';
    final pctKey = percentage.toStringAsFixed(4);
    return 'name:${name.trim().toLowerCase()}:$pctKey:${isDefault ? 'default' : 'tax'}';
  }

  factory OrderTaxBreakdownItem.fromJson(Map<String, dynamic> json) {
    final parsedId = AppConstants.parseInt(json['id'] ?? json['tax_id'], 0);
    return OrderTaxBreakdownItem(
      id: parsedId > 0 ? parsedId : null,
      name: (json['name'] ?? json['tax_name'] ?? 'Tax').toString().trim(),
      percentage: AppConstants.parseDouble(json['percentage'] ?? json['rate']),
      taxAmount: AppConstants.parseDouble(json['tax_amount'] ?? json['amount']),
      isDefault: json['is_default'] == true || json['is_default'] == 1,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (id != null) 'tax_id': id,
        'name': name,
        'percentage': percentage,
        'tax_amount': taxAmount,
        if (isDefault) 'is_default': true,
      };

  static List<OrderTaxBreakdownItem> parseList(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => OrderTaxBreakdownItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    return const [];
  }
}

/// Per-item multi-tax breakdown allocated across a bill's items.
class ItemTaxBreakdown {
  final int? itemId;
  final int? productId;
  final double taxableAmount;
  final double taxAmount;
  final List<OrderTaxBreakdownItem> taxes;

  const ItemTaxBreakdown({
    this.itemId,
    this.productId,
    required this.taxableAmount,
    required this.taxAmount,
    this.taxes = const [],
  });

  factory ItemTaxBreakdown.fromJson(Map<String, dynamic> json) {
    final rawItemId = AppConstants.parseInt(json['item_id'], 0);
    final rawProdId = AppConstants.parseInt(json['product_id'], 0);
    return ItemTaxBreakdown(
      itemId: rawItemId > 0 ? rawItemId : null,
      productId: rawProdId > 0 ? rawProdId : null,
      taxableAmount: AppConstants.parseDouble(json['taxable_amount']),
      taxAmount: AppConstants.parseDouble(json['tax_amount']),
      taxes: OrderTaxBreakdownItem.parseList(json['taxes']),
    );
  }

  Map<String, dynamic> toJson() => {
        if (itemId != null) 'item_id': itemId,
        if (productId != null) 'product_id': productId,
        'taxable_amount': taxableAmount,
        'tax_amount': taxAmount,
        'taxes': taxes.map((t) => t.toJson()).toList(),
      };
}

/// Returns true only when [taxGroupName] and multiple/explicit named tax components exist.
bool hasDetailedTaxBreakdown({
  String? taxGroupName,
  List<OrderTaxBreakdownItem> breakdown = const [],
}) {
  if (taxGroupName != null && taxGroupName.trim().isNotEmpty && breakdown.isNotEmpty) {
    return true;
  }
  if (breakdown.length > 1) return true;
  if (breakdown.length == 1 && !breakdown.first.isDefault) return true;
  return false;
}
