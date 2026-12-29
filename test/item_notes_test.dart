import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/utils/cart_signature.dart';
import 'package:pos_subterminal_app/utils/kitchen_delta.dart';
import 'package:pos_subterminal_app/widgets/cart_item_note_dialog.dart';

void main() {
  test('Waiter cartSignature and kitchenItemKey preserve legacy format and separate notes', () {
    final prod = ProductModel(id: 10, name: 'Orange Juice', price: 20.0);
    expect(cartSignature(prod, const [], 20.0), equals('10||20.00'));
    expect(
      cartSignature(prod, const [], 20.0, notes: 'Less Sugar'),
      equals('10||20.00|N:Less Sugar'),
    );
    expect(kitchenItemKey(10, 'Orange Juice', 20.0), equals('10|Orange Juice|20.00'));
    expect(
      kitchenItemKey(10, 'Orange Juice', 20.0, notes: 'No Ice'),
      equals('10|Orange Juice|20.00|note:No Ice'),
    );
  });

  test('Waiter CartItem includes notes in signature, kitchenKey, and toOrderItem', () {
    final prod = ProductModel(id: 10, name: 'Orange Juice', price: 20.0);
    final plain = CartItem(product: prod, quantity: 1);
    final noted = CartItem(product: prod, quantity: 1, notes: '  Less Sugar  ');

    expect(plain.toOrderItem().containsKey('notes'), isFalse);
    expect(noted.toOrderItem()['notes'], equals('Less Sugar'));
    expect(noted.signature, isNot(equals(plain.signature)));
    expect(noted.kitchenKey, isNot(equals(plain.kitchenKey)));
  });

  testWidgets('Waiter showItemNoteDialog toggles quick chips and saves on Done', (tester) async {
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                saved = await showItemNoteDialog(
                  context,
                  productName: 'Orange Juice',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Less Sugar'));
    await tester.tap(find.text('No Ice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(saved, equals('Less Sugar, No Ice'));
  });
}
