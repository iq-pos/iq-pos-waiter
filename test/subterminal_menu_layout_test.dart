import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/product_cache.dart';
import 'package:pos_subterminal_app/data/product_repository.dart';
import 'package:pos_subterminal_app/models/models.dart';
import 'package:pos_subterminal_app/screens/account_screen.dart';
import 'package:pos_subterminal_app/screens/order_composer_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/state/menu_layout_preference.dart';
import 'package:pos_subterminal_app/state/product_catalog.dart';
import 'package:pos_subterminal_app/widgets/product_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefUser: jsonEncode({
        'id': 1,
        'business_id': '988',
        'username': 'waiter01',
        'email': 'waiter01@pos.test',
        'role': 'Staff',
      }),
      AppConstants.prefToken: 'test-token',
    });
    MenuLayoutPreference.instance.resetForTests();
    ProductRepository.instance.cache = InMemoryProductCache();
    ProductCatalog.instance.resolveBusinessId = () async => '988';
    await PosService.instance.clearTerminal();
    await ProductCatalog.instance.resetForTests();

    await ProductRepository.instance.cache.open();
    await ProductRepository.instance.cache.replaceCatalog(
      businessId: '988',
      categories: const [CategoryModel(id: 1, name: 'Mains')],
      products: const [
        ProductModel(id: 1, name: 'Classic Burger', categoryId: 1, price: 120),
        ProductModel(id: 2, name: 'Fries', categoryId: 1, price: 80),
        ProductModel(id: 3, name: 'Cola', categoryId: 1, price: 50),
        ProductModel(
          id: 4,
          name: 'Custom Pizza',
          categoryId: 1,
          price: 250,
          productType: 'modifier',
          modifiers: [ProductModifierModel(id: 11, name: 'Extra Cheese', price: 30)],
        ),
      ],
      syncedAt: DateTime.utc(2026, 11, 30),
    );
    await ProductCatalog.instance.ensureLoaded();
  });

  tearDown(() async {
    MenuLayoutPreference.instance.resetForTests();
    await ProductCatalog.instance.resetForTests();
    await PosService.instance.clearTerminal();
  });

  group('Sub Terminal Menu Layout (Grid 3-col default & List View)', () {
    testWidgets('defaults to a 3-column grid layout with zero overflows on mobile width', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

      final grid = tester.widget<GridView>(find.byKey(const Key('product_grid_view')));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 3);
      expect(find.byKey(const Key('product_list_view')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AccountScreen layout setting toggles List View and persists across simulated restart', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AccountScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Menu Layout'), findsOneWidget);
      expect(find.text('Grid View'), findsOneWidget);
      expect(find.text('List View'), findsOneWidget);

      await tester.tap(find.byKey(const Key('account_layout_list_btn')));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConstants.prefMenuLayout), 'list');
      expect(MenuLayoutPreference.instance.isList, isTrue);

      // Simulate cold app restart by wiping in-memory preference state & reloading from SharedPreferences.
      MenuLayoutPreference.instance.resetForTests();
      expect(MenuLayoutPreference.instance.isGrid, isTrue);
      await MenuLayoutPreference.instance.reloadForTests();
      expect(MenuLayoutPreference.instance.isList, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: OrderComposerScreen(
            title: 'Table 2',
            subtitle: 'Dine In',
            submitLabel: 'Kitchen In',
            onSubmit: (_, _) async => {'success': true},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('product_list_view')), findsOneWidget);
      expect(find.byKey(const Key('product_grid_view')), findsNothing);
    });

    testWidgets('List View renders image on left and name, price, and +/- quantity buttons on right', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

      // Switch directly on OrderComposerScreen via the layout toggle.
      await tester.tap(find.byKey(const Key('menu_layout_list_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('product_list_view')), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConstants.prefMenuLayout), 'list');

      // Check image left & name/price/qty buttons right alignment for first item ("Classic Burger").
      final burgerText = find.text('Classic Burger');
      final burgerImage = find.byWidgetPredicate(
        (w) => w is ProductImage && w.product.id == 1,
      );
      expect(burgerText, findsOneWidget);
      expect(burgerImage, findsOneWidget);
      expect(
        tester.getTopLeft(burgerImage).dx < tester.getTopLeft(burgerText).dx,
        isTrue,
      );

      // Increment Classic Burger twice using its + button (first + icon in List View).
      final plusButton = find.byIcon(Icons.add_rounded).first;
      final minusButton = find.byIcon(Icons.remove_rounded).first;
      expect(
        tester.getTopLeft(burgerImage).dx < tester.getTopLeft(minusButton).dx,
        isTrue,
      );

      await tester.tap(plusButton);
      await tester.pump();
      await tester.tap(plusButton);
      await tester.pump();
      expect(find.text('2'), findsWidgets);

      // Decrement once using - button -> 1 item left in cart.
      await tester.tap(minusButton);
      await tester.pump();
      expect(find.text('1'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
