import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../models/location_model.dart';
import 'auth_service.dart';
import 'pos_service.dart';

class LocationFetchResult {
  final bool supported;
  final bool requestSucceeded;
  final bool unauthorized;
  final String? errorMessage;
  final List<LocationModel> locations;

  const LocationFetchResult({
    this.supported = true,
    this.requestSucceeded = true,
    this.unauthorized = false,
    this.errorMessage,
    this.locations = const [],
  });
}

/// Manages active Business Location (branch) state, persistence, and fetching
/// authorized locations for the signed-in Sub Terminal user.
class LocationService {
  LocationService._();
  static final LocationService instance = LocationService._();

  /// Optional HTTP client override for tests; defaults to [PosService.instance.httpClient].
  http.Client? clientOverride;

  final ValueNotifier<LocationModel?> currentNotifier =
      ValueNotifier<LocationModel?>(null);

  LocationModel? _current;
  LocationModel? get current => _current;

  int? get currentLocationId =>
      (_current != null && _current!.id > 0) ? _current!.id : null;

  String? get currentLocationName =>
      (_current != null && _current!.name.isNotEmpty) ? _current!.name : null;

  String? get currentLocationCode =>
      (_current != null && _current!.locationCode.isNotEmpty)
          ? _current!.locationCode
          : null;

  Future<LocationModel?> loadStoredLocation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConstants.prefLocation);
      if (raw != null && raw.isNotEmpty) {
        final loc = LocationModel.fromJsonString(raw);
        if (loc.id > 0) {
          _current = loc;
          currentNotifier.value = loc;
          return loc;
        }
      }
      final fallbackId = prefs.getInt(AppConstants.prefLocationId);
      if (fallbackId != null && fallbackId > 0) {
        final fallback = LocationModel(
          id: fallbackId,
          businessId: (await AuthService.instance.getBusinessId()) ?? '',
          name: 'Location #$fallbackId',
        );
        _current = fallback;
        currentNotifier.value = fallback;
        return fallback;
      }
    } catch (_) {}
    _current = null;
    currentNotifier.value = null;
    return null;
  }

  Future<void> saveLocation(LocationModel location) async {
    _current = location;
    currentNotifier.value = location;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(AppConstants.prefLocationId, location.id);
      await prefs.setString(AppConstants.prefLocation, location.toJsonString());
    } catch (_) {}
  }

  Future<void> clearLocation() async {
    _current = null;
    currentNotifier.value = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppConstants.prefLocationId);
      await prefs.remove(AppConstants.prefLocation);
    } catch (_) {}
  }

  void resetForTests() {
    _current = null;
    currentNotifier.value = null;
    clientOverride = null;
  }

  /// Picks the initial location to highlight when opening Terminal Selection.
  LocationModel? pickInitialLocation(
    List<LocationModel> locations, {
    int? preferredLocationId,
    int? userLocationId,
    int? terminalLocationId,
  }) {
    if (locations.isEmpty) return null;

    LocationModel? findById(int? id) {
      if (id == null || id <= 0) return null;
      for (final loc in locations) {
        if (loc.id == id) return loc;
      }
      return null;
    }

    return findById(preferredLocationId) ??
        findById(terminalLocationId) ??
        findById(userLocationId) ??
        locations.cast<LocationModel?>().firstWhere(
              (l) => l != null && l.isDefault,
              orElse: () => null,
            ) ??
        locations.first;
  }

  /// Fetches active authorized locations from `/api/locations`.
  ///
  /// When the server responds with `404` (legacy single-location backend or
  /// unstubbed test mock), returns `supported: false` so callers can degrade
  /// cleanly without blocking sub-terminal selection.
  Future<LocationFetchResult> fetchActiveLocations({
    String? businessId,
    http.Client? client,
  }) async {
    try {
      final resolvedBiz = (businessId != null && businessId.trim().isNotEmpty)
          ? businessId.trim()
          : ((await AuthService.instance.getBusinessId()) ??
              PosService.instance.terminal?.businessId ??
              (await PosService.instance.loadStoredTerminal())?.businessId ??
              '');

      final query = <String, String>{
        'status': 'Active',
        'include_inactive': 'false',
        if (resolvedBiz.isNotEmpty) 'business_id': resolvedBiz,
      };
      final uri = Uri.parse(
        '${AppConstants.baseUrl}${AppConstants.locationsEndpoint}',
      ).replace(queryParameters: query);

      final headers = await AuthService.instance.authHeaders(
        businessId: resolvedBiz.isNotEmpty ? resolvedBiz : null,
        includeLocationHeader: false,
      );
      final httpClient =
          client ?? clientOverride ?? PosService.instance.httpClient;
      final response = await httpClient
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 404) {
        return const LocationFetchResult(
          supported: false,
          requestSucceeded: false,
          locations: [],
        );
      }

      if (response.statusCode == 401 || response.statusCode == 403) {
        String? message;
        try {
          final body = jsonDecode(response.body);
          if (body is Map<String, dynamic>) {
            message = body['message']?.toString();
          }
        } catch (_) {}
        return LocationFetchResult(
          supported: true,
          requestSucceeded: false,
          unauthorized: true,
          errorMessage: message ?? 'No authorized location access.',
          locations: const [],
        );
      }

      if (response.statusCode != 200) {
        return LocationFetchResult(
          supported: true,
          requestSucceeded: false,
          errorMessage: 'Failed to load locations (${response.statusCode}).',
          locations: const [],
        );
      }

      final decoded = jsonDecode(response.body);
      final rawList = decoded is List
          ? decoded
          : (decoded is Map<String, dynamic>
              ? (decoded['locations'] ?? decoded['data'] ?? const [])
              : const []);

      if (rawList is! List) {
        return const LocationFetchResult(
          supported: false,
          requestSucceeded: false,
          locations: [],
        );
      }

      final list = <LocationModel>[];
      for (final item in rawList) {
        if (item is Map<String, dynamic>) {
          final loc = LocationModel.fromJson(item);
          if (loc.id > 0 && loc.isActive) {
            list.add(loc);
          }
        }
      }

      return LocationFetchResult(
        supported: true,
        requestSucceeded: true,
        locations: List.unmodifiable(list),
      );
    } catch (e) {
      return LocationFetchResult(
        supported: true,
        requestSucceeded: false,
        errorMessage: 'Failed to load locations: $e',
        locations: const [],
      );
    }
  }
}
