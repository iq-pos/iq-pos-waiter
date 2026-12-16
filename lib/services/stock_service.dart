import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../constants/app_constants.dart';
import '../data/product_repository.dart';
import '../models/models.dart';
import '../utils/api_error_helper.dart';
import 'app_mode_controller.dart';
import 'auth_service.dart';

class InsufficientStockItem {
  final int productId;
  final int? variationId;
  final String productName;
  final String? variationLabel;
  final String? sku;
  final int requestedStock;
  final int availableStock;
  final String reason;

  const InsufficientStockItem({
    required this.productId,
    this.variationId,
    required this.productName,
    this.variationLabel,
    this.sku,
    required this.requestedStock,
    required this.availableStock,
    required this.reason,
  });

  String get displayName =>
      (variationLabel != null && variationLabel!.trim().isNotEmpty)
          ? '$productName ($variationLabel)'
          : productName;

  factory InsufficientStockItem.fromJson(Map<String, dynamic> json) {
    final vid = AppConstants.parseInt(json['variation_id']);
    return InsufficientStockItem(
      productId: AppConstants.parseInt(json['product_id']),
      variationId: vid > 0 ? vid : null,
      productName: json['product_name']?.toString() ??
          'Product #${AppConstants.parseInt(json['product_id'])}',
      variationLabel: json['variation_label']?.toString(),
      sku: json['sku']?.toString(),
      requestedStock: AppConstants.parseInt(
        json['requested_stock'] ?? json['requested_qty'] ?? json['stock'],
      ),
      availableStock: AppConstants.parseInt(json['available_stock']),
      reason: json['reason']?.toString() ?? 'INSUFFICIENT_STOCK',
    );
  }
}

class StockValidationResult {
  final bool valid;
  final bool apiSkipped;
  final String? code;
  final String? message;
  final List<InsufficientStockItem> insufficientItems;

  const StockValidationResult({
    required this.valid,
    this.apiSkipped = false,
    this.code,
    this.message,
    this.insufficientItems = const [],
  });
}

/// Waiter client wrapper for centralized `/api/stocks` endpoints.
class StockService {
  StockService._();
  static final StockService instance = StockService._();

  @visibleForTesting
  http.Client client = http.Client();

  static String scopeKey(int productId, {int? variationId}) =>
      '$productId:${(variationId != null && variationId > 0) ? variationId : 0}';

  static bool isOutOfStockErrorResult(Map<String, dynamic> res) {
    final code = res['code']?.toString().trim().toUpperCase();
    final status = AppConstants.parseInt(res['statusCode']);
    return code == 'OUT_OF_STOCK' || status == 409;
  }

  static String buildOutOfStockErrorMessage(Map<String, dynamic> res) {
    final rawList = res['insufficient_items'];
    if (rawList is List && rawList.isNotEmpty) {
      final parts = <String>[];
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final item = InsufficientStockItem.fromJson(
          Map<String, dynamic>.from(raw),
        );
        parts.add(
          '${item.displayName} (requested ${item.requestedStock}, available ${item.availableStock})',
        );
      }
      if (parts.isNotEmpty) {
        return 'Out of stock: ${parts.join(', ')}';
      }
    }
    final msg = res['message']?.toString().trim() ?? '';
    return msg.isNotEmpty ? msg : 'Some items are out of stock.';
  }

  /// Builds `POST /api/stocks/validate` payload strictly including Track-Stock-enabled
  /// items with aggregated quantities (`stock` = requested qty), excluding untracked items
  /// and subtracting already committed table quantities for active Dine-In edits.
  static List<Map<String, dynamic>> buildTrackedValidationPayload(
    Iterable<CartItem> cartItems, {
    Map<String, int> existingSentByScopeKey = const {},
  }) {
    final byScope = <String, ({int productId, int? variationId, int qty})>{};
    for (final item in cartItems) {
      if (item.quantity <= 0 || item.product.id <= 0) continue;
      final selVar = item.selectedVariation;
      final tracked = selVar != null ? selVar.trackStock : item.product.trackStock;
      if (!tracked) continue;

      final vid = (selVar != null && selVar.id > 0) ? selVar.id : null;
      final key = scopeKey(item.product.id, variationId: vid);
      final prev = byScope[key];
      byScope[key] = (
        productId: item.product.id,
        variationId: vid,
        qty: (prev?.qty ?? 0) + item.quantity,
      );
    }

    final payload = <Map<String, dynamic>>[];
    for (final entry in byScope.entries) {
      final netQty = entry.value.qty - (existingSentByScopeKey[entry.key] ?? 0);
      if (netQty <= 0) continue;
      payload.add({
        'product_id': entry.value.productId,
        if (entry.value.variationId != null)
          'variation_id': entry.value.variationId,
        'stock': netQty,
      });
    }
    return payload;
  }

  Future<Map<String, dynamic>> fetchStocks({
    String? businessId,
    int? locationId,
  }) async {
    try {
      final biz = (businessId?.trim().isNotEmpty == true)
          ? businessId!.trim()
          : (await AuthService.instance.getBusinessId() ?? '');
      final loc = locationId ?? await AuthService.instance.getLocationId();
      final params = <String, String>{
        if (biz.isNotEmpty) 'business_id': biz,
        if (loc != null && loc > 0) 'location_id': '$loc',
      };
      final uri = Uri.parse('${AppConstants.baseUrl}/api/stocks')
          .replace(queryParameters: params.isEmpty ? null : params);
      final response = await client
          .get(
            uri,
            headers: await AuthService.instance.authHeaders(
              businessId: biz,
              locationId: loc,
            ),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);
      if (response.statusCode == 200 && data is Map && data['success'] == true) {
        return Map<String, dynamic>.from(data);
      }
      return {
        'success': false,
        'message': (data is Map ? data['message']?.toString() : null) ??
            'Failed to load stock quantities.',
      };
    } catch (e) {
      return ApiErrorHelper.fromException(e);
    }
  }

  /// Calls `POST /api/stocks/validate` with Track-Stock-enabled items ONLY.
  /// When [items] is empty, skips the network call cleanly.
  Future<StockValidationResult> validateTrackedItems({
    required List<Map<String, dynamic>> items,
    String? businessId,
    int? locationId,
    int? excludeOrderId,
  }) async {
    if (items.isEmpty) {
      return const StockValidationResult(valid: true, apiSkipped: true);
    }

    try {
      final biz = (businessId?.trim().isNotEmpty == true)
          ? businessId!.trim()
          : (await AuthService.instance.getBusinessId() ?? '');
      final loc = locationId ?? await AuthService.instance.getLocationId();
      final uri = Uri.parse('${AppConstants.baseUrl}/api/stocks/validate');
      final response = await client
          .post(
            uri,
            headers: await AuthService.instance.authHeaders(
              json: true,
              businessId: biz,
              locationId: loc,
            ),
            body: jsonEncode({
              if (biz.isNotEmpty) 'business_id': biz,
              if (loc != null && loc > 0) 'location_id': loc,
              if (excludeOrderId != null && excludeOrderId > 0)
                'exclude_order_id': excludeOrderId,
              'items': items,
            }),
          )
          .timeout(const Duration(seconds: 12));

      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        return const StockValidationResult(
          valid: false,
          message: 'Unexpected response from stock validation API.',
        );
      }
      final data = Map<String, dynamic>.from(decoded);
      if (response.statusCode == 200 && data['valid'] == true) {
        return const StockValidationResult(valid: true, apiSkipped: false);
      }

      final rawIns = data['insufficient_items'] as List? ?? const [];
      final insufficient = rawIns
          .whereType<Map>()
          .map(
            (e) => InsufficientStockItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(growable: false);
      return StockValidationResult(
        valid: false,
        apiSkipped: false,
        code: data['code']?.toString() ?? 'OUT_OF_STOCK',
        message: data['message']?.toString() ??
            'Some items are out of stock or have insufficient quantity.',
        insufficientItems: insufficient,
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return StockValidationResult(
        valid: false,
        apiSkipped: false,
        code: 'VALIDATION_NETWORK_ERROR',
        message: err['message']?.toString() ??
            'Unable to validate stock availability. Please try again.',
      );
    }
  }
}

/// Shared centralized `stocks` state for the Waiter app, backed strictly by
/// the SQLite `stocks` table & server responses (`updated_stocks` / `/api/stocks`).
class StockStore extends ChangeNotifier {
  StockStore._();
  static final StockStore instance = StockStore._();

  final Map<String, int> _qtyByKey = {};
  String _loadedBusinessId = '';
  bool _loaded = false;

  bool get isLoaded => _loaded;
  Map<String, int> get quantitiesByKey => Map.unmodifiable(_qtyByKey);

  Future<void> loadFromSqlite({String? businessId, int? locationId}) async {
    final biz = (businessId?.trim().isNotEmpty == true)
        ? businessId!.trim()
        : (await AuthService.instance.getBusinessId() ?? '');
    if (biz.isEmpty) return;
    final cached = await ProductRepository.instance.readStocks(
      biz,
      locationId: locationId,
    );
    _qtyByKey
      ..clear()
      ..addAll(cached);
    _loadedBusinessId = biz;
    _loaded = true;
    notifyListeners();
  }

  Future<void> ensureLoaded({bool forceRefresh = false}) async {
    final biz = await AuthService.instance.getBusinessId() ?? '';
    if (biz.isEmpty) return;
    if (_loaded && _loadedBusinessId == biz && !forceRefresh) return;
    await loadFromSqlite(businessId: biz);
    if (forceRefresh) {
      await refreshFromServer(businessId: biz);
    }
  }

  Future<void> refreshFromServer({String? businessId, int? locationId}) async {
    if (AppModeController.instance.isOfflineMode) return;
    final biz = (businessId?.trim().isNotEmpty == true)
        ? businessId!.trim()
        : (await AuthService.instance.getBusinessId() ?? '');
    if (biz.isEmpty) return;

    final res = await StockService.instance.fetchStocks(
      businessId: biz,
      locationId: locationId,
    );
    if (res['success'] == true && res['stocks'] is List) {
      final next = <String, int>{};
      for (final raw in (res['stocks'] as List)) {
        if (raw is! Map) continue;
        final pid = AppConstants.parseInt(raw['product_id']);
        if (pid <= 0) continue;
        final vid = AppConstants.parseInt(raw['variation_id']);
        final rawStock = raw['stock'];
        if (rawStock == null) continue;
        final qty = AppConstants.parseInt(rawStock);
        next[StockService.scopeKey(pid, variationId: vid > 0 ? vid : null)] = qty;
      }
      _qtyByKey
        ..clear()
        ..addAll(next);
      _loadedBusinessId = biz;
      _loaded = true;
      notifyListeners();
      await ProductRepository.instance.replaceStocks(
        biz,
        next,
        locationId: locationId,
      );
    }
  }

  Future<void> applyServerUpdatedStocks(
    dynamic rawUpdates, {
    String? businessId,
    int? locationId,
  }) async {
    if (rawUpdates is! List || rawUpdates.isEmpty) return;
    final biz = (businessId?.trim().isNotEmpty == true)
        ? businessId!.trim()
        : (await AuthService.instance.getBusinessId() ?? '');
    if (biz.isEmpty) return;

    final entries = <({int productId, int? variationId, int stock, String? updatedAt})>[];
    final nowIso = DateTime.now().toIso8601String();
    for (final raw in rawUpdates) {
      if (raw is! Map) continue;
      final pid = AppConstants.parseInt(raw['product_id']);
      if (pid <= 0) continue;
      final vid = AppConstants.parseInt(raw['variation_id']);
      final cleanVid = vid > 0 ? vid : null;
      final stockVal = int.tryParse(raw['stock']?.toString() ?? '');
      if (stockVal == null) continue;
      _qtyByKey[StockService.scopeKey(pid, variationId: cleanVid)] = stockVal;
      entries.add((
        productId: pid,
        variationId: cleanVid,
        stock: stockVal,
        updatedAt: nowIso,
      ));
    }
    if (entries.isEmpty) return;
    _loadedBusinessId = biz;
    _loaded = true;
    notifyListeners();
    await ProductRepository.instance.upsertStocks(
      biz,
      entries,
      locationId: locationId,
    );
  }

  Future<void> adjustOfflineStocksDelta(
    String businessId,
    Map<String, int> deltaByScopeKey, {
    int? locationId,
  }) async {
    if (deltaByScopeKey.isEmpty || businessId.trim().isEmpty) return;
    for (final entry in deltaByScopeKey.entries) {
      if (entry.value == 0) continue;
      final cur = _qtyByKey[entry.key] ?? 0;
      _qtyByKey[entry.key] = (cur - entry.value).clamp(0, 9999999);
    }
    notifyListeners();
    await ProductRepository.instance.adjustStocksDeltaOnly(
      businessId: businessId,
      deltaByScopeKey: deltaByScopeKey,
      locationId: locationId,
    );
  }

  int? stockFor(int productId, {int? variationId}) =>
      _qtyByKey[StockService.scopeKey(productId, variationId: variationId)];

  bool hasStockRecord(int productId, {int? variationId}) =>
      _qtyByKey.containsKey(StockService.scopeKey(productId, variationId: variationId));

  int? effectiveAvailableStock(
    ProductModel product, {
    ProductVariationModel? variation,
  }) {
    final tracked = variation != null ? variation.trackStock : product.trackStock;
    if (!tracked) return null;
    final fromStore = stockFor(product.id, variationId: variation?.id);
    if (fromStore != null) return fromStore;
    if (_loaded) return 0;
    return variation != null ? (variation.stock ?? 0) : (product.stock ?? 0);
  }

  bool isProductOutOfStock(
    ProductModel product, {
    ProductVariationModel? variation,
  }) {
    if (variation != null) {
      if (variation.trackStock) {
        return (effectiveAvailableStock(product, variation: variation) ?? 0) <= 0;
      }
      return variation.stockStatus == 'OutOfStock';
    }
    if (product.hasVariationOptions) {
      final active = product.activeVariations;
      if (active.isEmpty) return true;
      return active.every((v) => isProductOutOfStock(product, variation: v));
    }
    if (product.trackStock) {
      return (effectiveAvailableStock(product) ?? 0) <= 0;
    }
    return product.stockStatus == 'OutOfStock';
  }

  bool isProductSellable(
    ProductModel product, {
    ProductVariationModel? variation,
  }) {
    final active = variation != null ? variation.isActive : product.isActive;
    return active && !isProductOutOfStock(product, variation: variation);
  }

  @visibleForTesting
  void resetForTests() {
    _qtyByKey.clear();
    _loadedBusinessId = '';
    _loaded = false;
  }
}
