import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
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
import 'package:pos_subterminal_app/screens/order_composer_screen.dart';
import 'package:pos_subterminal_app/services/image_sync_service.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/services/stock_service.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:pos_subterminal_app/widgets/product_image.dart';
import 'package:pos_subterminal_app/widgets/refresh_products_button.dart';

/// Valid 1x1 transparent PNG bytes so `Image.file` decodes cleanly in widget tests.
const List<int> _kPngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

const TerminalModel _kSubTerminal = TerminalModel(
  id: 7,
  businessId: '988',
  terminalName: 'Waiter Handheld 1',
  terminalCode: 'SUB-07',
  terminalType: TerminalModel.typeSub,
  status: 'Active',
);

Map<String, dynamic> _productJson({
  required int id,
  required String name,
  required double price,
  int categoryId = 1,
  String categoryName = 'Mains',
  String? imageUrl,
  String status = 'Active',
  String stockStatus = 'InStock',
  bool trackStock = false,
  int stock = 0,
  String productType = 'normal',
  List<Map<String, dynamic>>? comboItems,
  String? updatedAt,
}) => {
  'id': id,
  'business_id': '988',
  'name': name,
  'price': price,
  'category_id': categoryId,
  'category_name': categoryName,
  'image_url': imageUrl,
  'status': status,
  'stock_status': stockStatus,
  'track_stock': trackStock,
  'stock': stock,
  'product_type': productType,
  'combo_items': ?comboItems,
  'updated_at': ?updatedAt,
};

Map<String, dynamic> _modifierJson({
  required int id,
  required String name,
  required double price,
  String status = 'Active',
}) => {
  'id': id,
  'business_id': '988',
  'name': name,
  'price': price,
  'status': status,
};

Map<String, dynamic> _modifierSetJson({
  required int id,
  required String name,
  int minSelection = 0,
  int maxSelection = 1,
  String status = 'Active',
  int displayOrder = 0,
  List<int> productIds = const [],
  List<int> modifierIds = const [],
}) => {
  'id': id,
  'business_id': '988',
  'name': name,
  'min_selection': minSelection,
  'max_selection': maxSelection,
  'status': status,
  'display_order': displayOrder,
  'product_ids': productIds,
  'modifier_ids': modifierIds,
};

/// Releases any `FileImage` memory-maps before Windows file cleanup in tests.
Future<void> _releaseWidgetImages(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

/// Runs async file/network work cleanly outside `testWidgets` FakeAsync zone.
Future<void> _drainRealAsync(
  WidgetTester tester, {
  Future<void> Function()? work,
}) async {
  await tester.runAsync(() async {
    if (work != null) {
      await work();
    }
    var spins = 0;
    while (ProductCatalog.instance.isRefreshing && spins < 200) {
      spins++;
      await Future.delayed(const Duration(milliseconds: 10));
    }
    await Future.delayed(const Duration(milliseconds: 25));
  });
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory dbDir;
  late Directory imagesDir;
  late http.Client originalPosClient;
  late http.Client originalImgClient;
  late ProductCache originalRepoCache;
  late Future<String> Function() originalBizResolver;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('subterminal_sync_test_');
    dbDir = await Directory(p.join(tempDir.path, 'db')).create(recursive: true);
    imagesDir = await Directory(
      p.join(tempDir.path, 'images'),
    ).create(recursive: true);

    originalPosClient = PosService.instance.client;
    originalImgClient = ImageSyncService.instance.client;
    originalRepoCache = ProductRepository.instance.cache;
    originalBizResolver = ProductCatalog.instance.resolveBusinessId;

    SharedPreferences.setMockInitialValues({
      AppConstants.prefUser: jsonEncode({
        'id': 42,
        'business_id': '988',
        'username': 'server1',
        'email': 'server1@pos.test',
        'role': 'Staff',
      }),
      AppConstants.prefToken: 'test-token',
    });

    ProductRepository.instance.cache = InMemoryProductCache();
    ImageSyncService.setImagesDirPath(imagesDir.path);
    ProductCatalog.instance.resolveBusinessId = () async => '988';

    await PosService.instance.selectTerminal(_kSubTerminal);
    await ProductCatalog.instance.resetForTests();
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await ProductCatalog.instance.resetForTests();
    await PosService.instance.clearTerminal();
    PosService.instance.client = originalPosClient;
    ImageSyncService.instance.client = originalImgClient;
    ProductRepository.instance.cache = originalRepoCache;
    ProductCatalog.instance.resolveBusinessId = originalBizResolver;
    SqliteProductCache.directoryOverride = null;
    if (tempDir.existsSync()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // On Windows desktop test runner, SQLite or FileImage handles can linger briefly.
      }
    }
  });

  group('SQLite v8 schema & legacy v2 migration', () {
    test('upgrades an outdated v2 database cleanly to v9 and stores linked modifiers & label_printer_enabled', () async {
      ffi.sqfliteFfiInit();
      final legacyDbDir = await Directory(
        p.join(tempDir.path, 'legacy_v2'),
      ).create(recursive: true);
      final dbPath = p.join(legacyDbDir.path, 'pos_product_catalog.db');

      // Seed an outdated v2 schema matching the old Sub Terminal implementation.
      final legacyDb = await ffi.databaseFactoryFfi.openDatabase(
        dbPath,
        options: ffi.OpenDatabaseOptions(
          version: 2,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE products (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                category_id INTEGER,
                category_name TEXT,
                price REAL NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'Active',
                stock_status TEXT NOT NULL DEFAULT 'InStock',
                image_url TEXT,
                product_type TEXT NOT NULL DEFAULT 'normal',
                search_text TEXT NOT NULL DEFAULT '',
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE categories (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'Active',
                position INTEGER NOT NULL DEFAULT 0,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute(
              'CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT)',
            );
          },
        ),
      );
      await legacyDb.close();

      SqliteProductCache.directoryOverride = legacyDbDir.path;
      final sqliteCache = SqliteProductCache();
      await sqliteCache.open();
      expect(sqliteCache.isPersistent, isTrue);

      await sqliteCache.replaceCatalog(
        businessId: '988',
        categories: const [CategoryModel(id: 1, name: 'Burgers')],
        products: const [
          ProductModel(
            id: 101,
            name: 'Smash Burger',
            categoryId: 1,
            categoryName: 'Burgers',
            productType: 'normal',
            price: 12.50,
            trackStock: true,
            stock: 15,
            labelPrinterEnabled: true,
            imageUrl: '/uploads/burger.png',
            localImagePath: 'C:/tmp/burger.png',
          ),
        ],
        modifiers: const [
          ModifierModel(id: 11, name: 'Cheddar', price: 1.50),
          ModifierModel(id: 12, name: 'Bacon', price: 2.00),
        ],
        modifierSets: const [
          ModifierSetModel(
            id: 201,
            name: 'Toppings',
            minSelection: 1,
            maxSelection: 2,
            displayOrder: 1,
            productIds: [101],
            modifierIds: [11, 12],
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 10),
      );

      // Reopen a fresh SQLite cache instance to prove v8 persistence.
      final freshReader = SqliteProductCache();
      await freshReader.open();
      final cached = await freshReader.read('988');
      expect(cached.products.single.localImagePath, 'C:/tmp/burger.png');
      expect(cached.products.single.trackStock, isTrue);
      expect(cached.products.single.stock, 15);
      expect(cached.products.single.labelPrinterEnabled, isTrue);
      expect(cached.modifiers.map((m) => m.name), ['Bacon', 'Cheddar']);
      expect(cached.modifierSets.single.productIds, [101]);
      expect(cached.modifierSets.single.modifierIds, [11, 12]);

      // Inspect raw SQLite v8 schema tables & link rows directly.
      final rawDb = await ffi.databaseFactoryFfi.openDatabase(dbPath);
      final tables = await rawDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final tableNames = tables.map((r) => r['name']).toSet();
      expect(
        tableNames,
        containsAll([
          'products',
          'categories',
          'sync_meta',
          'modifiers',
          'modifier_sets',
          'modifier_set_products',
          'modifier_set_modifiers',
          'stocks',
        ]),
      );
      final versionRows = await rawDb.rawQuery('PRAGMA user_version');
      expect(versionRows.first['user_version'], 12);
      final rawProdRows = await rawDb.rawQuery(
        'SELECT label_printer_enabled, location_id FROM products WHERE business_id = ? AND id = ?',
        ['988', 101],
      );
      expect(rawProdRows.single['label_printer_enabled'], 1);
      expect(rawProdRows.single['location_id'], 0);
      final productLinks = await rawDb.rawQuery(
        'SELECT * FROM modifier_set_products WHERE business_id = ?',
        ['988'],
      );
      final modLinks = await rawDb.rawQuery(
        'SELECT * FROM modifier_set_modifiers WHERE business_id = ? ORDER BY display_order',
        ['988'],
      );
      await rawDb.close();

      expect(productLinks.length, 1);
      expect(productLinks.first['modifier_set_id'], 201);
      expect(productLinks.first['product_id'], 101);
      expect(modLinks.map((r) => r['modifier_id']), [11, 12]);
    });
  });

  group('Product, Modifier, and Image synchronization parity', () {
    test('initial sync downloads images once; restart and canonical URLs make zero HTTP calls; delta removes deleted images', () async {
      SqliteProductCache.directoryOverride = dbDir.path;
      ProductRepository.instance.cache = SqliteProductCache();

      final apiPaths = <String>[];
      final imgPaths = <String>[];

      PosService.instance.client = MockClient((req) async {
        apiPaths.add(req.url.path);
        switch (req.url.path) {
          case '/api/categories':
            return http.Response(
              jsonEncode({
                'success': true,
                'categories': [
                  {'id': 1, 'name': 'Mains', 'status': 'Active'},
                ],
              }),
              200,
            );
          case '/api/products':
            return http.Response(
              jsonEncode({
                'success': true,
                'products': [
                  _productJson(
                    id: 101,
                    name: 'Truffle Burger',
                    price: 14.0,
                    imageUrl: '/uploads/burger_v1.png',
                  ),
                  _productJson(
                    id: 102,
                    name: 'Old Side',
                    price: 5.0,
                    imageUrl: '/uploads/old_side.png',
                  ),
                ],
                'pagination': {'totalPages': 1},
              }),
              200,
            );
          case '/api/modifiers/sync-bundle':
            return http.Response(
              jsonEncode({
                'success': true,
                'modifiers': [_modifierJson(id: 50, name: 'Egg', price: 1.5)],
                'modifier_sets': [
                  _modifierSetJson(
                    id: 500,
                    name: 'Add-ons',
                    maxSelection: 2,
                    productIds: [101],
                    modifierIds: [50],
                  ),
                ],
              }),
              200,
            );
          case '/api/products/sync-ack':
            return http.Response(jsonEncode({'success': true}), 200);
          default:
            return http.Response('{"success":false}', 404);
        }
      });

      ImageSyncService.instance.client = MockClient((req) async {
        imgPaths.add(req.url.path);
        return http.Response.bytes(_kPngBytes, 200);
      });

      // 1. Initial sync (empty SQLite cache)
      await ProductCatalog.instance.ensureLoaded();

      expect(
        apiPaths,
        containsAll([
          '/api/categories',
          '/api/products',
          '/api/modifiers/sync-bundle',
          '/api/products/sync-ack',
        ]),
      );
      expect(imgPaths, ['/uploads/burger_v1.png', '/uploads/old_side.png']);

      final syncedBurger = ProductCatalog.instance.productById(101)!;
      final syncedOldSide = ProductCatalog.instance.productById(102)!;
      expect(File(syncedBurger.localImagePath!).existsSync(), isTrue);
      expect(File(syncedOldSide.localImagePath!).existsSync(), isTrue);
      expect(
        ProductCatalog.instance
            .getModifierSetsForProduct(syncedBurger)
            .single
            .modifiers
            .single
            .name,
        'Egg',
      );

      // 2. Simulated cold restart using a fresh SQLite cache object
      apiPaths.clear();
      imgPaths.clear();
      ProductCatalog.instance.endSession();
      ProductRepository.instance.cache = SqliteProductCache();

      await ProductCatalog.instance.ensureLoaded();
      expect(apiPaths, isEmpty);
      expect(imgPaths, isEmpty);
      expect(
        ProductCatalog.instance.productById(101)!.localImagePath,
        syncedBurger.localImagePath,
      );
      expect(
        ProductCatalog.instance
            .getModifierSetsForProduct(ProductCatalog.instance.productById(101)!)
            .length,
        1,
      );

      // 3. Reusing canonical /uploads path under a new ngrok domain skips download,
      // while deleting product 102 removes only its cached file from disk.
      final res = await ImageSyncService.instance.syncDeltaImages(
        upsertedProducts: [
          syncedBurger.copyWith(
            imageUrl: 'https://changed-tunnel.example/uploads/burger_v1.png',
            localImagePath: '',
          ),
        ],
        deletedProductIds: const [102],
        existingById: {101: syncedBurger, 102: syncedOldSide},
      );
      expect(imgPaths, isEmpty);
      expect(res.single.localImagePath, syncedBurger.localImagePath);
      expect(File(syncedBurger.localImagePath!).existsSync(), isTrue);
      expect(File(syncedOldSide.localImagePath!).existsSync(), isFalse);
    });

    testWidgets('ProductImage renders strictly from FileImage and never triggers network image loads on rebuilds', (tester) async {
      var imgRequests = 0;
      ImageSyncService.instance.client = MockClient((req) async {
        imgRequests++;
        return http.Response.bytes(_kPngBytes, 200);
      });

      late String? localPath;
      await _drainRealAsync(
        tester,
        work: () async {
          localPath = await ImageSyncService.instance.ensureCachedLocally(
            const ProductModel(
              id: 77,
              name: 'Cached Pizza',
              price: 11.0,
              imageUrl: '/uploads/pizza.png',
            ),
          );
        },
      );
      expect(localPath, isNotNull);
      expect(imgRequests, 1);

      final productWithLocal = ProductModel(
        id: 77,
        name: 'Cached Pizza',
        price: 11.0,
        imageUrl: '/uploads/pizza.png',
        localImagePath: localPath,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProductImage(product: productWithLocal),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProductImage(
              product: productWithLocal.copyWith(name: 'Cached Pizza Renamed'),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(imgRequests, 1);
      final imageFinder = find.byWidgetPredicate(
        (w) => w is Image && w.image is FileImage,
      );
      expect(imageFinder, findsOneWidget);
      expect(tester.takeException(), isNull);

      await _releaseWidgetImages(tester);
    });

    testWidgets('RefreshProductsButton triggers full sync (categories, products, modifier bundle, images, ack)', (tester) async {
      await _drainRealAsync(
        tester,
        work: () async {
          await ProductRepository.instance.cache.open();
          await ProductRepository.instance.cache.replaceCatalog(
            businessId: '988',
            categories: const [CategoryModel(id: 1, name: 'Stale Cat')],
            products: const [
              ProductModel(id: 1, name: 'Stale Item', categoryId: 1, price: 5.0),
            ],
            syncedAt: DateTime.utc(2026, 11, 29),
          );
          await ProductCatalog.instance.ensureLoaded();
        },
      );
      expect(ProductCatalog.instance.products.single.name, 'Stale Item');

      final calledRoutes = <String>[];
      final imgRoutes = <String>[];
      Map<String, dynamic>? ackBody;

      PosService.instance.client = MockClient((req) async {
        calledRoutes.add(req.url.path);
        switch (req.url.path) {
          case '/api/categories':
            return http.Response(
              jsonEncode({
                'success': true,
                'categories': [
                  {'id': 2, 'name': 'Fresh Drinks', 'status': 'Active'},
                ],
              }),
              200,
            );
          case '/api/products':
            return http.Response(
              jsonEncode({
                'success': true,
                'products': [
                  _productJson(
                    id: 202,
                    name: 'Iced Matcha',
                    price: 6.50,
                    categoryId: 2,
                    categoryName: 'Fresh Drinks',
                    imageUrl: '/uploads/matcha.png',
                  ),
                ],
                'pagination': {'totalPages': 1},
              }),
              200,
            );
          case '/api/modifiers/sync-bundle':
            return http.Response(
              jsonEncode({
                'success': true,
                'modifiers': [_modifierJson(id: 91, name: 'Oat Milk', price: 1.0)],
                'modifier_sets': [
                  _modifierSetJson(
                    id: 901,
                    name: 'Milk Choice',
                    minSelection: 1,
                    maxSelection: 1,
                    productIds: [202],
                    modifierIds: [91],
                  ),
                ],
              }),
              200,
            );
          case '/api/products/sync-ack':
            ackBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(jsonEncode({'success': true}), 200);
          default:
            return http.Response('{"success":false}', 404);
        }
      });
      ImageSyncService.instance.client = MockClient((req) async {
        imgRoutes.add(req.url.path);
        return http.Response.bytes(_kPngBytes, 200);
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: RefreshProductsButton()),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(RefreshProductsButton));
      await tester.pump();
      await _drainRealAsync(tester);

      expect(calledRoutes, isNot(contains('/api/products/sync-delta')));
      expect(
        calledRoutes,
        containsAll([
          '/api/categories',
          '/api/products',
          '/api/modifiers/sync-bundle',
          '/api/products/sync-ack',
        ]),
      );
      expect(imgRoutes, ['/uploads/matcha.png']);
      expect(ackBody?['business_id'], '988');
      expect(ackBody?['terminal_id'], 7);

      final fresh = ProductCatalog.instance.productById(202)!;
      expect(fresh.name, 'Iced Matcha');
      expect(fresh.localImagePath, isNotNull);
      expect(
        ProductCatalog.instance
            .getModifierSetsForProduct(fresh)
            .single
            .modifiers
            .single
            .name,
        'Oat Milk',
      );
    });
  });

  group('Incremental sync on Kitchen In (Dine-In) and Place Order (Quick Sale)', () {
    testWidgets('syncs ONLY changed product & changed image when sync-status reports product-only change', (tester) async {
      ImageSyncService.instance.client = MockClient(
        (_) async => http.Response.bytes(_kPngBytes, 200),
      );
      await _drainRealAsync(
        tester,
        work: () async {
          final seeded = await ImageSyncService.instance.replaceAllImages(const [
            ProductModel(
              id: 101,
              name: 'Classic Burger',
              price: 10.0,
              imageUrl: '/uploads/b_old.png',
            ),
            ProductModel(
              id: 102,
              name: 'Fries',
              price: 4.0,
              imageUrl: '/uploads/fries.png',
            ),
          ]);
          await ProductRepository.instance.cache.open();
          await ProductRepository.instance.cache.replaceCatalog(
            businessId: '988',
            categories: const [CategoryModel(id: 1, name: 'Mains')],
            products: seeded,
            syncedAt: DateTime.utc(2026, 11, 30, 8),
          );
          await ProductCatalog.instance.ensureLoaded();
        },
      );

      final apiCalls = <String>[];
      final imageCalls = <String>[];
      var syncRequired = true;
      Map<String, dynamic>? submittedPayload;

      PosService.instance.client = MockClient((req) async {
        apiCalls.add('${req.method} ${req.url.path}');
        if (req.url.path == '/api/products/sync-status') {
          return http.Response(
            jsonEncode({
              'success': true,
              'sync_required': syncRequired,
              'pending_count': syncRequired ? 1 : 0,
              'pending_product_ids': syncRequired ? [101] : const [],
              'pending_modifier_ids': const [],
              'pending_modifier_set_ids': const [],
              'message': 'Classic Burger price/image updated',
            }),
            200,
          );
        }
        if (req.url.path == '/api/products/101') {
          return http.Response(
            jsonEncode({
              'success': true,
              'product': _productJson(
                id: 101,
                name: 'Classic Burger',
                price: 12.0,
                imageUrl: '/uploads/b_new.png',
              ),
            }),
            200,
          );
        }
        if (req.url.path == '/api/products/sync-ack') {
          syncRequired = false;
          return http.Response(jsonEncode({'success': true}), 200);
        }
        return http.Response('{"success":false}', 404);
      });

      ImageSyncService.instance.client = MockClient((req) async {
        imageCalls.add(req.url.path);
        return http.Response.bytes(_kPngBytes, 200);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Table T1',
            subtitle: 'Floor 1 · 10% tax',
            submitLabel: 'Kitchen In',
            onSubmit: (items, _) async {
              submittedPayload = {
                'items': items.map((e) => e.toOrderItem()).toList(),
              };
              return {'success': true};
            },
          ),
        ),
      );
      await _drainRealAsync(tester);

      await tester.tap(find.text('Fries'));
      await tester.pump();
      await tester.tap(find.text('Kitchen In'));
      await _drainRealAsync(tester);

      expect(find.text('Product Synchronization Required'), findsOneWidget);
      await tester.tap(find.byKey(const Key('subterminal_sync_update_btn')));
      await tester.pump();
      await _drainRealAsync(tester);

      expect(apiCalls, contains('GET /api/products/sync-status'));
      expect(apiCalls, contains('GET /api/products/101'));
      expect(apiCalls, contains('POST /api/products/sync-ack'));
      expect(apiCalls, isNot(contains('GET /api/categories')));
      expect(apiCalls, isNot(contains('GET /api/products')));
      expect(apiCalls, isNot(contains('GET /api/modifiers/sync-bundle')));

      expect(imageCalls, ['/uploads/b_new.png']);
      expect(ProductCatalog.instance.productById(101)!.price, 12.0);
      expect(ProductCatalog.instance.productById(102)!.name, 'Fries');

      if (submittedPayload == null) {
        await tester.tap(find.text('Kitchen In'));
        await _drainRealAsync(tester);
      }
      expect(submittedPayload, isNotNull);

      await _releaseWidgetImages(tester);
    });

    testWidgets('syncs modifier set and deleted product delta cleanly without full catalog reload on Quick Sale Place Order', (tester) async {
      ImageSyncService.instance.client = MockClient(
        (_) async => http.Response.bytes(_kPngBytes, 200),
      );
      await _drainRealAsync(
        tester,
        work: () async {
          final seeded = await ImageSyncService.instance.replaceAllImages(const [
            ProductModel(
              id: 301,
              name: 'Latte',
              price: 4.50,
              imageUrl: '/uploads/latte.png',
            ),
            ProductModel(
              id: 302,
              name: 'Old Muffin',
              price: 3.00,
              imageUrl: '/uploads/muffin.png',
            ),
          ]);
          await ProductRepository.instance.cache.open();
          await ProductRepository.instance.cache.replaceCatalog(
            businessId: '988',
            categories: const [CategoryModel(id: 1, name: 'Cafe')],
            products: seeded,
            modifiers: const [ModifierModel(id: 1, name: 'Vanilla', price: 0.5)],
            modifierSets: const [
              ModifierSetModel(
                id: 10,
                name: 'Syrups',
                productIds: [301],
                modifierIds: [1],
              ),
            ],
            syncedAt: DateTime.utc(2026, 11, 30, 8),
          );
          await ProductCatalog.instance.ensureLoaded();
        },
      );

      final apiCalls = <String>[];
      final imageCalls = <String>[];
      Map<String, dynamic>? ackPayload;

      PosService.instance.client = MockClient((req) async {
        apiCalls.add('${req.method} ${req.url.path}');
        switch (req.url.path) {
          case '/api/products/sync-status':
            return http.Response(
              jsonEncode({
                'success': true,
                'sync_required': true,
                'pending_count': 3,
                'pending_product_ids': [302],
                'pending_modifier_ids': [2],
                'pending_modifier_set_ids': [10],
              }),
              200,
            );
          case '/api/products/sync-delta':
            return http.Response(
              jsonEncode({
                'success': true,
                'upserted_products': const [],
                'deleted_product_ids': [302],
                'synced_product_ids': [302],
                'upserted_modifiers': [
                  _modifierJson(id: 2, name: 'Caramel', price: 0.75),
                ],
                'deleted_modifier_ids': const [],
                'synced_modifier_ids': [2],
                'upserted_modifier_sets': [
                  _modifierSetJson(
                    id: 10,
                    name: 'Syrups',
                    minSelection: 0,
                    maxSelection: 2,
                    productIds: [301],
                    modifierIds: [1, 2],
                  ),
                ],
                'deleted_modifier_set_ids': const [],
                'synced_modifier_set_ids': [10],
              }),
              200,
            );
          case '/api/products/sync-ack':
            ackPayload = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(jsonEncode({'success': true}), 200);
          default:
            return http.Response('{"success":false}', 404);
        }
      });

      ImageSyncService.instance.client = MockClient((req) async {
        imageCalls.add(req.url.path);
        return http.Response.bytes(_kPngBytes, 200);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Quick Sale',
            subtitle: 'Takeaway',
            submitLabel: 'Place Order',
            askForCustomer: true,
            onSubmit: (_, _) async => {'success': true},
          ),
        ),
      );
      await _drainRealAsync(tester);

      await tester.tap(find.text('Latte'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to Order'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Place Order'));
      await _drainRealAsync(tester);

      expect(find.text('Product Synchronization Required'), findsOneWidget);
      await tester.tap(find.byKey(const Key('subterminal_sync_update_btn')));
      await tester.pump();
      await _drainRealAsync(tester);

      expect(apiCalls, contains('GET /api/products/sync-delta'));
      expect(apiCalls, contains('POST /api/products/sync-ack'));
      expect(apiCalls, isNot(contains('GET /api/categories')));
      expect(apiCalls, isNot(contains('GET /api/products')));
      expect(imageCalls, isEmpty);

      expect(ackPayload?['product_ids'], [302]);
      expect(ackPayload?['modifier_ids'], [2]);
      expect(ackPayload?['modifier_set_ids'], [10]);

      expect(ProductCatalog.instance.productById(302), isNull);
      expect(find.text('Old Muffin'), findsNothing);

      final latteSets = ProductCatalog.instance.getModifierSetsForProduct(
        ProductCatalog.instance.productById(301)!,
      );
      expect(
        latteSets.single.modifiers.map((m) => m.name),
        ['Vanilla', 'Caramel'],
      );

      await _releaseWidgetImages(tester);
    });
  });

  group('Centralized Modifier Set & Combo customization UI + payload serialization', () {
    testWidgets('enforces required modifier set rules, allows duplicate quantities, and submits structured payloads', (tester) async {
      await _drainRealAsync(
        tester,
        work: () async {
          await ProductRepository.instance.cache.open();
          await ProductRepository.instance.cache.replaceCatalog(
            businessId: '988',
            categories: const [CategoryModel(id: 1, name: 'Bowls')],
            products: const [
              ProductModel(
                id: 401,
                name: 'Poke Bowl',
                categoryId: 1,
                price: 10.0,
                trackStock: true,
                stock: 2,
              ),
              ProductModel(
                id: 402,
                name: 'Combo Box',
                categoryId: 1,
                price: 15.0,
                productType: 'combo',
                comboItems: [
                  ProductModel(id: 403, name: 'Mini Wrap', price: 6.0),
                  ProductModel(id: 404, name: 'Iced Tea', price: 3.0),
                ],
              ),
              ProductModel(id: 403, name: 'Mini Wrap', categoryId: 1, price: 6.0),
              ProductModel(id: 404, name: 'Iced Tea', categoryId: 1, price: 3.0),
            ],
            modifiers: const [
              ModifierModel(id: 1, name: 'Spicy Mayo', price: 0.5),
              ModifierModel(id: 2, name: 'Avocado', price: 2.0),
              ModifierModel(id: 3, name: 'Less Ice', price: 0.0),
            ],
            modifierSets: const [
              ModifierSetModel(
                id: 101,
                name: 'Sauce (Required)',
                minSelection: 1,
                maxSelection: 2,
                productIds: [401],
                modifierIds: [1, 2],
              ),
              ModifierSetModel(
                id: 102,
                name: 'Tea Prep',
                minSelection: 0,
                maxSelection: 1,
                productIds: [404],
                modifierIds: [3],
              ),
            ],
            syncedAt: DateTime.utc(2026, 11, 30, 9),
          );
          await ProductCatalog.instance.ensureLoaded();
          await PosService.instance.clearTerminal();
        },
      );

      StockStore.instance.resetForTests();
      StockService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/stocks/validate') &&
            request.method == 'POST') {
          return http.Response(
            jsonEncode({'success': true, 'valid': true, 'insufficient_items': []}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(() {
        StockService.instance.client = http.Client();
        StockStore.instance.resetForTests();
      });

      late List<Map<String, dynamic>> sentItems;

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Table 4',
            subtitle: 'Dine In',
            submitLabel: 'Kitchen In',
            onSubmit: (items, _) async {
              sentItems = items.map((i) => i.toOrderItem()).toList();
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Modifier'), findsNWidgets(2));
      expect(find.text('Customize'), findsNWidgets(2));

      await tester.tap(find.text('Poke Bowl'));
      await tester.pumpAndSettle();

      final addButton = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(addButton.onPressed, isNull);

      await tester.tap(find.text('Spicy Mayo'));
      await tester.pump();
      await tester.tap(find.text('Spicy Mayo'));
      await tester.pump();
      await tester.tap(find.text('Add to Order'));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(GridView), const Offset(0, -180));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Combo Box'));
      await tester.pumpAndSettle();
      expect(find.text('Mini Wrap'), findsAtLeastNWidgets(1));
      expect(find.text('Iced Tea'), findsAtLeastNWidgets(1));

      await tester.tap(find.text('Less Ice'));
      await tester.pump();
      await tester.tap(find.text('Add Combo'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kitchen In'));
      await _drainRealAsync(tester);

      expect(sentItems.length, 2);
      final bowlPayload = sentItems.firstWhere((e) => e['product_id'] == 401);
      expect(bowlPayload['base_price'], 10.0);
      expect(bowlPayload['price'], 11.0);
      expect(bowlPayload['modifiers'], [
        {
          'modifier_set_id': 101,
          'modifier_set_name': 'Sauce (Required)',
          'modifier_id': 1,
          'modifier_name': 'Spicy Mayo',
          'unit_price': 0.5,
          'quantity': 2,
        },
      ]);

      final comboPayload = sentItems.firstWhere((e) => e['product_id'] == 402);
      expect(comboPayload['product_type'], 'combo');
      expect(comboPayload['combo_selections'], [
        {
          'included_product_id': 403,
          'included_product_name': 'Mini Wrap',
          'included_product_price': 6.0,
          'modifiers': const [],
        },
        {
          'included_product_id': 404,
          'included_product_name': 'Iced Tea',
          'included_product_price': 3.0,
          'modifiers': [
            {
              'modifier_set_id': 102,
              'modifier_set_name': 'Tea Prep',
              'modifier_id': 3,
              'modifier_name': 'Less Ice',
              'unit_price': 0.0,
              'quantity': 1,
              'included_product_id': 404,
              'included_product_name': 'Iced Tea',
              'included_product_price': 3.0,
            },
          ],
        },
      ]);

      await _releaseWidgetImages(tester);
    });
  });
}
