import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum PosConnectionMode {
  online,
  offline,
  syncing,
}

/// Manages explicit Online / Offline mode and pending queue counter for Sub-Terminal.
class AppModeController {
  AppModeController._();
  static final AppModeController instance = AppModeController._();

  static const String prefConnectionMode = 'subterminal_connection_mode';

  final ValueNotifier<PosConnectionMode> modeNotifier =
      ValueNotifier<PosConnectionMode>(PosConnectionMode.online);

  final ValueNotifier<int> pendingQueueCount = ValueNotifier<int>(0);
  final ValueNotifier<int> failedQueueCount = ValueNotifier<int>(0);

  PosConnectionMode get mode => modeNotifier.value;
  bool get isOfflineMode => modeNotifier.value == PosConnectionMode.offline;
  bool get isOnlineMode => modeNotifier.value == PosConnectionMode.online;
  bool get isSyncing => modeNotifier.value == PosConnectionMode.syncing;

  static final math.Random _rng = math.Random.secure();

  static String generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefConnectionMode)?.trim().toLowerCase();
      modeNotifier.value =
          raw == 'offline' ? PosConnectionMode.offline : PosConnectionMode.online;
    } catch (_) {}
  }

  Future<void> setOfflineMode() async {
    modeNotifier.value = PosConnectionMode.offline;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefConnectionMode, 'offline');
    } catch (_) {}
  }

  void setSyncingMode() {
    modeNotifier.value = PosConnectionMode.syncing;
  }

  Future<void> setOnlineMode() async {
    modeNotifier.value = PosConnectionMode.online;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefConnectionMode, 'online');
    } catch (_) {}
  }

  void updateQueueCounts({int? pending, int? failed}) {
    if (pending != null) pendingQueueCount.value = pending;
    if (failed != null) failedQueueCount.value = failed;
  }

  Future<void> resetForLogout() async {
    await setOnlineMode();
    pendingQueueCount.value = 0;
    failedQueueCount.value = 0;
  }
}
