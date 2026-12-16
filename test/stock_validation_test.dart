@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_cache_sqlite.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/services/stock_service.dart';

const _waiterUserJson = {
  'id': 7,
  'business_id': '100',
  'location_id': 2,
  'username': 'waiter1',
  'email': 'waiter@test.com',
  'role': 'Waiter',
  'status': 'Active',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Waiter SQLite v12 stocks table migration & isolation', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('waiter_stocks_test');
      SqliteProductCache.directoryOverride = tempDir.path;
    });

    tearDown(() {
      SqliteProductCache.directoryOverride = null;
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('upgrades v11 SQLite to v12 stocks table without mutating product tables on delta updates', () async {
      ffi.sqfliteFfiInit();
      final dbPath = p.join(tempDir.path, 'pos_product_catalog.db');
      final legacyDb = await ffi.databaseFactoryFfi.openDatabase(
        dbPath,
        options: ffi.OpenDatabaseOptions(
          version: 11,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE products (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                location_id INTEGER NOT NULL DEFAULT 0,
                name TEXT NOT NULL,
                subtitle TEXT,
                category_id INTEGER,
                category_name TEXT,
                sku TEXT,
                barcode TEXT,
                brand TEXT,
                price REAL NOT NULL DEFAULT 0,
                stock INTEGER,
                track_stock INTEGER NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'Active',
                stock_status TEXT NOT NULL DEFAULT 'InStock',
                image_url TEXT,
                local_image_path TEXT,
                product_type TEXT NOT NULL DEFAULT 'normal',
                updated_at TEXT,
                serving_start_date TEXT,
                serving_end_date TEXT,
                serving_start_time TEXT,
                serving_end_time TEXT,
                serving_days TEXT,
                serving_sequence INTEGER,
                product_tax_enabled INTEGER NOT NULL DEFAULT 0,
                product_tax_type TEXT,
                product_tax_ids TEXT,
                product_tax_group_id INTEGER,
                has_variations INTEGER NOT NULL DEFAULT 0,
                search_text TEXT NOT NULL DEFAULT '',
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, location_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE product_variations (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                location_id INTEGER NOT NULL DEFAULT 0,
                product_id INTEGER NOT NULL,
                variation_key TEXT NOT NULL,
                combination_label TEXT NOT NULL DEFAULT '',
                sku TEXT NOT NULL DEFAULT '',
                barcode TEXT,
                price REAL NOT NULL DEFAULT 0,
                stock INTEGER,
                track_stock INTEGER NOT NULL DEFAULT 0,
                stock_status TEXT NOT NULL DEFAULT 'InStock',
                status TEXT NOT NULL DEFAULT 'Active',
                is_default INTEGER NOT NULL DEFAULT 0,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, location_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE categories (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                location_id INTEGER NOT NULL DEFAULT 0,
                name TEXT NOT NULL,
                description TEXT,
                status TEXT NOT NULL DEFAULT 'Active',
                position INTEGER NOT NULL DEFAULT 0,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, location_id, id)
              )
            ''');
            await db.execute('CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT)');
            await db.execute('CREATE TABLE modifiers (id INTEGER NOT NULL, business_id TEXT NOT NULL, location_id INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL, price REAL NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT \'Active\', updated_at TEXT, payload TEXT NOT NULL, PRIMARY KEY (business_id, location_id, id))');
            await db.execute('CREATE TABLE modifier_sets (id INTEGER NOT NULL, business_id TEXT NOT NULL, location_id INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL, min_selection INTEGER NOT NULL DEFAULT 0, max_selection INTEGER NOT NULL DEFAULT 1, status TEXT NOT NULL DEFAULT \'Active\', updated_at TEXT, payload TEXT NOT NULL, PRIMARY KEY (business_id, location_id, id))');
            await db.execute('CREATE TABLE modifier_set_products (business_id TEXT NOT NULL, location_id INTEGER NOT NULL DEFAULT 0, modifier_set_id INTEGER NOT NULL, product_id INTEGER NOT NULL, display_order INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (business_id, location_id, modifier_set_id, product_id))');
            await db.execute('CREATE TABLE modifier_set_modifiers (business_id TEXT NOT NULL, location_id INTEGER NOT NULL DEFAULT 0, modifier_set_id INTEGER NOT NULL, modifier_id INTEGER NOT NULL, display_order INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (business_id, location_id, modifier_set_id, modifier_id))');

            await db.insert('products', {
              'id': 11,
              'business_id': '100',
              'location_id': 2,
              'name': 'Tracked Ramen',
              'price': 250.0,
              'stock': 12,
              'track_stock': 1,
              'payload': '{"id":11,"name":"Tracked Ramen","price":250,"stock":12,"track_stock":1}',
            });
            await db.insert('product_variations', {
              'id': 1101,
              'business_id': '100',
              'location_id': 2,
              'product_id': 11,
              'variation_key': 'spice:hot',
              'combination_label': 'Hot',
              'sku': 'RAM-HOT',
              'price': 260.0,
              'stock': 5,
              'track_stock': 1,
              'payload': '{"id":1101,"product_id":11,"variation_key":"spice:hot","combination_label":"Hot","sku":"RAM-HOT","price":260,"stock":5,"track_stock":1}',
            });
          },
        ),
      );
      await legacyDb.close();

      final cache = SqliteProductCache();
      await cache.open();

      final seeded = await cache.readStocks('100', locationId: 2);
      expect(seeded['11:0'], equals(12));
      expect(seeded['11:1101'], equals(5));

      await cache.adjustStocksDeltaOnly(
        businessId: '100',
        locationId: 2,
        deltaByScopeKey: {'11:0': 4, '11:1101': 2},
      );

      final updated = await cache.readStocks('100', locationId: 2);
      expect(updated['11:0'], equals(8));
      expect(updated['11:1101'], equals(3));

      // Products and variations tables remain completely unmutated
      final rawDb = await ffi.databaseFactoryFfi.openDatabase(dbPath);
      final verRow = await rawDb.rawQuery('PRAGMA user_version');
      expect(verRow.first.values.first, equals(12));
      final pRow = (await rawDb.rawQuery(
        'SELECT stock FROM products WHERE id = 11',
      ))
          .first;
      expect(pRow['stock'], equals(12));
      final vRow = (await rawDb.rawQuery(
        'SELECT stock FROM product_variations WHERE id = 1101',
      ))
          .first;
      expect(vRow['stock'], equals(5));
      await rawDb.close();
    });
  });

  group('Waiter StockService & StockStore validation behavior', () {
    late ProductCache originalCache;

    setUp(() {
      SharedPreferences.setMockInitialValues({
        AppConstants.prefToken: 'waiter-token',
        AppConstants.prefLocationId: 2,
        AppConstants.prefUser: jsonEncode(_waiterUserJson),
      });
      originalCache = ProductRepository.instance.cache;
      ProductRepository.instance.cache = InMemoryProductCache();
      StockStore.instance.resetForTests();
      StockService.instance.client = http.Client();
    });

    tearDown(() {
      StockService.instance.client = http.Client();
      StockStore.instance.resetForTests();
      ProductRepository.instance.cache = originalCache;
    });

    test('buildTrackedValidationPayload filters untracked items and subtracts committed Dine-In quantities', () {
      const tracked = ProductModel(
        id: 1,
        name: 'Craft Cola',
        price: 60.0,
        trackStock: true,
        stock: 9,
      );
      const untracked = ProductModel(
        id: 2,
        name: 'Tap Water',
        price: 0.0,
        trackStock: false,
      );
      const trackedVar = ProductVariationModel(
        id: 55,
        productId: 3,
        variationKey: 'cup:large',
        combinationLabel: 'Large',
        sku: 'TEA-L',
        price: 50.0,
        trackStock: true,
        stock: 4,
      );
      const varProduct = ProductModel(
        id: 3,
        name: 'Iced Tea',
        price: 40.0,
        hasVariations: true,
        variations: [trackedVar],
      );

      final items = [
        CartItem(product: tracked, quantity: 2),
        CartItem(product: tracked, quantity: 3),
        CartItem(product: untracked, quantity: 5),
        CartItem(product: varProduct, selectedVariation: trackedVar, quantity: 2),
      ];

      final payload = StockService.buildTrackedValidationPayload(items);
      expect(payload, equals([
        {'product_id': 1, 'stock': 5},
        {'product_id': 3, 'variation_id': 55, 'stock': 2},
      ]));

      // Table already committed 4 of Craft Cola and 2 of Iced Tea (Large)
      final deltaPayload = StockService.buildTrackedValidationPayload(
        items,
        existingSentByScopeKey: const {'1:0': 4, '3:55': 2},
      );
      expect(deltaPayload, equals([
        {'product_id': 1, 'stock': 1},
      ]));
    });

    test('validateTrackedItems skips HTTP call when empty and parses 409 OUT_OF_STOCK cleanly', () async {
      var calls = 0;
      StockService.instance.client = MockClient((request) async {
        calls++;
        return http.Response(
          jsonEncode({
            'success': false,
            'valid': false,
            'code': 'OUT_OF_STOCK',
            'message': 'Insufficient stock.',
            'insufficient_items': [
              {
                'product_id': 1,
                'product_name': 'Craft Cola',
                'requested_stock': 5,
                'available_stock': 2,
                'reason': 'INSUFFICIENT_STOCK',
              },
            ],
          }),
          409,
          headers: {'content-type': 'application/json'},
        );
      });

      final skipped = await StockService.instance.validateTrackedItems(items: const []);
      expect(skipped.valid, isTrue);
      expect(skipped.apiSkipped, isTrue);
      expect(calls, equals(0));

      final rejected = await StockService.instance.validateTrackedItems(
        items: const [
          {'product_id': 1, 'stock': 5},
        ],
      );
      expect(rejected.valid, isFalse);
      expect(rejected.apiSkipped, isFalse);
      expect(rejected.code, equals('OUT_OF_STOCK'));
      expect(rejected.insufficientItems, hasLength(1));
      expect(rejected.insufficientItems.first.productName, equals('Craft Cola'));
      expect(rejected.insufficientItems.first.availableStock, equals(2));
    });

    test('StockStore derives OutOfStock from centralized stocks rather than stale product stock_status', () async {
      // Stale stock_status says OutOfStock, but track_stock=true and stocks row has 7
      const trackedWithStaleStatus = ProductModel(
        id: 90,
        name: 'Craft Soda',
        price: 70.0,
        trackStock: true,
        stock: 0,
        stockStatus: 'OutOfStock',
      );

      await StockStore.instance.applyServerUpdatedStocks([
        {'product_id': 90, 'stock': 7},
      ]);

      expect(StockStore.instance.effectiveAvailableStock(trackedWithStaleStatus), equals(7));
      expect(StockStore.instance.isProductOutOfStock(trackedWithStaleStatus), isFalse);
      expect(StockStore.instance.isProductSellable(trackedWithStaleStatus), isTrue);

      await StockStore.instance.applyServerUpdatedStocks([
        {'product_id': 90, 'stock': 0},
      ]);
      expect(StockStore.instance.isProductOutOfStock(trackedWithStaleStatus), isTrue);
      expect(StockStore.instance.isProductSellable(trackedWithStaleStatus), isFalse);
    });
  });
}
