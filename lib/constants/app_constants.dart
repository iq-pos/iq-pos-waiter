import 'package:flutter/material.dart';

/// Constants for the Mobile POS.
///
/// Deliberately mirrors the tablet app's palette and preference keys so the two
/// look like one product, but the apps stay separate packages — the mobile
/// build has no printing stack and no admin screens to carry.
class AppConstants {
  AppConstants._();

  // ── API ──────────────────────────────────────────
  /// Point this at the machine running pos_backend.
  ///
  /// `localhost` only works for an emulator sharing the host's loopback. On a
  /// real handset over wifi this must be the server's LAN address, e.g.
  /// `http://192.168.1.20:5000` — a phone's localhost is the phone itself.
  static const String _envBaseUrl = String.fromEnvironment('API_BASE_URL');

  /// Override at build time with `--dart-define=API_BASE_URL=https://your-server.example.com`.
  static String get baseUrl {
    if (_envBaseUrl.isNotEmpty) return _envBaseUrl;
    return 'https://admin.iqpos.in';
  }

  static const String gitHubLatestReleaseApiUrl =
      'https://api.github.com/repos/iq-pos/iq-pos-waiter/releases/latest';

  static const String loginEndpoint = '/api/auth/login';
  static const String accountModulesEndpoint = '/api/account/modules';
  static const String locationsEndpoint = '/api/locations';
  static const String terminalsEndpoint = '/api/terminals';
  static const String syncSettingsEndpoint = '/api/settings/sync';
  static const String settingsEndpoint = '/api/settings';
  static const String taxesEndpoint = '/api/taxes';
  static const String floorsEndpoint = '/api/floors';
  static const String tablesEndpoint = '/api/tables';
  static const String paymentMethodsEndpoint = '/api/payment-methods';
  static const String printersEndpoint = '/api/printers';
  static const String deliveryPartnerLoginEndpoint =
      '/api/delivery/partner/login';
  static const String deliveryPartnerOrdersEndpoint =
      '/api/delivery/partner/orders';

  static const Map<String, String> apiHeaders = {
    'ngrok-skip-browser-warning': 'true',
  };

  static const Map<String, String> jsonHeaders = {
    'Content-Type': 'application/json',
    'ngrok-skip-browser-warning': 'true',
  };

  // ── SharedPreferences Keys ───────────────────────
  static const String prefToken = 'auth_token';
  static const String prefUser = 'auth_user';
  static const String prefTerminal = 'selected_terminal';
  static const String prefLocationId = 'selected_location_id';
  static const String prefLocation = 'selected_location';
  static const String prefLastCachedLocationKey = 'last_cached_location_key';
  static const String prefMenuLayout = 'menu_layout_mode';
  static const String prefSyncedBusinessId = 'synced_settings_business_id';
  static const String prefSyncedLocationId = 'synced_settings_location_id';
  static const String prefSyncedSettingsAt = 'synced_settings_at';
  static const String prefSyncedSettingsJson = 'synced_settings_json';
  static const String prefTax = 'configured_tax_percentage';
  static const String prefSyncedTax = 'synced_tax_percentage';
  static const String prefTaxesJson = 'synced_taxes_json';
  static const String prefTaxGroupsJson = 'synced_tax_groups_json';
  static const String prefActiveTaxGroupId = 'synced_active_tax_group_id';
  static const String prefActiveTaxGroupJson = 'synced_active_tax_group_json';
  static const String prefProductBasedTaxAllowed =
      'synced_product_based_tax_allowed';
  static const String prefProductBasedTaxEnabled =
      'synced_product_based_tax_enabled';
  static const String prefTaxMode = 'synced_tax_mode';
  static const String prefRoundOffEnabled = 'configured_round_off_enabled';
  static const String prefRoundOffType = 'configured_round_off_type';
  static const String prefRoundOffValue = 'configured_round_off_value';
  static const String prefSyncedRoundOffEnabled = 'synced_round_off_enabled';
  static const String prefSyncedRoundOffType = 'synced_round_off_type';
  static const String prefSyncedRoundOffValue = 'synced_round_off_value';
  static const String prefSyncedFloorsJson = 'synced_floors_json';
  static const String prefSyncedTablesJson = 'synced_tables_json';
  static const String prefSyncedPaymentMethodsJson = 'synced_payment_methods_json';
  static const String prefSyncedLanPrinterCount = 'synced_lan_printer_count';
  static const String prefQrOrderType = 'configured_qr_order_type';
  static const String prefSyncedQrOrderType = 'synced_qr_order_type';
  static const String prefModulesCachePrefix = 'business_modules_cache_';

  // ── Palette (matches the tablet POS light theme) ──
  static const Color green = Color(0xFF3DB83A);
  static const Color greenDark = Color(0xFF2A8328);
  static const Color greenLight = Color(0xFFEFF9EF);
  static const Color greenBorder = Color(0xFFBEF2BC);
  static const Color background = Color(0xFFF5F7FA);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color border = Color(0xFFF0F0F0);
  static const Color borderMedium = Color(0xFFE0E0E0);
  static const Color textDark = Color(0xFF1C1C1E);
  static const Color textMedium = Color(0xFF6B7280);
  static const Color textLight = Color(0xFF9CA3AF);
  static const Color red = Color(0xFFEF4444);
  static const Color redLight = Color(0xFFFFF1F1);
  static const Color orange = Color(0xFFF59E0B);
  static const Color indigo = Color(0xFF6366F1);

  /// Modifier products and their chosen extras, matching the tablet POS.
  static const Color violet = Color(0xFF8B5CF6);
  static const Color violetLight = Color(0xFFF3E8FF);

  /// Combo products and the items bundled inside them.
  static const Color amber = Color(0xFFD97706);
  static const Color amberLight = Color(0xFFFEF3C7);

  // ── Helpers ──────────────────────────────────────
  static double parseDouble(dynamic val, [double defaultValue = 0.0]) {
    if (val == null) return defaultValue;
    if (val is num) return val.toDouble();
    return double.tryParse(val.toString()) ?? defaultValue;
  }

  static int parseInt(dynamic val, [int defaultValue = 0]) {
    if (val == null) return defaultValue;
    if (val is int) return val;
    if (val is num) return val.toInt();
    return int.tryParse(val.toString()) ?? defaultValue;
  }

  /// Money, formatted the way the receipts and the tablet POS do.
  static String money(num? amount) =>
      '₹${(amount ?? 0).toDouble().toStringAsFixed(2)}';

  /// Resolves an image path or URL into a reachable network URL using [baseUrl].
  /// Handles server-relative paths (/uploads/xxx), bare paths (uploads/xxx),
  /// legacy hosts (localhost/10.0.2.2/expired tunnels), and external URLs.
  static String? resolveImageUrl(String? url) {
    if (url == null) return null;
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;

    final uploadsIdx = trimmed.indexOf('/uploads/');
    if (uploadsIdx != -1) {
      final uploadPath = trimmed.substring(uploadsIdx);
      final cleanBase = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      return '$cleanBase$uploadPath';
    }

    if (trimmed.startsWith('uploads/')) {
      final cleanBase = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      return '$cleanBase/$trimmed';
    }

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }

    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final cleanPath = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return '$cleanBase$cleanPath';
  }
}
