import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../constants/app_constants.dart';

/// Client for the existing Smart Order Delivery Partner APIs:
/// - `POST /api/delivery/partner/login`
/// - `GET /api/delivery/partner/orders`
/// - `PATCH /api/delivery/partner/orders/:id/status`
///
/// Matches `DeliveryPartnerApp.jsx` workflow and payloads identically.
class DeliveryPartnerService {
  DeliveryPartnerService._();
  static final DeliveryPartnerService instance = DeliveryPartnerService._();

  static const MethodChannel _externalLinksChannel = MethodChannel(
    'com.example.pos_subterminal_app/external_links',
  );
  static const Duration _timeout = Duration(seconds: 15);

  @visibleForTesting
  http.Client client = http.Client();

  @visibleForTesting
  Future<bool> Function({
    double? lat,
    double? lng,
    String? address,
  })? openGoogleMapsOverride;

  @visibleForTesting
  Future<bool> Function(String phone)? dialPhoneOverride;

  /// Exact workflow step progression mirrored from `DeliveryPartnerApp.jsx`.
  static const Map<String, ({String next, String label})> nextStatusMap = {
    'Pending': (next: 'Accepted', label: 'Accept Order'),
    'Accepted': (next: 'Started', label: 'Start Preparing'),
    'Started': (next: 'OutForDelivery', label: 'Out for Delivery'),
    'OutForDelivery': (next: 'Completed', label: 'Mark Delivered'),
  };

  static double? _parseCoord(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    return double.tryParse(s);
  }

  static ({double lat, double lng})? extractValidLatLng(
    Map<String, dynamic> order,
  ) {
    final lat = _parseCoord(
      order['delivery_latitude'] ?? order['customer_latitude'],
    );
    final lng = _parseCoord(
      order['delivery_longitude'] ?? order['customer_longitude'],
    );
    if (lat == null || lng == null) return null;
    if (!lat.isFinite || !lng.isFinite) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return (lat: lat, lng: lng);
  }

  static bool hasValidLatLng(Map<String, dynamic> order) =>
      extractValidLatLng(order) != null;

  static bool hasLocationTarget(Map<String, dynamic> order) {
    if (hasValidLatLng(order)) return true;
    final addr = order['delivery_address']?.toString().trim() ?? '';
    return addr.isNotEmpty;
  }

  /// Builds a Google Maps navigation URL omitting `origin` so the driver's
  /// live device GPS is used as the starting location.
  static String buildGoogleMapsNavUrl({
    double? lat,
    double? lng,
    String? address,
  }) {
    if (lat != null && lng != null) {
      final dest = Uri.encodeComponent('$lat,$lng');
      return 'https://www.google.com/maps/dir/?api=1&destination=$dest&travelmode=driving';
    }
    final dest = Uri.encodeComponent((address ?? '').trim());
    return 'https://www.google.com/maps/dir/?api=1&destination=$dest&travelmode=driving';
  }

  Map<String, String> _headers({
    required String businessId,
    required int locationId,
    String? token,
    bool json = false,
  }) {
    return {
      ...(json ? AppConstants.jsonHeaders : AppConstants.apiHeaders),
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      'x-business-id': businessId.trim(),
      'x-location-id': '$locationId',
    };
  }

  Future<Map<String, dynamic>> login({
    required String businessId,
    required int locationId,
    required String phone,
    required String password,
  }) async {
    try {
      final uri = Uri.parse(
        '${AppConstants.baseUrl}${AppConstants.deliveryPartnerLoginEndpoint}',
      );
      final response = await client
          .post(
            uri,
            headers: _headers(
              businessId: businessId,
              locationId: locationId,
              json: true,
            ),
            body: jsonEncode({
              'business_id': businessId.trim(),
              'location_id': locationId,
              'phone': phone.trim(),
              'password': password.trim(),
            }),
          )
          .timeout(_timeout);

      final decoded = _tryDecodeMap(response.body);
      final ok = response.statusCode >= 200 &&
          response.statusCode < 300 &&
          decoded['success'] == true &&
          (decoded['token']?.toString().isNotEmpty ?? false);

      return {
        ...decoded,
        'success': ok,
        'statusCode': response.statusCode,
        'authInvalid': response.statusCode == 401 || response.statusCode == 403,
        if (!ok && (decoded['message']?.toString().isEmpty ?? true))
          'message': 'Invalid phone number or password.',
      };
    } catch (_) {
      return {
        'success': false,
        'statusCode': 0,
        'networkError': true,
        'authInvalid': false,
        'message': 'Unable to reach server. Please check your connection.',
      };
    }
  }

  Future<Map<String, dynamic>> fetchOrders({
    required String businessId,
    required int locationId,
    required String token,
    bool includeCompleted = false,
  }) async {
    try {
      final uri = Uri.parse(
        '${AppConstants.baseUrl}${AppConstants.deliveryPartnerOrdersEndpoint}',
      ).replace(
        queryParameters: {
          'business_id': businessId.trim(),
          'location_id': '$locationId',
          'include_completed': includeCompleted ? 'true' : 'false',
        },
      );

      final response = await client
          .get(
            uri,
            headers: _headers(
              businessId: businessId,
              locationId: locationId,
              token: token,
            ),
          )
          .timeout(_timeout);

      final decoded = _tryDecodeMap(response.body);
      if (response.statusCode == 401) {
        return {
          'success': false,
          'statusCode': 401,
          'unauthorized': true,
          'message': 'Your session expired. Please sign in again.',
        };
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          decoded['success'] != true) {
        return {
          'success': false,
          'statusCode': response.statusCode,
          'message':
              decoded['message']?.toString() ?? 'Unable to load assigned orders.',
        };
      }
      return {
        'success': true,
        'statusCode': response.statusCode,
        'module_location_map': decoded['module_location_map'] == true ||
            decoded['module_location_map'] == 1,
        'orders': decoded['orders'] is List ? decoded['orders'] : const [],
      };
    } catch (_) {
      return {
        'success': false,
        'statusCode': 0,
        'networkError': true,
        'message': 'Network error while loading assigned orders.',
      };
    }
  }

  Future<Map<String, dynamic>> updateOrderStatus({
    required String businessId,
    required int locationId,
    required String token,
    required int orderId,
    required String nextStatus,
  }) async {
    try {
      final uri = Uri.parse(
        '${AppConstants.baseUrl}${AppConstants.deliveryPartnerOrdersEndpoint}/$orderId/status',
      ).replace(
        queryParameters: {
          'business_id': businessId.trim(),
          'location_id': '$locationId',
        },
      );

      final response = await client
          .patch(
            uri,
            headers: _headers(
              businessId: businessId,
              locationId: locationId,
              token: token,
              json: true,
            ),
            body: jsonEncode({'delivery_status': nextStatus}),
          )
          .timeout(_timeout);

      final decoded = _tryDecodeMap(response.body);
      if (response.statusCode == 401) {
        return {
          'success': false,
          'statusCode': 401,
          'unauthorized': true,
          'message': 'Your session expired. Please sign in again.',
        };
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          decoded['success'] != true) {
        return {
          'success': false,
          'statusCode': response.statusCode,
          'message':
              decoded['message']?.toString() ?? 'Failed to update status.',
        };
      }
      return {
        'success': true,
        'statusCode': response.statusCode,
        'order': decoded['order'] is Map
            ? Map<String, dynamic>.from(decoded['order'] as Map)
            : null,
      };
    } catch (_) {
      return {
        'success': false,
        'statusCode': 0,
        'networkError': true,
        'message': 'Network error while updating status.',
      };
    }
  }

  /// Opens the customer delivery destination in the Google Maps app (or
  /// browser fallback) using the driver's live device GPS as origin.
  Future<bool> openGoogleMaps({
    double? lat,
    double? lng,
    String? address,
  }) async {
    if (openGoogleMapsOverride != null) {
      return openGoogleMapsOverride!(lat: lat, lng: lng, address: address);
    }
    final webUrl = buildGoogleMapsNavUrl(lat: lat, lng: lng, address: address);
    try {
      if (Platform.isAndroid) {
        final ok = await _externalLinksChannel.invokeMethod<bool>(
          'openGoogleMaps',
          {
            'url': webUrl,
            'lat': ?lat,
            'lng': ?lng,
            if (address != null && address.trim().isNotEmpty)
              'address': address.trim(),
          },
        );
        return ok == true;
      }
      if (Platform.isWindows) {
        final res = await Process.run('cmd', ['/c', 'start', '', webUrl]);
        return res.exitCode == 0;
      }
      if (Platform.isMacOS) {
        final res = await Process.run('open', [webUrl]);
        return res.exitCode == 0;
      }
      if (Platform.isLinux) {
        final res = await Process.run('xdg-open', [webUrl]);
        return res.exitCode == 0;
      }
      return false;
    } catch (e) {
      debugPrint('DeliveryPartnerService.openGoogleMaps error: $e');
      return false;
    }
  }

  Future<bool> dialPhone(String phone) async {
    final trimmed = phone.trim();
    if (trimmed.isEmpty) return false;
    if (dialPhoneOverride != null) {
      return dialPhoneOverride!(trimmed);
    }
    try {
      if (Platform.isAndroid) {
        final ok = await _externalLinksChannel.invokeMethod<bool>(
          'dialPhone',
          {'phone': trimmed},
        );
        return ok == true;
      }
      return false;
    } catch (e) {
      debugPrint('DeliveryPartnerService.dialPhone error: $e');
      return false;
    }
  }

  Map<String, dynamic> _tryDecodeMap(String body) {
    try {
      final parsed = jsonDecode(body);
      if (parsed is Map<String, dynamic>) return parsed;
      if (parsed is Map) return Map<String, dynamic>.from(parsed);
    } catch (_) {}
    return <String, dynamic>{};
  }
}
