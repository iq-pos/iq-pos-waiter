import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../data/floor_table_repository.dart';
import '../data/product_repository.dart';
import '../state/floor_plan_state.dart';
import '../state/product_catalog.dart';
import 'auth_service.dart';
import 'business_module_service.dart';
import 'pos_service.dart';
import 'settings_service.dart';

/// Switches cached product catalog, floor plan, and branch-scoped settings
/// whenever the selected Business Location changes so stale data from another
/// branch never leaks across.
Future<void> switchLocationCacheIfNeeded(
  String businessId,
  int locationId,
) async {
  if (businessId.trim().isEmpty || locationId <= 0) return;

  final nextKey = '${businessId.trim()}::$locationId';
  String? prevKey;
  try {
    final prefs = await SharedPreferences.getInstance();
    prevKey = prefs.getString(AppConstants.prefLastCachedLocationKey);
    if (prevKey != null && prevKey.isNotEmpty && prevKey != nextKey) {
      ProductCatalog.instance.endSession();
      FloorPlanState.instance.endSession();
      await ProductRepository.instance.retainLocationContext(
        businessId.trim(),
        locationId: locationId,
      );
      await FloorTableRepository.instance.retainLocationContext(
        businessId.trim(),
        locationId: locationId,
      );
      await SettingsService.instance.clearBranchSyncedSettings();
    }
    await prefs.setString(AppConstants.prefLastCachedLocationKey, nextKey);
  } catch (_) {}
}

/// Leaves the current terminal/branch session (without signing out the user)
/// while keeping the active menu/floor cache intact until a different branch
/// is committed.
Future<void> leaveTerminalSession({bool clearLocation = true}) async {
  ProductCatalog.instance.endSession();
  FloorPlanState.instance.endSession();
  SettingsService.instance.endSession();
  BusinessModuleService.instance.endSession();
  await PosService.instance.clearTerminal(clearLocation: clearLocation);
}

/// Clears every part of a session.
///
/// The terminal has to go with the token: leaving it behind would let the next
/// person to sign in on this handset place orders stamped with a station they
/// never chose. The loaded catalogue goes with them, so nobody sees the
/// previous user's menu.
///
/// What stays is the catalogue on *disk*. Every cached row carries the business
/// and location it belongs to, so the next sign-in decides for itself: the same
/// restaurant and branch reads its own menu straight off storage, a different one
/// has these rows dropped before it reads. Wiping here would only make the
/// common case — the same restaurant's staff signing in tomorrow — pay for a
/// download.
Future<void> signOut() async {
  ProductCatalog.instance.endSession();
  FloorPlanState.instance.endSession();
  SettingsService.instance.endSession();
  BusinessModuleService.instance.endSession();
  await PosService.instance.clearTerminal(clearLocation: true);
  await AuthService.instance.logout();
}
