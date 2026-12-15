import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../models/tax_model.dart';
import '../utils/api_error_helper.dart';
import 'app_mode_controller.dart';
import 'auth_service.dart';
import 'location_service.dart';
import 'pos_service.dart';

/// Synchronizes and caches POS settings, Tax Groups, Normal Tax rate, Round-Off
/// configuration (Round Up / Round Down), Floors, Tables, Payment Methods,
/// Points, and Customer Feature toggles for the Sub Terminal.
///
/// Mirrors `pos_frontend/lib/services/settings_service.dart` so Sub Terminal
/// calculations, display, and `Sync Settings` stay 100% consistent with Main POS.
class SettingsService {
  SettingsService._();
  static final SettingsService instance = SettingsService._();

  static const String kRoundOffTypeUp = 'Round Up';
  static const String kRoundOffTypeDown = 'Round Down';

  /// Optional test HTTP client override. When null, delegates to
  /// [PosService.instance.client] so mocks configured on either service work.
  http.Client? client;
  http.Client get _client => client ?? PosService.instance.httpClient;

  final ValueNotifier<int> syncRevision = ValueNotifier<int>(0);
  final ValueNotifier<double> taxPercentageNotifier = ValueNotifier<double>(5.0);
  final ValueNotifier<List<TaxItemModel>> taxesNotifier =
      ValueNotifier<List<TaxItemModel>>(const []);
  final ValueNotifier<List<TaxGroupModel>> taxGroupsNotifier =
      ValueNotifier<List<TaxGroupModel>>(const []);
  final ValueNotifier<TaxGroupModel?> activeTaxGroupNotifier =
      ValueNotifier<TaxGroupModel?>(null);
  final ValueNotifier<bool> productBasedTaxAllowedNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> productBasedTaxEnabledNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<String> taxModeNotifier =
      ValueNotifier<String>('overall_tax_only');
  final ValueNotifier<({bool enabled, String type, double value})>
      roundOffNotifier = ValueNotifier(
    (enabled: true, type: kRoundOffTypeUp, value: 0.05),
  );

  bool _loaded = false;
  String? _loadedBusinessId;
  int? _loadedLocationId;
  double _cachedTaxPercentage = 5.0;
  List<TaxItemModel> _cachedTaxes = const [];
  List<TaxGroupModel> _cachedTaxGroups = const [];
  TaxGroupModel? _cachedActiveTaxGroup;
  bool _cachedProductBasedTaxAllowed = false;
  bool _cachedProductBasedTaxEnabled = false;
  String _cachedTaxMode = 'overall_tax_only';
  ({bool enabled, String type, double value}) _cachedRoundOff = (
    enabled: true,
    type: kRoundOffTypeUp,
    value: 0.05,
  );
  List<FloorModel> _cachedFloors = const [];
  List<TableModel> _cachedTables = const [];
  List<Map<String, dynamic>> _cachedPaymentMethods = const [];
  int? _cachedLanPrinterCount;
  DateTime? _cachedSyncedAt;
  bool _cachedSalesCommissionEnabled = false;
  Future<Map<String, dynamic>>? _inFlightSync;

  double get taxPercentageSync => _cachedTaxPercentage;
  List<TaxItemModel> get cachedTaxes => _cachedTaxes;
  List<TaxGroupModel> get cachedTaxGroups => _cachedTaxGroups;
  TaxGroupModel? get cachedActiveTaxGroup => _cachedActiveTaxGroup;
  TaxGroupModel? getActiveTaxGroupSync() => _cachedActiveTaxGroup;
  bool get productBasedTaxAllowedSync => _cachedProductBasedTaxAllowed;
  bool get productBasedTaxEnabledSync =>
      _cachedProductBasedTaxAllowed && _cachedProductBasedTaxEnabled;
  String get taxModeSync => _cachedTaxMode;

  static String deriveTaxMode({
    TaxGroupModel? activeTaxGroup,
    bool productBasedTaxAllowed = false,
    bool productBasedTaxEnabled = false,
  }) {
    final hasGroup = activeTaxGroup != null &&
        activeTaxGroup.id > 0 &&
        activeTaxGroup.taxes.isNotEmpty;
    final pTaxOn = productBasedTaxAllowed && productBasedTaxEnabled;
    if (hasGroup && pTaxOn) return 'tax_group_with_product_tax';
    if (!hasGroup && pTaxOn) return 'overall_tax_with_product_tax';
    if (hasGroup) return 'tax_group_only';
    return 'overall_tax_only';
  }

  static String formatTaxModeLabel(String mode) {
    switch (mode) {
      case 'tax_group_with_product_tax':
        return 'Tax Group + Product-Based Tax';
      case 'overall_tax_with_product_tax':
        return 'Overall Tax + Product-Based Tax';
      case 'tax_group_only':
        return 'Tax Group Only';
      case 'overall_tax_only':
      default:
        return 'Overall Tax Only';
    }
  }

  Future<bool> getProductBasedTaxEnabled() async {
    await ensureLoaded();
    return productBasedTaxEnabledSync;
  }
  ({bool enabled, String type, double value}) getRoundOffSettingsSync() =>
      _cachedRoundOff;
  List<FloorModel> get cachedFloors => _cachedFloors;
  List<TableModel> get cachedTables => _cachedTables;
  List<Map<String, dynamic>> get cachedPaymentMethods => _cachedPaymentMethods;
  int? get cachedLanPrinterCount => _cachedLanPrinterCount;
  DateTime? get cachedSyncedAt => _cachedSyncedAt;
  bool get salesCommissionEnabledSync => _cachedSalesCommissionEnabled;

  Future<bool> getSalesCommissionEnabled() async {
    await ensureLoaded();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey('sales_commission_enabled')) {
        _cachedSalesCommissionEnabled =
            prefs.getBool('sales_commission_enabled') ?? false;
        return _cachedSalesCommissionEnabled;
      }
    } catch (_) {}
    return _cachedSalesCommissionEnabled;
  }

  static double _round2(double value) =>
      (value * 100 + (value >= 0 ? 1e-9 : -1e-9)).roundToDouble() / 100.0;

  static bool _parseBool(dynamic val, {bool fallback = false}) {
    if (val == null) return fallback;
    if (val is bool) return val;
    if (val is num) return val != 0;
    final s = val.toString().trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
    return fallback;
  }

  static String normalizeRoundOffType(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.toLowerCase().contains('down')) {
      return kRoundOffTypeDown;
    }
    return kRoundOffTypeUp;
  }

  Future<String> _resolveBusinessId([String? explicit]) async {
    final direct = explicit?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final fromUser = await AuthService.instance.getBusinessId();
    if (fromUser != null && fromUser.trim().isNotEmpty) {
      return fromUser.trim();
    }
    final fromTerminal = PosService.instance.terminal?.businessId.trim();
    if (fromTerminal != null && fromTerminal.isNotEmpty) {
      return fromTerminal;
    }
    return '';
  }

  Future<int?> _resolveLocationId([int? explicit]) async {
    if (explicit != null && explicit > 0) return explicit;
    final fromLoc = LocationService.instance.currentLocationId;
    if (fromLoc != null && fromLoc > 0) return fromLoc;
    final fromTerminal = PosService.instance.terminal?.locationId;
    if (fromTerminal != null && fromTerminal > 0) return fromTerminal;
    final fromAuth = await AuthService.instance.getLocationId();
    if (fromAuth != null && fromAuth > 0) return fromAuth;
    return null;
  }

  Uri _buildUri(String path, {String? businessId, int? locationId}) {
    final uri = Uri.parse('${AppConstants.baseUrl}$path');
    final bId = businessId?.trim() ?? '';
    final qp = <String, String>{...uri.queryParameters};
    if (bId.isNotEmpty) qp['business_id'] = bId;
    if (locationId != null && locationId > 0) qp['location_id'] = '$locationId';
    if (qp.isEmpty) return uri;
    return uri.replace(queryParameters: qp);
  }

  Future<Map<String, String>> _headers({
    bool json = false,
    String? businessId,
    int? locationId,
  }) async {
    return AuthService.instance.authHeaders(
      json: json,
      businessId: businessId,
      locationId: locationId,
      terminalId: PosService.instance.terminal?.id,
    );
  }

  void _clearInMemoryState() {
    _loaded = false;
    _loadedBusinessId = null;
    _loadedLocationId = null;
    _cachedTaxPercentage = 5.0;
    _cachedTaxes = const [];
    _cachedTaxGroups = const [];
    _cachedActiveTaxGroup = null;
    _cachedProductBasedTaxAllowed = false;
    _cachedProductBasedTaxEnabled = false;
    _cachedTaxMode = 'overall_tax_only';
    _cachedRoundOff = (enabled: true, type: kRoundOffTypeUp, value: 0.05);
    _cachedFloors = const [];
    _cachedTables = const [];
    _cachedPaymentMethods = const [];
    _cachedLanPrinterCount = null;
    _cachedSyncedAt = null;
    _cachedSalesCommissionEnabled = false;
    taxPercentageNotifier.value = _cachedTaxPercentage;
    taxesNotifier.value = _cachedTaxes;
    taxGroupsNotifier.value = _cachedTaxGroups;
    activeTaxGroupNotifier.value = null;
    productBasedTaxAllowedNotifier.value = false;
    productBasedTaxEnabledNotifier.value = false;
    taxModeNotifier.value = 'overall_tax_only';
    roundOffNotifier.value = _cachedRoundOff;
  }

  /// Drops in-memory session state on sign-out while preserving disk storage for
  /// faster startup on next sign-in by the same business.
  void endSession() {
    _inFlightSync = null;
    _clearInMemoryState();
  }

  @visibleForTesting
  void resetForTests() {
    _inFlightSync = null;
    _clearInMemoryState();
    client = null;
  }

  /// Clears branch-scoped synced settings from memory and [SharedPreferences]
  /// when switching Business Locations so stale taxes, round-off, or floor/payment
  /// configurations from another branch cannot leak across.
  Future<void> clearBranchSyncedSettings() async {
    _inFlightSync = null;
    _clearInMemoryState();
    try {
      final prefs = await SharedPreferences.getInstance();
      const keysToRemove = <String>[
        AppConstants.prefSyncedBusinessId,
        AppConstants.prefSyncedLocationId,
        AppConstants.prefSyncedSettingsAt,
        AppConstants.prefSyncedSettingsJson,
        AppConstants.prefSyncedTax,
        AppConstants.prefTax,
        AppConstants.prefTaxesJson,
        AppConstants.prefTaxGroupsJson,
        AppConstants.prefActiveTaxGroupId,
        AppConstants.prefActiveTaxGroupJson,
        AppConstants.prefProductBasedTaxAllowed,
        AppConstants.prefProductBasedTaxEnabled,
        AppConstants.prefTaxMode,
        AppConstants.prefSyncedFloorsJson,
        AppConstants.prefSyncedTablesJson,
        AppConstants.prefSyncedPaymentMethodsJson,
        AppConstants.prefSyncedLanPrinterCount,
        AppConstants.prefRoundOffEnabled,
        AppConstants.prefSyncedRoundOffEnabled,
        AppConstants.prefRoundOffType,
        AppConstants.prefSyncedRoundOffType,
        AppConstants.prefRoundOffValue,
        AppConstants.prefSyncedRoundOffValue,
        AppConstants.prefQrOrderType,
        AppConstants.prefSyncedQrOrderType,
        'view_orders_mode',
        'show_print_qr_cart',
        'register_with_password',
        'smart_ordering_base_url',
        'configured_points_value',
        'configured_points_min_order_amount',
        'configured_points_redeem_amount',
        'customer_credits_enabled',
        'customer_points_enabled',
        'sales_commission_enabled',
      ];
      for (final key in keysToRemove) {
        await prefs.remove(key);
      }
    } catch (_) {}
    syncRevision.value++;
  }

  /// Hydrates tax, active tax group, round-off, and synced settings caches from
  /// [SharedPreferences] without performing network requests.
  Future<void> ensureLoaded({bool forceReload = false}) async {
    final currentBiz = await _resolveBusinessId();
    final currentLoc = await _resolveLocationId();
    final bizChanged = currentBiz.isNotEmpty &&
        _loadedBusinessId != null &&
        _loadedBusinessId!.isNotEmpty &&
        _loadedBusinessId != currentBiz;
    final locChanged = currentLoc != null &&
        currentLoc > 0 &&
        _loadedLocationId != null &&
        _loadedLocationId! > 0 &&
        _loadedLocationId != currentLoc;

    if (!forceReload && _loaded && !bizChanged && !locChanged) {
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final storedBiz =
          prefs.getString(AppConstants.prefSyncedBusinessId)?.trim() ?? '';
      final storedLoc = prefs.getInt(AppConstants.prefSyncedLocationId);

      // If cached settings belong to another business or branch, do not apply them.
      if ((currentBiz.isNotEmpty &&
              storedBiz.isNotEmpty &&
              storedBiz != currentBiz) ||
          (currentLoc != null &&
              currentLoc > 0 &&
              storedLoc != null &&
              storedLoc > 0 &&
              storedLoc != currentLoc)) {
        _clearInMemoryState();
        _loaded = true;
        _loadedBusinessId = currentBiz;
        _loadedLocationId = currentLoc;
        return;
      }

      final tax = prefs.getDouble(AppConstants.prefTax) ??
          prefs.getDouble(AppConstants.prefSyncedTax) ??
          5.0;
      _cachedTaxPercentage = tax;
      taxPercentageNotifier.value = tax;

      await getLocalTaxes(forceReload: true);
      await getLocalTaxGroups(forceReload: true);
      await getLocalActiveTaxGroup(forceReload: true);

      final pTaxAllowed =
          prefs.getBool(AppConstants.prefProductBasedTaxAllowed) ?? false;
      final pTaxEnabledRaw =
          prefs.getBool(AppConstants.prefProductBasedTaxEnabled) ?? false;
      final effectivePTaxEnabled = pTaxAllowed && pTaxEnabledRaw;
      final savedTaxMode = prefs.getString(AppConstants.prefTaxMode) ??
          deriveTaxMode(
            activeTaxGroup: _cachedActiveTaxGroup,
            productBasedTaxAllowed: pTaxAllowed,
            productBasedTaxEnabled: effectivePTaxEnabled,
          );
      _cachedProductBasedTaxAllowed = pTaxAllowed;
      _cachedProductBasedTaxEnabled = effectivePTaxEnabled;
      _cachedTaxMode = savedTaxMode;
      productBasedTaxAllowedNotifier.value = pTaxAllowed;
      productBasedTaxEnabledNotifier.value = effectivePTaxEnabled;
      taxModeNotifier.value = savedTaxMode;

      final roEnabled = prefs.getBool(AppConstants.prefRoundOffEnabled) ??
          prefs.getBool(AppConstants.prefSyncedRoundOffEnabled) ??
          true;
      final roType = normalizeRoundOffType(
        prefs.getString(AppConstants.prefRoundOffType) ??
            prefs.getString(AppConstants.prefSyncedRoundOffType),
      );
      final roValRaw = prefs.getDouble(AppConstants.prefRoundOffValue) ??
          prefs.getDouble(AppConstants.prefSyncedRoundOffValue);
      final roVal = (roValRaw != null && roValRaw > 0) ? roValRaw : 0.05;
      _cachedRoundOff = (enabled: roEnabled, type: roType, value: roVal);
      roundOffNotifier.value = _cachedRoundOff;

      await getLocalFloors(forceReload: true);
      await getLocalTables(forceReload: true);
      await getLocalPaymentMethods(forceReload: true);

      _cachedLanPrinterCount =
          prefs.getInt(AppConstants.prefSyncedLanPrinterCount);
      _cachedSalesCommissionEnabled =
          prefs.getBool('sales_commission_enabled') ?? false;
      final syncedAtStr = prefs.getString(AppConstants.prefSyncedSettingsAt);
      _cachedSyncedAt =
          syncedAtStr != null ? DateTime.tryParse(syncedAtStr) : null;

      _loadedBusinessId = currentBiz.isNotEmpty ? currentBiz : storedBiz;
      _loadedLocationId = currentLoc ?? storedLoc;
      _loaded = true;
    } catch (_) {
      _loaded = true;
    }
  }

  Future<void> ensureMultiTaxCacheLoaded() async {
    await getLocalTaxes(forceReload: _cachedTaxes.isEmpty);
    await getLocalTaxGroups(forceReload: _cachedTaxGroups.isEmpty);
    await getLocalActiveTaxGroup(forceReload: true);
  }

  Future<double> getTaxPercentage() async {
    await ensureLoaded();
    return _cachedTaxPercentage;
  }

  Future<double?> getLocalTax() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getDouble(AppConstants.prefTax) ??
          prefs.getDouble(AppConstants.prefSyncedTax);
    } catch (_) {
      return null;
    }
  }

  Future<({bool enabled, String type, double value})>
      getRoundOffSettings() async {
    await ensureLoaded();
    return _cachedRoundOff;
  }

  TaxGroupModel? getTaxGroupByIdSync(int? taxGroupId) {
    if (taxGroupId == null || taxGroupId <= 0) return null;
    for (final g in _cachedTaxGroups) {
      if (g.id == taxGroupId) return g;
    }
    return null;
  }

  Future<void> saveLocalTaxes(List<TaxItemModel> items) async {
    final activeList = items.where((t) => t.status != 'Inactive').toList();
    _cachedTaxes = List.unmodifiable(activeList);
    taxesNotifier.value = _cachedTaxes;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.prefTaxesJson,
        jsonEncode(activeList.map((t) => t.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<TaxItemModel>> getLocalTaxes({bool forceReload = false}) async {
    if (!forceReload && _cachedTaxes.isNotEmpty) return _cachedTaxes;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefTaxesJson);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final parsed = decoded
              .whereType<Map>()
              .map((e) => TaxItemModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          _cachedTaxes = List.unmodifiable(parsed);
          taxesNotifier.value = _cachedTaxes;
          return _cachedTaxes;
        }
      }
    } catch (_) {}
    _cachedTaxes = const [];
    taxesNotifier.value = _cachedTaxes;
    return _cachedTaxes;
  }

  Future<void> saveLocalTaxGroups(List<TaxGroupModel> groups) async {
    final activeList = groups.where((g) => g.status != 'Inactive').toList();
    _cachedTaxGroups = List.unmodifiable(activeList);
    taxGroupsNotifier.value = _cachedTaxGroups;
    if (_cachedActiveTaxGroup != null) {
      final refreshed = getTaxGroupByIdSync(_cachedActiveTaxGroup!.id);
      if (refreshed != null && refreshed.taxes.isNotEmpty) {
        _cachedActiveTaxGroup = refreshed;
        activeTaxGroupNotifier.value = refreshed;
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.prefTaxGroupsJson,
        jsonEncode(activeList.map((g) => g.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<TaxGroupModel>> getLocalTaxGroups({
    bool forceReload = false,
  }) async {
    if (!forceReload && _cachedTaxGroups.isNotEmpty) return _cachedTaxGroups;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefTaxGroupsJson);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final parsed = decoded
              .whereType<Map>()
              .map((e) => TaxGroupModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          _cachedTaxGroups = List.unmodifiable(parsed);
          taxGroupsNotifier.value = _cachedTaxGroups;
          return _cachedTaxGroups;
        }
      }
    } catch (_) {}
    _cachedTaxGroups = const [];
    taxGroupsNotifier.value = _cachedTaxGroups;
    return _cachedTaxGroups;
  }

  Future<void> saveLocalActiveTaxGroup(TaxGroupModel? group) async {
    final effectiveGroup =
        (group != null && group.id > 0 && group.isActive && group.taxes.isNotEmpty)
            ? group
            : null;
    _cachedActiveTaxGroup = effectiveGroup;
    activeTaxGroupNotifier.value = effectiveGroup;

    try {
      final prefs = await SharedPreferences.getInstance();
      if (effectiveGroup != null) {
        await prefs.setInt(AppConstants.prefActiveTaxGroupId, effectiveGroup.id);
        await prefs.setString(
          AppConstants.prefActiveTaxGroupJson,
          jsonEncode(effectiveGroup.toJson()),
        );
      } else {
        await prefs.remove(AppConstants.prefActiveTaxGroupId);
        await prefs.remove(AppConstants.prefActiveTaxGroupJson);
      }
    } catch (_) {}
  }

  Future<TaxGroupModel?> getLocalActiveTaxGroup({
    bool forceReload = false,
  }) async {
    if (!forceReload && _cachedActiveTaxGroup != null) {
      return _cachedActiveTaxGroup;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final rawJson = prefs.getString(AppConstants.prefActiveTaxGroupJson);
      if (rawJson != null && rawJson.isNotEmpty) {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          final parsed = TaxGroupModel.fromJson(
            Map<String, dynamic>.from(decoded),
          );
          if (parsed.id > 0 && parsed.isActive) {
            _cachedActiveTaxGroup = parsed;
            activeTaxGroupNotifier.value = parsed;
            return _cachedActiveTaxGroup;
          }
        }
      }

      final activeId = prefs.getInt(AppConstants.prefActiveTaxGroupId);
      if (activeId != null && activeId > 0) {
        if (_cachedTaxGroups.isEmpty) {
          await getLocalTaxGroups(forceReload: true);
        }
        final matched = getTaxGroupByIdSync(activeId);
        if (matched != null && matched.isActive) {
          _cachedActiveTaxGroup = matched;
          activeTaxGroupNotifier.value = matched;
          return _cachedActiveTaxGroup;
        }
      }
    } catch (_) {}

    _cachedActiveTaxGroup = null;
    activeTaxGroupNotifier.value = null;
    return null;
  }

  Future<List<FloorModel>> getLocalFloors({bool forceReload = false}) async {
    if (!forceReload && _cachedFloors.isNotEmpty) return _cachedFloors;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefSyncedFloorsJson);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _cachedFloors = decoded
              .whereType<Map>()
              .map((e) => FloorModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          return _cachedFloors;
        }
      }
    } catch (_) {}
    _cachedFloors = const [];
    return _cachedFloors;
  }

  Future<List<TableModel>> getLocalTables({bool forceReload = false}) async {
    if (!forceReload && _cachedTables.isNotEmpty) return _cachedTables;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefSyncedTablesJson);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _cachedTables = decoded
              .whereType<Map>()
              .map((e) => TableModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          return _cachedTables;
        }
      }
    } catch (_) {}
    _cachedTables = const [];
    return _cachedTables;
  }

  Future<List<Map<String, dynamic>>> getLocalPaymentMethods({
    bool forceReload = false,
  }) async {
    if (!forceReload && _cachedPaymentMethods.isNotEmpty) {
      return _cachedPaymentMethods;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefSyncedPaymentMethodsJson);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _cachedPaymentMethods = decoded
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          return _cachedPaymentMethods;
        }
      }
    } catch (_) {}
    _cachedPaymentMethods = const [];
    return _cachedPaymentMethods;
  }

  Future<DateTime?> getLastSyncedSettingsAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefSyncedSettingsAt);
      _cachedSyncedAt =
          (raw != null && raw.isNotEmpty) ? DateTime.tryParse(raw) : null;
    } catch (_) {
      _cachedSyncedAt = null;
    }
    return _cachedSyncedAt;
  }

  /// Synchronizes all POS settings (Normal Tax %, Individual Taxes, Tax Groups,
  /// Active Tax Group, Round-Off Up/Down, Floors, Tables, Payment Types,
  /// LAN Printers, Points, and Customer Toggles) from `/api/settings/sync`,
  /// falling back to individual endpoints on 404 — exact parity with Main POS.
  Future<Map<String, dynamic>> syncSettings({
    String? businessId,
    int? locationId,
  }) {
    final existing = _inFlightSync;
    if (existing != null) return existing;

    final future = _performSyncSettings(
      businessId: businessId,
      locationId: locationId,
    );
    _inFlightSync = future;
    future.whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    });
    return future;
  }

  Future<Map<String, dynamic>> _performSyncSettings({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return {
        'success': false,
        'offline_mode': true,
        'message': 'Settings sync is unavailable in Offline Mode.',
      };
    }
    double? tax;
    bool? roundOffEnabled;
    String? roundOffType;
    double? roundOffValue;
    int? pointsValue;
    double? pointsMinOrderAmount;
    double? pointsRedeemAmount;
    bool? customerCreditsEnabled;
    bool? customerPointsEnabled;
    bool? salesCommissionEnabled;
    bool? productBasedTaxAllowed;
    bool? productBasedTaxEnabled;
    String? syncedTaxMode;
    int? qrOrderType;
    Map<String, dynamic>? settingsObj;
    List<FloorModel>? floors;
    List<TableModel>? tables;
    List<Map<String, dynamic>>? paymentMethods;
    List<Map<String, dynamic>>? lanPrinters;
    List<TaxItemModel>? syncedTaxes;
    List<TaxGroupModel>? syncedTaxGroups;
    TaxGroupModel? syncedActiveTaxGroup;
    int? syncedActiveTaxGroupId;
    bool hasActiveTaxGroupField = false;
    String? syncedAtRaw;
    final errors = <String>[];
    var useLegacyFallback = false;

    final bId = await _resolveBusinessId(businessId);
    final locId = await _resolveLocationId(locationId);
    final reqHeaders = await _headers(businessId: bId, locationId: locId);

    void recordFailure(http.Response response) {
      final parsed = ApiErrorHelper.fromHttpResponse(response);
      final msg = parsed['message']?.toString().trim() ?? '';
      errors.add(
        msg.isNotEmpty ? msg : ApiErrorHelper.somethingWentWrongMessage,
      );
    }

    // ── 1. Unified Sync Endpoint ───────────────────────────────────
    try {
      final uri = _buildUri(
        AppConstants.syncSettingsEndpoint,
        businessId: bId,
        locationId: locId,
      );
      final response = await _client
          .get(uri, headers: reqHeaders)
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        if (body['success'] == true) {
          syncedAtRaw = body['synced_at']?.toString();
          if (body['settings'] is Map) {
            settingsObj = Map<String, dynamic>.from(body['settings'] as Map);
          }

          if (body['tax_percentage'] != null) {
            tax = AppConstants.parseDouble(body['tax_percentage'], 5.0);
          } else if (settingsObj != null &&
              settingsObj['tax_percentage'] != null) {
            tax = AppConstants.parseDouble(settingsObj['tax_percentage'], 5.0);
          }

          if (body.containsKey('round_off_enabled') ||
              (settingsObj != null &&
                  settingsObj.containsKey('round_off_enabled'))) {
            roundOffEnabled = _parseBool(
              body['round_off_enabled'] ?? settingsObj?['round_off_enabled'],
              fallback: true,
            );
          }

          final rawRoType =
              body['round_off_type'] ?? settingsObj?['round_off_type'];
          if (rawRoType != null && rawRoType.toString().trim().isNotEmpty) {
            roundOffType = normalizeRoundOffType(rawRoType.toString());
          }

          final rawRoVal =
              body['round_off_value'] ?? settingsObj?['round_off_value'];
          if (rawRoVal != null) {
            final parsed = double.tryParse(rawRoVal.toString().trim());
            if (parsed != null && parsed > 0) roundOffValue = parsed;
          }

          final rawPtsVal = body['points_value'] ?? settingsObj?['points_value'];
          if (rawPtsVal != null) {
            final parsed = int.tryParse(rawPtsVal.toString().trim());
            if (parsed != null && parsed >= 0) pointsValue = parsed;
          }
          final rawMinAmt = body['points_min_order_amount'] ??
              settingsObj?['points_min_order_amount'];
          if (rawMinAmt != null) {
            final parsed = double.tryParse(rawMinAmt.toString().trim());
            if (parsed != null && parsed >= 0) {
              pointsMinOrderAmount = _round2(parsed);
            }
          }
          final rawRedeemAmt =
              body['points_redeem_amount'] ?? settingsObj?['points_redeem_amount'];
          if (rawRedeemAmt != null) {
            final parsed = double.tryParse(rawRedeemAmt.toString().trim());
            if (parsed != null && parsed > 0) pointsRedeemAmount = _round2(parsed);
          }

          if (body.containsKey('customer_credits_enabled') ||
              (settingsObj != null &&
                  settingsObj.containsKey('customer_credits_enabled'))) {
            customerCreditsEnabled = _parseBool(
              body['customer_credits_enabled'] ??
                  settingsObj?['customer_credits_enabled'],
              fallback: true,
            );
          }
          if (body.containsKey('customer_points_enabled') ||
              (settingsObj != null &&
                  settingsObj.containsKey('customer_points_enabled'))) {
            customerPointsEnabled = _parseBool(
              body['customer_points_enabled'] ??
                  settingsObj?['customer_points_enabled'],
              fallback: true,
            );
          }
          if (body.containsKey('sales_commission_enabled') ||
              body.containsKey('is_commission_enabled') ||
              (settingsObj != null &&
                  settingsObj.containsKey('sales_commission_enabled'))) {
            salesCommissionEnabled = _parseBool(
              body['sales_commission_enabled'] ??
                  body['is_commission_enabled'] ??
                  settingsObj?['sales_commission_enabled'],
              fallback: false,
            );
          }

          if (body['floors'] is List) {
            floors = (body['floors'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => FloorModel.fromJson(Map<String, dynamic>.from(e)))
                .toList();
          }

          if (body['tables'] is List) {
            tables = (body['tables'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => TableModel.fromJson(Map<String, dynamic>.from(e)))
                .toList();
          }

          if (body['payment_methods'] is List) {
            paymentMethods = (body['payment_methods'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }

          if (body['lan_printers'] is List) {
            lanPrinters = (body['lan_printers'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }

          if (body['taxes'] is List) {
            syncedTaxes = (body['taxes'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => TaxItemModel.fromJson(Map<String, dynamic>.from(e)))
                .toList();
          }

          if (body['tax_groups'] is List) {
            syncedTaxGroups = (body['tax_groups'] as List<dynamic>)
                .whereType<Map>()
                .map(
                  (e) => TaxGroupModel.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList();
          }

          if (body.containsKey('active_tax_group_id') ||
              (settingsObj != null &&
                  settingsObj.containsKey('active_tax_group_id'))) {
            hasActiveTaxGroupField = true;
            final rawActiveId = body['active_tax_group_id'] ??
                settingsObj?['active_tax_group_id'];
            final parsedActiveId = int.tryParse(rawActiveId?.toString() ?? '');
            syncedActiveTaxGroupId =
                (parsedActiveId != null && parsedActiveId > 0)
                    ? parsedActiveId
                    : null;
          }

          if (body['active_tax_group'] is Map) {
            hasActiveTaxGroupField = true;
            syncedActiveTaxGroup = TaxGroupModel.fromJson(
              Map<String, dynamic>.from(body['active_tax_group'] as Map),
            );
            syncedActiveTaxGroupId ??=
                syncedActiveTaxGroup.id > 0 ? syncedActiveTaxGroup.id : null;
          } else if (body.containsKey('active_tax_group') &&
              body['active_tax_group'] == null) {
            hasActiveTaxGroupField = true;
          }

          if (body.containsKey('product_based_tax_allowed') ||
              (settingsObj != null &&
                  settingsObj.containsKey('product_based_tax_allowed'))) {
            productBasedTaxAllowed = _parseBool(
              body['product_based_tax_allowed'] ??
                  settingsObj?['product_based_tax_allowed'],
              fallback: false,
            );
          }
          if (body.containsKey('product_based_tax_enabled') ||
              (settingsObj != null &&
                  settingsObj.containsKey('product_based_tax_enabled'))) {
            productBasedTaxEnabled = _parseBool(
              body['product_based_tax_enabled'] ??
                  settingsObj?['product_based_tax_enabled'],
              fallback: false,
            );
          }
          final rawMode = body['tax_mode'] ?? settingsObj?['tax_mode'];
          if (rawMode != null && rawMode.toString().trim().isNotEmpty) {
            syncedTaxMode = rawMode.toString().trim();
          }

          final rawOrderType = body['order_type'] ??
              body['qr_order_type'] ??
              settingsObj?['qr_order_type'];
          if (rawOrderType != null) {
            qrOrderType = int.tryParse(rawOrderType.toString());
          }
        } else {
          final msg = body['message']?.toString().trim() ?? '';
          errors.add(msg.isNotEmpty ? msg : 'Unable to sync settings.');
        }
      } else if (response.statusCode == 404) {
        useLegacyFallback = true;
      } else {
        recordFailure(response);
      }
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      errors.add(
        err['message']?.toString() ?? ApiErrorHelper.internetUnavailableMessage,
      );
      debugPrint('SubTerminal SyncSettings error: $e');
    }

    // ── 2. Fallback for legacy backends or partial responses ───────
    if (errors.isEmpty && (useLegacyFallback || tax == null)) {
      try {
        final uri = _buildUri(
          AppConstants.settingsEndpoint,
          businessId: bId,
          locationId: locId,
        );
        final res = await _client
            .get(uri, headers: reqHeaders)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          if (body['success'] == true) {
            final s = body['settings'] is Map
                ? Map<String, dynamic>.from(body['settings'] as Map)
                : <String, dynamic>{};
            settingsObj ??= s;
            tax = AppConstants.parseDouble(
              body['tax_percentage'] ?? s['tax_percentage'],
              5.0,
            );
            if (roundOffEnabled == null &&
                (body.containsKey('round_off_enabled') ||
                    s.containsKey('round_off_enabled'))) {
              roundOffEnabled = _parseBool(
                body['round_off_enabled'] ?? s['round_off_enabled'],
                fallback: true,
              );
            }
            roundOffType ??= (body['round_off_type'] ?? s['round_off_type']) != null
                ? normalizeRoundOffType(
                    (body['round_off_type'] ?? s['round_off_type']).toString(),
                  )
                : null;
            if (roundOffValue == null) {
              final rawV = body['round_off_value'] ?? s['round_off_value'];
              final parsedV = rawV != null ? double.tryParse(rawV.toString()) : null;
              if (parsedV != null && parsedV > 0) roundOffValue = parsedV;
            }
            if (salesCommissionEnabled == null &&
                (body.containsKey('sales_commission_enabled') ||
                    body.containsKey('is_commission_enabled') ||
                    s.containsKey('sales_commission_enabled'))) {
              salesCommissionEnabled = _parseBool(
                body['sales_commission_enabled'] ??
                    body['is_commission_enabled'] ??
                    s['sales_commission_enabled'],
                fallback: false,
              );
            }
          }
        } else {
          recordFailure(res);
        }
      } catch (e) {
        errors.add('Could not sync base settings.');
        debugPrint('SubTerminal legacy settings fallback failed: $e');
      }
    }

    if (errors.isEmpty &&
        (useLegacyFallback || syncedTaxes == null || syncedTaxGroups == null)) {
      try {
        final uri = _buildUri(
          AppConstants.taxesEndpoint,
          businessId: bId,
          locationId: locId,
        );
        final res = await _client
            .get(uri, headers: reqHeaders)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          if (body['success'] == true) {
            if (body['taxes'] is List) {
              syncedTaxes ??= (body['taxes'] as List<dynamic>)
                  .whereType<Map>()
                  .map(
                    (e) => TaxItemModel.fromJson(Map<String, dynamic>.from(e)),
                  )
                  .toList();
            }
            if (body['tax_groups'] is List) {
              syncedTaxGroups ??= (body['tax_groups'] as List<dynamic>)
                  .whereType<Map>()
                  .map(
                    (e) => TaxGroupModel.fromJson(Map<String, dynamic>.from(e)),
                  )
                  .toList();
            }
            if (!hasActiveTaxGroupField &&
                body.containsKey('active_tax_group_id')) {
              hasActiveTaxGroupField = true;
              final parsedId = int.tryParse(
                body['active_tax_group_id']?.toString() ?? '',
              );
              syncedActiveTaxGroupId =
                  (parsedId != null && parsedId > 0) ? parsedId : null;
            }
            if (syncedActiveTaxGroup == null && body['active_tax_group'] is Map) {
              hasActiveTaxGroupField = true;
              syncedActiveTaxGroup = TaxGroupModel.fromJson(
                Map<String, dynamic>.from(body['active_tax_group'] as Map),
              );
              syncedActiveTaxGroupId ??=
                  syncedActiveTaxGroup.id > 0 ? syncedActiveTaxGroup.id : null;
            }
            if (productBasedTaxAllowed == null &&
                body.containsKey('product_based_tax_allowed')) {
              productBasedTaxAllowed = _parseBool(
                body['product_based_tax_allowed'],
                fallback: false,
              );
            }
            if (productBasedTaxEnabled == null &&
                body.containsKey('product_based_tax_enabled')) {
              productBasedTaxEnabled = _parseBool(
                body['product_based_tax_enabled'],
                fallback: false,
              );
            }
            if (syncedTaxMode == null &&
                body['tax_mode'] != null &&
                body['tax_mode'].toString().trim().isNotEmpty) {
              syncedTaxMode = body['tax_mode'].toString().trim();
            }
          }
        }
      } catch (e) {
        debugPrint('SubTerminal legacy /api/taxes fallback failed: $e');
      }
    }

    if (errors.isEmpty && (useLegacyFallback || floors == null)) {
      try {
        final uri = _buildUri(
          AppConstants.floorsEndpoint,
          businessId: bId,
          locationId: locId,
        );
        final res = await _client
            .get(uri, headers: reqHeaders)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          if (body['success'] == true && body['floors'] is List) {
            floors = (body['floors'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => FloorModel.fromJson(Map<String, dynamic>.from(e)))
                .toList();
          }
        }
      } catch (_) {}
    }

    if (errors.isEmpty && (useLegacyFallback || tables == null)) {
      try {
        final uri = _buildUri(
          AppConstants.tablesEndpoint,
          businessId: bId,
          locationId: locId,
        );
        final res = await _client
            .get(uri, headers: reqHeaders)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          if (body['success'] == true && body['tables'] is List) {
            tables = (body['tables'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => TableModel.fromJson(Map<String, dynamic>.from(e)))
                .toList();
          }
        }
      } catch (_) {}
    }

    if (errors.isEmpty && (useLegacyFallback || paymentMethods == null)) {
      try {
        final uri = _buildUri(
          AppConstants.paymentMethodsEndpoint,
          businessId: bId,
          locationId: locId,
        );
        final res = await _client
            .get(uri, headers: reqHeaders)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          if (body['success'] == true && body['payment_methods'] is List) {
            paymentMethods = (body['payment_methods'] as List<dynamic>)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
        }
      } catch (_) {}
    }

    // ── 3. Persist locally to SharedPreferences & memory caches ─────
    final parsedSyncedAt =
        syncedAtRaw != null ? DateTime.tryParse(syncedAtRaw) : null;
    final nowDt = parsedSyncedAt ?? DateTime.now();
    final nowIso = nowDt.toIso8601String();

    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {}

    if (settingsObj != null) {
      try {
        await prefs?.setString(
          AppConstants.prefSyncedSettingsJson,
          jsonEncode(settingsObj),
        );
        final mode = settingsObj['view_orders_mode']?.toString();
        if (mode != null && mode.isNotEmpty) {
          await prefs?.setString('view_orders_mode', mode);
        }
        if (settingsObj.containsKey('show_print_qr_cart')) {
          await prefs?.setBool(
            'show_print_qr_cart',
            _parseBool(settingsObj['show_print_qr_cart']),
          );
        }
        if (settingsObj.containsKey('register_with_password')) {
          await prefs?.setBool(
            'register_with_password',
            _parseBool(settingsObj['register_with_password']),
          );
        }
        final soUrl = settingsObj['smart_ordering_base_url']?.toString();
        if (soUrl != null && soUrl.isNotEmpty) {
          await prefs?.setString('smart_ordering_base_url', soUrl);
        }
      } catch (_) {}
    }

    if (tax != null) {
      _cachedTaxPercentage = tax;
      taxPercentageNotifier.value = tax;
      try {
        await prefs?.setDouble(AppConstants.prefTax, tax);
        await prefs?.setDouble(AppConstants.prefSyncedTax, tax);
      } catch (_) {}
    }

    if (syncedTaxes != null) {
      await saveLocalTaxes(syncedTaxes);
    }

    if (syncedTaxGroups != null) {
      await saveLocalTaxGroups(syncedTaxGroups);
    }

    if (syncedActiveTaxGroup != null) {
      final resolvedGroup = syncedActiveTaxGroup.taxes.isNotEmpty
          ? syncedActiveTaxGroup
          : (getTaxGroupByIdSync(syncedActiveTaxGroup.id) ??
              syncedActiveTaxGroup);
      await saveLocalActiveTaxGroup(resolvedGroup);
    } else if (hasActiveTaxGroupField) {
      if (syncedActiveTaxGroupId != null && syncedActiveTaxGroupId > 0) {
        final matchedGroup = getTaxGroupByIdSync(syncedActiveTaxGroupId);
        await saveLocalActiveTaxGroup(matchedGroup);
      } else {
        await saveLocalActiveTaxGroup(null);
      }
    } else if (syncedTaxGroups != null && _cachedActiveTaxGroup != null) {
      final refreshed = getTaxGroupByIdSync(_cachedActiveTaxGroup!.id);
      await saveLocalActiveTaxGroup(refreshed);
    }

    if (productBasedTaxAllowed != null ||
        productBasedTaxEnabled != null ||
        syncedTaxMode != null) {
      final nextAllowed = productBasedTaxAllowed ?? _cachedProductBasedTaxAllowed;
      final rawEnabled = productBasedTaxEnabled ?? _cachedProductBasedTaxEnabled;
      final nextEnabled = nextAllowed && rawEnabled;
      final nextMode = syncedTaxMode ??
          deriveTaxMode(
            activeTaxGroup: _cachedActiveTaxGroup,
            productBasedTaxAllowed: nextAllowed,
            productBasedTaxEnabled: nextEnabled,
          );
      _cachedProductBasedTaxAllowed = nextAllowed;
      _cachedProductBasedTaxEnabled = nextEnabled;
      _cachedTaxMode = nextMode;
      productBasedTaxAllowedNotifier.value = nextAllowed;
      productBasedTaxEnabledNotifier.value = nextEnabled;
      taxModeNotifier.value = nextMode;
      try {
        await prefs?.setBool(
          AppConstants.prefProductBasedTaxAllowed,
          nextAllowed,
        );
        await prefs?.setBool(
          AppConstants.prefProductBasedTaxEnabled,
          nextEnabled,
        );
        await prefs?.setString(AppConstants.prefTaxMode, nextMode);
      } catch (_) {}
    } else {
      final nextMode = deriveTaxMode(
        activeTaxGroup: _cachedActiveTaxGroup,
        productBasedTaxAllowed: _cachedProductBasedTaxAllowed,
        productBasedTaxEnabled: productBasedTaxEnabledSync,
      );
      _cachedTaxMode = nextMode;
      taxModeNotifier.value = nextMode;
    }

    if (floors != null) {
      _cachedFloors = List.unmodifiable(floors);
      try {
        await prefs?.setString(
          AppConstants.prefSyncedFloorsJson,
          jsonEncode(floors.map((f) => f.toJson()).toList()),
        );
      } catch (_) {}
    }

    if (tables != null) {
      _cachedTables = List.unmodifiable(tables);
      try {
        await prefs?.setString(
          AppConstants.prefSyncedTablesJson,
          jsonEncode(tables.map((t) => t.toJson()).toList()),
        );
      } catch (_) {}
    }

    if (paymentMethods != null) {
      _cachedPaymentMethods = List.unmodifiable(paymentMethods);
      try {
        await prefs?.setString(
          AppConstants.prefSyncedPaymentMethodsJson,
          jsonEncode(paymentMethods),
        );
      } catch (_) {}
    }

    if (lanPrinters != null) {
      _cachedLanPrinterCount = lanPrinters.length;
      try {
        await prefs?.setInt(
          AppConstants.prefSyncedLanPrinterCount,
          lanPrinters.length,
        );
      } catch (_) {}
    }

    var roChanged = false;
    var nextRoEnabled = _cachedRoundOff.enabled;
    var nextRoType = _cachedRoundOff.type;
    var nextRoValue = _cachedRoundOff.value;

    if (roundOffEnabled != null) {
      nextRoEnabled = roundOffEnabled;
      roChanged = true;
      try {
        await prefs?.setBool(AppConstants.prefRoundOffEnabled, roundOffEnabled);
        await prefs?.setBool(
          AppConstants.prefSyncedRoundOffEnabled,
          roundOffEnabled,
        );
      } catch (_) {}
    }

    if (roundOffType != null && roundOffType.isNotEmpty) {
      nextRoType = normalizeRoundOffType(roundOffType);
      roChanged = true;
      try {
        await prefs?.setString(AppConstants.prefRoundOffType, nextRoType);
        await prefs?.setString(AppConstants.prefSyncedRoundOffType, nextRoType);
      } catch (_) {}
    }

    if (roundOffValue != null && roundOffValue > 0) {
      nextRoValue = roundOffValue;
      roChanged = true;
      try {
        await prefs?.setDouble(AppConstants.prefRoundOffValue, nextRoValue);
        await prefs?.setDouble(
          AppConstants.prefSyncedRoundOffValue,
          nextRoValue,
        );
      } catch (_) {}
    }

    if (roChanged) {
      _cachedRoundOff = (
        enabled: nextRoEnabled,
        type: nextRoType,
        value: nextRoValue,
      );
      roundOffNotifier.value = _cachedRoundOff;
    }

    if (qrOrderType != null) {
      try {
        await prefs?.setInt(AppConstants.prefQrOrderType, qrOrderType);
        await prefs?.setInt(AppConstants.prefSyncedQrOrderType, qrOrderType);
      } catch (_) {}
    }

    if (pointsValue != null) {
      try {
        await prefs?.setInt('configured_points_value', pointsValue);
      } catch (_) {}
    }
    if (pointsMinOrderAmount != null) {
      try {
        await prefs?.setDouble(
          'configured_points_min_order_amount',
          pointsMinOrderAmount,
        );
      } catch (_) {}
    }
    if (pointsRedeemAmount != null) {
      try {
        await prefs?.setDouble(
          'configured_points_redeem_amount',
          pointsRedeemAmount,
        );
      } catch (_) {}
    }
    if (customerCreditsEnabled != null) {
      try {
        await prefs?.setBool(
          'customer_credits_enabled',
          customerCreditsEnabled,
        );
      } catch (_) {}
    }
    if (customerPointsEnabled != null) {
      try {
        await prefs?.setBool(
          'customer_points_enabled',
          customerPointsEnabled,
        );
      } catch (_) {}
    }
    if (salesCommissionEnabled != null) {
      _cachedSalesCommissionEnabled = salesCommissionEnabled;
      try {
        await prefs?.setBool(
          'sales_commission_enabled',
          salesCommissionEnabled,
        );
      } catch (_) {}
    }

    final persistedAny = tax != null ||
        syncedTaxes != null ||
        syncedTaxGroups != null ||
        hasActiveTaxGroupField ||
        syncedActiveTaxGroup != null ||
        productBasedTaxAllowed != null ||
        productBasedTaxEnabled != null ||
        syncedTaxMode != null ||
        floors != null ||
        tables != null ||
        paymentMethods != null ||
        lanPrinters != null ||
        qrOrderType != null ||
        roChanged ||
        pointsValue != null ||
        pointsMinOrderAmount != null ||
        pointsRedeemAmount != null ||
        customerCreditsEnabled != null ||
        customerPointsEnabled != null ||
        salesCommissionEnabled != null;

    if (persistedAny) {
      _cachedSyncedAt = nowDt;
      _loaded = true;
      _loadedBusinessId = bId;
      _loadedLocationId = locId;
      try {
        await prefs?.setString(AppConstants.prefSyncedSettingsAt, nowIso);
        if (bId.isNotEmpty) {
          await prefs?.setString(AppConstants.prefSyncedBusinessId, bId);
        }
        if (locId != null && locId > 0) {
          await prefs?.setInt(AppConstants.prefSyncedLocationId, locId);
        } else {
          await prefs?.remove(AppConstants.prefSyncedLocationId);
        }
      } catch (_) {}
      syncRevision.value++;
    }

    final success = errors.isEmpty;
    return {
      'success': success,
      'message': success ? null : errors.toSet().join('; '),
      'tax': tax,
      'taxCount': syncedTaxes?.length ?? _cachedTaxes.length,
      'taxGroupCount': syncedTaxGroups?.length ?? _cachedTaxGroups.length,
      'activeTaxGroup': _cachedActiveTaxGroup,
      'floorCount': floors?.length,
      'tableCount': tables?.length,
      'paymentMethodCount': paymentMethods?.length,
      'lanPrinterCount': lanPrinters?.length,
      'roundOffEnabled': _cachedRoundOff.enabled,
      'roundOffType': _cachedRoundOff.type,
      'roundOffValue': _cachedRoundOff.value,
      'syncedAt': nowIso,
    };
  }
}
