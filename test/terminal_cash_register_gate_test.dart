import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/screens/terminal_selection_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';

final _subTerminalsPayload = {
  'success': true,
  'terminals': [
    {
      'id': 2,
      'business_id': '100',
      'terminal_name': 'Waiter Tablet A',
      'terminal_code': 'SUB-01',
      'terminal_type': 'Sub',
      'status': 'Active',
    },
  ],
};

final _closedStatusPayload = {
  'success': true,
  'isOpen': false,
  'activeShift': null,
};

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode({
        'id': 5,
        'business_id': '100',
        'username': 'waiter1',
        'email': 'waiter1@example.com',
        'role': 'Staff',
        'status': 'Active',
      }),
    });
    await PosService.instance.clearTerminal();
  });

  tearDown(() async {
    PosService.instance.client = http.Client();
    await PosService.instance.clearTerminal();
  });

  testWidgets(
      'Subterminal with closed Cash Register shows dialog and stays on TerminalSelectionScreen after clicking Understood',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    PosService.instance.client = MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/api/terminals')) {
        return http.Response(jsonEncode(_subTerminalsPayload), 200,
            headers: {'content-type': 'application/json'});
      }
      if (path.endsWith('/api/cash-float/status')) {
        return http.Response(jsonEncode(_closedStatusPayload), 200,
            headers: {'content-type': 'application/json'});
      }
      return http.Response('{"success":false}', 404);
    });

    var navigatedToHome = false;
    await tester.pumpWidget(
      MaterialApp(
        initialRoute: '/terminal',
        routes: {
          '/terminal': (_) => const TerminalSelectionScreen(),
          '/home': (_) {
            navigatedToHome = true;
            return const Scaffold(body: Text('HOME_SCREEN_SENTINEL'));
          },
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Select Terminal'), findsOneWidget);
    expect(find.text('Waiter Tablet A'), findsOneWidget);

    await tester.tap(find.text('Waiter Tablet A'));
    await tester.pumpAndSettle();

    expect(find.text('Cash Register Closed'), findsOneWidget);
    expect(find.text('Understood'), findsOneWidget);
    expect(navigatedToHome, isFalse);
    expect(find.text('HOME_SCREEN_SENTINEL'), findsNothing);
    expect(PosService.instance.terminal, isNull);

    // Tapping outside the modal must not dismiss it.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Cash Register Closed'), findsOneWidget);

    // Clicking Understood leaves the user on TerminalSelectionScreen.
    await tester.tap(find.text('Understood'));
    await tester.pumpAndSettle();

    expect(find.text('Cash Register Closed'), findsNothing);
    expect(find.byType(TerminalSelectionScreen), findsOneWidget);
    expect(navigatedToHome, isFalse);
    expect(find.text('HOME_SCREEN_SENTINEL'), findsNothing);
    expect(PosService.instance.terminal, isNull);

    // Tapping again works because pending state was cleared.
    await tester.tap(find.text('Waiter Tablet A'));
    await tester.pumpAndSettle();
    expect(find.text('Cash Register Closed'), findsOneWidget);
    await tester.tap(find.text('Understood'));
    await tester.pumpAndSettle();
    expect(navigatedToHome, isFalse);
  });
}

