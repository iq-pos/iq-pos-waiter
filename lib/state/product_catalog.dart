import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/product_cache.dart';
import '../data/product_repository.dart';
import '../models/models.dart';
import '../services/app_mode_controller.dart';
import '../services/auth_service.dart';
import '../services/image_sync_service.dart';
import '../services/location_service.dart';
import '../services/pos_service.dart';
import '../utils/api_error_helper.dart';
import '../utils/serving_schedule_helper.dart';

// ══════════════════════════════════════════════════════
//  PRODUCT CATALOGUE  —  the shared product state
//
//                    Quick Sale ──┐
//                                 ├──▶ ProductCatalog ──▶ ProductRepository
//                    Dining ──────┘         │                     │
//                                           │              Local Product DB (v7)
//                                    notifyListeners
//
//  One catalogue for the whole handset, loaded once. Every order composer —
//  whichever table opened it, and every quick sale — reads from this and none
//  of them talks to the product API directly.
// ══════════════════════════════════════════════════════

/// The pseudo-category meaning "no category filter". A filter value, not a
/// category anyone created — hence an id of null rather than a magic number.
const int? kAllCategories = null;

enum ProductCatalogStatus {
  /// Nothing has asked for it yet.
  idle,

  /// A first load is in flight — the cache read, or the download that follows
  /// when the cache turns out to be empty.
  loading,

  /// There are products to show. Not the same as "fresh": a catalogue read off
  /// disk at start-up is ready before the server has been spoken to at all.
  ready,
}

class ProductCatalog extends ChangeNotifier {
  ProductCatalog._();
  static final ProductCatalog instance = ProductCatalog._();

  /// Overridable for tests.
  @visibleForTesting
  ProductRepository repository = ProductRepository.instance;

  /// How the catalogue learns which restaurant it belongs to.
  @visibleForTesting
  Future<String> Function() resolveBusinessId = () async {
    try {
      final user = await AuthService.instance.getStoredUser();
      final fromUser = user?.businessId.trim() ?? '';
      if (fromUser.isNotEmpty) return fromUser;
      final fromTerminal = PosService.instance.terminal?.businessId.trim() ?? '';
      return fromTerminal;
    } catch (_) {
      return '';
    }
  };

  /// How the catalogue learns which branch location it belongs to.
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

  // ── State ───────────────────────────────────────────────────

  /// The business and branch location whose catalogue is currently loaded.
  String _businessId = '';
  int _locationId = 0;

  List<ProductModel> _products = const [];
  List<CategoryModel> _categories = const [];
  List<ModifierModel> _modifiers = const [];
  List<ModifierSetModel> _modifierSets = const [];

  Map<int, ProductModel> _byId = const {};
  Map<int, ModifierModel> _modifiersById = const {};
  Map<int, List<ModifierSetModel>> _modifierSetsByProductId = const {};
  bool _hasModifierCatalogData = false;
  bool _anyServingSchedule = false;

  /// Lowercased search text per entry of [_products], in the same order.
  List<String> _haystacks = const [];

  ProductCatalogStatus _status = ProductCatalogStatus.idle;
  bool _isRefreshing = false;
  String? _lastError;
  DateTime? _lastSyncedAt;

  /// The in-flight first load, so two screens opening at once share one.
  Future<void>? _initialLoad;

  /// A stored catalogue being erased in the background. See [clear].
  Future<void>? _pendingWipe;

  // ── Reads ───────────────────────────────────────────────────

  List<ProductModel> get products => _products;

  List<CategoryModel> get categories => _categories;

  List<ModifierModel> get modifiers => _modifiers;

  List<ModifierSetModel> get modifierSets => _modifierSets;

  bool get hasModifierCatalogData => _hasModifierCatalogData;

  ProductCatalogStatus get status => _status;

  /// Whether there is nothing to draw yet.
  bool get isInitialLoading =>
      _status != ProductCatalogStatus.ready && _products.isEmpty;

  /// Whether a sync is running. Drives the Refresh button's disabled and
  /// spinning state.
  bool get isRefreshing => _isRefreshing;

  /// Why the last sync failed, if it did. Cleared by the next success.
  String? get lastError => _lastError;

  /// When the server was last read successfully — restored from the cache on a
  /// cold start. Null means never, on this device.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  ProductModel? productById(int id) => _byId[id];

  /// The business whose catalogue is loaded. Empty before the first load.
  String get businessId => _businessId;

  // ── Modifier Set Resolution ──────────────────────────────────

  /// Resolves active [ModifierSetModel]s and their active [ModifierModel]s
  /// linked to [product] from SQLite-backed catalog state (falling back to any
  /// inline modifier sets attached directly to [product]).
  List<ResolvedModifierSet> getModifierSetsForProduct(ProductModel product) {
    final setsById = <int, ModifierSetModel>{};

    for (final s
        in _modifierSetsByProductId[product.id] ?? const <ModifierSetModel>[]) {
      if (s.id > 0) setsById[s.id] = s;
    }

    for (final inlineSet in product.modifierSets) {
      if (inlineSet.id > 0) {
        setsById.putIfAbsent(inlineSet.id, () => inlineSet);
      }
    }

    if (setsById.isEmpty) return const [];

    final activeSets = setsById.values.where((s) => s.isActive).toList()
      ..sort((a, b) {
        final cmpOrder = a.displayOrder.compareTo(b.displayOrder);
        if (cmpOrder != 0) return cmpOrder;
        final cmpName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        if (cmpName != 0) return cmpName;
        return a.id.compareTo(b.id);
      });

    final resolved = <ResolvedModifierSet>[];
    for (final set in activeSets) {
      final resolvedMods = _resolveModifiersForSet(set);
      if (resolvedMods.isNotEmpty) {
        resolved.add(
          ResolvedModifierSet(modifierSet: set, modifiers: resolvedMods),
        );
      }
    }
    return List.unmodifiable(resolved);
  }

  List<ModifierModel> _resolveModifiersForSet(ModifierSetModel set) {
    final inlineById = <int, ModifierModel>{
      for (final m in set.inlineModifiers)
        if (m.id > 0) m.id: m,
    };

    final mods = <ModifierModel>[];
    final seen = <int>{};

    if (set.modifierIds.isNotEmpty) {
      for (final mid in set.modifierIds) {
        if (!seen.add(mid)) continue;
        final candidate = _modifiersById[mid] ?? inlineById[mid];
        if (candidate != null && candidate.isActive) {
          mods.add(candidate);
        }
      }
    } else {
      for (final inlineMod in set.inlineModifiers) {
        if (inlineMod.id <= 0 || !seen.add(inlineMod.id)) continue;
        final candidate = _modifiersById[inlineMod.id] ?? inlineMod;
        if (candidate.isActive) {
          mods.add(candidate);
        }
      }
    }

    return List.unmodifiable(mods);
  }

  /// Whether tapping [product] requires opening a combo or modifier popup.
  bool hasCustomizationsForProduct(ProductModel product) {
    if (product.isCombo) return true;
    if (getModifierSetsForProduct(product).isNotEmpty) return true;
    return product.isModifier && product.modifiers.isNotEmpty;
  }

  // ── Loading ─────────────────────────────────────────────────

  /// Ensures the catalogue is loaded from local SQLite cache first, only
  /// hitting the API on first run or after cache clear.
  Future<void> ensureLoaded() {
    if (_status == ProductCatalogStatus.ready) {
      final activeLoc = LocationService.instance.currentLocationId ??
          PosService.instance.terminal?.locationId;
      if (activeLoc == null || activeLoc <= 0 || activeLoc == _locationId) {
        return Future.value();
      }
      _status = ProductCatalogStatus.idle;
    }
    return _initialLoad ??= _load();
  }

  Future<void> _load() async {
    _status = ProductCatalogStatus.loading;
    notifyListeners();

    try {
      await _pendingWipe;

      _businessId = await resolveBusinessId();
      _locationId = await resolveLocationId();

      try {
        await ImageSyncService.instance.initialize();
      } catch (_) {
        // Non-fatal in headless test environments.
      }

      final cached = await repository.loadFromCache(
        _businessId,
        locationId: _locationId,
      );

      if (cached.isNotEmpty) {
        final reconciled = _reconcileDiskImagePaths(cached.products);
        _publish(
          products: reconciled,
          categories: cached.categories,
          modifiers: cached.modifiers,
          modifierSets: cached.modifierSets,
          syncedAt: cached.syncedAt,
        );
        _status = ProductCatalogStatus.ready;
        notifyListeners();
        return;
      }

      if (AppModeController.instance.isOfflineMode) {
        _publish(
          products: const <ProductModel>[],
          categories: const <CategoryModel>[],
          modifiers: const <ModifierModel>[],
          modifierSets: const <ModifierSetModel>[],
          syncedAt: null,
        );
        _status = ProductCatalogStatus.ready;
        notifyListeners();
        return;
      }

      // Empty local store — initial full synchronization.
      await _sync(forceFull: true);
    } finally {
      _initialLoad = null;
    }
  }

  List<ProductModel> _reconcileDiskImagePaths(List<ProductModel> products) {
    return products
        .map((p) {
          final existing = p.localImagePath?.trim();
          if (existing != null &&
              existing.isNotEmpty &&
              File(existing).existsSync()) {
            return p;
          }
          final onDisk = ImageSyncService.getCachedLocalPath(p.id, p.imageUrl);
          if (onDisk != null && onDisk.isNotEmpty) {
            return p.copyWith(localImagePath: onDisk);
          }
          return p;
        })
        .toList(growable: false);
  }

  /// Synchronizes the catalogue from the server.
  /// - When [forceFull] is `true` (e.g., manual Product Catalogue Refresh),
  ///   always executes a full sync (categories + all products + modifier bundle
  ///   + local images).
  /// - Otherwise uses incremental delta sync when a cached catalogue and active
  ///   terminal exist, falling back to full sync on first run.
  Future<bool> refresh({bool forceFull = false}) async {
    if (AppModeController.instance.isOfflineMode) {
      _lastError = 'Product synchronization is unavailable in Offline Mode.';
      notifyListeners();
      return false;
    }
    if (_isRefreshing) return false;
    return _sync(forceFull: forceFull);
  }

  /// Executes incremental delta synchronization (`/api/products/sync-delta`
  /// plus modifier/image deltas), or full sync if no local catalog exists yet.
  Future<bool> syncPendingUpdates() async {
    if (AppModeController.instance.isOfflineMode) {
      _lastError = 'Product synchronization is unavailable in Offline Mode.';
      notifyListeners();
      return false;
    }
    if (_isRefreshing) return false;

    _isRefreshing = true;
    _lastError = null;
    notifyListeners();

    try {
      _businessId = await resolveBusinessId();
      _locationId = await resolveLocationId();
      try {
        await ImageSyncService.instance.initialize();
      } catch (_) {}

      final result = _products.isNotEmpty
          ? await repository.syncDelta(
              businessId: _businessId,
              locationId: _locationId,
            )
          : await repository.sync(
              businessId: _businessId,
              locationId: _locationId,
            );

      if (!result.success) {
        _lastError = result.message ?? 'Unable to synchronize updated products.';
        _status = ProductCatalogStatus.ready;
        return false;
      }

      _publish(
        products: result.products,
        categories: result.categories,
        modifiers: result.modifiers,
        modifierSets: result.modifierSets,
        syncedAt: result.syncedAt,
      );
      _lastError = null;
      _status = ProductCatalogStatus.ready;
      return true;
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }

  /// Targeted incremental sync for specific pending product IDs returned by
  /// `GET /api/products/sync-status` when no modifier or deletion changes
  /// require a full delta bundle.
  ///
  /// Fetches only those changed product records (`GET /api/products/:id`),
  /// downloads/updates only changed product images, saves them into SQLite, and
  /// acknowledges those product IDs. If any ID was deleted/deactivated on the
  /// backend (404 / null / inactive) or `syncModifiersToo` is true, falls back
  /// seamlessly to incremental delta sync (`syncDelta`) without doing a full
  /// catalog reload.
  Future<bool> syncUpdatedProducts(
    List<int>? productIds, {
    bool syncModifiersToo = false,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      _lastError = 'Product synchronization is unavailable in Offline Mode.';
      notifyListeners();
      return false;
    }
    if (_isRefreshing) return false;

    final ids = (productIds ?? const <int>[])
        .where((id) => id > 0)
        .toSet()
        .toList();

    if (syncModifiersToo || ids.isEmpty || _products.isEmpty) {
      return syncPendingUpdates();
    }

    _isRefreshing = true;
    _lastError = null;
    notifyListeners();

    try {
      _businessId = await resolveBusinessId();
      _locationId = await resolveLocationId();
      try {
        await ImageSyncService.instance.initialize();
      } catch (_) {}

      final fetched = <ProductModel>[];
      var requiresDeltaFallback = false;

      for (final id in ids) {
        final product = await PosService.instance.getProduct(
          id,
          businessId: _businessId,
          locationId: _locationId > 0 ? _locationId : null,
        );
        if (product == null || !product.isActive) {
          requiresDeltaFallback = true;
          break;
        }
        fetched.add(product);
      }

      if (requiresDeltaFallback) {
        final deltaResult = await repository.syncDelta(
          businessId: _businessId,
          locationId: _locationId,
        );
        if (!deltaResult.success) {
          _lastError =
              deltaResult.message ?? 'Unable to synchronize updated products.';
          _status = ProductCatalogStatus.ready;
          return false;
        }
        _publish(
          products: deltaResult.products,
          categories: deltaResult.categories,
          modifiers: deltaResult.modifiers,
          modifierSets: deltaResult.modifierSets,
          syncedAt: deltaResult.syncedAt,
        );
        _lastError = null;
        _status = ProductCatalogStatus.ready;
        return true;
      }

      // Sync ONLY changed product images against the previous cached URLs.
      final imageSynced = await ImageSyncService.instance.syncDeltaImages(
        upsertedProducts: fetched,
        deletedProductIds: const [],
        existingById: _byId,
      );

      // Persist only those updated product rows into SQLite while preserving
      // existing categories, modifiers, and modifier sets.
      await repository.saveProducts(
        _businessId,
        imageSynced,
        locationId: _locationId,
      );

      // Update in-memory catalog in place (or append new active products).
      final updatedById = <int, ProductModel>{
        for (final p in imageSynced) p.id: p,
      };
      final nextProducts = <ProductModel>[];
      final seenIds = <int>{};
      for (final existing in _products) {
        final replacement = updatedById[existing.id];
        if (replacement != null) {
          nextProducts.add(replacement);
        } else {
          nextProducts.add(existing);
        }
        seenIds.add(existing.id);
      }
      for (final added in imageSynced) {
        if (!seenIds.contains(added.id)) {
          nextProducts.add(added);
        }
      }

      await PosService.instance.acknowledgeProductSync(
        productIds: ids,
        businessId: _businessId,
        locationId: _locationId > 0 ? _locationId : null,
      );

      _publish(
        products: nextProducts,
        categories: _categories,
        modifiers: _modifiers,
        modifierSets: _modifierSets,
        syncedAt: DateTime.now(),
      );
      _lastError = null;
      _status = ProductCatalogStatus.ready;
      return true;
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      _lastError = err['message']?.toString() ??
          ApiErrorHelper.somethingWentWrongMessage;
      _status = ProductCatalogStatus.ready;
      return false;
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }

  /// Attaches a newly cached [localPath] in memory without hitting network APIs.
  void attachLocalImagePath(int productId, String localPath) {
    final existing = _byId[productId];
    if (existing == null || existing.localImagePath == localPath) return;

    final updated = existing.copyWith(localImagePath: localPath);
    final nextProducts = _products
        .map((p) => p.id == productId ? updated : p)
        .toList(growable: false);

    _publish(
      products: nextProducts,
      categories: _categories,
      modifiers: _modifiers,
      modifierSets: _modifierSets,
      syncedAt: _lastSyncedAt,
    );
    notifyListeners();
  }

  Future<bool> _sync({bool forceFull = false}) async {
    if (AppModeController.instance.isOfflineMode) {
      _lastError = 'Product synchronization is unavailable in Offline Mode.';
      _status = ProductCatalogStatus.ready;
      notifyListeners();
      return false;
    }
    _isRefreshing = true;
    _lastError = null;
    notifyListeners();

    try {
      _businessId = await resolveBusinessId();
      _locationId = await resolveLocationId();
      try {
        await ImageSyncService.instance.initialize();
      } catch (_) {}

      final hasTerminal = (PosService.instance.terminal?.id ?? 0) > 0;
      final useIncremental = !forceFull && hasTerminal && _products.isNotEmpty;

      final result = useIncremental
          ? await repository.syncDelta(
              businessId: _businessId,
              locationId: _locationId,
            )
          : await repository.sync(
              businessId: _businessId,
              locationId: _locationId,
              since: _lastSyncedAt,
            );

      if (!result.success) {
        _lastError = result.message ?? 'Unable to refresh products.';
        _status = ProductCatalogStatus.ready;
        return false;
      }

      _publish(
        products: result.products,
        categories: result.categories,
        modifiers: result.modifiers,
        modifierSets: result.modifierSets,
        syncedAt: result.syncedAt,
      );
      _lastError = null;
      _status = ProductCatalogStatus.ready;
      return true;
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }

  /// Forgets the loaded catalogue, leaving the stored SQLite rows and images
  /// on disk for fast launch when the same business signs back in.
  void endSession() {
    _resetMemory();
    notifyListeners();
  }

  /// Drops everything, in memory and on disk, for every business.
  Future<void> clear() async {
    _pendingWipe = Future.wait([
      repository.clearCache(),
      ImageSyncService.instance.clearAllImages(),
    ]);
    _resetMemory();
    notifyListeners();
  }

  void _resetMemory() {
    _products = const [];
    _categories = const [];
    _modifiers = const [];
    _modifierSets = const [];
    _byId = const {};
    _modifiersById = const {};
    _modifierSetsByProductId = const {};
    _hasModifierCatalogData = false;
    _anyServingSchedule = false;
    _haystacks = const [];
    _businessId = '';
    _locationId = 0;
    _status = ProductCatalogStatus.idle;
    _isRefreshing = false;
    _lastError = null;
    _lastSyncedAt = null;
    _initialLoad = null;
    _filterKey = null;
    _filterResult = const [];
  }

  void _publish({
    required List<ProductModel> products,
    required List<CategoryModel> categories,
    List<ModifierModel> modifiers = const [],
    List<ModifierSetModel> modifierSets = const [],
    DateTime? syncedAt,
  }) {
    _products = List.unmodifiable(products);
    _categories = List.unmodifiable(categories);
    _modifiers = List.unmodifiable(modifiers);
    _modifierSets = List.unmodifiable(modifierSets);
    _lastSyncedAt = syncedAt ?? _lastSyncedAt;
    _haystacks = List.unmodifiable(products.map(productSearchText));
    _byId = Map.unmodifiable({for (final p in products) p.id: p});
    _modifiersById = Map.unmodifiable({
      for (final m in modifiers)
        if (m.id > 0) m.id: m,
    });

    final byProduct = <int, List<ModifierSetModel>>{};
    for (final s in modifierSets) {
      for (final pid in s.productIds) {
        if (pid <= 0) continue;
        byProduct.putIfAbsent(pid, () => <ModifierSetModel>[]).add(s);
      }
    }
    _modifierSetsByProductId = Map.unmodifiable({
      for (final entry in byProduct.entries)
        entry.key: List<ModifierSetModel>.unmodifiable(entry.value),
    });
    _hasModifierCatalogData = modifiers.isNotEmpty || modifierSets.isNotEmpty;
    _anyServingSchedule = products.any((p) => p.hasServingSchedule);

    // Anything memoised was computed against the catalogue this just replaced.
    _filterKey = null;
    _filterResult = const [];
  }

  // ── Search and filtering ────────────────────────────────────

  String? _filterKey;
  List<ProductModel> _filterResult = const [];

  /// Returns active/available products matching [categoryId] and [query],
  /// sorted deterministically by optional serving sequence.
  List<ProductModel> filter({
    int? categoryId,
    String query = '',
    DateTime? now,
  }) {
    final trimmed = query.trim().toLowerCase();
    final checkTime = _anyServingSchedule ? (now ?? DateTime.now()) : null;
    final timeBucket = checkTime == null
        ? ''
        : '${checkTime.year}-${checkTime.month}-${checkTime.day}T${checkTime.hour}:${checkTime.minute}';
    final key = '${categoryId ?? ''} $trimmed $timeBucket';
    if (_filterKey == key) return _filterResult;

    final result = <ProductModel>[];

    for (var i = 0; i < _products.length; i++) {
      final product = _products[i];
      if (!product.isActive) continue;
      if (categoryId != null && product.categoryId != categoryId) continue;
      if (trimmed.isNotEmpty && !_haystacks[i].contains(trimmed)) continue;
      if (checkTime != null &&
          product.hasServingSchedule &&
          !ServingScheduleHelper.isProductAvailableAt(product, checkTime)) {
        continue;
      }
      result.add(product);
    }

    final sorted = result.any((p) => p.servingSequence != null)
        ? ServingScheduleHelper.sortByServingSequence(result)
        : result;

    _filterKey = key;
    _filterResult = List.unmodifiable(sorted);
    return _filterResult;
  }

  /// Resolves an exact SKU or barcode scan in memory (variations first, then
  /// parent product) so handheld keyboard scanners work without network latency.
  ProductScanMatch? findScanMatchByCode(String code) {
    final wanted = code.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    for (final p in _products) {
      if (!p.isActive) continue;
      for (final v in p.variations) {
        if (v.sku.trim().toLowerCase() == wanted) {
          return ProductScanMatch(product: p, matchedVariation: v);
        }
      }
    }
    for (final p in _products) {
      if (!p.isActive) continue;
      for (final v in p.variations) {
        if ((v.barcode ?? '').trim().toLowerCase() == wanted) {
          return ProductScanMatch(product: p, matchedVariation: v);
        }
      }
    }
    for (final p in _products) {
      if (!p.isActive) continue;
      if ((p.sku ?? '').trim().toLowerCase() == wanted ||
          (p.barcode ?? '').trim().toLowerCase() == wanted) {
        return ProductScanMatch(product: p);
      }
    }
    return null;
  }

  /// Puts the catalogue back to a just-started state (for tests).
  @visibleForTesting
  Future<void> resetForTests() async {
    await clear();
    await _pendingWipe;
    _pendingWipe = null;
  }
}
