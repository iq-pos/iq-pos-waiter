import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/screens/account_screen.dart';
import 'package:pos_subterminal_app/screens/dining_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:pos_subterminal_app/widgets/refresh_products_button.dart';

final _user = UserModel(
  id: 1,
  businessId: '100',
  username: 'Test Waiter',
  email: 'waiter@example.com',
  role: 'Staff',
);

late List<Uri> _recordedRequests;

http.Client _createMockClient() {
  return MockClient((request) async {
    _recordedRequests.add(request.url);
    final path = request.url.path;

    if (path.contains('/api/floors')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'floors': [
            {'id': 1, 'name': 'Ground Floor', 'status': 'Active'},
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path.contains('/api/tables')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'tables': [
            {
              'id': 101,
              'table_name': 'T-01',
              'floor_id': 1,
              'status': 'Active',
              'is_active': true,
              'seating_capacity': 4,
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path.contains('/api/categories')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'categories': [
            {'id': 1, 'name': 'Starters', 'status': 'Active'},
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path.contains('/api/products')) {
      return http.Response(
        jsonEncode({
          'success': true,
          'products': [
            {
              'id': 10,
              'name': 'Spring Rolls',
              'price': 150,
              'status': 'Active',
              'product_type': 'normal',
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }

    return http.Response('{"success":false}', 404);
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUp(() async {
    _recordedRequests = [];
    final client = _createMockClient();
    PosService.instance.client = client;

    final inMemoryCache = InMemoryProductCache();
    ProductRepository.instance.cache = inMemoryCache;

    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode(_user.toJson()),
    });

    await ProductCatalog.instance.resetForTests();
  });

  group('Subterminal Refresh Behavior Separation Tests', () {
    testWidgets(
        'Table section refresh calls only Table + Floor APIs and does NOT call Product Update API',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: DiningScreen(),
        ),
      );
      await _settle(tester);

      // Verify initial load fetched floors and tables
      expect(_recordedRequests.any((u) => u.path.contains('/api/floors')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/tables')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/products')), isFalse);

      _recordedRequests.clear();

      // Tap the card-style Table Refresh button
      final refreshBtn = find.widgetWithText(InkWell, 'Refresh');
      expect(refreshBtn, findsOneWidget);
      await tester.tap(refreshBtn);
      await _settle(tester);

      // Verify Table + Floor APIs were called, and NO product/category APIs were called
      expect(_recordedRequests.any((u) => u.path.contains('/api/floors')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/tables')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/products')), isFalse);
      expect(_recordedRequests.any((u) => u.path.contains('/api/categories')), isFalse);
    });

    testWidgets(
        'Account section refresh calls only Product Update API and does NOT call Table/Floor APIs',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: AccountScreen(),
        ),
      );
      await _settle(tester);

      // Product sync card and AppBar refresh button exist in Account section
      expect(find.text('Product Catalogue'), findsOneWidget);
      expect(find.byType(RefreshProductsButton), findsWidgets);

      _recordedRequests.clear();

      // Tap the refresh button on the Product Catalogue card
      await tester.tap(find.byType(RefreshProductsButton).last);
      await _settle(tester);

      // Verify Product and Category APIs were called, and NO Floor/Table APIs were called
      expect(_recordedRequests.any((u) => u.path.contains('/api/products')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/categories')), isTrue);
      expect(_recordedRequests.any((u) => u.path.contains('/api/floors')), isFalse);
      expect(_recordedRequests.any((u) => u.path.contains('/api/tables')), isFalse);
    });
  });
}
