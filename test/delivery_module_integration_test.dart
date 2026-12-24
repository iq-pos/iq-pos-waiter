import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/delivery_partner_sqlite.dart';
import 'package:pos_subterminal_app/models/business_module_config.dart';
import 'package:pos_subterminal_app/screens/delivery_screen.dart';
import 'package:pos_subterminal_app/screens/home_screen.dart';
import 'package:pos_subterminal_app/services/business_module_service.dart';
import 'package:pos_subterminal_app/services/delivery_partner_service.dart';

http.Response _json(Map<String, dynamic> data, {int status = 200}) =>
    http.Response(
      jsonEncode(data),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'waiter-jwt',
      AppConstants.prefUser: jsonEncode({
        'id': 1,
        'business_id': '686',
        'location_id': 1,
        'username': 'Waiter 1',
        'email': 'waiter@test.com',
        'role': 'Waiter',
      }),
      AppConstants.prefLocationId: 1,
    });
    DeliveryPartnerSqlite.directoryOverride = null;
    DeliveryPartnerSqlite.instance.resetForTest();
    DeliveryPartnerService.instance.openGoogleMapsOverride = null;
    DeliveryPartnerService.instance.dialPhoneOverride = null;
  });

  tearDown(() {
    BusinessModuleService.instance.client = http.Client();
    BusinessModuleService.instance.endSession();
    DeliveryPartnerService.instance.client = http.Client();
    DeliveryPartnerService.instance.openGoogleMapsOverride = null;
    DeliveryPartnerSqlite.directoryOverride = null;
    DeliveryPartnerSqlite.instance.resetForTest();
  });

  test('BusinessModuleService parses /api/account/modules flags accurately', () async {
    BusinessModuleService.instance.client = MockClient((req) async {
      expect(req.url.path, AppConstants.accountModulesEndpoint);
      expect(req.url.queryParameters['business_id'], '686');
      expect(req.url.queryParameters['location_id'], '1');
      return _json({
        'success': true,
        'business': {'business_id': '686', 'location_id': 1},
        'effective_modules': {
          'module_dine_in': false,
          'module_quick_sale': true,
          'module_food_delivery': true,
          'module_location_map': true,
        },
      });
    });

    final cfg = await BusinessModuleService.instance.initialize(
      businessId: '686',
      locationId: 1,
      forceRefresh: true,
    );
    expect(cfg.isDineInEnabled, isFalse);
    expect(cfg.isQuickSaleEnabled, isTrue);
    expect(cfg.isFoodDeliveryEnabled, isTrue);
    expect(cfg.isLocationMapEnabled, isTrue);
  });

  testWidgets('HomeScreen nav bar renders only enabled modules dynamically', (tester) async {
    BusinessModuleService.instance.setConfigForTest(
      BusinessModuleConfig(
        businessId: '686',
        locationId: 1,
        moduleDineIn: false,
        moduleFoodDelivery: true,
        moduleLocationMap: true,
      ),
    );

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();

    final navBar = find.byType(NavigationBar);
    expect(find.descendant(of: navBar, matching: find.text('Dining')), findsNothing);
    expect(find.descendant(of: navBar, matching: find.text('Quick Sale')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Delivery')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Account')), findsOneWidget);

    BusinessModuleService.instance.setConfigForTest(
      BusinessModuleConfig(
        businessId: '686',
        locationId: 1,
        moduleDineIn: true,
        moduleFoodDelivery: false,
      ),
    );
    await tester.pump();

    expect(find.descendant(of: navBar, matching: find.text('Dining')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Delivery')), findsNothing);

    BusinessModuleService.instance.setConfigForTest(
      BusinessModuleConfig(
        businessId: '686',
        locationId: 1,
        moduleDineIn: true,
        moduleFoodDelivery: true,
      ),
    );
    await tester.pump();

    expect(find.descendant(of: navBar, matching: find.text('Dining')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Delivery')), findsOneWidget);
  });

  test('DeliveryPartnerSqlite encrypts password in real SQLite DB and clears on logout', () async {
    final tmpDir = await Directory.systemTemp.createTemp('iq_dp_sqlite_test_');
    addTearDown(() async {
      await DeliveryPartnerSqlite.instance.closeForTest();
      DeliveryPartnerSqlite.directoryOverride = null;
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    });

    DeliveryPartnerSqlite.directoryOverride = tmpDir.path;
    DeliveryPartnerSqlite.instance.resetForTest();

    await DeliveryPartnerSqlite.instance.saveCredentials(
      businessId: '686',
      locationId: 1,
      phone: '9876543210',
      password: 'SecretRiderPassword!',
      token: 'tok-123',
      partner: {'id': 9, 'name': 'Arjun'},
    );

    // Inspect raw SQLite row to confirm password is NOT stored in plaintext.
    ffi.sqfliteFfiInit();
    final rawDb = await ffi.databaseFactoryFfi.openDatabase(
      '${tmpDir.path}${Platform.pathSeparator}delivery_partner_auth.db',
    );
    final rows = await rawDb.query('delivery_partner_credentials');
    expect(rows.length, 1);
    expect(rows.first['phone'], '9876543210');
    expect(rows.first['password_enc'].toString(), startsWith('v1:'));
    expect(
      rows.first['password_enc'].toString().contains('SecretRiderPassword!'),
      isFalse,
    );
    await rawDb.close();

    // Reopen through DeliveryPartnerSqlite and verify decrypted round-trip.
    await DeliveryPartnerSqlite.instance.closeForTest();
    final loaded = await DeliveryPartnerSqlite.instance.getSavedCredentials(
      businessId: '686',
      locationId: 1,
    );
    expect(loaded, isNotNull);
    expect(loaded!.phone, '9876543210');
    expect(loaded.password, 'SecretRiderPassword!');
    expect(loaded.token, 'tok-123');

    await DeliveryPartnerSqlite.instance.clearCredentials(
      businessId: '686',
      locationId: 1,
    );
    final cleared = await DeliveryPartnerSqlite.instance.getSavedCredentials(
      businessId: '686',
      locationId: 1,
    );
    expect(cleared, isNull);
  });

  testWidgets(
    'DeliveryScreen handles login, remembers credentials silently, advances status, opens Google Maps, handles 401 redirect, and logs out',
    (tester) async {
      var authShouldFail = false;
      var currentStatus = 'Pending';
      var loginCalls = 0;
      String? launchedMapsUrl;

      DeliveryPartnerService.instance.openGoogleMapsOverride = ({
        double? lat,
        double? lng,
        String? address,
      }) async {
        launchedMapsUrl = DeliveryPartnerService.buildGoogleMapsNavUrl(
          lat: lat,
          lng: lng,
          address: address,
        );
        return true;
      };

      DeliveryPartnerService.instance.client = MockClient((req) async {
        if (req.url.path == AppConstants.deliveryPartnerLoginEndpoint) {
          loginCalls++;
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          if (authShouldFail || body['password'] != 'rider123') {
            return _json(
              {'success': false, 'message': 'Invalid phone number or password.'},
              status: 401,
            );
          }
          return _json({
            'success': true,
            'token': 'partner-jwt-1',
            'module_location_map': true,
            'partner': {
              'id': 5,
              'name': 'Ravi Rider',
              'phone': '9999988888',
              'location_name': 'Main Branch',
            },
          });
        }
        if (req.url.path == AppConstants.deliveryPartnerOrdersEndpoint) {
          return _json({
            'success': true,
            'module_location_map': true,
            'orders': [
              {
                'id': 42,
                'order_number': 'DEL-0042',
                'customer_name': 'Meera Nair',
                'customer_phone': '9123456789',
                'delivery_address': '12 MG Road, Bengaluru',
                'delivery_latitude': 12.9716,
                'delivery_longitude': 77.5946,
                'delivery_status': currentStatus,
                'payment_method': 'Cash',
                'payment_status': 'Pending',
                'grand_total': 450.0,
                'order_items': [
                  {'product_name': 'Veg Biryani', 'quantity': 2, 'total': 450.0},
                ],
              },
            ],
          });
        }
        if (req.url.path == '${AppConstants.deliveryPartnerOrdersEndpoint}/42/status') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          currentStatus = body['delivery_status'].toString();
          return _json({
            'success': true,
            'order': {
              'id': 42,
              'order_number': 'DEL-0042',
              'customer_name': 'Meera Nair',
              'customer_phone': '9123456789',
              'delivery_address': '12 MG Road, Bengaluru',
              'delivery_latitude': 12.9716,
              'delivery_longitude': 77.5946,
              'delivery_status': currentStatus,
              'payment_method': 'Cash',
              'payment_status': 'Pending',
              'grand_total': 450.0,
              'order_items': [
                {'product_name': 'Veg Biryani', 'quantity': 2, 'total': 450.0},
              ],
            },
          });
        }
        return _json({'success': false}, status: 404);
      });

      // 1. First visit shows login screen.
      await tester.pumpWidget(const MaterialApp(home: DeliveryScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Delivery Partner Login'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('delivery_phone_field')), '9999988888');
      await tester.enterText(find.byKey(const Key('delivery_password_field')), 'rider123');
      await tester.tap(find.byKey(const Key('delivery_sign_in_btn')));
      await tester.pumpAndSettle();

      expect(loginCalls, 1);
      expect(find.text('Ravi Rider'), findsOneWidget);
      expect(find.text('DEL-0042'), findsOneWidget);
      expect(find.text('GPS Ready'), findsOneWidget);

      // 2. Open order details → View Location opens Google Maps URL.
      await tester.tap(find.text('DEL-0042'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('delivery_view_location_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('delivery_view_location_btn')));
      await tester.pumpAndSettle();
      expect(
        launchedMapsUrl,
        'https://www.google.com/maps/dir/?api=1&destination=12.9716%2C77.5946&travelmode=driving',
      );

      // 3. Advance status Pending → Accepted.
      expect(find.text('Accept Order'), findsOneWidget);
      await tester.tap(find.byKey(const Key('delivery_advance_status_btn')));
      await tester.pumpAndSettle();
      expect(currentStatus, 'Accepted');
      expect(find.text('Start Preparing'), findsOneWidget);

      // 4. Rebuild DeliveryScreen → auto-validates saved SQLite credentials without login screen!
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(const MaterialApp(home: DeliveryScreen()));
      await tester.pumpAndSettle();
      expect(loginCalls, 2);
      expect(find.text('Delivery Partner Login'), findsNothing);
      expect(find.text('DEL-0042'), findsOneWidget);

      // 5. Logout clears saved SQLite credentials and returns to login screen.
      await tester.tap(find.byKey(const Key('delivery_logout_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Delivery Partner Login'), findsOneWidget);
      expect(
        await DeliveryPartnerSqlite.instance.getSavedCredentials(
          businessId: '686',
          locationId: 1,
        ),
        isNull,
      );

      // 6. Save stale credentials, fail backend auth (401) → clears and redirects to login.
      await DeliveryPartnerSqlite.instance.saveCredentials(
        businessId: '686',
        locationId: 1,
        phone: '9999988888',
        password: 'old-password',
      );
      authShouldFail = true;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(const MaterialApp(home: DeliveryScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Delivery Partner Login'), findsOneWidget);
      expect(find.text('Invalid phone number or password.'), findsOneWidget);
      expect(
        await DeliveryPartnerSqlite.instance.getSavedCredentials(
          businessId: '686',
          locationId: 1,
        ),
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
