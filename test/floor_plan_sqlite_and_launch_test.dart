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
    'DiningScreen displays SQLite Grid View with table Pax capacity, prompts TablePaxSelectionDialog on tap, supports header edit, and sends pax in KitchenIn order',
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
            pax: 4,
          ),
          TableModel(
            id: 2,
            floorId: 1,
            floorName: 'Main Floor',
            tableName: 'T-Res',
            status: 'Reserved',
            pax: 0,
          ),
          TableModel(
            id: 3,
            floorId: 1,
            floorName: 'Main Floor',
            tableName: 'T-Busy',
            status: 'Reserved',
            pax: 6,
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
                  'pax': 4,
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
          final tableId = request.url.queryParameters['table_id'];
          if (tableId == '3') {
            return http.Response(
              jsonEncode({
                'success': true,
                'orders': [
                  {
                    'id': 90,
                    'order_number': 'ORD-90',
                    'table_id': 3,
                    'table_name': 'T-Busy',
                    'pax': 5,
                    'order_status': 'KitchenIn',
                    'order_type': 'DineIn',
                    'items': [
                      {
                        'product_id': 50,
                        'product_name': 'Margherita',
                        'price': 200.0,
                        'quantity': 1,
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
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

      // Grid View renders all three states plus table Pax capacity badges when > 0.
      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);
      expect(find.text('Reserved'), findsOneWidget);
      expect(find.text('Occupied'), findsOneWidget);
      expect(find.text('4 Pax'), findsOneWidget);
      expect(find.text('6 Pax'), findsOneWidget);
      expect(find.text('0 Pax'), findsNothing);

      // Tap Occupied table -> skips initial Pax dialog and opens with active order's pax.
      await tester.tap(find.text('T-Busy'));
      await tester.pumpAndSettle();
      expect(find.text('Select Pax Count'), findsNothing);
      expect(find.text('5 Pax'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      requests.clear();

      // Tap T-Free -> shows TablePaxSelectionDialog BEFORE hitting /api/orders.
      await tester.tap(find.text('T-Free'));
      await tester.pumpAndSettle();

      expect(find.text('Select Pax Count'), findsOneWidget);
      expect(find.text('Table Capacity: 4 Pax'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(requests.where((r) => r.contains('/api/orders')), isEmpty);

      // Test Cancel returns to DiningScreen without calling /api/orders.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Select Pax Count'), findsNothing);
      expect(requests.where((r) => r.contains('/api/orders')), isEmpty);

      // Open again, increment to 4 to verify max capacity warning, then back to 3 and Proceed.
      await tester.tap(find.text('T-Free'));
      await tester.pumpAndSettle();

      final plusBtn = find.byIcon(Icons.add_rounded);
      final minusBtn = find.byIcon(Icons.remove_rounded);
      await tester.tap(plusBtn); // 2
      await tester.tap(plusBtn); // 3
      await tester.tap(plusBtn); // 4
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
      expect(find.text('Only 4 pax allowed for this table'), findsOneWidget);

      await tester.tap(plusBtn); // clamped at 4
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);

      await tester.tap(minusBtn); // 3
      await tester.pumpAndSettle();
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Only 4 pax allowed for this table'), findsNothing);

      await tester.tap(find.text('Proceed'));
      await tester.pumpAndSettle();

      expect(find.text('Margherita'), findsOneWidget);
      expect(find.text('3 Pax'), findsOneWidget);

      // Edit Pax from OrderComposerScreen header chip: 3 -> 2.
      await tester.tap(find.byKey(const ValueKey('order_composer_pax_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Update Pax Count'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.remove_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update Pax'));
      await tester.pumpAndSettle();
      expect(find.text('2 Pax'), findsOneWidget);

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
      expect(orderPayload!['pax'], 2);
      // After placement, T-Free updates to Reserved/Occupied in SQLite state.
      expect(FloorPlanState.instance.tableById(1)?.status, 'Reserved');
    },
  );
}
