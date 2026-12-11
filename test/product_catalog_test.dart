import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';

// ══════════════════════════════════════════════════════
//  The behaviour the local-first catalogue exists for on the handset:
//
//    • a first load with an empty cache downloads, and stores what it got
//    • opening a second table makes no request at all
//    • a restart reads the stored catalogue instead of downloading again
//    • Refresh forces a download even though the cache is full
//    • a failed Refresh leaves the previous catalogue on the handset
//    • two Refreshes at once are one download
//    • search and category filtering never reach the network
// ══════════════════════════════════════════════════════

late List<Map<String, dynamic>> _serverProducts;
late List<Uri> _productRequests;
late bool _productsFail;

/// Whichever business is "signed in". Changed mid-test to stand for the
/// handset being handed to a different restaurant.
late String _businessId;

/// The two businesses these tests move between.
const _shop = '100';
const _otherShop = '277';

Map<String, dynamic> _product(
  int id,
  String name, {
  int categoryId = 1,
  String category = 'Starters',
  double price = 10,
  String? sku,
}) {
  return {
    'id': id,
    'name': name,
    'sku': sku,
    'price': price,
    'status': 'Active',
    'stock_status': 'InStock',
    'category_id': categoryId,
    'category_name': category,
    'product_type': 'normal',
  };
}

http.Client _client() {
  return MockClient((request) async {
    final path = request.url.path;

    if (path.startsWith('/api/categories')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'categories': [
            {'id': 1, 'name': 'Starters', 'status': 'Active'},
            {'id': 2, 'name': 'Mains', 'status': 'Active'},
          ],
        }),
        200,
      );
    }

    if (path.startsWith('/api/products')) {
      _productRequests.add(request.url);
      if (_productsFail) {
        return http.Response(
          jsonEncode({'success': false, 'message': 'Server unavailable.'}),
          500,
        );
      }
      return http.Response(
        jsonEncode({
          'success': true,
          'products': _serverProducts,
          'pagination': {
            'total': _serverProducts.length,
            'page': 1,
            'limit': 500,
            'totalPages': 1,
          },
        }),
        200,
      );
    }

    return http.Response('{"success":false}', 404);
  });
}

void main() {
  late InMemoryProductCache cache;

  setUp(() async {
    _serverProducts = [
      _product(1, 'Paneer Tikka', sku: 'PT-1'),
      _product(2, 'Butter Chicken', categoryId: 2, category: 'Mains', sku: 'BC-2'),
    ];
    _productRequests = [];
    _productsFail = false;
    _businessId = _shop;

    cache = InMemoryProductCache();
    ProductRepository.instance.cache = cache;
    PosService.instance.client = _client();
    // Named directly rather than through a signed-in session: these tests are
    // about what the catalogue does with a business id, not how it finds one.
    ProductCatalog.instance.resolveBusinessId = () async => _businessId;

    await ProductCatalog.instance.resetForTests();
  });

  group('first load', () {
    test('an empty cache downloads once and stores what it got', () async {
      await ProductCatalog.instance.ensureLoaded();

      expect(_productRequests, hasLength(1));
      expect(ProductCatalog.instance.products, hasLength(2));

      final stored = await cache.read(_shop);
      expect(stored.products, hasLength(2));
      expect(stored.categories, hasLength(2));
      expect(stored.syncedAt, isNotNull);
    });

    test('the whole catalogue is paged down, not just the first 200', () async {
      // The handset used to ask for `limit=200` once and take what came back,
      // which left every product past the two-hundredth simply unorderable.
      await ProductCatalog.instance.ensureLoaded();

      expect(_productRequests.single.queryParameters['limit'], '500');
      expect(_productRequests.single.queryParameters['page'], '1');
    });
  });

  group('opening tables', () {
    test('a second composer makes no request at all', () async {
      await ProductCatalog.instance.ensureLoaded();
      expect(_productRequests, hasLength(1));

      // Table 4 → table 7 → a quick sale → table 2.
      await ProductCatalog.instance.ensureLoaded();
      await ProductCatalog.instance.ensureLoaded();
      await ProductCatalog.instance.ensureLoaded();

      expect(_productRequests, hasLength(1));
    });

    test('two screens opening at once share one download', () async {
      await Future.wait([
        ProductCatalog.instance.ensureLoaded(),
        ProductCatalog.instance.ensureLoaded(),
      ]);

      expect(_productRequests, hasLength(1));
    });
  });

  group('restart', () {
    test('a stored catalogue is read back without a request', () async {
      await cache.replaceCatalog(
        businessId: _shop,
        products: [ProductModel.fromJson(_product(9, 'Stored Dish'))],
        categories: const [CategoryModel(id: 1, name: 'Starters')],
        syncedAt: DateTime(2026, 8, 1),
      );

      await ProductCatalog.instance.ensureLoaded();

      expect(_productRequests, isEmpty);
      expect(ProductCatalog.instance.products.single.name, 'Stored Dish');
      expect(ProductCatalog.instance.lastSyncedAt, DateTime(2026, 8, 1));
    });
  });

  group('refresh', () {
    test('forces a request even though the cache is full', () async {
      await ProductCatalog.instance.ensureLoaded();
      expect(_productRequests, hasLength(1));

      _serverProducts = [
        ..._serverProducts,
        _product(3, 'Chef Special', categoryId: 2, category: 'Mains'),
      ];

      final ok = await ProductCatalog.instance.refresh();

      expect(ok, isTrue);
      expect(_productRequests, hasLength(2));
      expect(ProductCatalog.instance.products, hasLength(3));
      expect((await cache.read(_shop)).products, hasLength(3));
    });

    test('a failure keeps the existing products and reports why', () async {
      await ProductCatalog.instance.ensureLoaded();
      final before = ProductCatalog.instance.products;

      _productsFail = true;
      final ok = await ProductCatalog.instance.refresh();

      expect(ok, isFalse);
      expect(ProductCatalog.instance.products, same(before));
      expect(ProductCatalog.instance.lastError, isNotNull);
      // And the handset is still usable, not stuck on a spinner.
      expect(ProductCatalog.instance.isInitialLoading, isFalse);
      expect(ProductCatalog.instance.isRefreshing, isFalse);
      // The stored copy is untouched too — a failed sync must not empty it.
      expect((await cache.read(_shop)).products, hasLength(2));
    });

    test('two taps at once are one download', () async {
      await ProductCatalog.instance.ensureLoaded();
      expect(_productRequests, hasLength(1));

      final results = await Future.wait([
        ProductCatalog.instance.refresh(),
        ProductCatalog.instance.refresh(),
      ]);

      // One did the work; the other was refused rather than queued.
      expect(results, containsAll([true, false]));
      expect(_productRequests, hasLength(2));
    });
  });

  group('search and filtering', () {
    setUp(() async {
      await ProductCatalog.instance.ensureLoaded();
    });

    test('a category chip filters without a request', () {
      final mains = ProductCatalog.instance.filter(categoryId: 2);

      expect(mains.map((p) => p.name), ['Butter Chicken']);
      expect(_productRequests, hasLength(1));
    });

    test('searching is local and covers name and SKU', () {
      expect(
        ProductCatalog.instance.filter(query: 'paneer').map((p) => p.name),
        ['Paneer Tikka'],
      );
      expect(
        ProductCatalog.instance.filter(query: 'BC-2').map((p) => p.name),
        ['Butter Chicken'],
      );
      expect(ProductCatalog.instance.filter(query: 'nothing'), isEmpty);
      // Still one request: the first load's. Typing cost nothing.
      expect(_productRequests, hasLength(1));
    });

    test('category and search combine', () {
      expect(
        ProductCatalog.instance.filter(categoryId: 1, query: 'butter'),
        isEmpty,
      );
      expect(
        ProductCatalog.instance
            .filter(categoryId: 2, query: 'butter')
            .map((p) => p.name),
        ['Butter Chicken'],
      );
    });

    test('repeating a filter returns the same list rather than rebuilding it',
        () {
      final first = ProductCatalog.instance.filter(query: 'a');
      final second = ProductCatalog.instance.filter(query: 'a');

      expect(second, same(first));
    });
  });

  group('sign-out', () {
    test('drops the loaded catalogue but keeps the stored one', () async {
      await ProductCatalog.instance.ensureLoaded();
      expect((await cache.read(_shop)).products, isNotEmpty);

      ProductCatalog.instance.endSession();

      expect(ProductCatalog.instance.products, isEmpty);
      expect(ProductCatalog.instance.status, ProductCatalogStatus.idle);
      // Still on the handset: whether it may be used is decided at the next
      // load, by who signs in — not by wiping it on the way out.
      expect((await cache.read(_shop)).products, isNotEmpty);
    });

    test('the same business signing back in reads the cache, not the API',
        () async {
      await ProductCatalog.instance.ensureLoaded();
      expect(_productRequests, hasLength(1));

      ProductCatalog.instance.endSession();
      await ProductCatalog.instance.ensureLoaded();

      // The whole point of keeping the cache: tomorrow's shift gets a menu
      // instantly instead of a download over the restaurant's wifi.
      expect(_productRequests, hasLength(1));
      expect(ProductCatalog.instance.products, hasLength(2));
    });

    test('a different business gets its own menu, and the old one is gone',
        () async {
      await ProductCatalog.instance.ensureLoaded();
      expect(ProductCatalog.instance.businessId, _shop);

      ProductCatalog.instance.endSession();

      // The handset is handed to a second restaurant.
      _businessId = _otherShop;
      _serverProducts = [_product(9, 'Their Special')];

      await ProductCatalog.instance.ensureLoaded();

      expect(ProductCatalog.instance.businessId, _otherShop);
      expect(
        ProductCatalog.instance.products.map((p) => p.name),
        ['Their Special'],
      );
      expect(_productRequests, hasLength(2));

      // And the first restaurant's menu is off the handset entirely, not
      // merely filtered out of the queries.
      expect((await cache.read(_shop)).products, isEmpty);
      expect((await cache.read(_otherShop)).products, hasLength(1));
    });

    test('clear() wipes every business, for when that is what is wanted',
        () async {
      await ProductCatalog.instance.ensureLoaded();

      await ProductCatalog.instance.clear();

      expect(ProductCatalog.instance.products, isEmpty);
      expect((await cache.read(_shop)).products, isEmpty);
    });
  });
}
