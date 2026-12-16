import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../services/image_sync_service.dart';
import '../services/location_service.dart';
import '../services/pos_service.dart';
import 'product_cache.dart';
import 'product_cache_unsupported.dart'
    if (dart.library.io) 'product_cache_sqlite.dart';

// ══════════════════════════════════════════════════════
//  PRODUCT REPOSITORY
//
//  Mirrors Primary POS Frontend's `ProductRepository` so the Sub Terminal
//  synchronizes Products, Categories, Modifiers, Modifier Sets, and local
//  product images into the identical SQLite structure.
// ══════════════════════════════════════════════════════

class SyncResult {
  final bool success;
  final String? message;
  final List<ProductModel> products;
  final List<CategoryModel> categories;
  final List<ModifierModel> modifiers;
  final List<ModifierSetModel> modifierSets;
  final DateTime? syncedAt;

  const SyncResult._({
    required this.success,
    this.message,
    this.products = const [],
    this.categories = const [],
    this.modifiers = const [],
    this.modifierSets = const [],
    this.syncedAt,
  });

  const SyncResult.success({
    required List<ProductModel> products,
    required List<CategoryModel> categories,
    required DateTime syncedAt,
    List<ModifierModel> modifiers = const [],
    List<ModifierSetModel> modifierSets = const [],
  }) : this._(
          success: true,
          products: products,
          categories: categories,
          modifiers: modifiers,
          modifierSets: modifierSets,
          syncedAt: syncedAt,
        );

  const SyncResult.failure(String message)
      : this._(success: false, message: message);
}

class ProductRepository {
  ProductRepository._();
  static final ProductRepository instance = ProductRepository._();

  @visibleForTesting
  ProductCache cache = createProductCache();

  static const int _pageSize = 500;
  static const int _maxPages = 200;
  static const bool deltaSyncEnabled = false;
  static const Duration _cacheBudget = Duration(seconds: 20);

  int _effectiveLocationId([int? locationId]) =>
      (locationId != null && locationId > 0)
          ? locationId
          : (LocationService.instance.currentLocationId ?? 0);

  // ── Local ───────────────────────────────────────────────────

  Future<bool> retainLocationContext(
    String businessId, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    final dropped = await _guard(() async {
      await ImageSyncService.instance.initialize();
      await cache.open();
      if (businessId.trim().isNotEmpty) {
        final didDrop = await cache.retainOnly(businessId, locationId: locId);
        if (didDrop) {
          await ImageSyncService.instance.clearAllImages();
        }
        return didDrop;
      }
      return false;
    }, 'retain location context');
    return dropped ?? false;
  }

  Future<CachedCatalog> loadFromCache(
    String businessId, {
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    final read = await _guard(() async {
      await ImageSyncService.instance.initialize();
      await cache.open();
      if (businessId.trim().isNotEmpty) {
        final droppedOtherBusiness =
            await cache.retainOnly(businessId, locationId: locId);
        if (droppedOtherBusiness) {
          await ImageSyncService.instance.clearAllImages();
        }
      }
      return cache.read(businessId, locationId: locId);
    }, 'read');
    return read ?? const CachedCatalog.empty();
  }

  Future<ProductModel?> findCachedByScanCode(
    String businessId,
    String code, {
    int? locationId,
  }) =>
      _guard<ProductModel?>(
        () => cache.findByScanCode(
          businessId,
          code,
          locationId: _effectiveLocationId(locationId),
        ),
        'scan lookup',
      );

  Future<ProductScanMatch?> findCachedScanMatchByCode(
    String businessId,
    String code, {
    int? locationId,
  }) =>
      _guard<ProductScanMatch?>(
        () => cache.findScanMatchByCode(
          businessId,
          code,
          locationId: _effectiveLocationId(locationId),
        ),
        'variation scan lookup',
      );

  Future<List<ProductModel>> searchCachedProducts(
    String businessId,
    String query, {
    int? locationId,
    int limit = 50,
  }) async {
    final results = await _guard<List<ProductModel>>(
      () => cache.searchProducts(
        businessId,
        query,
        locationId: _effectiveLocationId(locationId),
        limit: limit,
      ),
      'search products',
    );
    return results ?? const [];
  }

  bool get isCachePersistent => cache.isPersistent;

  Future<void> clearCache() async {
    await _guard(cache.clear, 'clear');
    try {
      await ImageSyncService.instance.clearAllImages();
    } catch (error) {
      debugPrint('Image cache clear failed: $error');
    }
  }

  // ── Local writes ────────────────────────────────────────────

  Future<ProductModel> saveProduct(
    String businessId,
    ProductModel product, {
    int? locationId,
    String? previousLocalPath,
    String? previousImageUrl,
    bool syncImage = true,
  }) async {
    final locId = _effectiveLocationId(locationId);
    var enriched = product;
    if (syncImage) {
      try {
        enriched = await ImageSyncService.instance.syncSingleProductImage(
          product,
          previousLocalPath: previousLocalPath,
          previousImageUrl: previousImageUrl,
        );
      } catch (error) {
        debugPrint('Single product image sync failed: $error');
      }
    }
    await _guard(
      () => cache.upsertProducts(businessId, [enriched], locationId: locId),
      'save product',
    );
    return enriched;
  }

  Future<void> saveProducts(
    String businessId,
    List<ProductModel> products, {
    int? locationId,
  }) =>
      _guard(
        () => cache.upsertProducts(
          businessId,
          products,
          locationId: _effectiveLocationId(locationId),
        ),
        'save products',
      );

  Future<void> deleteProduct(
    String businessId,
    int id, {
    int? locationId,
    String? localImagePath,
  }) async {
    await _guard(
      () => cache.removeProducts(
        businessId,
        [id],
        locationId: _effectiveLocationId(locationId),
      ),
      'delete product',
    );
    try {
      await ImageSyncService.instance.deleteLocalImage(
        id,
        extraPath: localImagePath,
      );
    } catch (error) {
      debugPrint('Delete product local image failed: $error');
    }
  }

  Future<void> saveCategory(
    String businessId,
    CategoryModel category, {
    int? locationId,
  }) =>
      _guard(
        () => cache.upsertCategories(
          businessId,
          [category],
          locationId: _effectiveLocationId(locationId),
        ),
        'save category',
      );

  Future<void> deleteCategory(
    String businessId,
    int id,
    List<ProductModel> orphaned, {
    int? locationId,
  }) =>
      _guard(() async {
        final locId = _effectiveLocationId(locationId);
        await cache.removeCategories(businessId, [id], locationId: locId);
        if (orphaned.isNotEmpty) {
          await cache.upsertProducts(businessId, orphaned, locationId: locId);
        }
      }, 'delete category');

  Future<void> saveModifier(
    String businessId,
    ModifierModel modifier, {
    int? locationId,
  }) =>
      _guard(
        () => cache.upsertModifiers(
          businessId,
          [modifier],
          locationId: _effectiveLocationId(locationId),
        ),
        'save modifier',
      );

  Future<void> removeModifier(
    String businessId,
    int id, {
    int? locationId,
  }) =>
      _guard(
        () => cache.removeModifiers(
          businessId,
          [id],
          locationId: _effectiveLocationId(locationId),
        ),
        'delete modifier',
      );

  Future<void> saveModifierSet(
    String businessId,
    ModifierSetModel modifierSet, {
    int? locationId,
  }) =>
      _guard(
        () => cache.upsertModifierSets(
          businessId,
          [modifierSet],
          locationId: _effectiveLocationId(locationId),
        ),
        'save modifier set',
      );

  Future<void> removeModifierSet(
    String businessId,
    int id, {
    int? locationId,
  }) =>
      _guard(
        () => cache.removeModifierSets(
          businessId,
          [id],
          locationId: _effectiveLocationId(locationId),
        ),
        'delete modifier set',
      );

  Future<T?> _guard<T>(Future<T> Function() operation, String label) async {
    try {
      return await operation().timeout(_cacheBudget);
    } on TimeoutException {
      debugPrint('Product cache $label timed out; continuing without it.');
      return null;
    } catch (error) {
      debugPrint('Product cache $label failed: $error');
      return null;
    }
  }

  // ── Server ──────────────────────────────────────────────────

  /// Full catalogue synchronization (initial empty cache or manual Refresh):
  /// retrieves all categories, products, modifiers, modifier sets, replaces all
  /// local product images, stores everything into SQLite, and acknowledges sync.
  Future<SyncResult> sync({
    required String businessId,
    int? locationId,
    DateTime? since,
  }) async {
    final locId = _effectiveLocationId(locationId);
    final apiLocId = locId > 0 ? locId : null;
    final categoryFuture = PosService.instance.fetchCategories(
      businessId: businessId,
      locationId: apiLocId,
    );
    final modifierBundleFuture = PosService.instance.getModifierSyncBundle(
      businessId: businessId,
      locationId: apiLocId,
    );

    final categoryResult = await categoryFuture;
    if (categoryResult.failed) {
      return SyncResult.failure(categoryResult.error!);
    }

    final download = await _downloadProducts(
      businessId: businessId,
      locationId: apiLocId,
    );
    if (download.error != null) return SyncResult.failure(download.error!);

    final modifierBundle = await modifierBundleFuture;
    final modifiers = modifierBundle?.modifiers ?? const <ModifierModel>[];
    final modifierSets = modifierBundle?.modifierSets ?? const <ModifierSetModel>[];

    final uniqueById = <int, ProductModel>{};
    for (final product in download.products) {
      uniqueById[product.id] = product;
    }
    final uniqueProducts = uniqueById.values.toList(growable: false);

    final syncedAt = DateTime.now();

    List<ProductModel> enriched;
    try {
      enriched = await ImageSyncService.instance.replaceAllImages(uniqueProducts);
    } catch (error) {
      debugPrint('Product image sync failed: $error');
      enriched = uniqueProducts;
    }

    final wrote = await _guard(() async {
      await cache.replaceCatalog(
        businessId: businessId,
        locationId: locId,
        products: enriched,
        categories: categoryResult.categories,
        modifiers: modifiers,
        modifierSets: modifierSets,
        syncedAt: syncedAt,
      );
      return true;
    }, 'write');

    if (wrote == true) {
      await PosService.instance.acknowledgeProductSync(
        businessId: businessId,
        locationId: apiLocId,
      );
    }

    return SyncResult.success(
      products: enriched,
      categories: categoryResult.categories,
      modifiers: modifiers,
      modifierSets: modifierSets,
      syncedAt: syncedAt,
    );
  }

  /// Incremental delta synchronization for an already-seeded Sub-Terminal.
  /// Synchronizes ONLY changed/deleted products, modifiers, modifier sets,
  /// and changed/deleted product images without performing a full sync.
  Future<SyncResult> syncDelta({
    required String businessId,
    int? locationId,
  }) async {
    final locId = _effectiveLocationId(locationId);
    final apiLocId = locId > 0 ? locId : null;
    final existing = await loadFromCache(businessId, locationId: locId);
    if (existing.isEmpty) {
      return sync(businessId: businessId, locationId: locId);
    }

    final raw = await PosService.instance.fetchProductSyncDelta(
      businessId: businessId,
      locationId: apiLocId,
    );
    if (raw['unsupported'] == true) {
      return sync(businessId: businessId, locationId: locId);
    }
    if (raw['success'] != true) {
      return SyncResult.failure(
        raw['message']?.toString() ?? 'Could not synchronize product updates.',
      );
    }

    final syncedAt = DateTime.now();
    final upsertedRaw = raw['upserted_products'] as List<dynamic>? ?? const [];
    final upserted = upsertedRaw
        .whereType<Map>()
        .map((m) => ProductModel.fromJson(Map<String, dynamic>.from(m)))
        .toList(growable: false);

    final deletedProductIds =
        (raw['deleted_product_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);

    final syncedProductIds =
        (raw['synced_product_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);

    final upsertedModifiers =
        (raw['upserted_modifiers'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((m) => ModifierModel.fromJson(Map<String, dynamic>.from(m)))
            .where((m) => m.id > 0)
            .toList(growable: false);
    final deletedModifierIds =
        (raw['deleted_modifier_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);
    final syncedModifierIds =
        (raw['synced_modifier_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);

    final upsertedModifierSets =
        (raw['upserted_modifier_sets'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((s) => ModifierSetModel.fromJson(Map<String, dynamic>.from(s)))
            .where((s) => s.id > 0)
            .toList(growable: false);
    final deletedModifierSetIds =
        (raw['deleted_modifier_set_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);
    final syncedModifierSetIds =
        (raw['synced_modifier_set_ids'] as List<dynamic>? ?? const [])
            .map((e) => int.tryParse('$e'))
            .whereType<int>()
            .toList(growable: false);

    final serverTime = raw['server_time']?.toString();

    final hasChanges = raw['has_changes'] == true ||
        upserted.isNotEmpty ||
        deletedProductIds.isNotEmpty ||
        syncedProductIds.isNotEmpty ||
        upsertedModifiers.isNotEmpty ||
        deletedModifierIds.isNotEmpty ||
        syncedModifierIds.isNotEmpty ||
        upsertedModifierSets.isNotEmpty ||
        deletedModifierSetIds.isNotEmpty ||
        syncedModifierSetIds.isNotEmpty;

    if (!hasChanges) {
      return SyncResult.success(
        products: existing.products,
        categories: existing.categories,
        modifiers: existing.modifiers,
        modifierSets: existing.modifierSets,
        syncedAt: syncedAt,
      );
    }

    // Active vs inactive: keep SQLite complete just like Primary POS Frontend,
    // while removing deleted IDs. (Inactive items are filtered from menu in ProductCatalog.)
    final uniqueUpsertsById = <int, ProductModel>{};
    for (final product in upserted) {
      uniqueUpsertsById[product.id] = product;
    }
    final uniqueUpserts = uniqueUpsertsById.values.toList(growable: false);
    final existingById = {for (final p in existing.products) p.id: p};

    List<ProductModel> enrichedUpserts;
    try {
      enrichedUpserts = await ImageSyncService.instance.syncDeltaImages(
        upsertedProducts: uniqueUpserts,
        deletedProductIds: deletedProductIds,
        existingById: existingById,
      );
    } catch (error) {
      debugPrint('Delta product image sync failed: $error');
      enrichedUpserts = uniqueUpserts;
    }

    final categoriesRaw = raw['categories'] as List<dynamic>? ?? const [];
    final categories = categoriesRaw
        .whereType<Map>()
        .map((m) => CategoryModel.fromJson(Map<String, dynamic>.from(m)))
        .toList(growable: false);

    final merged = await _guard<CachedCatalog>(() async {
      if (enrichedUpserts.isNotEmpty) {
        await cache.upsertProducts(
          businessId,
          enrichedUpserts,
          locationId: locId,
          syncedAt: syncedAt,
        );
      }
      if (deletedProductIds.isNotEmpty) {
        await cache.removeProducts(
          businessId,
          deletedProductIds,
          locationId: locId,
        );
      }
      if (categories.isNotEmpty) {
        await cache.upsertCategories(
          businessId,
          categories,
          locationId: locId,
        );
      }
      if (upsertedModifiers.isNotEmpty) {
        await cache.upsertModifiers(
          businessId,
          upsertedModifiers,
          locationId: locId,
        );
      }
      if (deletedModifierIds.isNotEmpty) {
        await cache.removeModifiers(
          businessId,
          deletedModifierIds,
          locationId: locId,
        );
      }
      if (upsertedModifierSets.isNotEmpty) {
        await cache.upsertModifierSets(
          businessId,
          upsertedModifierSets,
          locationId: locId,
        );
      }
      if (deletedModifierSetIds.isNotEmpty) {
        await cache.removeModifierSets(
          businessId,
          deletedModifierSetIds,
          locationId: locId,
        );
      }
      return cache.read(businessId, locationId: locId);
    }, 'delta write');

    if (merged == null) {
      return const SyncResult.failure(
        'Could not update local product database. Please try again.',
      );
    }

    await PosService.instance.acknowledgeProductSync(
      productIds: syncedProductIds,
      modifierIds: syncedModifierIds,
      modifierSetIds: syncedModifierSetIds,
      syncedBefore: serverTime,
      businessId: businessId,
      locationId: apiLocId,
    );

    return SyncResult.success(
      products: merged.products,
      categories: merged.categories.isNotEmpty
          ? merged.categories
          : (categories.isNotEmpty ? categories : existing.categories),
      modifiers: merged.modifiers,
      modifierSets: merged.modifierSets,
      syncedAt: syncedAt,
    );
  }

  Future<void> updateStockDirect(
    String businessId,
    int productId,
    int? stock,
    String stockStatus, {
    int? locationId,
    bool? trackStock,
  }) async {
    await _guard(
      () => cache.updateStockDirect(
        businessId,
        productId,
        stock,
        stockStatus,
        locationId: _effectiveLocationId(locationId),
        trackStock: trackStock,
      ),
      'updateStockDirect',
    );
  }

  /// Reads cached stock quantities strictly from the local SQLite `stocks` table.
  Future<Map<String, int>> readStocks(
    String businessId, {
    int? locationId,
  }) async {
    final result = await _guard<Map<String, int>>(
      () => cache.readStocks(
        businessId,
        locationId: _effectiveLocationId(locationId),
      ),
      'readStocks',
    );
    return result ?? const {};
  }

  /// Authoritatively replaces the local SQLite `stocks` rows for `(businessId, locationId)`.
  Future<void> replaceStocks(
    String businessId,
    Map<String, int> qtyByScopeKey, {
    int? locationId,
  }) async {
    await _guard(
      () => cache.replaceStocks(
        businessId,
        qtyByScopeKey,
        locationId: _effectiveLocationId(locationId),
      ),
      'replaceStocks',
    );
  }

  /// Upserts `stocks` rows strictly in SQLite `stocks` table without touching
  /// `products` or `product_variations`.
  Future<void> upsertStocks(
    String businessId,
    List<({int productId, int? variationId, int stock, String? updatedAt})> entries, {
    int? locationId,
  }) async {
    if (entries.isEmpty) return;
    await _guard(
      () => cache.upsertStocks(
        businessId,
        entries,
        locationId: _effectiveLocationId(locationId),
      ),
      'upsertStocks',
    );
  }

  /// Applies stock quantity deltas strictly to the local SQLite `stocks` table.
  Future<void> adjustStocksDeltaOnly({
    required String businessId,
    required Map<String, int> deltaByScopeKey,
    int? locationId,
  }) async {
    if (deltaByScopeKey.isEmpty) return;
    await _guard(
      () => cache.adjustStocksDeltaOnly(
        businessId: businessId,
        deltaByScopeKey: deltaByScopeKey,
        locationId: _effectiveLocationId(locationId),
      ),
      'adjustStocksDeltaOnly',
    );
  }

  /// Pages the product list down in full.
  Future<_Download> _downloadProducts({
    DateTime? updatedSince,
    String? businessId,
    int? locationId,
  }) async {
    final products = <ProductModel>[];

    for (var page = 1; page <= _maxPages; page++) {
      final result = await PosService.instance.fetchProductPage(
        page: page,
        limit: _pageSize,
        updatedSince: updatedSince,
        businessId: businessId,
        locationId: locationId,
      );

      if (result.failed) return _Download.failed(result.error!);

      products.addAll(result.products);
      if (page >= result.totalPages) break;
    }

    return _Download.ok(products);
  }
}

class _Download {
  final List<ProductModel> products;
  final String? error;

  const _Download.ok(this.products) : error = null;
  const _Download.failed(this.error) : products = const [];
}
