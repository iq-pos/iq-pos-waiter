import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/floor_table_cache.dart';
import 'package:pos_subterminal_app/data/floor_table_cache_sqlite.dart';
import 'package:pos_subterminal_app/data/floor_table_repository.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_cache_sqlite.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/main.dart' as app_main;
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/screens/account_screen.dart';
import 'package:pos_subterminal_app/screens/terminal_selection_screen.dart';
import 'package:pos_subterminal_app/services/auth_service.dart';
import 'package:pos_subterminal_app/services/location_service.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/services/session.dart';
import 'package:pos_subterminal_app/services/settings_service.dart';
import 'package:pos_subterminal_app/state/floor_plan_state.dart';
import 'package:pos_subterminal_app/state/menu_layout_preference.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

String? _headerIgnoreCase(Map<String, String> headers, String key) {
  final lower = key.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lower) return entry.value;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-jwt',
      AppConstants.prefUser: jsonEncode({
        'id': 9,
        'business_id': '500',
        'location_id': 1,
        'username': 'waiter_multi',
        'email': 'waiter@multi.test',
        'role': 'Staff',
        'status': 'Active',
      }),
    });
    LocationService.instance.resetForTests();
    SettingsService.instance.resetForTests();
    MenuLayoutPreference.instance.resetForTests();
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
    ProductRepository.instance.cache = InMemoryProductCache();
    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    await ProductCatalog.instance.resetForTests();
    await FloorPlanState.instance.resetForTests();

    tempDir = await Directory.systemTemp.createTemp('sub_loc_test_');
  });

  tearDown(() async {
    SqliteProductCache.directoryOverride = null;
    SqliteFloorTableCache.directoryOverride = null;
    ProductRepository.instance.cache = InMemoryProductCache();
    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    LocationService.instance.resetForTests();
    SettingsService.instance.resetForTests();
    MenuLayoutPreference.instance.resetForTests();
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
    await ProductCatalog.instance.resetForTests();
    await FloorPlanState.instance.resetForTests();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('LocationService & Auth headers', () {
    test('fetchActiveLocations parses active locations without X-Location-Id header',
        () async {
      late http.Request captured;
      PosService.instance.client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'success': true,
            'locations': [
              {
                'id': 1,
                'business_id': '500',
                'location_code': 'MAIN',
                'name': 'Main Branch',
                'is_default': true,
                'status': 'Active',
              },
              {
                'id': 2,
                'business_id': '500',
                'location_code': 'DOWN',
                'name': 'Downtown',
                'is_default': false,
                'status': 'Active',
              },
              {
                'id': 3,
                'business_id': '500',
                'location_code': 'OLD',
                'name': 'Closed Branch',
                'status': 'Inactive',
              },
            ],
          }),
          200,
        );
      });

      await LocationService.instance.saveLocation(
        const LocationModel(id: 99, businessId: '500', name: 'Stale'),
      );

      final result = await LocationService.instance.fetchActiveLocations();
      expect(result.supported, isTrue);
      expect(result.requestSucceeded, isTrue);
      expect(result.unauthorized, isFalse);
      expect(result.locations.map((l) => l.id), [1, 2]);
      expect(captured.url.queryParameters['business_id'], '500');
      expect(_headerIgnoreCase(captured.headers, 'X-Business-Id'), '500');
      expect(_headerIgnoreCase(captured.headers, 'X-Location-Id'), isNull);
    });

    test('fetchActiveLocations degrades gracefully on 404 and flags 403 unauthorized',
        () async {
      PosService.instance.client =
          MockClient((_) async => http.Response('Not Found', 404));
      final legacy = await LocationService.instance.fetchActiveLocations();
      expect(legacy.supported, isFalse);
      expect(legacy.requestSucceeded, isFalse);

      PosService.instance.client = MockClient(
        (_) async => http.Response(
          jsonEncode({'success': false, 'message': 'No location access'}),
          403,
        ),
      );
      final denied = await LocationService.instance.fetchActiveLocations();
      expect(denied.supported, isTrue);
      expect(denied.unauthorized, isTrue);
      expect(denied.errorMessage, 'No location access');
    });

    test('pickInitialLocation honors preferred -> terminal -> user -> default -> first',
        () {
      const locs = [
        LocationModel(id: 1, businessId: '500', name: 'A'),
        LocationModel(id: 2, businessId: '500', name: 'B', isDefault: true),
        LocationModel(id: 3, businessId: '500', name: 'C'),
      ];

      expect(
        LocationService.instance
            .pickInitialLocation(
              locs,
              preferredLocationId: 3,
              terminalLocationId: 2,
              userLocationId: 1,
            )
            ?.id,
        3,
      );
      expect(
        LocationService.instance
            .pickInitialLocation(locs, terminalLocationId: 1, userLocationId: 3)
            ?.id,
        1,
      );
      expect(
        LocationService.instance.pickInitialLocation(locs, userLocationId: 3)?.id,
        3,
      );
      expect(LocationService.instance.pickInitialLocation(locs)?.id, 2);
    });

    test('AuthService.authHeaders attaches X-Location-Id when active and omits when disabled',
        () async {
      await LocationService.instance.saveLocation(
        const LocationModel(id: 7, businessId: '500', name: 'Airport'),
      );
      final withLoc = await AuthService.instance.authHeaders();
      final withoutLoc = await AuthService.instance.authHeaders(
        includeLocationHeader: false,
      );
      expect(_headerIgnoreCase(withLoc, 'X-Location-Id'), '7');
      expect(_headerIgnoreCase(withLoc, 'X-Business-Id'), '500');
      expect(_headerIgnoreCase(withoutLoc, 'X-Location-Id'), isNull);
    });
  });

  group('Multi-location API headers & payload propagation', () {
    test(
        'PosService & SettingsService include X-Location-Id and location_id across endpoints',
        () async {
      final calls = <http.Request>[];
      PosService.instance.client = MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path.endsWith('/api/terminals')) {
          return http.Response(jsonEncode({'success': true, 'terminals': []}), 200);
        }
        if (path.endsWith('/api/cash-float/status')) {
          return http.Response(jsonEncode({'success': true, 'isOpen': true}), 200);
        }
        if (path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'tax_percentage': 12.0,
              'round_off_enabled': false,
            }),
            200,
          );
        }
        if (path.endsWith('/api/floors')) {
          return http.Response(jsonEncode({'success': true, 'floors': []}), 200);
        }
        if (path.endsWith('/api/tables')) {
          return http.Response(jsonEncode({'success': true, 'tables': []}), 200);
        }
        if (path.endsWith('/api/orders') && request.method == 'POST') {
          return http.Response(
            jsonEncode({'success': true, 'order': {'order_number': 'ORD-22'}}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': true}), 200);
      });

      const branch2 = LocationModel(
        id: 2,
        businessId: '500',
        name: 'Downtown',
        locationCode: 'DT',
      );
      await PosService.instance.selectTerminal(
        const TerminalModel(
          id: 44,
          businessId: '500',
          locationId: 2,
          locationName: 'Downtown',
          locationCode: 'DT',
          terminalName: 'Handset DT-1',
          terminalCode: 'SUB-DT-1',
          terminalType: 'Sub',
          status: 'Active',
        ),
        location: branch2,
      );

      await PosService.instance.fetchSubTerminals();
      await PosService.instance.checkCashRegisterStatus(terminalId: 44);
      await SettingsService.instance.syncSettings();
      await PosService.instance.fetchFloors();
      await PosService.instance.fetchTables();
      final orderRes = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: const ProductModel(id: 7, name: 'Espresso', price: 3.5),
            quantity: 1,
          ),
        ],
        orderType: PosService.typeQuickSale,
        orderStatus: PosService.statusPending,
      );
      expect(orderRes['success'], isTrue);

      for (final req in calls) {
        expect(
          _headerIgnoreCase(req.headers, 'X-Location-Id'),
          '2',
          reason: '${req.method} ${req.url.path} missing X-Location-Id header',
        );
        expect(
          req.url.queryParameters['location_id'],
          '2',
          reason: '${req.method} ${req.url.path} missing location_id query param',
        );
        if (req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['location_id'], 2);
        }
      }
    });

    test('SettingsService clears branch settings when active location changes',
        () async {
      var activeTax = 10.0;
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({'success': true, 'tax_percentage': activeTax}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': false}), 404);
      });

      await LocationService.instance.saveLocation(
        const LocationModel(id: 1, businessId: '500', name: 'Branch 1'),
      );
      await SettingsService.instance.syncSettings();
      expect(await SettingsService.instance.getTaxPercentage(), 10.0);

      // Switch active branch without hitting network yet: stale Branch 1 tax
      // percentage must not be returned for Branch 2.
      activeTax = 18.0;
      await LocationService.instance.saveLocation(
        const LocationModel(id: 2, businessId: '500', name: 'Branch 2'),
      );
      await SettingsService.instance.ensureLoaded(forceReload: true);
      expect(await SettingsService.instance.getTaxPercentage(), 5.0);

      await SettingsService.instance.syncSettings();
      expect(await SettingsService.instance.getTaxPercentage(), 18.0);
    });
  });

  group('TerminalSelectionScreen & AccountScreen multi-location UI', () {
    testWidgets(
        'renders location picker, filters Sub terminals on branch change, and saves committed location',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      PosService.instance.client = MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/api/locations')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'locations': [
                {
                  'id': 1,
                  'business_id': '500',
                  'location_code': 'B1',
                  'name': 'North Branch',
                  'is_default': true,
                  'status': 'Active',
                },
                {
                  'id': 2,
                  'business_id': '500',
                  'location_code': 'B2',
                  'name': 'South Branch',
                  'is_default': false,
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        if (path.endsWith('/api/terminals')) {
          final locId = request.url.queryParameters['location_id'];
          if (locId == '2') {
            return http.Response(
              jsonEncode({
                'success': true,
                'terminals': [
                  {
                    'id': 202,
                    'business_id': '500',
                    'location_id': 2,
                    'location_name': 'South Branch',
                    'location_code': 'B2',
                    'terminal_name': 'South Handset',
                    'terminal_code': 'SUB-S2',
                    'terminal_type': 'Sub',
                    'status': 'Active',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'success': true,
              'terminals': [
                {
                  'id': 101,
                  'business_id': '500',
                  'location_id': 1,
                  'location_name': 'North Branch',
                  'location_code': 'B1',
                  'terminal_name': 'North Handset',
                  'terminal_code': 'SUB-N1',
                  'terminal_type': 'Sub',
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        if (path.endsWith('/api/cash-float/status')) {
          final locId = request.url.queryParameters['location_id'];
          return http.Response(
            jsonEncode({'success': true, 'isOpen': locId == '2'}),
            200,
          );
        }
        if (path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({'success': true, 'tax_percentage': 8.0}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': true, 'floors': []}), 200);
      });

      var navigatedHome = false;
      await tester.pumpWidget(
        MaterialApp(
          initialRoute: '/terminal',
          routes: {
            '/terminal': (_) => const TerminalSelectionScreen(),
            '/home': (_) {
              navigatedHome = true;
              return const Scaffold(body: Text('HOME_OK'));
            },
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Business Location'), findsOneWidget);
      expect(find.text('North Branch (B1)'), findsOneWidget);
      expect(find.text('North Handset'), findsOneWidget);
      expect(find.text('South Handset'), findsNothing);

      // Tapping North Handset (register closed for Branch 1) explains which branch is closed.
      await tester.tap(find.text('North Handset'));
      await tester.pumpAndSettle();
      expect(find.text('Cash Register Closed'), findsOneWidget);
      expect(
        find.textContaining('North Branch (B1)'),
        findsWidgets,
      );
      await tester.tap(find.text('Understood'));
      await tester.pumpAndSettle();

      // Switch to South Branch in the Business Location dropdown.
      await tester.tap(find.byKey(const ValueKey('subterminal_location_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('South Branch (B2)').last);
      await tester.pumpAndSettle();

      expect(find.text('South Handset'), findsOneWidget);
      expect(find.text('North Handset'), findsNothing);

      await tester.tap(find.text('South Handset'));
      await tester.pumpAndSettle();

      expect(navigatedHome, isTrue);
      expect(PosService.instance.terminal?.id, 202);
      expect(LocationService.instance.currentLocationId, 2);
      expect(LocationService.instance.currentLocationName, 'South Branch');
    });

    testWidgets(
        'shows No Authorized Locations when user has 0 assigned branches',
        (tester) async {
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/locations')) {
          return http.Response(
            jsonEncode({'success': true, 'locations': []}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': false}), 404);
      });

      await tester.pumpWidget(
        const MaterialApp(home: TerminalSelectionScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text('No Authorized Locations'), findsOneWidget);
    });

    testWidgets('AccountScreen displays active Branch on terminal card',
        (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 1200);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await PosService.instance.selectTerminal(
        const TerminalModel(
          id: 202,
          businessId: '500',
          locationId: 2,
          locationName: 'South Branch',
          locationCode: 'B2',
          terminalName: 'South Handset',
          terminalCode: 'SUB-S2',
          terminalType: 'Sub',
          status: 'Active',
        ),
        location: const LocationModel(
          id: 2,
          businessId: '500',
          name: 'South Branch',
          locationCode: 'B2',
        ),
      );

      await tester.pumpWidget(const MaterialApp(home: AccountScreen()));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('South Handset'), 200);
      expect(find.text('South Handset'), findsOneWidget);
      expect(find.text('South Branch (B2)'), findsOneWidget);
      expect(find.text('Switch'), findsOneWidget);
    });
  });

  group('SQLite multi-location partitioning, migrations & switchLocationCacheIfNeeded',
      () {
    test(
        'SqliteProductCache migrates v8 -> v9 non-destructively and isolates products by location_id',
        () async {
      ffi.sqfliteFfiInit();
      final dbDir = await Directory(p.join(tempDir.path, 'prod_v8_to_v9'))
          .create(recursive: true);
      final dbPath = p.join(dbDir.path, 'pos_product_catalog.db');

      final legacy = await ffi.databaseFactoryFfi.openDatabase(
        dbPath,
        options: ffi.OpenDatabaseOptions(
          version: 8,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE products (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                subtitle TEXT,
                category_id INTEGER,
                category_name TEXT,
                sku TEXT,
                barcode TEXT,
                brand TEXT,
                price REAL NOT NULL DEFAULT 0,
                stock INTEGER NOT NULL DEFAULT 0,
                track_stock INTEGER NOT NULL DEFAULT 0,
                label_printer_enabled INTEGER NOT NULL DEFAULT 0,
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
                description TEXT,
                status TEXT NOT NULL DEFAULT 'Active',
                position INTEGER NOT NULL DEFAULT 0,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute(
              'CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT)',
            );
            await db.execute('''
              CREATE TABLE modifiers (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                price REAL NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'Active',
                updated_at TEXT,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE modifier_sets (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                min_selection INTEGER NOT NULL DEFAULT 0,
                max_selection INTEGER NOT NULL DEFAULT 1,
                status TEXT NOT NULL DEFAULT 'Active',
                updated_at TEXT,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE modifier_set_products (
                business_id TEXT NOT NULL,
                modifier_set_id INTEGER NOT NULL,
                product_id INTEGER NOT NULL,
                display_order INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (business_id, modifier_set_id, product_id)
              )
            ''');
            await db.execute('''
              CREATE TABLE modifier_set_modifiers (
                business_id TEXT NOT NULL,
                modifier_set_id INTEGER NOT NULL,
                modifier_id INTEGER NOT NULL,
                display_order INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (business_id, modifier_set_id, modifier_id)
              )
            ''');

            await db.insert('products', {
              'id': 1,
              'business_id': '500',
              'name': 'Legacy Coffee',
              'price': 4.5,
              'payload': jsonEncode({'id': 1, 'name': 'Legacy Coffee', 'price': 4.5}),
            });
            await db.insert('sync_meta', {
              'key': 'synced_at:500',
              'value': '2026-12-01T00:00:00.000Z',
            });
          },
        ),
      );
      await legacy.close();

      SqliteProductCache.directoryOverride = dbDir.path;
      final cache = SqliteProductCache();
      await cache.open();
      expect(cache.isPersistent, isTrue);

      final legacyRead = await cache.read('500', locationId: 0);
      expect(legacyRead.products.map((p) => p.name), ['Legacy Coffee']);
      expect(legacyRead.syncedAt, DateTime.utc(2026, 12, 1));

      // Write same product ID 10 into Branch 1 and Branch 2 with distinct prices.
      await cache.replaceCatalog(
        businessId: '500',
        locationId: 1,
        products: const [ProductModel(id: 10, name: 'Burger', price: 9.0)],
        categories: const [CategoryModel(id: 1, name: 'Main')],
        syncedAt: DateTime.utc(2026, 12, 5),
      );
      await cache.replaceCatalog(
        businessId: '500',
        locationId: 2,
        products: const [ProductModel(id: 10, name: 'Burger', price: 14.0)],
        categories: const [CategoryModel(id: 1, name: 'Main')],
        syncedAt: DateTime.utc(2026, 12, 6),
      );

      final loc1 = await cache.read('500', locationId: 1);
      final loc2 = await cache.read('500', locationId: 2);
      expect(loc1.products.single.price, 9.0);
      expect(loc2.products.single.price, 14.0);

      // retainOnly scoped to locationId=2 drops location 0 and 1, keeping 2.
      await cache.retainOnly('500', locationId: 2);
      expect((await cache.read('500', locationId: 1)).isEmpty, isTrue);
      expect((await cache.read('500', locationId: 0)).isEmpty, isTrue);
      expect((await cache.read('500', locationId: 2)).products.single.price, 14.0);
      await cache.close();
    });

    test(
        'SqliteFloorTableCache migrates v3 -> v4 cleanly and isolates floors/tables per location_id',
        () async {
      ffi.sqfliteFfiInit();
      final dbDir = await Directory(p.join(tempDir.path, 'floor_v3_to_v4'))
          .create(recursive: true);
      final dbPath = p.join(dbDir.path, 'pos_floor_plan.db');

      final legacy = await ffi.databaseFactoryFfi.openDatabase(
        dbPath,
        options: ffi.OpenDatabaseOptions(
          version: 3,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE floors (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                name TEXT NOT NULL,
                table_count INTEGER NOT NULL DEFAULT 0,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute('''
              CREATE TABLE tables (
                id INTEGER NOT NULL,
                business_id TEXT NOT NULL,
                floor_id INTEGER NOT NULL,
                floor_name TEXT,
                table_name TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'Available',
                pax INTEGER NOT NULL DEFAULT 0,
                has_active_order INTEGER NOT NULL DEFAULT 0,
                active_order_id INTEGER,
                active_order_number TEXT,
                payload TEXT NOT NULL,
                PRIMARY KEY (business_id, id)
              )
            ''');
            await db.execute(
              'CREATE TABLE floor_sync_meta (key TEXT PRIMARY KEY, value TEXT)',
            );
            await db.insert('floors', {
              'id': 1,
              'business_id': '500',
              'name': 'Old Patio',
              'table_count': 1,
              'payload': jsonEncode({'id': 1, 'name': 'Old Patio', 'table_count': 1}),
            });
            await db.insert('floor_sync_meta', {
              'key': '500_synced_at',
              'value': '2026-12-01T00:00:00.000Z',
            });
          },
        ),
      );
      await legacy.close();

      SqliteFloorTableCache.directoryOverride = dbDir.path;
      final cache = SqliteFloorTableCache();
      await cache.open();
      expect(cache.isPersistent, isTrue);

      final legacyRead = await cache.read('500', locationId: 0);
      expect(legacyRead.floors.single.name, 'Old Patio');

      await cache.replaceFloorPlan(
        businessId: '500',
        locationId: 1,
        floors: const [FloorModel(id: 1, name: 'North Hall', tableCount: 1)],
        tables: const [
          TableModel(
            id: 10,
            floorId: 1,
            floorName: 'North Hall',
            tableName: 'N-1',
            status: 'Available',
          ),
        ],
        syncedAt: DateTime.utc(2026, 12, 2),
      );
      await cache.replaceFloorPlan(
        businessId: '500',
        locationId: 2,
        floors: const [FloorModel(id: 1, name: 'South Rooftop', tableCount: 1)],
        tables: const [
          TableModel(
            id: 10,
            floorId: 1,
            floorName: 'South Rooftop',
            tableName: 'S-1',
            status: 'Occupied',
          ),
        ],
        syncedAt: DateTime.utc(2026, 12, 3),
      );

      expect((await cache.read('500', locationId: 1)).tables.single.tableName, 'N-1');
      expect((await cache.read('500', locationId: 2)).tables.single.tableName, 'S-1');

      await cache.retainOnly('500', locationId: 2);
      expect((await cache.read('500', locationId: 1)).isEmpty, isTrue);
      expect((await cache.read('500', locationId: 2)).tables.single.tableName, 'S-1');
      await cache.close();
    });

    test('switchLocationCacheIfNeeded purges stale branch caches and settings',
        () async {
      final prodCache = InMemoryProductCache();
      final floorCache = InMemoryFloorTableCache();
      ProductRepository.instance.cache = prodCache;
      FloorTableRepository.instance.cache = floorCache;

      await prodCache.replaceCatalog(
        businessId: '500',
        locationId: 1,
        products: const [ProductModel(id: 1, name: 'Branch1Dish', price: 5)],
        categories: const [],
        syncedAt: DateTime.utc(2026, 12, 1),
      );
      await floorCache.replaceFloorPlan(
        businessId: '500',
        locationId: 1,
        floors: const [FloorModel(id: 1, name: 'F1')],
        tables: const [],
        syncedAt: DateTime.utc(2026, 12, 1),
      );

      await switchLocationCacheIfNeeded('500', 1);
      expect((await prodCache.read('500', locationId: 1)).products, hasLength(1));

      await switchLocationCacheIfNeeded('500', 2);
      expect((await prodCache.read('500', locationId: 1)).isEmpty, isTrue);
      expect((await floorCache.read('500', locationId: 1)).isEmpty, isTrue);
    });
  });

  group('Startup resolveInitialRoute location & terminal revalidation', () {
    Future<void> seedStoredSession() async {
      SharedPreferences.setMockInitialValues({
        AppConstants.prefToken: 'test-jwt',
        AppConstants.prefUser: jsonEncode({
          'id': 9,
          'business_id': '500',
          'location_id': 2,
          'username': 'waiter_multi',
          'email': 'waiter@multi.test',
          'role': 'Staff',
          'status': 'Active',
        }),
        AppConstants.prefLocationId: 2,
        AppConstants.prefLocation: jsonEncode({
          'id': 2,
          'business_id': '500',
          'location_code': 'B2',
          'name': 'South Branch',
          'status': 'Active',
        }),
        AppConstants.prefTerminal: jsonEncode({
          'id': 202,
          'business_id': '500',
          'location_id': 2,
          'location_name': 'South Branch',
          'location_code': 'B2',
          'terminal_name': 'South Handset',
          'terminal_code': 'SUB-S2',
          'terminal_type': 'Sub',
          'status': 'Active',
        }),
      });
    }

    test('returns /home when location, terminal, and register are valid',
        () async {
      await seedStoredSession();
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/locations')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'locations': [
                {
                  'id': 2,
                  'business_id': '500',
                  'location_code': 'B2',
                  'name': 'South Branch',
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/terminals')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'terminals': [
                {
                  'id': 202,
                  'business_id': '500',
                  'location_id': 2,
                  'terminal_name': 'South Handset',
                  'terminal_code': 'SUB-S2',
                  'terminal_type': 'Sub',
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/cash-float/status')) {
          return http.Response(
            jsonEncode({'success': true, 'isOpen': true}),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      final route =
          await app_main.resolveInitialRoute(triggerBackgroundSync: false);
      expect(route, '/home');
      expect(PosService.instance.terminal?.id, 202);
      expect(LocationService.instance.currentLocationId, 2);
    });

    test(
        'clears restored session and routes to /terminal when location access is revoked',
        () async {
      await seedStoredSession();
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/locations')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'locations': [
                {
                  'id': 1,
                  'business_id': '500',
                  'location_code': 'B1',
                  'name': 'North Branch',
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      final route =
          await app_main.resolveInitialRoute(triggerBackgroundSync: false);
      expect(route, '/terminal');
      expect(PosService.instance.terminal, isNull);
      expect(LocationService.instance.current, isNull);
    });

    test(
        'clears restored session and routes to /terminal when restored terminal is no longer in branch',
        () async {
      await seedStoredSession();
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/locations')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'locations': [
                {
                  'id': 2,
                  'business_id': '500',
                  'location_code': 'B2',
                  'name': 'South Branch',
                  'status': 'Active',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/terminals')) {
          return http.Response(
            jsonEncode({'success': true, 'terminals': []}),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      final route =
          await app_main.resolveInitialRoute(triggerBackgroundSync: false);
      expect(route, '/terminal');
      expect(PosService.instance.terminal, isNull);
      expect(LocationService.instance.current, isNull);
    });

    test('preserves offline startup to /home when server is unreachable',
        () async {
      await seedStoredSession();
      PosService.instance.client = MockClient((_) async {
        throw const SocketException('offline');
      });

      final route =
          await app_main.resolveInitialRoute(triggerBackgroundSync: false);
      expect(route, '/home');
      expect(PosService.instance.terminal?.id, 202);
      expect(LocationService.instance.currentLocationId, 2);
    });
  });
}
