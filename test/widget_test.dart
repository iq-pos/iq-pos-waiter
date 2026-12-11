import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/main.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/screens/login_screen.dart';
import 'package:pos_subterminal_app/screens/order_composer_screen.dart';
import 'package:pos_subterminal_app/screens/terminal_selection_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';

/// A catalogue with one of each product type, shaped exactly like the
/// /api/products response (which always sends both `modifiers` and
/// `combo_items`, empty for the types that do not use them).
final _catalogueProducts = {
  'success': true,
  'products': [
    {
      'id': 21,
      'name': 'Family Meal Combo',
      'price': 899,
      'status': 'Active',
      'product_type': 'combo',
      'modifiers': [],
      'combo_items': [
        {'id': 6, 'name': 'Butter Chicken', 'price': 320},
        {'id': 7, 'name': 'Butter Naan', 'price': 60},
      ],
    },
    {
      'id': 11,
      'name': 'Margherita Pizza',
      'price': 250,
      'status': 'Active',
      'product_type': 'modifier',
      'combo_items': [],
      'modifiers': [
        {'id': 1, 'product_id': 11, 'name': 'Extra cheese', 'price': '30.00'},
        {'id': 2, 'product_id': 11, 'name': 'Olives', 'price': '20.00'},
      ],
    },
    {
      'id': 4,
      'name': 'Masala Dosa',
      'price': 120,
      'status': 'Active',
      'product_type': 'normal',
      'modifiers': [],
      'combo_items': [],
    },
    {
      'id': 5,
      'name': 'Sold Out Special',
      'price': 150,
      'status': 'Active',
      'stock_status': 'OutOfStock',
      'product_type': 'normal',
      'modifiers': [],
      'combo_items': [],
    },
  ],
};

final _catalogueCategories = {
  'success': true,
  'categories': [
    {'id': 2, 'name': 'Main Course', 'status': 'Active'},
  ],
};

void _useCatalogueStub() {
  PosService.instance.client = MockClient((request) async {
    final path = request.url.path;
    if (path.contains('/api/categories')) {
      return http.Response(jsonEncode(_catalogueCategories), 200,
          headers: {'content-type': 'application/json'});
    }
    if (path.contains('/api/products')) {
      return http.Response(jsonEncode(_catalogueProducts), 200,
          headers: {'content-type': 'application/json'});
    }
    return http.Response('{"success":false}', 404);
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('starts at login when there is no session',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MobilePosApp(initialRoute: '/login'));
    await tester.pump();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    // There is deliberately no registration path in the mobile app.
    expect(find.textContaining('Create Account'), findsNothing);
  });

  testWidgets('a signed-in session with no terminal lands on the picker',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MobilePosApp(initialRoute: '/terminal'));
    await tester.pump();

    expect(find.byType(TerminalSelectionScreen), findsOneWidget);
    expect(find.text('Select Terminal'), findsOneWidget);
  });

  group('CartItem', () {
    const product = ProductModel(id: 7, name: 'Masala Dosa', price: 120);

    test('line total multiplies price by quantity', () {
      final item = CartItem(product: product, quantity: 3);
      expect(item.lineTotal, 360);
    });

    test('order payload carries the fields the API expects', () {
      final payload = CartItem(product: product, quantity: 2).toOrderItem();
      expect(payload['product_id'], 7);
      expect(payload['product_name'], 'Masala Dosa');
      expect(payload['quantity'], 2);
      expect(payload['price'], 120);
    });
  });

  group('CartItem with modifiers', () {
    const cheese = ProductModifierModel(name: 'Extra cheese', price: 30);
    const olives = ProductModifierModel(name: 'Olives', price: 20);

    const pizza = ProductModel(
      id: 11,
      name: 'Margherita',
      price: 250,
      productType: 'modifier',
      modifiers: [cheese, olives],
    );

    test('extras are added on top of the base price', () {
      final item = CartItem(
        product: pizza,
        selectedModifiers: const [cheese, olives],
      );
      expect(item.unitPrice, 300);
    });

    test('the same extra taken twice is charged twice', () {
      final item = CartItem(
        product: pizza,
        selectedModifiers: const [cheese, cheese],
      );
      expect(item.unitPrice, 310);
      expect(item.modifierCounts, {'Extra cheese': 2});
    });

    test('quantity multiplies the customised unit price', () {
      final item = CartItem(
        product: pizza,
        quantity: 3,
        selectedModifiers: const [cheese],
      );
      expect(item.lineTotal, 840); // (250 + 30) * 3
    });

    test('extras print as bullet sub-lines under the product name', () {
      final payload = CartItem(
        product: pizza,
        selectedModifiers: const [cheese, cheese, olives],
      ).toOrderItem();

      expect(payload['product_name'],
          'Margherita\n• Extra cheese (x2)\n• Olives');
      expect(payload['price'], 330); // 250 + 30*2 + 20
    });

    test('a customised item with no extras chosen is just the base', () {
      final payload = CartItem(product: pizza).toOrderItem();
      expect(payload['product_name'], 'Margherita');
      expect(payload['price'], 250);
    });
  });

  group('CartItem with a combo', () {
    const combo = ProductModel(
      id: 21,
      name: 'Family Meal',
      price: 899,
      productType: 'combo',
      comboItems: [
        ProductModel(id: 1, name: 'Butter Chicken', price: 320),
        ProductModel(id: 2, name: 'Butter Naan', price: 60),
        ProductModel(id: 3, name: 'Sweet Lassi', price: 80),
      ],
    );

    test('a combo is charged its bundle price, not the sum of its parts', () {
      expect(CartItem(product: combo).unitPrice, 899);
    });

    test('bundled items print as ">" sub-lines', () {
      final payload = CartItem(product: combo, quantity: 2).toOrderItem();

      expect(
        payload['product_name'],
        'Family Meal\n> Butter Chicken\n> Butter Naan\n> Sweet Lassi',
      );
      expect(payload['price'], 899);
      expect(payload['quantity'], 2);
    });
  });

  group('order composer — combos and modifiers', () {
    List<CartItem>? submitted;

    Future<void> mountComposer(WidgetTester tester) async {
      _useCatalogueStub();
      submitted = null;

      // A phone-shaped surface. The default 800x600 is too short for the
      // second row of the product grid, and GridView does not build tiles it
      // cannot show — they would be untappable and unfindable.
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: OrderComposerScreen(
          title: 'Table 4',
          subtitle: 'Ground Floor · Dine In',
          submitLabel: 'Send to Kitchen',
          onSubmit: (items, _) async {
            submitted = items;
            return {'success': true, 'order_number': 'ORD-123456'};
          },
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('a combo lists the products bundled inside it',
        (tester) async {
      await mountComposer(tester);

      expect(find.text('Family Meal Combo'), findsOneWidget);
      expect(find.text('Combo'), findsOneWidget);
      expect(find.text('> Butter Chicken'), findsOneWidget);
      expect(find.text('> Butter Naan'), findsOneWidget);
    });

    testWidgets('a product with modifiers offers a Customize label',
        (tester) async {
      await mountComposer(tester);

      expect(find.text('Customize'), findsOneWidget);
      expect(find.text('Modifier'), findsOneWidget);
      // A plain product must not be labelled as customisable.
      expect(find.text('Masala Dosa'), findsOneWidget);
    });

    testWidgets('tapping a modifier product opens the selection popup',
        (tester) async {
      await mountComposer(tester);

      await tester.tap(find.text('Margherita Pizza'));
      await tester.pumpAndSettle();

      expect(find.text('Customize Margherita Pizza'), findsOneWidget);
      expect(find.text('Extra cheese'), findsOneWidget);
      expect(find.text('Olives'), findsOneWidget);
      // Base 250 + 30 + 20, with every extra starting at one.
      expect(find.text('₹300.00'), findsOneWidget);
    });

    testWidgets('a plain product is added directly, with no popup',
        (tester) async {
      await mountComposer(tester);

      await tester.tap(find.text('Masala Dosa'));
      await tester.pumpAndSettle();

      expect(find.text('Customize Masala Dosa'), findsNothing);
      expect(find.text('Send to Kitchen'), findsOneWidget);
    });

    testWidgets('confirming the popup carries the chosen extras into the order',
        (tester) async {
      await mountComposer(tester);

      await tester.tap(find.text('Margherita Pizza'));
      await tester.pumpAndSettle();

      // One more cheese, and drop the olives entirely.
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.remove_rounded).last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add to Cart'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send to Kitchen'));
      await tester.pumpAndSettle();

      expect(submitted, isNotNull);
      expect(submitted, hasLength(1));

      final payload = submitted!.single.toOrderItem();
      expect(payload['product_name'], 'Margherita Pizza\n• Extra cheese (x2)');
      expect(payload['price'], 310); // 250 + 30*2, olives removed
    });

    testWidgets('two of the same product with different extras stay separate',
        (tester) async {
      await mountComposer(tester);

      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Margherita Pizza'));
        await tester.pumpAndSettle();
        if (i == 1) {
          // Second one: no olives.
          await tester.tap(find.byIcon(Icons.remove_rounded).last);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Add to Cart'));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Send to Kitchen'));
      await tester.pumpAndSettle();

      // Merging these would tell the kitchen to make two identical pizzas.
      expect(submitted, hasLength(2));
      expect(submitted![0].unitPrice, 300);
      expect(submitted![1].unitPrice, 280);
    });
  });

  group('product availability', () {
    test('reads stock_status, defaulting to sellable when absent', () {
      final soldOut = ProductModel.fromJson(const {
        'id': 5, 'name': 'Sold Out Special', 'price': 150,
        'status': 'Active', 'stock_status': 'OutOfStock',
      });
      expect(soldOut.isOutOfStock, isTrue);
      expect(soldOut.isSellable, isFalse);

      // A row predating the column must stay on the menu, not vanish from it.
      final legacy = ProductModel.fromJson(
          const {'id': 6, 'name': 'Legacy', 'price': 10});
      expect(legacy.isInStock, isTrue);
      expect(legacy.isSellable, isTrue);
    });

    test('an Inactive product is never sellable', () {
      final inactive = ProductModel.fromJson(const {
        'id': 7, 'name': 'Discontinued', 'price': 10, 'status': 'Inactive',
      });
      expect(inactive.isInStock, isTrue);
      expect(inactive.isSellable, isFalse);
    });

    testWidgets('an out-of-stock product is shown, badged and untappable',
        (tester) async {
      List<CartItem>? submitted;
      _useCatalogueStub();

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: OrderComposerScreen(
          title: 'Table 4',
          subtitle: 'Dine In',
          submitLabel: 'Send to Kitchen',
          onSubmit: (items, _) async {
            submitted = items;
            return {'success': true, 'order_number': 'ORD-1'};
          },
        ),
      ));
      await tester.pumpAndSettle();

      // Visible, so a waiter can tell the customer it has sold out.
      expect(find.text('Sold Out Special'), findsOneWidget);
      expect(find.text('OUT OF STOCK'), findsOneWidget);

      await tester.tap(find.text('Sold Out Special'), warnIfMissed: false);
      await tester.pumpAndSettle();

      // Nothing was added, so there is no cart bar to submit from.
      expect(find.text('Send to Kitchen'), findsNothing);
      expect(submitted, isNull);
    });
  });

  group('ProductModel type parsing', () {
    test('reads a combo and its inner products from the API shape', () {
      final product = ProductModel.fromJson(const {
        'id': 21,
        'name': 'Family Meal',
        'price': 899,
        'product_type': 'combo',
        'combo_items': [
          {'id': 1, 'name': 'Butter Chicken', 'price': 320},
          {'id': 2, 'name': 'Butter Naan', 'price': 60},
        ],
        'modifiers': [],
      });

      expect(product.isCombo, isTrue);
      expect(product.isNormal, isFalse);
      expect(product.comboItems, hasLength(2));
      expect(product.comboItems.first.name, 'Butter Chicken');
    });

    test('reads a modifier product and its extras', () {
      final product = ProductModel.fromJson(const {
        'id': 11,
        'name': 'Margherita',
        'price': 250,
        'product_type': 'modifier',
        'modifiers': [
          {'id': 5, 'product_id': 11, 'name': 'Extra cheese', 'price': '30.00'},
        ],
        'combo_items': [],
      });

      expect(product.isModifier, isTrue);
      expect(product.modifiers, hasLength(1));
      expect(product.modifiers.first.name, 'Extra cheese');
      expect(product.modifiers.first.price, 30.0);
    });

    test('a plain product has neither, and defaults to normal', () {
      final product = ProductModel.fromJson(
          const {'id': 1, 'name': 'Filter Coffee', 'price': 45});

      expect(product.isNormal, isTrue);
      expect(product.modifiers, isEmpty);
      expect(product.comboItems, isEmpty);
    });
  });

  group('TerminalModel', () {
    test('reads the API shape and classifies the type', () {
      final terminal = TerminalModel.fromJson(const {
        'id': 3,
        'business_id': '101',
        'terminal_name': 'Waiter Tablet A',
        'terminal_code': 'MOB-01',
        'terminal_type': 'Sub',
        'status': 'Active',
      });

      expect(terminal.terminalName, 'Waiter Tablet A');
      expect(terminal.isSub, isTrue);
      expect(terminal.isPrimary, isFalse);
    });

    test('survives a round trip through storage', () {
      const original = TerminalModel(
        id: 9,
        businessId: '101',
        terminalName: 'Bar Station',
        terminalCode: 'POS-02',
        terminalType: 'Sub',
        status: 'Active',
      );

      final restored = TerminalModel.fromJsonString(original.toJsonString());
      expect(restored.id, original.id);
      expect(restored.terminalName, original.terminalName);
      expect(restored.isSub, isTrue);
    });
  });

  group('ProductModel', () {
    test('turns a server-relative image path into an absolute URL', () {
      final product = ProductModel.fromJson(const {
        'id': 1,
        'name': 'Filter Coffee',
        'price': '45.00',
        'image_url': '/uploads/coffee.jpg',
      });

      expect(product.price, 45.0);
      expect(product.absoluteImageUrl, endsWith('/uploads/coffee.jpg'));
      expect(product.absoluteImageUrl, startsWith('http'));
    });

    test('leaves an already-absolute URL alone', () {
      final product = ProductModel.fromJson(const {
        'id': 2,
        'name': 'Tea',
        'price': 20,
        'image_url': 'https://cdn.example.com/tea.png',
      });

      expect(product.absoluteImageUrl, 'https://cdn.example.com/tea.png');
    });

    test('has no image URL when the product has no image', () {
      final product =
          ProductModel.fromJson(const {'id': 3, 'name': 'Water', 'price': 10});
      expect(product.absoluteImageUrl, isNull);
    });
  });

  group('CartItem signature', () {
    const cheese = ProductModifierModel(name: 'Extra cheese', price: 30);
    const olives = ProductModifierModel(name: 'Olives', price: 20);

    const pizza = ProductModel(
      id: 11,
      name: 'Margherita',
      price: 250,
      productType: 'modifier',
      modifiers: [cheese, olives],
    );

    const combo = ProductModel(
      id: 21,
      name: 'Family Combo',
      price: 500,
      productType: 'combo',
    );

    test('the same configuration is one line', () {
      final a = CartItem(product: pizza, selectedModifiers: const [cheese]);
      final b = CartItem(product: pizza, selectedModifiers: const [cheese]);
      expect(a.signature, b.signature);
    });

    test('extras chosen in a different order still match', () {
      final a =
          CartItem(product: pizza, selectedModifiers: const [cheese, olives]);
      final b =
          CartItem(product: pizza, selectedModifiers: const [olives, cheese]);
      expect(a.signature, b.signature);
    });

    test('different extras are different lines', () {
      final a = CartItem(product: pizza, selectedModifiers: const [cheese]);
      final b = CartItem(product: pizza, selectedModifiers: const [olives]);
      expect(a.signature, isNot(b.signature));
    });

    test('a combo matches itself, so taps stack rather than duplicate', () {
      expect(
        CartItem(product: combo).signature,
        CartItem(product: combo).signature,
      );
    });

    test('quantity is not part of the identity', () {
      expect(
        CartItem(product: combo, quantity: 1).signature,
        CartItem(product: combo, quantity: 5).signature,
      );
    });

    test('matches the tablet POS format: id|sorted extras|price', () {
      final item =
          CartItem(product: pizza, selectedModifiers: const [olives, cheese]);
      expect(item.signature, '11|Extra cheese,Olives|300.00');
    });

    test('a stacked line totals price x quantity', () {
      final item = CartItem(
        product: pizza,
        quantity: 3,
        selectedModifiers: const [cheese],
      );
      expect(item.unitPrice, 280);
      expect(item.lineTotal, 840);
    });

    test('a stacked combo sends one payload line, not three', () {
      final payload = CartItem(product: combo, quantity: 3).toOrderItem();
      expect(payload['quantity'], 3);
      expect(payload['price'], 500);
    });
  });

  testWidgets('LoginScreen displays iq_waiter_logo_transparent_corners asset as top icon',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.room_service_rounded), findsNothing);
    final image = tester.widget<Image>(find.byType(Image).first);
    expect(image.image, isA<AssetImage>());
    expect(
      (image.image as AssetImage).assetName,
      'assets/images/iq_waiter_logo_transparent_corners.png',
    );
  });
}
