@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'package:pos_subterminal_app/data/product_cache_sqlite.dart';
import 'package:pos_subterminal_app/models/models.dart';

// ══════════════════════════════════════════════════════
//  The catalogue on disk: that it survives a restart, that a product comes
//  back exactly as it went in — modifiers included, because those decide
//  whether a restored line is the same dish to the kitchen — and that a
//  shop-sized catalogue is workable rather than a stall at the start of a
//  waiter's shift.
// ══════════════════════════════════════════════════════

ProductModel _product(int id, String name, {int categoryId = 1}) {
  return ProductModel(
    id: id,
    name: name,
    sku: 'SKU-$id',
    price: 12.5 + id,
    categoryId: categoryId,
    categoryName: 'Category $categoryId',
  );
}

/// The signed-in business every row in these tests belongs to.
const _shop = '100';

/// A different restaurant sharing the same device.
const _otherShop = '277';

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('subterminal_catalog_test');
    SqliteProductCache.directoryOverride = directory.path;
  });

  tearDown(() {
    SqliteProductCache.directoryOverride = null;
    try {
      directory.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the file open a moment longer than the test lives.
    }
  });

  test('an unwritten cache reads back empty', () async {
    final cache = SqliteProductCache();
    await cache.open();

    expect(cache.isPersistent, isTrue);
    final read = await cache.read(_shop);
    expect(read.isEmpty, isTrue);
    expect(read.syncedAt, isNull);
  });

  test('a catalogue written by one run is read by the next', () async {
    final syncedAt = DateTime.utc(2026, 8, 1, 9, 30);

    final first = SqliteProductCache();
    await first.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'Paneer Tikka'), _product(2, 'Butter Chicken')],
      categories: const [
        CategoryModel(id: 1, name: 'Starters'),
        CategoryModel(id: 2, name: 'Mains'),
      ],
      syncedAt: syncedAt,
    );

    // A separate instance against the same file — the restart case.
    final second = SqliteProductCache();
    final read = await second.read(_shop);

    expect(read.products.map((p) => p.name), ['Paneer Tikka', 'Butter Chicken']);
    expect(read.categories.map((c) => c.name), ['Starters', 'Mains']);
    expect(read.syncedAt, syncedAt);
  });

  test('a product survives the round trip whole, modifiers and all', () async {
    const original = ProductModel(
      id: 7,
      name: 'Build-Your-Own Pizza',
      subtitle: 'Twelve inch',
      categoryId: 3,
      categoryName: 'Pizza',
      sku: 'PZ-7',
      price: 18.0,
      stockStatus: 'OutOfStock',
      imageUrl: '/uploads/pizza.png',
      productType: 'modifier',
      modifiers: [
        ProductModifierModel(id: 1, productId: 7, name: 'Extra cheese', price: 2.5),
        ProductModifierModel(id: 2, productId: 7, name: 'Olives', price: 1.0),
      ],
    );

    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: const [original],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 2),
    );

    final restored = (await cache.read(_shop)).products.single;

    expect(restored.id, original.id);
    expect(restored.name, original.name);
    expect(restored.subtitle, original.subtitle);
    expect(restored.sku, original.sku);
    expect(restored.price, original.price);
    expect(restored.imageUrl, original.imageUrl);
    expect(restored.productType, 'modifier');
    // Availability has to come back, or a dish that sold out mid-service would
    // be orderable again after the app restarts.
    expect(restored.isOutOfStock, isTrue);
    // The extras are part of the line's kitchen identity — losing them would
    // make a restored dish look like a different one and get it cooked twice.
    expect(restored.modifiers.map((m) => m.name), ['Extra cheese', 'Olives']);
    expect(restored.modifiers.map((m) => m.price), [2.5, 1.0]);
  });

  test('a combo keeps its contents through the round trip', () async {
    const combo = ProductModel(
      id: 20,
      name: 'Lunch Combo',
      price: 25,
      productType: 'combo',
      comboItems: [
        ProductModel(id: 1, name: 'Soup', price: 6),
        ProductModel(id: 2, name: 'Sandwich', price: 12),
      ],
    );

    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: const [combo],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 2),
    );

    final restored = (await cache.read(_shop)).products.single;
    expect(restored.isCombo, isTrue);
    expect(restored.comboItems.map((c) => c.name), ['Soup', 'Sandwich']);
  });

  test('a replace really replaces — deleted products do not linger', () async {
    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'Kept'), _product(2, 'Deleted')],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 1),
    );

    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'Kept')],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 2),
    );

    expect((await cache.read(_shop)).products.map((p) => p.name), ['Kept']);
  });

  test('an upsert changes only the products it names', () async {
    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'Paneer Tikka'), _product(2, 'Butter Chicken')],
      categories: const [CategoryModel(id: 1, name: 'Starters')],
      syncedAt: DateTime.utc(2026, 8, 1),
    );

    await cache.upsertProducts(_shop, 
      [_product(2, 'Butter Chicken (new recipe)'), _product(3, 'Naan')],
      syncedAt: DateTime.utc(2026, 8, 3),
    );

    final read = await cache.read(_shop);
    expect(read.products.map((p) => p.name), [
      'Paneer Tikka',
      'Butter Chicken (new recipe)',
      'Naan',
    ]);
    expect(read.categories, hasLength(1));
    expect(read.syncedAt, DateTime.utc(2026, 8, 3));
  });

  test('removing products drops exactly those rows', () async {
    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'A'), _product(2, 'B'), _product(3, 'C')],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 1),
    );

    await cache.removeProducts(_shop, [1, 3]);

    expect((await cache.read(_shop)).products.map((p) => p.name), ['B']);
  });

  test('clear empties everything, including when it was last synced', () async {
    final cache = SqliteProductCache();
    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'A')],
      categories: const [CategoryModel(id: 1, name: 'Starters')],
      syncedAt: DateTime.utc(2026, 8, 1),
    );

    await cache.clear();

    final read = await cache.read(_shop);
    expect(read.products, isEmpty);
    expect(read.categories, isEmpty);
    expect(read.syncedAt, isNull);
  });

  test('a 5,000 product catalogue writes and reads back in full', () async {
    final products = [
      for (var i = 1; i <= 5000; i++)
        _product(i, 'Product $i', categoryId: (i % 20) + 1),
    ];

    final cache = SqliteProductCache();
    final started = DateTime.now();
    await cache.replaceCatalog(
      businessId: _shop,
      products: products,
      categories: [
        for (var i = 1; i <= 20; i++) CategoryModel(id: i, name: 'Category $i'),
      ],
      syncedAt: DateTime.utc(2026, 8, 1),
    );
    final read = await cache.read(_shop);
    final elapsed = DateTime.now().difference(started);

    expect(read.products, hasLength(5000));
    expect(read.products.last.name, 'Product 5000');
    // Not a benchmark, a ceiling: this is the work between launching the app
    // and having a menu, and it has to be over before a waiter notices.
    expect(elapsed.inSeconds, lessThan(10));
  });

  test('a cache that cannot be opened degrades instead of throwing', () async {
    // A path no database can be created at: a *file* standing where the
    // directory should be. (A merely missing directory is not enough — the
    // backend creates those.)
    final blocker = File('${directory.path}/blocked')..writeAsStringSync('x');
    SqliteProductCache.directoryOverride = blocker.path;

    final cache = SqliteProductCache();
    await cache.open();

    expect(cache.isPersistent, isFalse);

    // And it still behaves like a cache for this session, so the handset keeps
    // its shared catalogue and only loses persistence.
    await cache.replaceCatalog(
      businessId: _shop,
      products: [_product(1, 'A')],
      categories: const [],
      syncedAt: DateTime.utc(2026, 8, 1),
    );
    expect((await cache.read(_shop)).products, hasLength(1));
  });

  // ── Business scoping ──────────────────────────────────────
  //
  // One handset, two restaurants. A menu is the last thing that may cross
  // between them, and the same restaurant coming back must not pay for a
  // re-download over the floor's wifi.

  group('business scoping', () {
    Future<void> seed(SqliteProductCache cache, String business, String dish) {
      return cache.replaceCatalog(
        businessId: business,
        products: [_product(1, dish)],
        categories: [CategoryModel(id: 1, name: '$dish category')],
        syncedAt: DateTime.utc(2026, 8, 1),
      );
    }

    test('a read only ever sees its own business', () async {
      final cache = SqliteProductCache();
      await seed(cache, _shop, 'Ours');
      await seed(cache, _otherShop, 'Theirs');

      expect((await cache.read(_shop)).products.single.name, 'Ours');
      expect((await cache.read(_otherShop)).products.single.name, 'Theirs');
    });

    test('retainOnly drops every other business', () async {
      final cache = SqliteProductCache();
      await seed(cache, _shop, 'Ours');
      await seed(cache, _otherShop, 'Theirs');

      await cache.retainOnly(_otherShop);

      // Signing in as the second restaurant does not merely hide the first
      // one's menu — the handset no longer holds it.
      expect((await cache.read(_shop)).isEmpty, isTrue);
      expect((await cache.read(_otherShop)).products.single.name, 'Theirs');
    });

    test('retaining the business already stored keeps its catalogue', () async {
      final cache = SqliteProductCache();
      await seed(cache, _shop, 'Ours');

      // The same restaurant signing back in: the point of the whole scheme is
      // that this costs nothing and the menu is simply still here.
      await cache.retainOnly(_shop);

      final read = await cache.read(_shop);
      expect(read.products.single.name, 'Ours');
      expect(read.categories, hasLength(1));
      expect(read.syncedAt, DateTime.utc(2026, 8, 1));
    });

    test('sync times are kept per business', () async {
      final cache = SqliteProductCache();
      await cache.replaceCatalog(
        businessId: _shop,
        products: [_product(1, 'Ours')],
        categories: const [],
        syncedAt: DateTime.utc(2026, 8, 1),
      );
      await cache.replaceCatalog(
        businessId: _otherShop,
        products: [_product(1, 'Theirs')],
        categories: const [],
        syncedAt: DateTime.utc(2026, 8, 9),
      );

      expect((await cache.read(_shop)).syncedAt, DateTime.utc(2026, 8, 1));
      expect((await cache.read(_otherShop)).syncedAt, DateTime.utc(2026, 8, 9));
    });

    test('the same product id in two businesses is two rows', () async {
      final cache = SqliteProductCache();
      await seed(cache, _shop, 'Ours');
      await seed(cache, _otherShop, 'Theirs');

      // Both seeded product id 1. Ids are only unique within a business, so the
      // primary key has to be the pair — one row overwriting the other would be
      // one restaurant's menu quietly replacing the other's.
      await cache.removeProducts(_shop, [1]);

      expect((await cache.read(_shop)).products, isEmpty);
      expect((await cache.read(_otherShop)).products.single.name, 'Theirs');
    });
  });

  group('label_printer_enabled v8 schema', () {
    test('stores 1/0 in SQLite products.label_printer_enabled with default 0', () async {
      final cache = SqliteProductCache();
      await cache.replaceCatalog(
        businessId: _shop,
        products: [
          ProductModel(id: 1, name: 'Plain Item', price: 25),
          ProductModel(id: 2, name: 'Sticker Item', price: 60, labelPrinterEnabled: true),
        ],
        categories: const [],
        syncedAt: DateTime.utc(2026, 12, 5),
      );

      final rawPath = p.join(directory.path, 'pos_product_catalog.db');
      ffi.sqfliteFfiInit();
      final rawDb = await ffi.databaseFactoryFfi.openDatabase(rawPath);
      final rows = await rawDb.rawQuery(
        'SELECT id, label_printer_enabled FROM products WHERE business_id = ? ORDER BY id ASC',
        [_shop],
      );
      expect(rows.map((r) => (r['id'], r['label_printer_enabled'])).toList(), [
        (1, 0),
        (2, 1),
      ]);
      await rawDb.close();

      final restored = await SqliteProductCache().read(_shop);
      expect(restored.products.firstWhere((p) => p.id == 1).labelPrinterEnabled, isFalse);
      expect(restored.products.firstWhere((p) => p.id == 2).labelPrinterEnabled, isTrue);
    });
  });
}
