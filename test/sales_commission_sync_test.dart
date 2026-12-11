import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode({
        'id': 2,
        'business_id': '988',
        'username': 'waiter01',
        'email': 'waiter01@pos.test',
        'role': 'Staff',
      }),
    });
    SettingsService.instance.resetForTests();
    PosService.instance.client = http.Client();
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
  });

  tearDown(() async {
    SettingsService.instance.resetForTests();
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
  });

  test('Subterminal syncSettings persists sales_commission_enabled and placeOrder sends it', () async {
    bool serverCommissionEnabled = false;
    final sentPayloads = <Map<String, dynamic>>[];

    final mockClient = MockClient((req) async {
      if (req.url.path == AppConstants.syncSettingsEndpoint) {
        return http.Response(
          jsonEncode({
            'success': true,
            'business_id': '988',
            'tax_percentage': 0.0,
            'round_off_enabled': false,
            'sales_commission_enabled': serverCommissionEnabled,
            'is_commission_enabled': serverCommissionEnabled,
            'settings': {'tax_percentage': '0.00'},
            'floors': [],
            'tables': [],
            'payment_methods': [],
            'lan_printers': [],
          }),
          200,
        );
      }
      if (req.url.path == '/api/orders' && req.method == 'POST') {
        sentPayloads.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(jsonEncode({'success': true, 'order_id': 90}), 201);
      }
      return http.Response(jsonEncode({'success': false}), 404);
    });

    SettingsService.instance.client = mockClient;
    PosService.instance.client = mockClient;

    final item = CartItem(
      product: const ProductModel(id: 1, name: 'Pasta', categoryId: 1, price: 20.0),
      quantity: 1,
    );

    await SettingsService.instance.syncSettings(businessId: '988');
    expect(await SettingsService.instance.getSalesCommissionEnabled(), isFalse);
    await PosService.instance.placeOrder(
      items: [item],
      orderType: 'QuickSale',
      orderStatus: 'Completed',
      businessId: '988',
    );
    expect(sentPayloads.last['sales_commission_enabled'], isFalse);

    serverCommissionEnabled = true;
    await SettingsService.instance.syncSettings(businessId: '988');
    expect(await SettingsService.instance.getSalesCommissionEnabled(), isTrue);
    await PosService.instance.placeOrder(
      items: [item],
      orderType: 'QuickSale',
      orderStatus: 'Completed',
      businessId: '988',
    );
    expect(sentPayloads.last['sales_commission_enabled'], isTrue);
  });
}
