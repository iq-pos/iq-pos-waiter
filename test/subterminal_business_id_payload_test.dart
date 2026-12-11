import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/services/auth_service.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';

String? _headerValue(Map<String, String> headers, String key) {
  final lower = key.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lower) return entry.value;
  }
  return null;
}

class _RecordedCall {
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final Map<String, dynamic>? body;

  const _RecordedCall({
    required this.method,
    required this.url,
    required this.headers,
    this.body,
  });
}

void main() {
  late List<_RecordedCall> recorded;
  late String expectedBizId;

  http.Client createValidatingClient() {
    return MockClient((request) async {
      Map<String, dynamic>? bodyJson;
      if (request.body.isNotEmpty) {
        final decoded = jsonDecode(request.body);
        if (decoded is Map<String, dynamic>) {
          bodyJson = decoded;
        }
      }
      recorded.add(
        _RecordedCall(
          method: request.method,
          url: request.url,
          headers: Map<String, String>.from(request.headers),
          body: bodyJson,
        ),
      );

      final headerBiz = _headerValue(request.headers, 'X-Business-Id');
      final queryBiz = request.url.queryParameters['business_id'];
      final bodyBiz = bodyJson?['business_id']?.toString();

      // Mirror pos_backend requireBusinessId middleware: 400 when missing,
      // and assert the tenant matches expectedBizId rather than '100'.
      final effectiveBiz = headerBiz ?? queryBiz ?? bodyBiz ?? '';
      if (effectiveBiz.isEmpty) {
        return http.Response(
          jsonEncode({
            'success': false,
            'message': 'business_id is required.',
            'error': 'MISSING_BUSINESS_ID',
          }),
          400,
        );
      }

      if (effectiveBiz != expectedBizId) {
        return http.Response(
          jsonEncode({
            'success': false,
            'message': "Unexpected business_id '$effectiveBiz'.",
          }),
          400,
        );
      }

      final path = request.url.path;
      if (path.endsWith('/api/terminals')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'terminals': [
              {
                'id': 42,
                'business_id': expectedBizId,
                'terminal_name': 'Waiter Handheld 1',
                'terminal_code': 'SUB-42',
                'terminal_type': 'Sub',
                'status': 'Active',
              },
            ],
          }),
          200,
        );
      }
      if (path.endsWith('/api/cash-float/status')) {
        return http.Response(
          jsonEncode({'success': true, 'isOpen': true}),
          200,
        );
      }
      if (path.endsWith('/api/categories')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'categories': [
              {'id': 1, 'name': 'Starters', 'status': 'Active'},
            ],
          }),
          200,
        );
      }
      if (path.endsWith('/api/products')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'products': [
              {
                'id': 10,
                'name': 'Masala Chai',
                'price': 30,
                'status': 'Active',
                'product_type': 'normal',
              },
            ],
            'pagination': {'total': 1, 'page': 1, 'limit': 500, 'totalPages': 1},
          }),
          200,
        );
      }
      if (path.endsWith('/api/products/sync-status')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'sync_required': true,
            'pending_count': 1,
            'pending_product_ids': [10],
          }),
          200,
        );
      }
      if (path.endsWith('/api/products/sync-delta')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'has_changes': true,
            'server_time': '2026-11-30T03:00:00Z',
            'upserted_products': [
              {
                'id': 10,
                'name': 'Masala Chai Updated',
                'price': 35,
                'status': 'Active',
                'product_type': 'normal',
              },
            ],
            'deleted_product_ids': [],
            'synced_product_ids': [10],
            'categories': [
              {'id': 1, 'name': 'Starters', 'status': 'Active'},
            ],
          }),
          200,
        );
      }
      if (path.endsWith('/api/products/sync-ack')) {
        return http.Response(jsonEncode({'success': true}), 200);
      }
      if (path.endsWith('/api/floors')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'floors': [
              {'id': 1, 'name': 'Main Floor', 'table_count': 2},
            ],
          }),
          200,
        );
      }
      if (path.endsWith('/api/tables')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'tables': [
              {
                'id': 7,
                'floor_id': 1,
                'table_name': 'T7',
                'status': 'Available',
                'has_active_order': false,
              },
            ],
          }),
          200,
        );
      }
      if (path.endsWith('/status') && path.contains('/api/tables/')) {
        return http.Response(jsonEncode({'success': true}), 200);
      }
      if (path.endsWith('/api/orders') && request.method == 'GET') {
        return http.Response(
          jsonEncode({'success': true, 'orders': []}),
          200,
        );
      }
      if (path.endsWith('/api/orders') && request.method == 'POST') {
        return http.Response(
          jsonEncode({'success': true, 'order_number': 'ORD-988-01'}),
          201,
        );
      }
      return http.Response('{"success":false}', 404);
    });
  }

  setUp(() async {
    recorded = [];
    expectedBizId = '988';
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'jwt-sub-988',
      AppConstants.prefUser: jsonEncode({
        'id': 12,
        'business_id': '988',
        'username': 'waiter988',
        'email': 'waiter@988.test',
        'role': 'Staff',
        'status': 'Active',
      }),
    });
    PosService.instance.client = createValidatingClient();
    await PosService.instance.selectTerminal(
      const TerminalModel(
        id: 42,
        businessId: '988',
        terminalName: 'Waiter Handheld 1',
        terminalCode: 'SUB-42',
        terminalType: 'Sub',
        status: 'Active',
      ),
    );
    ProductRepository.instance.cache = InMemoryProductCache();
  });

  tearDown(() async {
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
  });

  test(
    'every PosService endpoint sends signed-in business_id in headers, query, and payload',
    () async {
      final termRes = await PosService.instance.fetchSubTerminals();
      expect(termRes['success'], isTrue);

      final cashRes =
          await PosService.instance.checkCashRegisterStatus(terminalId: 42);
      expect(cashRes['requestSucceeded'], isTrue);
      expect(cashRes['isOpen'], isTrue);

      final catRes = await PosService.instance.fetchCategories();
      expect(catRes.failed, isFalse);
      expect(catRes.categories, hasLength(1));

      final prodRes = await PosService.instance.fetchProductPage();
      expect(prodRes.failed, isFalse);
      expect(prodRes.products, hasLength(1));

      final syncStatusRes = await PosService.instance.checkProductSyncStatus();
      expect(syncStatusRes['success'], isTrue);

      final syncDeltaRes = await PosService.instance.fetchProductSyncDelta();
      expect(syncDeltaRes['success'], isTrue);

      final ackOk = await PosService.instance.acknowledgeProductSync(
        productIds: [10],
        syncedBefore: '2026-11-30T03:00:00Z',
      );
      expect(ackOk, isTrue);

      final floors = await PosService.instance.fetchFloors();
      expect(floors, hasLength(1));

      final tables = await PosService.instance.fetchTables(floorId: 1);
      expect(tables, hasLength(1));

      final statusOk = await PosService.instance.setTableStatus(7, 'Reserved');
      expect(statusOk, isTrue);

      final activeOrder = await PosService.instance.fetchActiveOrderForTable(7);
      expect(activeOrder.available, isTrue);

      final orderRes = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: const ProductModel(id: 10, name: 'Masala Chai', price: 30),
            quantity: 2,
          ),
        ],
        orderType: PosService.typeDineIn,
        orderStatus: PosService.statusKitchenIn,
        floorId: 1,
        floorName: 'Main Floor',
        tableId: 7,
        tableName: 'T7',
      );
      expect(orderRes['success'], isTrue);

      expect(recorded, hasLength(12));
      for (final call in recorded) {
        expect(
          _headerValue(call.headers, 'X-Business-Id'),
          expectedBizId,
          reason: '${call.method} ${call.url.path} missing X-Business-Id header',
        );
        expect(
          _headerValue(call.headers, 'Authorization'),
          'Bearer jwt-sub-988',
          reason: '${call.method} ${call.url.path} missing Authorization header',
        );
        expect(
          call.url.queryParameters['business_id'],
          expectedBizId,
          reason: '${call.method} ${call.url.path} missing business_id query param',
        );
        if (call.method == 'POST' || call.method == 'PUT') {
          expect(
            call.body?['business_id'],
            expectedBizId,
            reason: '${call.method} ${call.url.path} missing business_id in body',
          );
        }
      }
    },
  );

  test(
    'falls back to selected terminal businessId when stored user lacks business_id',
    () async {
      expectedBizId = '742';
      SharedPreferences.setMockInitialValues({
        AppConstants.prefToken: 'jwt-sub-742',
        AppConstants.prefUser: jsonEncode({
          'id': 13,
          'business_id': '',
          'username': 'waiter742',
          'email': 'waiter@742.test',
          'role': 'Staff',
          'status': 'Active',
        }),
      });
      await PosService.instance.selectTerminal(
        const TerminalModel(
          id: 99,
          businessId: '742',
          terminalName: 'Bar Tablet',
          terminalCode: 'SUB-99',
          terminalType: 'Sub',
          status: 'Active',
        ),
      );

      final floors = await PosService.instance.fetchFloors();
      final tables = await PosService.instance.fetchTables();
      final cats = await PosService.instance.fetchCategories();

      expect(floors, hasLength(1));
      expect(tables, hasLength(1));
      expect(cats.failed, isFalse);
      expect(await AuthService.instance.getBusinessId(), isNull);

      expect(recorded, hasLength(3));
      for (final call in recorded) {
        expect(call.url.queryParameters['business_id'], '742');
        expect(_headerValue(call.headers, 'X-Business-Id'), '742');
      }
    },
  );

  test(
    'ProductRepository sync and syncDelta forward explicit businessId to API calls',
    () async {
      final fullSync = await ProductRepository.instance.sync(businessId: '988');
      expect(fullSync.success, isTrue);

      recorded.clear();
      final deltaSync =
          await ProductRepository.instance.syncDelta(businessId: '988');
      expect(deltaSync.success, isTrue);

      // delta fetch + sync-ack
      expect(recorded, hasLength(2));
      for (final call in recorded) {
        expect(call.url.queryParameters['business_id'], '988');
        expect(_headerValue(call.headers, 'X-Business-Id'), '988');
      }
      expect(recorded.last.body?['business_id'], '988');
    },
  );
}
