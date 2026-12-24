import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../models/business_module_config.dart';
import 'auth_service.dart';

/// Fetches and caches business/location module flags from the same
/// `GET /api/account/modules` API used by `iq-pos-app`.
class BusinessModuleService {
  BusinessModuleService._();
  static final BusinessModuleService instance = BusinessModuleService._();

  static const Duration _timeout = Duration(seconds: 12);
  static const List<String> _knownKeys = [
    'module_dine_in',
    'module_quick_sale',
    'module_food_delivery',
    'module_location_map',
  ];

  @visibleForTesting
  http.Client client = http.Client();

  final ValueNotifier<BusinessModuleConfig> configNotifier =
      ValueNotifier<BusinessModuleConfig>(
    BusinessModuleConfig.defaultForBusiness(''),
  );

  bool _loadedForCurrentSession = false;

  BusinessModuleConfig get currentConfig => configNotifier.value;
  bool get isDineInEnabled => configNotifier.value.isDineInEnabled;
  bool get isFoodDeliveryEnabled => configNotifier.value.isFoodDeliveryEnabled;
  bool get isLocationMapEnabled => configNotifier.value.isLocationMapEnabled;

  String _cacheKey(String businessId, int locationId) =>
      '${AppConstants.prefModulesCachePrefix}${businessId.trim()}_$locationId';

  /// Loads cached module flags (if present) immediately and refreshes from
  /// `GET /api/account/modules` on app open.
  Future<BusinessModuleConfig> initialize({
    String? businessId,
    int? locationId,
    bool forceRefresh = true,
  }) async {
    final biz = (businessId?.trim().isNotEmpty == true)
        ? businessId!.trim()
        : (await AuthService.instance.getBusinessId() ?? '');
    final loc = (locationId != null && locationId > 0)
        ? locationId
        : (await AuthService.instance.getLocationId() ?? 0);

    if (biz.isEmpty) {
      return configNotifier.value;
    }

    final cached = await _loadFromCache(biz, loc);
    if (cached != null) {
      configNotifier.value = cached;
    } else if (configNotifier.value.businessId != biz ||
        configNotifier.value.locationId != loc) {
      configNotifier.value =
          BusinessModuleConfig.defaultForBusiness(biz, locationId: loc);
    }

    if (forceRefresh || !_loadedForCurrentSession) {
      final remote = await refresh(businessId: biz, locationId: loc);
      if (remote != null) return remote;
    }
    return configNotifier.value;
  }

  Future<BusinessModuleConfig?> refresh({
    String? businessId,
    int? locationId,
  }) async {
    final biz = (businessId?.trim().isNotEmpty == true)
        ? businessId!.trim()
        : (await AuthService.instance.getBusinessId() ?? '');
    final loc = (locationId != null && locationId > 0)
        ? locationId
        : (await AuthService.instance.getLocationId() ?? 0);
    if (biz.isEmpty) return null;

    try {
      final query = <String, String>{
        'business_id': biz,
        if (loc > 0) 'location_id': '$loc',
      };
      final uri = Uri.parse(
        '${AppConstants.baseUrl}${AppConstants.accountModulesEndpoint}',
      ).replace(queryParameters: query);

      final headers = await AuthService.instance.authHeaders(
        businessId: biz,
        locationId: loc > 0 ? loc : null,
      );
      final response =
          await client.get(uri, headers: headers).timeout(_timeout);
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
        return null;
      }

      final businessMap = decoded['business'] is Map<String, dynamic>
          ? decoded['business'] as Map<String, dynamic>
          : <String, dynamic>{};
      final effMap = decoded['effective_modules'] is Map<String, dynamic>
          ? decoded['effective_modules'] as Map<String, dynamic>
          : <String, dynamic>{};

      final hasFlags = _knownKeys.any(
        (k) => effMap.containsKey(k) || businessMap.containsKey(k),
      );
      if (!hasFlags) return null;

      final apiBiz = businessMap['business_id']?.toString().trim() ?? '';
      if (apiBiz.isNotEmpty && apiBiz != biz) return null;

      final mergedBiz = <String, dynamic>{
        ...businessMap,
        'business_id': biz,
        if (loc > 0 && !businessMap.containsKey('location_id'))
          'location_id': loc,
      };
      final config = BusinessModuleConfig.fromApi(
        businessData: mergedBiz,
        effectiveModules: effMap,
      );

      configNotifier.value = config;
      _loadedForCurrentSession = true;
      await _saveToCache(config, locIdOverride: loc);
      return config;
    } catch (e) {
      debugPrint('BusinessModuleService.refresh error: $e');
      return null;
    }
  }

  void endSession() {
    _loadedForCurrentSession = false;
    configNotifier.value = BusinessModuleConfig.defaultForBusiness('');
  }

  @visibleForTesting
  void setConfigForTest(BusinessModuleConfig config) {
    _loadedForCurrentSession = true;
    configNotifier.value = config;
  }

  Future<BusinessModuleConfig?> _loadFromCache(
    String businessId,
    int locationId,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey(businessId, locationId)) ??
          (locationId > 0 ? prefs.getString(_cacheKey(businessId, 0)) : null);
      if (raw == null || raw.isEmpty) return null;
      return BusinessModuleConfig.fromJsonString(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveToCache(
    BusinessModuleConfig config, {
    int locIdOverride = 0,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final loc = config.locationId > 0 ? config.locationId : locIdOverride;
      await prefs.setString(
        _cacheKey(config.businessId, loc),
        config.toJsonString(),
      );
    } catch (_) {}
  }
}
