import '../models/models.dart';

// ══════════════════════════════════════════════════════
//  PRODUCT CACHE
//
//  The local half of the catalogue: what this handset already knows about the
//  menu, matching the Primary POS Frontend's SQLite schema and relationships
//  for Products, Categories, Modifiers, Modifier Sets, and local images.
// ══════════════════════════════════════════════════════

/// The lowercased haystack a product is searched by (includes variation SKUs,
/// barcodes, and combination labels when product variations are enabled).
String productSearchText(ProductModel product) {
  if (!product.hasVariations || product.variations.isEmpty) {
    return '${product.name} ${product.sku ?? ''}'.toLowerCase();
  }
  final varTokens = product.variations
      .map((v) => '${v.sku} ${v.barcode ?? ''} ${v.combinationLabel}')
      .join(' ');
  return '${product.name} ${product.sku ?? ''} $varTokens'.toLowerCase();
}

/// A catalogue read back out of local storage, for one business.
class CachedCatalog {
  final List<ProductModel> products;
  final List<CategoryModel> categories;
  final List<ModifierModel> modifiers;
  final List<ModifierSetModel> modifierSets;

  /// When the server was last successfully read, or null if it never has been.
  final DateTime? syncedAt;

  const CachedCatalog({
    this.products = const [],
    this.categories = const [],
    this.modifiers = const [],
    this.modifierSets = const [],
    this.syncedAt,
  });

  const CachedCatalog.empty() : this();

  /// Whether there is anything here worth showing. Products alone decide it —
  /// categories with no products is an empty menu.
  bool get isEmpty => products.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

abstract class ProductCache {
  Future<void> open();

  bool get isPersistent;

  Future<CachedCatalog> read(String businessId, {int? locationId});

  Future<ProductModel?> findByScanCode(
    String businessId,
    String code, {
    int? locationId,
  });

  Future<ProductScanMatch?> findScanMatchByCode(
    String businessId,
    String code, {
    int? locationId,
  });

  Future<bool> retainOnly(String businessId, {int? locationId});

  Future<void> replaceCatalog({
    required String businessId,
    int? locationId,
    required List<ProductModel> products,
    required List<CategoryModel> categories,
    required DateTime syncedAt,
    List<ModifierModel> modifiers = const [],
    List<ModifierSetModel> modifierSets = const [],
  });

  Future<void> replaceModifiers({
    required String businessId,
    int? locationId,
    required List<ModifierModel> modifiers,
    required List<ModifierSetModel> modifierSets,
  });

  Future<void> upsertModifiers(
    String businessId,
    List<ModifierModel> modifiers, {
    int? locationId,
  });

  Future<void> removeModifiers(
    String businessId,
    List<int> ids, {
    int? locationId,
  });

  Future<void> upsertModifierSets(
    String businessId,
    List<ModifierSetModel> modifierSets, {
    int? locationId,
  });

  Future<void> removeModifierSets(
    String businessId,
    List<int> ids, {
    int? locationId,
  });

  Future<void> upsertProducts(
    String businessId,
    List<ProductModel> products, {
    int? locationId,
    DateTime? syncedAt,
  });

  Future<void> removeProducts(
    String businessId,
    List<int> ids, {
    int? locationId,
  });

  Future<List<ProductModel>> searchProducts(
    String businessId,
    String query, {
    int? locationId,
    int limit = 50,
  });

  Future<void> updateStockDirect(
    String businessId,
    int productId,
    int? stock,
    String stockStatus, {
    int? locationId,
    bool? trackStock,
    int? variationId,
  });

  Future<void> upsertCategories(
    String businessId,
    List<CategoryModel> categories, {
    int? locationId,
  });

  Future<void> removeCategories(
    String businessId,
    List<int> ids, {
    int? locationId,
  });

  Future<Map<String, int>> readStocks(
    String businessId, {
    int? locationId,
  });

  Future<void> replaceStocks(
    String businessId,
    Map<String, int> qtyByScopeKey, {
    int? locationId,
  });

  Future<void> upsertStocks(
    String businessId,
    List<({int productId, int? variationId, int stock, String? updatedAt})> entries, {
    int? locationId,
  });

  Future<void> adjustStocksDeltaOnly({
    required String businessId,
    required Map<String, int> deltaByScopeKey,
    int? locationId,
  });

  Future<void> clear();
}

/// The cache for platforms with no SQLite of their own, and the fallback for a
/// handset whose database would not open.
class InMemoryProductCache implements ProductCache {
  final Map<String, CachedCatalog> _byScope = {};
  final Map<String, Map<String, int>> _stocksByScope = {};

  static String _stockScopeKey(int productId, int? variationId) =>
      '$productId:${(variationId != null && variationId > 0) ? variationId : 0}';

  static int _loc(int? locationId) =>
      (locationId != null && locationId > 0) ? locationId : 0;

  static String _scopeKey(String businessId, int? locationId) =>
      '$businessId::${_loc(locationId)}';

  @override
  bool get isPersistent => false;

  @override
  Future<void> open() async {}

  @override
  Future<CachedCatalog> read(String businessId, {int? locationId}) async =>
      _byScope[_scopeKey(businessId, locationId)] ??
      const CachedCatalog.empty();

  @override
  Future<ProductModel?> findByScanCode(
    String businessId,
    String code, {
    int? locationId,
  }) async {
    final m = await findScanMatchByCode(businessId, code, locationId: locationId);
    return m?.product;
  }

  @override
  Future<ProductScanMatch?> findScanMatchByCode(
    String businessId,
    String code, {
    int? locationId,
  }) async {
    final wanted = code.trim();
    if (wanted.isEmpty) return null;

    final products = (await read(businessId, locationId: locationId)).products;
    for (final product in products) {
      for (final v in product.variations) {
        if (_sameCode(v.sku, wanted)) {
          return ProductScanMatch(product: product, matchedVariation: v);
        }
      }
    }
    for (final product in products) {
      for (final v in product.variations) {
        if (_sameCode(v.barcode, wanted)) {
          return ProductScanMatch(product: product, matchedVariation: v);
        }
      }
    }
    for (final product in products) {
      if (_sameCode(product.sku, wanted)) {
        return ProductScanMatch(product: product);
      }
    }
    for (final product in products) {
      if (_sameCode(product.barcode, wanted)) {
        return ProductScanMatch(product: product);
      }
    }
    return null;
  }

  static bool _sameCode(String? stored, String wanted) {
    final value = stored?.trim();
    if (value == null || value.isEmpty) return false;
    return value.toLowerCase() == wanted.toLowerCase();
  }

  @override
  Future<bool> retainOnly(String businessId, {int? locationId}) async {
    final before = _byScope.length;
    if (locationId != null) {
      final keep = _scopeKey(businessId, locationId);
      _byScope.removeWhere((key, _) => key != keep);
      _stocksByScope.removeWhere((key, _) => key != keep);
    } else {
      final prefix = '$businessId::';
      _byScope.removeWhere((key, _) => !key.startsWith(prefix));
      _stocksByScope.removeWhere((key, _) => !key.startsWith(prefix));
    }
    return _byScope.length < before;
  }

  @override
  Future<void> replaceCatalog({
    required String businessId,
    int? locationId,
    required List<ProductModel> products,
    required List<CategoryModel> categories,
    required DateTime syncedAt,
    List<ModifierModel> modifiers = const [],
    List<ModifierSetModel> modifierSets = const [],
  }) async {
    final key = _scopeKey(businessId, locationId);
    _byScope[key] = CachedCatalog(
      products: List<ProductModel>.unmodifiable(products),
      categories: List<CategoryModel>.unmodifiable(categories),
      modifiers: List<ModifierModel>.unmodifiable(modifiers),
      modifierSets: List<ModifierSetModel>.unmodifiable(modifierSets),
      syncedAt: syncedAt,
    );
    final seededStocks = <String, int>{};
    for (final p in products) {
      if (p.id <= 0) continue;
      if (p.stock != null) {
        seededStocks[_stockScopeKey(p.id, null)] = p.stock!;
      }
      for (final v in p.variations) {
        if (v.id > 0 && v.stock != null) {
          seededStocks[_stockScopeKey(p.id, v.id)] = v.stock!;
        }
      }
    }
    _stocksByScope[key] = seededStocks;
  }

  @override
  Future<void> replaceModifiers({
    required String businessId,
    int? locationId,
    required List<ModifierModel> modifiers,
    required List<ModifierSetModel> modifierSets,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: current.categories,
      modifiers: List<ModifierModel>.unmodifiable(modifiers),
      modifierSets: List<ModifierSetModel>.unmodifiable(modifierSets),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> upsertModifiers(
    String businessId,
    List<ModifierModel> modifiers, {
    int? locationId,
  }) async {
    if (modifiers.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final m in current.modifiers) m.id: m};
    for (final m in modifiers) {
      byId[m.id] = m;
    }
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: current.categories,
      modifiers: List<ModifierModel>.unmodifiable(byId.values),
      modifierSets: current.modifierSets,
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> removeModifiers(
    String businessId,
    List<int> ids, {
    int? locationId,
  }) async {
    if (ids.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final drop = ids.toSet();
    final nextMods = current.modifiers.where((m) => !drop.contains(m.id)).toList();
    final nextSets = current.modifierSets.map((ms) {
      final filteredMIds = ms.modifierIds.where((id) => !drop.contains(id)).toList();
      final filteredInline = ms.inlineModifiers.where((m) => !drop.contains(m.id)).toList();
      return ModifierSetModel(
        id: ms.id,
        businessId: ms.businessId,
        name: ms.name,
        minSelection: ms.minSelection,
        maxSelection: ms.maxSelection,
        status: ms.status,
        displayOrder: ms.displayOrder,
        productIds: ms.productIds,
        modifierIds: List<int>.unmodifiable(filteredMIds),
        inlineModifiers: List<ModifierModel>.unmodifiable(filteredInline),
        updatedAt: ms.updatedAt,
      );
    }).toList();
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: current.categories,
      modifiers: List<ModifierModel>.unmodifiable(nextMods),
      modifierSets: List<ModifierSetModel>.unmodifiable(nextSets),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> upsertModifierSets(
    String businessId,
    List<ModifierSetModel> modifierSets, {
    int? locationId,
  }) async {
    if (modifierSets.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final s in current.modifierSets) s.id: s};
    for (final s in modifierSets) {
      byId[s.id] = s;
    }
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: current.categories,
      modifiers: current.modifiers,
      modifierSets: List<ModifierSetModel>.unmodifiable(byId.values),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> removeModifierSets(
    String businessId,
    List<int> ids, {
    int? locationId,
  }) async {
    if (ids.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final drop = ids.toSet();
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: current.categories,
      modifiers: current.modifiers,
      modifierSets: List<ModifierSetModel>.unmodifiable(
        current.modifierSets.where((s) => !drop.contains(s.id)),
      ),
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> upsertProducts(
    String businessId,
    List<ProductModel> products, {
    int? locationId,
    DateTime? syncedAt,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final p in current.products) p.id: p};
    for (final p in products) {
      byId[p.id] = p;
    }
    _byScope[key] = CachedCatalog(
      products: List<ProductModel>.unmodifiable(byId.values),
      categories: current.categories,
      modifiers: current.modifiers,
      modifierSets: current.modifierSets,
      syncedAt: syncedAt ?? current.syncedAt,
    );
  }

  @override
  Future<void> removeProducts(
    String businessId,
    List<int> ids, {
    int? locationId,
  }) async {
    if (ids.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final drop = ids.toSet();
    _byScope[key] = CachedCatalog(
      products: List<ProductModel>.unmodifiable(
        current.products.where((p) => !drop.contains(p.id)),
      ),
      categories: current.categories,
      modifiers: current.modifiers,
      modifierSets: current.modifierSets,
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<List<ProductModel>> searchProducts(
    String businessId,
    String query, {
    int? locationId,
    int limit = 50,
  }) async {
    final wanted = query.trim().toLowerCase();
    if (wanted.isEmpty) return const [];

    final catalog = await read(businessId, locationId: locationId);
    final results = <ProductModel>[];
    for (final p in catalog.products) {
      final name = p.name.toLowerCase();
      final sku = p.sku?.toLowerCase() ?? '';
      final barcode = p.barcode?.toLowerCase() ?? '';
      final varMatch = p.variations.any(
        (v) =>
            v.sku.toLowerCase().contains(wanted) ||
            (v.barcode?.toLowerCase() ?? '').contains(wanted) ||
            v.combinationLabel.toLowerCase().contains(wanted),
      );
      if (name.contains(wanted) || sku.contains(wanted) || barcode.contains(wanted) || varMatch) {
        results.add(p);
        if (results.length >= limit) break;
      }
    }
    return results;
  }

  @override
  Future<void> updateStockDirect(
    String businessId,
    int productId,
    int? stock,
    String stockStatus, {
    int? locationId,
    bool? trackStock,
    int? variationId,
  }) async {
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final list = List<ProductModel>.from(current.products);
    final idx = list.indexWhere((p) => p.id == productId);
    if (idx >= 0) {
      if (variationId != null && variationId > 0) {
        final vars = list[idx].variations.map((v) {
          if (v.id != variationId) return v;
          return v.copyWith(
            stock: stock,
            stockStatus: stockStatus,
            trackStock: trackStock ?? v.trackStock,
          );
        }).toList(growable: false);
        list[idx] = list[idx].copyWith(variations: vars);
      } else {
        list[idx] = list[idx].copyWith(
          stock: stock,
          stockStatus: stockStatus,
          trackStock: trackStock ?? list[idx].trackStock,
        );
      }
      _byScope[key] = CachedCatalog(
        products: List<ProductModel>.unmodifiable(list),
        categories: current.categories,
        modifiers: current.modifiers,
        modifierSets: current.modifierSets,
        syncedAt: current.syncedAt,
      );
    }
  }

  @override
  Future<void> upsertCategories(
    String businessId,
    List<CategoryModel> categories, {
    int? locationId,
  }) async {
    if (categories.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final byId = {for (final c in current.categories) c.id: c};
    for (final c in categories) {
      byId[c.id] = c;
    }
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: List.unmodifiable(byId.values),
      modifiers: current.modifiers,
      modifierSets: current.modifierSets,
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<void> removeCategories(
    String businessId,
    List<int> ids, {
    int? locationId,
  }) async {
    if (ids.isEmpty) return;
    final key = _scopeKey(businessId, locationId);
    final current = await read(businessId, locationId: locationId);
    final drop = ids.toSet();
    _byScope[key] = CachedCatalog(
      products: current.products,
      categories: List.unmodifiable(
        current.categories.where((c) => !drop.contains(c.id)),
      ),
      modifiers: current.modifiers,
      modifierSets: current.modifierSets,
      syncedAt: current.syncedAt,
    );
  }

  @override
  Future<Map<String, int>> readStocks(
    String businessId, {
    int? locationId,
  }) async {
    final map = _stocksByScope[_scopeKey(businessId, locationId)];
    if (map == null) return const {};
    return Map<String, int>.from(map);
  }

  @override
  Future<void> replaceStocks(
    String businessId,
    Map<String, int> qtyByScopeKey, {
    int? locationId,
  }) async {
    _stocksByScope[_scopeKey(businessId, locationId)] =
        Map<String, int>.from(qtyByScopeKey);
  }

  @override
  Future<void> upsertStocks(
    String businessId,
    List<({int productId, int? variationId, int stock, String? updatedAt})> entries, {
    int? locationId,
  }) async {
    final map = _stocksByScope.putIfAbsent(
      _scopeKey(businessId, locationId),
      () => <String, int>{},
    );
    for (final e in entries) {
      if (e.productId <= 0) continue;
      map[_stockScopeKey(e.productId, e.variationId)] = e.stock;
    }
  }

  @override
  Future<void> adjustStocksDeltaOnly({
    required String businessId,
    required Map<String, int> deltaByScopeKey,
    int? locationId,
  }) async {
    if (deltaByScopeKey.isEmpty) return;
    final map = _stocksByScope.putIfAbsent(
      _scopeKey(businessId, locationId),
      () => <String, int>{},
    );
    for (final entry in deltaByScopeKey.entries) {
      if (entry.value == 0) continue;
      final cur = map[entry.key] ?? 0;
      map[entry.key] = (cur - entry.value).clamp(0, 9999999);
    }
  }

  @override
  Future<void> clear() async {
    _byScope.clear();
    _stocksByScope.clear();
  }
}
