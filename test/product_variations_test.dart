import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_subterminal_app/data/product_cache_sqlite.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/utils/cart_signature.dart';
import 'package:pos_subterminal_app/widgets/variation_selection_dialog.dart';

ProductModel _buildShirt() {
  return ProductModel.fromJson({
    'id': 601,
    'name': 'Subterminal Polo',
    'price': 25.0,
    'sku': 'SUB-POLO',
    'category_id': 2,
    'category_name': 'Apparel',
    'product_type': 'normal',
    'status': 'Active',
    'stock_status': 'InStock',
    'has_variations': 1,
    'variation_attributes': [
      {
        'id': 1,
        'name': 'Size',
        'options': [
          {'attribute_id': 1, 'option_id': 11, 'option_name': 'Small'},
          {'attribute_id': 1, 'option_id': 12, 'option_name': 'Medium'},
        ],
      },
      {
        'id': 2,
        'name': 'Colour',
        'options': [
          {'attribute_id': 2, 'option_id': 21, 'option_name': 'Black', 'color_hex': '#000000'},
          {'attribute_id': 2, 'option_id': 22, 'option_name': 'Red', 'color_hex': '#DC2626'},
        ],
      },
    ],
    'variations': [
      {
        'id': 2001,
        'product_id': 601,
        'variation_key': '1:11|2:21',
        'combination_label': 'Small - Black',
        'sku': 'SUB-S-BLK',
        'barcode': 'PV06010001',
        'price': 22.0,
        'track_stock': 1,
        'stock': 8,
        'stock_status': 'InStock',
        'status': 'Active',
        'is_default': 1,
        'options': [
          {'attribute_id': 1, 'attribute_name': 'Size', 'option_id': 11, 'option_name': 'Small'},
          {'attribute_id': 2, 'attribute_name': 'Colour', 'option_id': 21, 'option_name': 'Black'},
        ],
      },
      {
        'id': 2002,
        'product_id': 601,
        'variation_key': '1:12|2:22',
        'combination_label': 'Medium - Red',
        'sku': 'SUB-M-RED',
        'barcode': 'PV06010002',
        'price': 26.0,
        'track_stock': 1,
        'stock': 4,
        'stock_status': 'InStock',
        'status': 'Active',
        'is_default': 0,
        'options': [
          {'attribute_id': 1, 'attribute_name': 'Size', 'option_id': 12, 'option_name': 'Medium'},
          {'attribute_id': 2, 'attribute_name': 'Colour', 'option_id': 22, 'option_name': 'Red'},
        ],
      },
    ],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Subterminal CartItem & signature serialize variation fields cleanly', () {
    final p = _buildShirt();
    final v1 = p.variations[0];
    final v2 = p.variations[1];

    final c1 = CartItem(product: p, selectedVariation: v1);
    final c2 = CartItem(product: p, selectedVariation: v2);

    expect(c1.signature, isNot(c2.signature));
    expect(c1.formattedName, 'Subterminal Polo (Small - Black)');
    expect(c1.unitPrice, 22.0);
    expect(c1.toOrderItem()['variation_id'], 2001);
    expect(c1.toOrderItem()['variation_sku'], 'SUB-S-BLK');
    expect(c2.toOrderItem()['variation_id'], 2002);
    expect(cartSignatureV2(product: p, unitPrice: 22.0, variationId: 2001),
        isNot(cartSignatureV2(product: p, unitPrice: 22.0)));
  });

  test('Subterminal SqliteProductCache v11 resolves variation SKU/barcode first', () async {
    final dir = Directory.systemTemp.createTempSync('sub_var_test_');
    final prev = SqliteProductCache.directoryOverride;
    SqliteProductCache.directoryOverride = dir.path;
    final sqlite = SqliteProductCache();

    try {
      final p = _buildShirt();
      await sqlite.replaceCatalog(
        businessId: 'SUB_BIZ',
        locationId: 3,
        products: [p],
        categories: [CategoryModel(id: 2, name: 'Apparel')],
        syncedAt: DateTime.now(),
      );

      final hit = await sqlite.findScanMatchByCode('SUB_BIZ', 'PV06010002', locationId: 3);
      expect(hit, isNotNull);
      expect(hit!.product.id, 601);
      expect(hit.matchedVariation?.id, 2002);
      expect(hit.matchedVariation?.combinationLabel, 'Medium - Red');
      await sqlite.close();
    } finally {
      SqliteProductCache.directoryOverride = prev;
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('Subterminal VariationSelectionDialog lets staff pick combination', (tester) async {
    final p = _buildShirt();
    ProductVariationModel? chosen;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                chosen = await VariationSelectionDialog.show(
                  ctx,
                  product: p,
                  formatCurrency: (v) => '\$${v.toStringAsFixed(2)}',
                );
              },
              child: const Text('Pick'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Pick'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Medium'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Red'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add Variation'));
    await tester.pumpAndSettle();

    expect(chosen, isNotNull);
    expect(chosen!.id, 2002);
    expect(chosen!.sku, 'SUB-M-RED');
  });
}
