import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';

/// Supported display modes for the Sub Terminal product menu.
enum MenuLayoutMode {
  grid,
  list,
}

/// Offline-only preference storing whether the Sub Terminal product catalogue
/// renders in a 3-column Grid View (default) or compact List View.
///
/// Backed by [SharedPreferences] so the selection survives app restarts, and
/// notifies mounted order-composer / account screens immediately.
class MenuLayoutPreference extends ChangeNotifier {
  MenuLayoutPreference._();
  static final MenuLayoutPreference instance = MenuLayoutPreference._();

  MenuLayoutMode _mode = MenuLayoutMode.grid;
  Future<void>? _loadFuture;

  MenuLayoutMode get mode => _mode;
  bool get isGrid => _mode == MenuLayoutMode.grid;
  bool get isList => _mode == MenuLayoutMode.list;

  /// Reads the saved layout mode from [SharedPreferences] once.
  Future<void> ensureLoaded() {
    return _loadFuture ??= _loadFromPrefs();
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefMenuLayout);
      final loaded =
          raw == 'list' ? MenuLayoutMode.list : MenuLayoutMode.grid;
      if (_mode != loaded) {
        _mode = loaded;
        notifyListeners();
      }
    } catch (_) {
      // Unreadable preferences keep the safe 3-column grid default.
    }
  }

  /// Switches layout mode immediately in memory and persists it locally.
  Future<void> setMode(MenuLayoutMode next) async {
    if (_mode != next) {
      _mode = next;
      notifyListeners();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.prefMenuLayout,
        next == MenuLayoutMode.list ? 'list' : 'grid',
      );
    } catch (_) {}
  }

  /// Resets in-memory state for deterministic unit/widget tests.
  @visibleForTesting
  void resetForTests() {
    _mode = MenuLayoutMode.grid;
    _loadFuture = null;
  }

  /// Forces a fresh read from [SharedPreferences] (simulates app restart in tests).
  @visibleForTesting
  Future<void> reloadForTests() async {
    _loadFuture = null;
    await ensureLoaded();
  }
}
