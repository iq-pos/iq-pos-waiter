import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/models/tax_model.dart';
import 'package:pos_subterminal_app/services/settings_service.dart';
import 'package:pos_subterminal_app/utils/order_pricing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final gstGroupJson = {
    'id': 7,
    'name': 'GST 5%',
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
        'business_id': 'B01',
        'location_id': 10,
        'username': 'waiter01',
        'role': 'Staff',
      }),
    });
    SettingsService.instance.resetForTests();
  });

  test('ProductModel parses and badges product tax fields with disabled default', () {
    final pOff = ProductModel.fromJson({
      'id': 1,
      'name': 'Burger',
      'price': 100.0,
    });
    expect(pOff.productTaxEnabled, isFalse);
    expect(pOff.productTaxBadgeLabel, isNull);

    final pOn = ProductModel.fromJson({
      'id': 2,
      'name': 'Cold Drink',
      'price': 50.0,
      'product_tax_enabled': 1,
      'product_tax_type': 'custom',
      'product_tax_name': 'Beverage Tax',
      'product_tax_percentage': 12.0,
    });
    expect(pOn.productTaxEnabled, isTrue);
    expect(pOn.productTaxBadgeLabel, 'Beverage Tax (12%)');
    expect(pOn.toJson()['product_tax_enabled'], 1);

    final cleared = pOn.copyWith(clearProductTax: true);
    expect(cleared.productTaxEnabled, isFalse);
    expect(cleared.productTaxPercentage, isNull);
  });

  test('SettingsService syncs product_based_tax_allowed, product_based_tax_enabled & tax_mode', () async {
    SettingsService.instance.client = MockClient((req) async {
      if (req.url.path.endsWith('/api/settings/sync')) {
        return http.Response(
          jsonEncode({
            'success': true,
            'tax_percentage': 5.0,
            'taxes': [
              {'id': 1, 'name': 'CGST', 'percentage': 2.5, 'status': 'Active'},
              {'id': 2, 'name': 'SGST', 'percentage': 2.5, 'status': 'Active'},
              {'id': 9, 'name': 'VAT', 'percentage': 18.0, 'status': 'Active'},
            ],
            'tax_groups': [gstGroupJson],
            'active_tax_group_id': 7,
            'active_tax_group': gstGroupJson,
            'product_based_tax_allowed': true,
            'product_based_tax_enabled': true,
            'tax_mode': 'tax_group_with_product_tax',
          }),
          200,
        );
      }
      return http.Response('{"success":false}', 404);
    });

    final res = await SettingsService.instance.syncSettings(
      businessId: 'B01',
      locationId: 10,
    );
    expect(res['success'], isTrue);
    expect(SettingsService.instance.productBasedTaxAllowedSync, isTrue);
    expect(SettingsService.instance.productBasedTaxEnabledSync, isTrue);
    expect(SettingsService.instance.taxModeSync, 'tax_group_with_product_tax');

    // Reload from SharedPreferences cleanly
    SettingsService.instance.resetForTests();
    await SettingsService.instance.ensureLoaded(forceReload: true);
    expect(SettingsService.instance.productBasedTaxAllowedSync, isTrue);
    expect(SettingsService.instance.productBasedTaxEnabledSync, isTrue);
    expect(SettingsService.instance.taxModeSync, 'tax_group_with_product_tax');
  });

  test('OrderPricing supports mixed Product-Based Tax + Global fallback without stacking', () {
    final gstGroup = TaxGroupModel.fromJson(gstGroupJson);
    const vatTax = TaxItemModel(id: 9, name: 'VAT', percentage: 18.0);

    final burger = ProductModel(id: 1, name: 'Burger', price: 100.0);
    final drink = ProductModel(
      id: 2,
      name: 'Drink',
      price: 100.0,
      productTaxEnabled: true,
      productTaxType: 'tax',
      productTaxId: 9,
      productTaxName: 'VAT',
      productTaxPercentage: 18.0,
    );
    final fruit = ProductModel(
      id: 3,
      name: 'Fruit',
      price: 100.0,
      productTaxEnabled: true,
      productTaxType: 'custom',
      productTaxName: 'Exempt',
      productTaxPercentage: 0.0,
    );

    final items = [burger, drink, fruit]
        .map(
          (p) => OrderPricingItem.fromProduct(
            p,
            lineSubtotal: p.price,
            productBasedTaxEnabled: true,
            availableTaxes: const [vatTax],
            availableTaxGroups: [gstGroup],
          ),
        )
        .toList();

    // Config 3: 300 gross - 30 (10% discount) = 270 -> 90 each
    // Burger: GST 5% of 90 = 4.50; Drink: VAT 18% of 90 = 16.20; Fruit: Exempt 0% = 0.00 -> Total tax = 20.70
    final cfg3 = OrderPricing.computeTotals(
      subtotal: 300.0,
      normalDiscountType: 'percentage',
      normalDiscountValue: 10.0,
      taxPercentage: 5.0,
      taxGroup: gstGroup,
      items: items,
      productBasedTaxEnabled: true,
    );
    expect(cfg3.taxAmount, 20.70);
    expect(cfg3.grandTotal, 290.70);
    expect(cfg3.hasProductWiseTax, isTrue);
    expect(cfg3.itemTaxBreakdowns[0].source, 'tax_group');
    expect(cfg3.itemTaxBreakdowns[1].source, 'product_wise');
    expect(cfg3.itemTaxBreakdowns[1].taxAmount, 16.20);
    expect(cfg3.itemTaxBreakdowns[2].source, 'product_wise');
    expect(cfg3.itemTaxBreakdowns[2].taxAmount, 0.0);

    // Config 1 when productBasedTaxEnabled = false: ignores product tax completely
    final cfg1 = OrderPricing.computeTotals(
      subtotal: 300.0,
      normalDiscountType: 'percentage',
      normalDiscountValue: 10.0,
      taxPercentage: 5.0,
      taxGroup: gstGroup,
      items: items,
      productBasedTaxEnabled: false,
    );
    expect(cfg1.taxAmount, 13.50);
    expect(cfg1.grandTotal, 283.50);
    expect(cfg1.hasProductWiseTax, isFalse);
  });
}
