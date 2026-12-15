import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/floor_table_cache.dart';
import 'package:pos_subterminal_app/data/floor_table_repository.dart';
import 'package:pos_subterminal_app/data/offline_order_sqlite.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/screens/dining_screen.dart';
import 'package:pos_subterminal_app/services/app_mode_controller.dart';
import 'package:pos_subterminal_app/services/floor_table_service.dart';
import 'package:pos_subterminal_app/services/offline_sync_service.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/services/settings_service.dart';
import 'package:pos_subterminal_app/state/floor_plan_state.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:pos_subterminal_app/utils/api_error_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    ffi.sqfliteFfiInit();
    tempDir = await Directory.systemTemp.createTemp('sub_offline_mode_test_');
    OfflineOrderSqlite.directoryOverride = tempDir.path;
    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    FloorPlanState.instance.resolveBusinessId = () async => '100';
    FloorPlanState.instance.resolveLocationId = () async => 10;
    await FloorPlanState.instance.resetForTests();

    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'sub-token',
      AppConstants.prefUser: jsonEncode({
        'id': 8,
        'username': 'waiter1',
        'email': 'waiter@test.com',
        'business_id': '100',
        'role': 'Staff',
      }),
      AppConstants.prefTerminal: jsonEncode({
        'id': 3,
        'business_id': '100',
        'terminal_name': 'Waiter 1',
        'terminal_code': 'SUB-1',
        'terminal_type': 'Sub',
        'status': 'Active',
        'location_id': 10,
      }),
      AppConstants.prefLocationId: 10,
    });
    await OfflineOrderSqlite.instance.clear();
    await PosService.instance.loadStoredTerminal();
    await AppModeController.instance.init();
    await AppModeController.instance.setOfflineMode();
  });

  tearDown(() async {
    OfflineSyncService.instance.client = http.Client();
    await AppModeController.instance.setOnlineMode();
    await FloorPlanState.instance.resetForTests();
    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    await OfflineOrderSqlite.instance.clear();
    await OfflineOrderSqlite.instance.close();
    OfflineOrderSqlite.directoryOverride = null;
    try {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  test('Sub-Terminal Offline Mode saves Quick Sale to SQLite and blocks Dine-In API calls', () async {
    PosService.instance.client = MockClient((_) async => throw StateError('No HTTP allowed offline'));

    final cashRes = await PosService.instance.checkCashRegisterStatus(terminalId: 3, locationId: 10);
    expect(cashRes['requestSucceeded'], true);
    expect(cashRes['isOpen'], true);

    final quickRes = await PosService.instance.placeOrder(
      items: [
        CartItem(
          product: ProductModel(
            id: 42,
            name: 'Iced Coffee',
            price: 6.5,
            categoryId: 1,
            categoryName: 'Drinks',
          ),
          quantity: 2,
        ),
      ],
      orderType: PosService.typeQuickSale,
      orderStatus: PosService.statusPending,
      customerName: 'Alex',
    );
    expect(quickRes['success'], true);
    expect(quickRes['offline'], true);
    expect(quickRes['order_number'].toString(), startsWith('OFF-S3-'));

    final history = await OfflineOrderSqlite.instance.getOfflineOrdersHistory(businessId: '100');
    expect(history['total'], 1);

    final dineRes = await PosService.instance.placeOrder(
      items: [
        CartItem(
          product: ProductModel(
            id: 42,
            name: 'Iced Coffee',
            price: 6.5,
            categoryId: 1,
            categoryName: 'Drinks',
          ),
          quantity: 1,
        ),
      ],
      orderType: PosService.typeDineIn,
      orderStatus: PosService.statusKitchenIn,
      tableId: 5,
      tableName: 'Table 5',
    );
    expect(dineRes['success'], false);
  });

  testWidgets('Clicking a Dine-In table in Sub-Terminal Offline Mode shows Dine-In Not Available dialog', (tester) async {
    await FloorPlanState.instance.applySyncedFloorPlan(
      floors: [
        const FloorModel(id: 1, name: 'Main Hall'),
      ],
      tables: [
        TableModel(
          id: 1,
          floorId: 1,
          floorName: 'Main Hall',
          tableName: 'Table 1',
          status: 'Available',
          businessId: '100',
        ),
      ],
    );

    await tester.pumpWidget(const MaterialApp(home: DiningScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Table 1'));
    await tester.pumpAndSettle();

    expect(find.text('Dine-In Not Available'), findsOneWidget);
    expect(
      find.textContaining('Primary POS Offline Mode does not support Dine-In ordering from Sub-Terminals.'),
      findsOneWidget,
    );
    expect(find.textContaining('Please switch to Online Mode to use Dine-In functionality.'), findsOneWidget);
  });

  group('Strict Mode-Based Execution Acceptance Matrix (Sub-Terminal)', () {
    test('Offline Mode blocks all HTTP APIs across PosService, SettingsService, ProductCatalog & FloorPlanState', () async {
      int httpCalls = 0;
      final strictNoHttp = MockClient((req) async {
        httpCalls++;
        throw StateError('HTTP ${req.method} ${req.url} forbidden in Sub-Terminal Offline Mode');
      });

      PosService.instance.client = strictNoHttp;
      SettingsService.instance.client = strictNoHttp;
      FloorTableService.instance.client = strictNoHttp;
      ProductRepository.instance.cache = InMemoryProductCache();
      ProductCatalog.instance.resolveBusinessId = () async => '100';
      ProductCatalog.instance.resolveLocationId = () async => 10;

      await ProductCatalog.instance.ensureLoaded();
      expect(await ProductCatalog.instance.refresh(forceFull: true), false);
      expect(await ProductCatalog.instance.syncPendingUpdates(), false);
      await FloorPlanState.instance.ensureLoaded();

      final settingsRes = await SettingsService.instance.syncSettings();
      expect(settingsRes['success'], false);
      expect(settingsRes['offline_mode'], true);

      final syncStatus = await PosService.instance.checkProductSyncStatus();
      expect(syncStatus['sync_required'], false);
      expect(syncStatus['offline_mode'], true);

      expect(await FloorTableService.instance.getFloors(forceApi: true), containsPair('success', true));
      expect(httpCalls, 0);
      expect(AppModeController.instance.isOfflineMode, isTrue);
    });

    test('Online Mode + Internet Unavailable: NO SQLite fallback, stays Online, exact connectivity message, preserves 4xx vs 5xx', () async {
      await AppModeController.instance.setOnlineMode();
      expect(AppModeController.instance.isOnlineMode, isTrue);

      final offlineClient = MockClient((_) async {
        throw const SocketException('Network unreachable');
      });
      PosService.instance.client = offlineClient;
      FloorTableService.instance.client = offlineClient;

      final beforeCount = (await OfflineOrderSqlite.instance.getOfflineOrdersHistory(businessId: '100'))['total'];

      final orderRes = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: ProductModel(
              id: 42,
              name: 'Iced Coffee',
              price: 6.5,
              categoryId: 1,
              categoryName: 'Drinks',
            ),
            quantity: 1,
          ),
        ],
        orderType: PosService.typeQuickSale,
        orderStatus: PosService.statusPending,
      );
      expect(orderRes['success'], false);
      expect(orderRes['offline'], true);
      expect(
        orderRes['message'],
        'Something Went Wrong. Check your Internet Connectivity and try again.',
      );
      expect(AppModeController.instance.isOnlineMode, isTrue);

      // Must NOT save any offline order in Online Mode!
      final afterCount = (await OfflineOrderSqlite.instance.getOfflineOrdersHistory(businessId: '100'))['total'];
      expect(afterCount, beforeCount);

      final tableRes = await PosService.instance.fetchActiveOrderForTable(1);
      expect(tableRes.available, false);
      expect(
        tableRes.errorMessage,
        'Something Went Wrong. Check your Internet Connectivity and try again.',
      );

      final floorsRes = await FloorTableService.instance.getFloors(forceApi: true);
      expect(floorsRes['success'], false);
      expect(
        floorsRes['message'],
        'Something Went Wrong. Check your Internet Connectivity and try again.',
      );

      // 4xx backend validation message must be preserved intact
      PosService.instance.client = MockClient((_) async => http.Response(
            jsonEncode({'success': false, 'message': 'Kitchen shift is closed on server.'}),
            409,
          ));
      final res409 = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: ProductModel(
              id: 42,
              name: 'Iced Coffee',
              price: 6.5,
              categoryId: 1,
              categoryName: 'Drinks',
            ),
            quantity: 1,
          ),
        ],
        orderType: PosService.typeQuickSale,
        orderStatus: PosService.statusPending,
      );
      expect(res409['success'], false);
      expect(res409['message'], 'Kitchen shift is closed on server.');

      // 5xx server error must show non-connectivity message
      PosService.instance.client = MockClient((_) async => http.Response('<html>502 Bad Gateway</html>', 502));
      final res502 = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: ProductModel(
              id: 42,
              name: 'Iced Coffee',
              price: 6.5,
              categoryId: 1,
              categoryName: 'Drinks',
            ),
            quantity: 1,
          ),
        ],
        orderType: PosService.typeQuickSale,
        orderStatus: PosService.statusPending,
      );
      expect(res502['success'], false);
      expect(res502['offline'], false);
      expect(res502['message'], ApiErrorHelper.somethingWentWrongMessage);
      expect(res502['message'], isNot(ApiErrorHelper.internetUnavailableMessage));
    });

    test('synchronizeAndSwitchOnline accepts backend /api/health {success: true, status: OK} payload', () async {
      await AppModeController.instance.setOfflineMode();
      await OfflineOrderSqlite.instance.saveOfflineQuickSaleOrder({
        'client_order_uuid': 'sub-health-uuid-1',
        'order_number': 'OFF-S3-9001',
        'offline_order_number': 'OFF-S3-9001',
        'business_id': '100',
        'location_id': 10,
        'terminal_id': 3,
        'order_type': 'QuickSale',
        'order_status': 'Completed',
        'grand_total': 6.5,
        'items': [
          {'product_id': 42, 'product_name': 'Iced Coffee', 'price': 6.5, 'quantity': 1},
        ],
      });

      OfflineSyncService.instance.client = MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('/api/health')) {
          return http.Response(
            jsonEncode({'success': true, 'status': 'OK', 'timestamp': '2026-12-11T01:50:00.000Z'}),
            200,
          );
        }
        if (path.endsWith('/api/orders/sync-batch')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'results': [
                {
                  'client_order_uuid': 'sub-health-uuid-1',
                  'status': 'synced',
                  'server_order_id': 8001,
                  'order_number': 'OFF-S3-9001',
                },
              ],
            }),
            200,
          );
        }
        if (path.endsWith('/api/orders/verify-sync')) {
          return http.Response(
            jsonEncode({'success': true, 'verified': true, 'missing_order_uuids': []}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': true}), 200);
      });

      final report = await OfflineSyncService.instance.synchronizeAndSwitchOnline();
      expect(report.reachedServer, isTrue);
      expect(report.switchedToOnline, isTrue);
      expect(report.syncedCount, 1);
      expect(AppModeController.instance.isOnlineMode, isTrue);

      OfflineSyncService.instance.client = MockClient(
        (_) async => http.Response(jsonEncode({'success': false}), 500),
      );
      expect(await OfflineSyncService.instance.checkBackendHealth(), isFalse);
      OfflineSyncService.instance.client = http.Client();
    });
  });
}
