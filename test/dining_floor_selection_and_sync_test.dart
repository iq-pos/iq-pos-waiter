import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_subterminal_app/constants/app_constants.dart';
import 'package:pos_subterminal_app/data/floor_table_cache.dart';
import 'package:pos_subterminal_app/data/floor_table_repository.dart';
import 'package:pos_subterminal_app/models/floor_table_model.dart';
import 'package:pos_subterminal_app/screens/account_screen.dart';
import 'package:pos_subterminal_app/screens/dining_screen.dart';
import 'package:pos_subterminal_app/screens/quick_sale_screen.dart';
import 'package:pos_subterminal_app/services/pos_service.dart';
import 'package:pos_subterminal_app/state/floor_plan_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      AppConstants.prefToken: 'test-token',
      AppConstants.prefUser: jsonEncode({
        'id': 7,
        'name': 'Waiter One',
        'email': 'waiter@test.com',
        'business_id': '100',
        'role': 'staff',
      }),
    });

    FloorTableRepository.instance.cache = InMemoryFloorTableCache();
    FloorPlanState.instance.resolveBusinessId = () async => '100';
    FloorPlanState.instance.resolveLocationId = () async => 10;
    await FloorPlanState.instance.resetForTests();

    await FloorPlanState.instance.applySyncedFloorPlan(
      floors: const [
        FloorModel(id: 1, name: 'Floor 1', tableCount: 2),
        FloorModel(id: 2, name: 'Floor 2', tableCount: 2),
      ],
      tables: const [
        TableModel(
          id: 101,
          floorId: 1,
          floorName: 'Floor 1',
          tableName: 'F1-T1',
          status: 'Available',
        ),
        TableModel(
          id: 102,
          floorId: 1,
          floorName: 'Floor 1',
          tableName: 'F1-T2',
          status: 'Reserved',
        ),
        TableModel(
          id: 201,
          floorId: 2,
          floorName: 'Floor 2',
          tableName: 'F2-T1',
          status: 'Available',
        ),
        TableModel(
          id: 202,
          floorId: 2,
          floorName: 'Floor 2',
          tableName: 'F2-T2',
          status: 'Available',
        ),
      ],
    );
  });

  tearDown(() async {
    await FloorPlanState.instance.resetForTests();
    PosService.instance.client = http.Client();
  });

  Map<String, dynamic> statusResponse({
    required String f1t1Status,
    bool f1t1Active = false,
    String f2t1Status = 'Available',
    bool f2t1Active = false,
  }) =>
      {
        'success': true,
        'floors': [
          {
            'id': 1,
            'name': 'Floor 1',
            'table_count': 2,
            'tables': [
              {
                'id': 101,
                'floor_id': 1,
                'table_name': 'F1-T1',
                'status': f1t1Status,
                'has_active_order': f1t1Active,
                if (f1t1Active) 'active_order_id': 901,
                if (f1t1Active) 'active_order_number': 'KOT-901',
              },
              {
                'id': 102,
                'floor_id': 1,
                'table_name': 'F1-T2',
                'status': 'Reserved',
                'has_active_order': false,
              },
            ],
          },
          {
            'id': 2,
            'name': 'Floor 2',
            'table_count': 2,
            'tables': [
              {
                'id': 201,
                'floor_id': 2,
                'table_name': 'F2-T1',
                'status': f2t1Status,
                'has_active_order': f2t1Active,
                if (f2t1Active) 'active_order_id': 902,
                if (f2t1Active) 'active_order_number': 'KOT-902',
              },
              {
                'id': 202,
                'floor_id': 2,
                'table_name': 'F2-T2',
                'status': 'Available',
                'has_active_order': false,
              },
            ],
          },
        ],
      };

  testWidgets(
    'DiningScreen omits All button, defaults to Floor 1, filters tables floor-wise, and refreshes /api/floors/statuses in background without spinner on open, floor switch, and app resume',
    (tester) async {
      var statusCalls = 0;
      Completer<http.Response>? openCompleter = Completer<http.Response>();
      var nextBody = statusResponse(f1t1Status: 'Available');

      PosService.instance.client = MockClient((request) async {
        if (request.url.path == '/api/floors/statuses') {
          statusCalls++;
          if (statusCalls == 1 && openCompleter != null) {
            return openCompleter!.future;
          }
          return http.Response(jsonEncode(nextBody), 200);
        }
        return http.Response(jsonEncode({'success': true}), 200);
      });

      await tester.pumpWidget(const MaterialApp(home: DiningScreen()));
      await tester.pump();

      // Background refresh on open is in flight: cached Floor 1 tables are
      // visible immediately with NO full-screen loading spinner.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('All'), findsNothing);
      expect(find.text('Floor 1'), findsOneWidget);
      expect(find.text('Floor 2'), findsOneWidget);
      expect(find.text('F1-T1'), findsOneWidget);
      expect(find.text('F1-T2'), findsOneWidget);
      expect(find.text('F2-T1'), findsNothing);
      expect(find.text('F2-T2'), findsNothing);
      expect(statusCalls, 1);

      // Complete open background refresh with F1-T1 now Occupied.
      openCompleter.complete(
        http.Response(
          jsonEncode(
            statusResponse(f1t1Status: 'Reserved', f1t1Active: true),
          ),
          200,
        ),
      );
      openCompleter = null;
      await tester.pumpAndSettle();

      expect(find.text('Occupied'), findsOneWidget);
      expect(find.text('Reserved'), findsOneWidget);

      // Switch to Floor 2: only Floor 2 tables show and /api/floors/statuses
      // is called in the background with updated status for F2-T1.
      nextBody = statusResponse(
        f1t1Status: 'Reserved',
        f1t1Active: true,
        f2t1Status: 'Reserved',
      );
      await tester.tap(find.text('Floor 2'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('F2-T1'), findsOneWidget);
      expect(find.text('F2-T2'), findsOneWidget);
      expect(find.text('F1-T1'), findsNothing);
      expect(find.text('F1-T2'), findsNothing);

      await tester.pumpAndSettle();
      expect(statusCalls, 2);
      expect(find.text('Reserved'), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);

      // Simulate returning to app (AppLifecycleState.resumed): refreshes in
      // background and updates F2-T1 immediately to Occupied.
      nextBody = statusResponse(
        f1t1Status: 'Reserved',
        f1t1Active: true,
        f2t1Status: 'Reserved',
        f2t1Active: true,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpAndSettle();

      expect(statusCalls, 3);
      expect(find.text('Occupied'), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);

      // Unchanged status payload triggers zero listener notifications.
      var notifications = 0;
      void listener() => notifications++;
      FloorPlanState.instance.addListener(listener);
      final ok = await FloorPlanState.instance.refreshStatusesInBackground();
      FloorPlanState.instance.removeListener(listener);
      expect(ok, isTrue);
      expect(statusCalls, 4);
      expect(notifications, 0);
    },
  );

  testWidgets(
    'Waiter app screens have no Offline/Online mode switching controls',
    (tester) async {
      PosService.instance.client = MockClient(
        (_) async => http.Response(
          jsonEncode(statusResponse(f1t1Status: 'Available')),
          200,
        ),
      );

      for (final screen in const <Widget>[
        DiningScreen(),
        QuickSaleScreen(),
        AccountScreen(),
      ]) {
        await tester.pumpWidget(MaterialApp(home: screen));
        await tester.pumpAndSettle();

        expect(find.textContaining('Offline'), findsNothing);
        expect(find.text('Online'), findsNothing);
        expect(find.text('Online Mode'), findsNothing);
        expect(find.text('Offline Mode'), findsNothing);
      }
    },
  );
}
