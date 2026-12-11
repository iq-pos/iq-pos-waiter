import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/floor_table_cache.dart';
import 'package:pos_subterminal_app/data/floor_table_cache_sqlite.dart';
import 'package:pos_subterminal_app/data/floor_table_repository.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/floor_table_model.dart';
import 'package:pos_subterminal_app/screens/dining_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/state/floor_plan_state.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode({
        'id': 7,
        'name': 'Waiter',
        'email': 'waiter@test.com',
        'business_id': '100',
        'role': 'staff',
      }),
    });

    ffi.sqfliteFfiInit();
    tempDir = await Directory.systemTemp.createTemp('sub_floor_sqlite_test_');
    SqliteFloorTableCache.directoryOverride = tempDir.path;
    FloorTableRepository.instance.cache = SqliteFloorTableCache();
    FloorPlanState.instance.resolveBusinessId = () async => '100';
    await FloorPlanState.instance.resetForTests();

    ProductRepository.instance.cache = InMemoryProductCache();
    ProductCatalog.instance.resolveBusinessId = () async => '100';
    await ProductCatalog.instance.resetForTests();
  });

  tearDown(() async {
    await FloorPlanState.instance.resetForTests();
    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    SqliteFloorTableCache.directoryOverride = null;
    await ProductCatalog.instance.resetForTests();
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'SqliteFloorTableCache persists floors/tables and syncTableStatusesOnLaunch hits /api/floors/statuses ONCE per launch',
    () async {
      // Seed SQLite first with initial layout.
      final writer = SqliteFloorTableCache();
      await writer.open();
      expect(writer.isPersistent, isTrue);
      await writer.replaceFloorPlan(
        businessId: '100',
        floors: const [FloorModel(id: 1, name: 'Ground Floor', tableCount: 2)],
        tables: const [
          TableModel(
            id: 101,
            floorId: 1,
            floorName: 'Ground Floor',
            tableName: 'Table 1',
            status: 'Available',
          ),
          TableModel(
            id: 102,
            floorId: 1,
            floorName: 'Ground Floor',
            tableName: 'Table 2',
            status: 'Available',
          ),
        ],
        syncedAt: DateTime.utc(2026, 1, 1),
      );

      // Reopen via repository (new instance pointing at same SQLite file).
      FloorTableRepository.instance.cache = SqliteFloorTableCache();

      var statusHits = 0;
      var fullFloorHits = 0;
      PosService.instance.client = MockClient((request) async {
        if (request.url.path == '/api/floors/statuses') {
          statusHits++;
          return http.Response(
            jsonEncode({
              'success': true,
              'floors': [
                {
                  'id': 1,
                  'name': 'Ground Floor',
                  'table_count': 2,
                  'tables': [
                    {
                      'id': 101,
                      'floor_id': 1,
                      'table_name': 'Table 1',
                      'status': 'Reserved',
                      'has_active_order': true,
                      'active_order_id': 501,
                      'active_order_number': 'KOT-501',
                    },
                    {
                      'id': 102,
                      'floor_id': 1,
                      'table_name': 'Table 2',
                      'status': 'Available',
                      'has_active_order': false,
                    },
                  ],
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/floors') {
          fullFloorHits++;
        }
        return http.Response('{}', 404);
      });

      final firstOk = await FloorPlanState.instance.syncTableStatusesOnLaunch();
      final secondOk = await FloorPlanState.instance.syncTableStatusesOnLaunch();
      expect(firstOk, isTrue);
      expect(secondOk, isTrue);
      expect(statusHits, 1);
      expect(fullFloorHits, 0);

      final t1 = FloorPlanState.instance.tableById(101);
      expect(t1?.isInKitchen, isTrue);
      expect(t1?.activeOrderNumber, 'KOT-501');

      // Placing order on Table 2 updates SQLite and survives fresh reload.
      await FloorPlanState.instance.onTableOrderPlaced(
        tableId: 102,
        orderId: 502,
        orderNumber: 'KOT-502',
      );
      FloorPlanState.instance.endSession();
      FloorTableRepository.instance.cache = SqliteFloorTableCache();
      await FloorPlanState.instance.ensureLoaded();
      expect(FloorPlanState.instance.tableById(102)?.status, 'Reserved');
      expect(FloorPlanState.instance.tableById(102)?.activeOrderNumber, 'KOT-502');
    },
  );

  testWidgets(
    'DiningScreen displays SQLite Grid View (Free/Reserved/Occupied), NO Pax or Floor Canvas, and submits KitchenIn only',
    (tester) async {
      // Use in-memory caches inside Flutter FakeAsync testWidgets zone so FFI
      // isolates cannot stall pumpAndSettle; SQLite FFI durability is verified above.
      FloorTableRepository.instance.cache = InMemoryFloorTableCache();
      await FloorPlanState.instance.resetForTests();

      await FloorPlanState.instance.applySyncedFloorPlan(
        floors: const [
          FloorModel(id: 1, name: 'Main Floor', tableCount: 3),
        ],
        tables: const [
          TableModel(
            id: 1,
            floorId: 1,
            floorName: 'Main Floor',
            tableName: 'T-Free',
            status: 'Available',
          ),
          TableModel(
            id: 2,
            floorId: 1,
            floorName: 'Main Floor',
            tableName: 'T-Res',
            status: 'Reserved',
          ),
          TableModel(
            id: 3,
            floorId: 1,
            floorName: 'Main Floor',
            tableName: 'T-Busy',
            status: 'Reserved',
            hasActiveOrder: true,
            activeOrderId: 90,
            activeOrderNumber: 'ORD-90',
          ),
        ],
      );

      final requests = <String>[];
      Map<String, dynamic>? orderPayload;

      PosService.instance.client = MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        if (request.url.path == '/api/floors') {
          return http.Response(
            jsonEncode({
              'success': true,
              'floors': [
                {'id': 1, 'name': 'Main Floor', 'table_count': 3},
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/tables') {
          return http.Response(
            jsonEncode({
              'success': true,
              'tables': [
                {
                  'id': 1,
                  'floor_id': 1,
                  'table_name': 'T-Free',
                  'status': 'Available',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/categories') {
          return http.Response(jsonEncode({'success': true, 'categories': []}), 200);
        }
        if (request.url.path == '/api/products') {
          return http.Response(
            jsonEncode({
              'success': true,
              'products': [
                {
                  'id': 50,
                  'name': 'Margherita',
                  'price': 200.0,
                  'status': 'Active',
                  'stock_status': 'InStock',
                  'product_type': 'normal',
                },
              ],
              'pagination': {'page': 1, 'totalPages': 1},
            }),
            200,
          );
        }
        if (request.url.path == '/api/products/sync-status') {
          return http.Response(
            jsonEncode({'success': true, 'sync_required': false}),
            200,
          );
        }
        if (request.url.path == '/api/orders' && request.method == 'GET') {
          return http.Response(
            jsonEncode({'success': true, 'orders': []}),
            200,
          );
        }
        if (request.url.path == '/api/orders' && request.method == 'POST') {
          orderPayload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'success': true, 'order_id': 777, 'order_number': 'KOT-777'}),
            200,
          );
        }
        if (request.url.path == '/api/tables/1/status') {
          return http.Response(jsonEncode({'success': true}), 200);
        }
        return http.Response('{"success": true}', 200);
      });

      await ProductCatalog.instance.ensureLoaded();

      await tester.pumpWidget(const MaterialApp(home: DiningScreen()));
      await tester.pumpAndSettle();

      // Grid View renders all three states; no Visual Floor Plan canvas or Pax UI.
      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);
      expect(find.text('Reserved'), findsOneWidget);
      expect(find.text('Occupied'), findsOneWidget);
      expect(find.textContaining('Pax'), findsNothing);

      // Tap T-Free -> opens OrderComposer immediately (no Pax dialog!).
      await tester.tap(find.text('T-Free'));
      await tester.pumpAndSettle();

      expect(find.text('Margherita'), findsOneWidget);

      await tester.tap(find.text('Margherita'));
      await tester.pumpAndSettle();
      expect(find.text('Kitchen In'), findsOneWidget);
      expect(find.text('Complete Order'), findsNothing);
      await tester.tap(find.text('Kitchen In'));
      await tester.pumpAndSettle();

      expect(orderPayload, isNotNull);
      expect(orderPayload!['order_type'], 'DineIn');
      expect(orderPayload!['order_status'], 'KitchenIn');
      expect(orderPayload!['table_id'], 1);
      // After placement, T-Free updates to Reserved/Occupied in SQLite state.
      expect(FloorPlanState.instance.tableById(1)?.status, 'Reserved');
    },
  );
}
