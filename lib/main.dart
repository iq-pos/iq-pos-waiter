import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'constants/app_constants.dart';
import 'constants/app_fonts.dart';
import 'models/models.dart';
import 'screens/app_update_screen.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/terminal_selection_screen.dart';
import 'services/auth_service.dart';
import 'services/business_module_service.dart';
import 'services/location_service.dart';
import 'services/pos_service.dart';
import 'services/session.dart';
import 'services/settings_service.dart';
import 'state/floor_plan_state.dart';
import 'state/menu_layout_preference.dart';
import 'state/product_catalog.dart';

/// Resolves the initial route on app launch and validates any restored
/// `(business_id, location_id, terminal_id)` context against authorized
/// locations and active sub terminals in Online Mode.
@visibleForTesting
Future<String> resolveInitialRoute({
  bool triggerBackgroundSync = true,
}) async {
  await MenuLayoutPreference.instance.ensureLoaded();
  final isLoggedIn = await AuthService.instance.isLoggedIn();
  if (!isLoggedIn) return '/login';

  final storedLocation = await LocationService.instance.loadStoredLocation();
  final terminal = await PosService.instance.loadStoredTerminal();
  if (terminal == null || !terminal.isSub) {
    return '/terminal';
  }

  final user = await AuthService.instance.getStoredUser();
  final bizId = user?.businessId.trim().isNotEmpty == true
      ? user!.businessId.trim()
      : terminal.businessId.trim();

  var resolvedLocationId = storedLocation?.id ?? terminal.locationId;
  final locResult = await LocationService.instance.fetchActiveLocations(
    businessId: bizId.isNotEmpty ? bizId : null,
  );

  if (locResult.unauthorized) {
    await leaveTerminalSession(clearLocation: true);
    return '/terminal';
  }

  LocationModel? activeLocation = storedLocation;
  if (locResult.supported && locResult.requestSucceeded) {
    if (locResult.locations.isEmpty ||
        resolvedLocationId == null ||
        !locResult.locations.any((l) => l.id == resolvedLocationId)) {
      await leaveTerminalSession(clearLocation: true);
      return '/terminal';
    }

    activeLocation = locResult.locations.firstWhere(
      (l) => l.id == resolvedLocationId,
    );
    await LocationService.instance.saveLocation(activeLocation);
    resolvedLocationId = activeLocation.id;
    if (bizId.isNotEmpty) {
      await switchLocationCacheIfNeeded(bizId, activeLocation.id);
    }

    final termRes = await PosService.instance.fetchSubTerminals(
      businessId: bizId.isNotEmpty ? bizId : null,
      locationId: activeLocation.id,
    );
    if (termRes['success'] == true) {
      final list =
          (termRes['terminals'] as List<dynamic>).cast<TerminalModel>();
      final matched = list.cast<TerminalModel?>().firstWhere(
            (t) => t != null && t.id == terminal.id,
            orElse: () => null,
          );
      if (matched == null) {
        await leaveTerminalSession(clearLocation: true);
        return '/terminal';
      }
      await PosService.instance
          .selectTerminal(matched, location: activeLocation);
    }
  } else if (terminal.locationId != null &&
      terminal.locationId! > 0 &&
      storedLocation == null) {
    await LocationService.instance.saveLocation(
      LocationModel(
        id: terminal.locationId!,
        businessId: bizId,
        name: (terminal.locationName?.isNotEmpty == true)
            ? terminal.locationName!
            : 'Location #${terminal.locationId}',
        locationCode: terminal.locationCode ?? '',
      ),
    );
  }

  final cashStatus = await PosService.instance.checkCashRegisterStatus(
    terminalId: terminal.id,
    locationId: resolvedLocationId,
    businessId: bizId.isNotEmpty ? bizId : null,
  );
  if (cashStatus['requestSucceeded'] == true && cashStatus['isOpen'] != true) {
    await leaveTerminalSession(clearLocation: true);
    return '/terminal';
  }

  await SettingsService.instance.ensureLoaded();
  await BusinessModuleService.instance.initialize(
    businessId: bizId,
    locationId: resolvedLocationId,
    forceRefresh: true,
  );
  if (triggerBackgroundSync) {
    unawaited(SettingsService.instance.syncSettings());
    unawaited(FloorPlanState.instance.syncTableStatusesOnLaunch());
    unawaited(ProductCatalog.instance.ensureLoaded());
  }
  return '/home';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MobilePosApp(
      initialRoute: '/update-check',
      onResolveNextRoute: resolveInitialRoute,
    ),
  );
}

class MobilePosApp extends StatelessWidget {
  final String initialRoute;
  final Future<String> Function()? onResolveNextRoute;

  const MobilePosApp({
    super.key,
    required this.initialRoute,
    this.onResolveNextRoute,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'IQ POS Mobile',
      debugShowCheckedModeBanner: false,
      theme: _theme(),
      initialRoute: initialRoute,
      routes: {
        '/update-check': (_) => AppUpdateScreen(
              resolveNextRoute: onResolveNextRoute ?? resolveInitialRoute,
            ),
        '/login': (_) => const LoginScreen(),
        '/terminal': (_) => const TerminalSelectionScreen(),
        '/home': (_) => const HomeScreen(),
      },
    );
  }

  ThemeData _theme() {
    final base = ThemeData.light(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: AppConstants.background,
      colorScheme: base.colorScheme.copyWith(
        primary: AppConstants.green,
        secondary: AppConstants.indigo,
        surface: AppConstants.surface,
        error: AppConstants.red,
      ),
      textTheme: withTamilFallback(
        GoogleFonts.interTextTheme(base.textTheme).apply(
          bodyColor: AppConstants.textDark,
          displayColor: AppConstants.textDark,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppConstants.surface,
        foregroundColor: AppConstants.textDark,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}
