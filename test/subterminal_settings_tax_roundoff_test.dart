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
import 'package:pos_subterminal_app/models/tax_model.dart';
import 'package:pos_subterminal_app/screens/account_screen.dart';
import 'package:pos_subterminal_app/screens/order_composer_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/services/settings_service.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:pos_subterminal_app/utils/order_pricing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final gstGroup = {
    'id': 7,
    'name': 'GST 5%',
    'description': 'CGST + SGST',
    'status': 'Active',
    'total_percentage': 5.0,
    'taxes': [
      {'id': 1, 'name': 'CGST', 'percentage': 2.5, 'status': 'Active'},
      {'id': 2, 'name': 'SGST', 'percentage': 2.5, 'status': 'Active'},
    ],
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode({
        'id': 1,
        'business_id': '988',
        'username': 'waiter01',
        'email': 'waiter01@pos.test',
        'role': 'Staff',
      }),
    });
    SettingsService.instance.resetForTests();
    PosService.instance.client = http.Client();
    ProductRepository.instance.cache = InMemoryProductCache();
    ProductCatalog.instance.resolveBusinessId = () async => '988';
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
    await ProductCatalog.instance.resetForTests();
    await ProductRepository.instance.cache.open();
    await ProductRepository.instance.cache.replaceCatalog(
      businessId: '988',
      categories: const [CategoryModel(id: 1, name: 'Mains')],
      products: const [
        ProductModel(id: 1, name: 'Pasta Plate', categoryId: 1, price: 97.0),
        ProductModel(id: 2, name: 'Masala Chai', categoryId: 1, price: 100.0),
      ],
      syncedAt: DateTime.utc(2026, 12, 1),
    );
    await ProductCatalog.instance.ensureLoaded();
  });

  tearDown(() async {
    SettingsService.instance.resetForTests();
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
    await ProductCatalog.instance.resetForTests();
  });

  group('OrderPricing unit tests — Tax Group, Normal Tax & Round-Off', () {
    test('calculates Tax Group component breakdown and proportional items', () {
      final group = TaxGroupModel.fromJson(gstGroup);
      final pricing = OrderPricing.computeTotals(
        subtotal: 200.0,
        taxPercentage: 18.0, // ignored while Tax Group is active
        taxGroup: group,
        roundOffEnabled: true,
        roundOffType: 'Round Up',
        roundOffValue: 0.05,
        items: const [
          OrderPricingItem(productId: 1, lineSubtotal: 100.0),
          OrderPricingItem(productId: 2, lineSubtotal: 100.0),
        ],
      );

      expect(pricing.hasTaxGroup, isTrue);
      expect(pricing.taxGroupId, 7);
      expect(pricing.taxGroupName, 'GST 5%');
      expect(pricing.taxPercentage, 5.0);
      expect(pricing.taxAmount, 10.0);
      expect(pricing.taxBreakdown, hasLength(2));
      expect(pricing.taxBreakdown[0].name, 'CGST');
      expect(pricing.taxBreakdown[0].taxAmount, 5.0);
      expect(pricing.taxBreakdown[1].name, 'SGST');
      expect(pricing.taxBreakdown[1].taxAmount, 5.0);
      expect(pricing.itemTaxBreakdowns, hasLength(2));
      expect(pricing.originalAmount, 210.0);
      expect(pricing.payableAmount, 210.0);
    });

    test('falls back to Normal Tax when no active Tax Group is configured', () {
      final pricing = OrderPricing.computeTotals(
        subtotal: 100.0,
        taxPercentage: 8.5,
        taxGroup: null,
        roundOffEnabled: false,
      );

      expect(pricing.hasTaxGroup, isFalse);
      expect(pricing.taxGroupId, isNull);
      expect(pricing.taxPercentage, 8.5);
      expect(pricing.taxAmount, 8.5);
      expect(pricing.taxBreakdown, hasLength(1));
      expect(pricing.taxBreakdown.first.name, 'Tax');
      expect(pricing.taxBreakdown.first.isDefault, isTrue);
      expect(pricing.grandTotal, 108.5);
      expect(pricing.payableAmount, 108.5);
    });

    test('Round Off Up and Round Off Down match main POS step math (0.05, 0.10, 1.00)', () {
      // 97.00 + 12% normal tax = 108.64
      final up05 = OrderPricing.computeTotals(
        subtotal: 97.0,
        taxPercentage: 12.0,
        roundOffEnabled: true,
        roundOffType: 'Round Up',
        roundOffValue: 0.05,
      );
      expect(up05.originalAmount, 108.64);
      expect(up05.roundOffAmount, 0.01);
      expect(up05.payableAmount, 108.65);

      final up10 = OrderPricing.computeTotals(
        subtotal: 97.0,
        taxPercentage: 12.0,
        roundOffEnabled: true,
        roundOffType: 'Round Up',
        roundOffValue: 0.10,
      );
      expect(up10.roundOffAmount, 0.06);
      expect(up10.payableAmount, 108.70);

      final up100 = OrderPricing.computeTotals(
        subtotal: 97.0,
        taxPercentage: 12.0,
        roundOffEnabled: true,
        roundOffType: 'Round Up',
        roundOffValue: 1.00,
      );
      expect(up100.roundOffAmount, 0.36);
      expect(up100.payableAmount, 109.00);

      final down05 = OrderPricing.computeTotals(
        subtotal: 97.0,
        taxPercentage: 12.0,
        roundOffEnabled: true,
        roundOffType: 'Round Down',
        roundOffValue: 0.05,
      );
      expect(down05.roundOffAmount, -0.04);
      expect(down05.payableAmount, 108.60);

      final down100 = OrderPricing.computeTotals(
        subtotal: 97.0,
        taxPercentage: 12.0,
        roundOffEnabled: true,
        roundOffType: 'Round Down',
        roundOffValue: 1.00,
      );
      expect(down100.roundOffAmount, -0.64);
      expect(down100.payableAmount, 108.00);
    });
  });

  group('SettingsService sync & persistence tests', () {
    test('syncSettings downloads and persists Tax Group, Normal Tax, Round-Off, Floors, Tables & Payments', () async {
      PosService.instance.client = MockClient((request) async {
        expect(request.url.path, '/api/settings/sync');
        expect(request.url.queryParameters['business_id'], '988');
        expect(request.headers['X-Business-Id'], '988');
        return http.Response(
          jsonEncode({
            'success': true,
            'business_id': '988',
            'synced_at': '2026-12-02T09:00:00.000Z',
            'settings': {'view_orders_mode': 'common'},
            'tax_percentage': 12.0,
            'taxes': gstGroup['taxes'],
            'tax_groups': [gstGroup],
            'active_tax_group_id': 7,
            'active_tax_group': gstGroup,
            'round_off_enabled': true,
            'round_off_type': 'Round Down',
            'round_off_value': '0.10',
            'floors': [
              {'id': 1, 'name': 'Ground Floor', 'table_count': 4},
            ],
            'tables': [
              {
                'id': 11,
                'floor_id': 1,
                'floor_name': 'Ground Floor',
                'table_name': 'T1',
                'status': 'Available',
                'has_active_order': false,
              },
            ],
            'payment_methods': [
              {'id': 1, 'name': 'Cash'},
              {'id': 2, 'name': 'Card'},
            ],
            'lan_printers': [
              {'id': 3, 'printer_name': 'Kitchen LAN'},
            ],
          }),
          200,
        );
      });

      final res = await SettingsService.instance.syncSettings();
      expect(res['success'], isTrue);
      expect(res['tax'], 12.0);
      expect(res['taxGroupCount'], 1);
      expect((res['activeTaxGroup'] as TaxGroupModel?)?.name, 'GST 5%');
      expect(res['roundOffEnabled'], isTrue);
      expect(res['roundOffType'], 'Round Down');
      expect(res['roundOffValue'], 0.10);

      // Simulate restart: reset memory cache only, reload from SharedPreferences.
      SettingsService.instance.resetForTests();
      await SettingsService.instance.ensureLoaded(forceReload: true);

      expect(SettingsService.instance.taxPercentageSync, 12.0);
      expect(SettingsService.instance.getActiveTaxGroupSync()?.name, 'GST 5%');
      expect(SettingsService.instance.getActiveTaxGroupSync()?.taxes, hasLength(2));
      final ro = SettingsService.instance.getRoundOffSettingsSync();
      expect(ro.enabled, isTrue);
      expect(ro.type, 'Round Down');
      expect(ro.value, 0.10);
      expect(SettingsService.instance.cachedFloors, hasLength(1));
      expect(SettingsService.instance.cachedTables, hasLength(1));
      expect(SettingsService.instance.cachedPaymentMethods, hasLength(2));
    });

    test('syncSettings clears active Tax Group cleanly when backend switches to Normal Tax', () async {
      var mode = 'group';
      PosService.instance.client = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'success': true,
            'tax_percentage': 8.0,
            'taxes': gstGroup['taxes'],
            'tax_groups': [gstGroup],
            'active_tax_group_id': mode == 'group' ? 7 : null,
            'active_tax_group': mode == 'group' ? gstGroup : null,
            'round_off_enabled': false,
            'round_off_type': 'Round Up',
            'round_off_value': '0.05',
          }),
          200,
        );
      });

      await SettingsService.instance.syncSettings();
      expect(SettingsService.instance.getActiveTaxGroupSync()?.id, 7);

      mode = 'normal';
      await SettingsService.instance.syncSettings();
      expect(SettingsService.instance.getActiveTaxGroupSync(), isNull);
      expect(SettingsService.instance.taxPercentageSync, 8.0);
      expect(SettingsService.instance.getRoundOffSettingsSync().enabled, isFalse);
    });

    test('PosService.placeOrder applies synced Tax Group and Round-Off into API body', () async {
      Map<String, dynamic>? postedBody;
      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'tax_percentage': 12.0,
              'taxes': gstGroup['taxes'],
              'tax_groups': [gstGroup],
              'active_tax_group_id': 7,
              'active_tax_group': gstGroup,
              'round_off_enabled': true,
              'round_off_type': 'Round Up',
              'round_off_value': '0.10',
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/orders') && request.method == 'POST') {
          postedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'success': true, 'order_number': 'ORD-100'}),
            201,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      await SettingsService.instance.syncSettings();

      // Subtotal 97.00 * 5% GST Group = 101.85 -> Round Up 0.10 => 101.90 (+0.05)
      final orderRes = await PosService.instance.placeOrder(
        items: [
          CartItem(
            product: const ProductModel(id: 1, name: 'Pasta Plate', price: 97.0),
            quantity: 1,
          ),
        ],
        orderType: PosService.typeQuickSale,
        orderStatus: PosService.statusPending,
      );

      expect(orderRes['success'], isTrue);
      expect(postedBody, isNotNull);
      expect(postedBody!['subtotal'], 97.0);
      expect(postedBody!['tax_group_id'], 7);
      expect(postedBody!['tax_group_name'], 'GST 5%');
      expect(postedBody!['tax_percentage'], 5.0);
      expect(postedBody!['tax_amount'], 4.86); // 2.43 + 2.43
      expect(postedBody!['tax_breakdown'], hasLength(2));
      expect(postedBody!['original_amount'], 101.86);
      expect(postedBody!['round_off_amount'], 0.04);
      expect(postedBody!['payable_amount'], 101.90);
      expect(postedBody!['grand_total'], 101.90);
      expect(postedBody!['round_off_enabled'], isTrue);
      expect(postedBody!['round_off_type'], 'Round Up');
      expect(postedBody!['round_off_value'], 0.10);
    });
  });

  group('UI Widget tests — Account Sync Settings, Tax Group Display & Round-Off', () {
    testWidgets('AccountScreen displays Sync Settings option and updates synced chips on tap', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'synced_at': '2026-12-02T09:15:00.000Z',
              'tax_percentage': 5.0,
              'taxes': gstGroup['taxes'],
              'tax_groups': [gstGroup],
              'active_tax_group_id': 7,
              'active_tax_group': gstGroup,
              'round_off_enabled': true,
              'round_off_type': 'Round Down',
              'round_off_value': '0.10',
              'floors': [
                {'id': 1, 'name': 'Main Floor', 'table_count': 2},
              ],
              'tables': [
                {'id': 1, 'floor_id': 1, 'table_name': 'T1', 'status': 'Available'},
              ],
              'payment_methods': [
                {'id': 1, 'name': 'Cash'},
              ],
            }),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      await tester.pumpWidget(const MaterialApp(home: AccountScreen()));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('account_sync_settings_card')), findsOneWidget);
      final syncBtn = find.byKey(const Key('account_sync_settings_btn'));
      await tester.ensureVisible(syncBtn);
      await tester.pumpAndSettle();

      await tester.tap(syncBtn);
      await tester.pumpAndSettle();

      expect(find.text('Settings synced and saved locally.'), findsWidgets);
      expect(find.text('GST 5% (5%)'), findsOneWidget);
      expect(find.text('Round Down (0.10)'), findsOneWidget);
    });

    testWidgets('OrderComposerScreen displays synced Tax Group, component breakdown dialog, and Round Off Down', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'tax_percentage': 5.0,
              'taxes': gstGroup['taxes'],
              'tax_groups': [gstGroup],
              'active_tax_group_id': 7,
              'active_tax_group': gstGroup,
              'round_off_enabled': true,
              'round_off_type': 'Round Down',
              'round_off_value': '0.10',
            }),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      await SettingsService.instance.syncSettings();

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Quick Sale',
            subtitle: 'Walk-in',
            submitLabel: 'Place Order',
            onSubmit: (_, _) async => {'success': true},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Add Pasta Plate (97.00): 2.5% CGST (2.43) + 2.5% SGST (2.43) = 4.86 tax
      // Original total = 101.86; Round Down 0.10 => -0.06, Payable = 101.80
      await tester.tap(find.text('Pasta Plate'));
      await tester.pumpAndSettle();

      expect(find.text('· GST 5% (5%)'), findsOneWidget);
      expect(find.text('₹101.80'), findsOneWidget);

      // Open cart sheet to view Tax Group row & Round-Off breakdown
      await tester.tap(find.text('1 item'));
      await tester.pumpAndSettle();

      expect(find.text('GST 5% (5%)'), findsOneWidget);
      expect(find.text('Round-Off (Round Down)'), findsOneWidget);
      expect(find.text('-₹0.06'), findsOneWidget);
      expect(find.text('Payable Amount'), findsOneWidget);
      expect(find.text('₹101.80'), findsWidgets);

      // Tap Tax Group row to inspect CGST + SGST popup breakdown
      await tester.tap(find.byKey(const Key('cart_tax_group_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Tax Breakdown'), findsOneWidget);
      expect(find.text('CGST (2.5%)'), findsOneWidget);
      expect(find.text('SGST (2.5%)'), findsOneWidget);
      expect(find.text('₹2.43'), findsNWidgets(2));
      expect(find.text('Total Tax (5%)'), findsOneWidget);
      expect(find.text('₹4.86'), findsWidgets);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    });

    testWidgets('OrderComposerScreen displays Normal Tax fallback and Round Off Up when no Tax Group is active', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'tax_percentage': 12.0,
              'taxes': const [],
              'tax_groups': const [],
              'active_tax_group_id': null,
              'active_tax_group': null,
              'round_off_enabled': true,
              'round_off_type': 'Round Up',
              'round_off_value': '0.05',
            }),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      await SettingsService.instance.syncSettings();

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Quick Sale',
            subtitle: 'Walk-in',
            submitLabel: 'Place Order',
            onSubmit: (_, _) async => {'success': true},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Pasta Plate 97.00 * 12% = 11.64 tax => 108.64 original
      // Round Up 0.05 => +0.01, Payable = 108.65
      await tester.tap(find.text('Pasta Plate'));
      await tester.pumpAndSettle();

      expect(find.text('· Tax 12%'), findsOneWidget);
      expect(find.text('₹108.65'), findsOneWidget);

      await tester.tap(find.text('1 item'));
      await tester.pumpAndSettle();

      expect(find.text('Tax (12%)'), findsOneWidget);
      expect(find.byKey(const Key('cart_tax_group_btn')), findsNothing);
      expect(find.text('Round-Off (Round Up)'), findsOneWidget);
      expect(find.text('+₹0.01'), findsOneWidget);
      expect(find.text('Payable Amount'), findsOneWidget);
      expect(find.text('₹108.65'), findsWidgets);
    });

    testWidgets('OrderComposerScreen reacts live when SettingsService syncs and hides Round-Off when disabled', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      PosService.instance.client = MockClient((request) async {
        if (request.url.path.endsWith('/api/settings/sync')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'tax_percentage': 12.0,
              'taxes': const [],
              'tax_groups': const [],
              'active_tax_group_id': null,
              'active_tax_group': null,
              'round_off_enabled': false,
              'round_off_type': 'Round Up',
              'round_off_value': '0.05',
            }),
            200,
          );
        }
        return http.Response('{"success":false}', 404);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Quick Sale',
            subtitle: 'Walk-in',
            submitLabel: 'Place Order',
            onSubmit: (_, _) async => {'success': true},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially defaults to 5% Tax on Pasta Plate (97.00 + 4.85 = 101.85)
      await tester.tap(find.text('Pasta Plate'));
      await tester.pumpAndSettle();
      expect(find.text('· Tax 5%'), findsOneWidget);
      expect(find.text('₹101.85'), findsOneWidget);

      // Trigger syncSettings while composer is mounted
      await SettingsService.instance.syncSettings();
      await tester.pumpAndSettle();

      // Composer updates live to 12% Tax with Round-Off disabled (108.64)
      expect(find.text('· Tax 12%'), findsOneWidget);
      expect(find.text('₹108.64'), findsOneWidget);

      await tester.tap(find.text('1 item'));
      await tester.pumpAndSettle();
      expect(find.text('Tax (12%)'), findsOneWidget);
      expect(find.textContaining('Round-Off'), findsNothing);
      expect(find.text('Total'), findsOneWidget);
      expect(find.text('₹108.64'), findsWidgets);
    });
  });

  test('SettingsService syncSettings falls back cleanly to /api/settings + /api/taxes on 404', () async {
    PosService.instance.client = MockClient((request) async {
      final p = request.url.path;
      if (p.endsWith('/api/settings/sync')) {
        return http.Response('{"success":false}', 404);
      }
      if (p.endsWith('/api/settings')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'settings': {'tax_percentage': '6.0'},
            'round_off_enabled': true,
            'round_off_type': 'Round Down',
            'round_off_value': '0.05',
          }),
          200,
        );
      }
      if (p.endsWith('/api/taxes')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'taxes': gstGroup['taxes'],
            'tax_groups': [gstGroup],
            'active_tax_group_id': 7,
            'active_tax_group': gstGroup,
          }),
          200,
        );
      }
      if (p.endsWith('/api/floors')) {
        return http.Response(jsonEncode({'success': true, 'floors': []}), 200);
      }
      if (p.endsWith('/api/tables')) {
        return http.Response(jsonEncode({'success': true, 'tables': []}), 200);
      }
      if (p.endsWith('/api/payment-methods')) {
        return http.Response(
          jsonEncode({'success': true, 'payment_methods': []}),
          200,
        );
      }
      return http.Response('{"success":false}', 404);
    });

    final res = await SettingsService.instance.syncSettings();
    expect(res['success'], isTrue);
    expect(res['tax'], 6.0);
    expect(SettingsService.instance.getActiveTaxGroupSync()?.id, 7);
    expect(SettingsService.instance.getRoundOffSettingsSync().type, 'Round Down');
  });
}
