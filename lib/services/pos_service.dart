import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/app_constants.dart';
import '../data/offline_order_sqlite.dart';
import '../models/models.dart';
import '../models/tax_model.dart';
import '../utils/api_error_helper.dart';
import '../utils/order_pricing.dart';
import 'app_mode_controller.dart';
import 'auth_service.dart';
import 'location_service.dart';
import 'settings_service.dart';
import 'stock_service.dart';

/// Everything the Mobile POS reads and writes, in one service.
///
/// The handset touches a small, fixed slice of the API — terminals, the
/// catalogue, the floor plan and order creation — so splitting it across five
/// classes would be more files than behaviour.
/// The answer to "does this table already have an order open?".
///
/// Three states, not two. "I could not find out" has to be distinguishable
/// from "there is nothing there", because the two lead to opposite actions:
/// one refuses to open the cart, the other opens an empty one.
class ActiveTableOrder {
  /// Whether the server answered at all.
  final bool available;

  /// The open order, or null when the table has none.
  final Map<String, dynamic>? order;

  /// Localized failure detail when [available] is false.
  final String? errorMessage;

  const ActiveTableOrder.found(Map<String, dynamic> this.order)
      : available = true,
        errorMessage = null;

  const ActiveTableOrder.none()
      : available = true,
        order = null,
        errorMessage = null;

  const ActiveTableOrder.unavailable([this.errorMessage])
      : available = false,
        order = null;

  bool get hasOrder => order != null;
}

/// One page of products, or the reason there is none.
class ProductPageFetch {
  final List<ProductModel> products;
  final int totalPages;
  final String? error;

  const ProductPageFetch.ok(this.products, {this.totalPages = 1})
      : error = null;

  const ProductPageFetch.failed(String this.error)
      : products = const [],
        totalPages = 1;

  bool get failed => error != null;
}

/// The category list, or the reason there is none.
class CategoryFetch {
  final List<CategoryModel> categories;
  final String? error;

  const CategoryFetch.ok(this.categories) : error = null;

  const CategoryFetch.failed(String this.error) : categories = const [];

  bool get failed => error != null;
}

class PosService {
  PosService._();
  static final PosService instance = PosService._();

  /// Overridable so tests can drive the screens without a live server, the
  /// same seam the tablet app's services use.
  @visibleForTesting
  http.Client client = http.Client();

  /// Active HTTP client used by services; delegates to [client] so tests
  /// mocking [PosService.instance.client] also cover settings sync requests.
  http.Client get httpClient => client;

  static const String typeQuickSale = 'QuickSale';
  static const String typeDineIn = 'DineIn';
  static const String statusPending = 'Pending';
  static const String statusKitchenIn = 'KitchenIn';

  // ── Selected terminal ─────────────────────────────

  TerminalModel? _terminal;
  TerminalModel? get terminal => _terminal;

  Future<TerminalModel?> loadStoredTerminal() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppConstants.prefTerminal);
    if (raw == null || raw.isEmpty) return _terminal = null;

    try {
      return _terminal = TerminalModel.fromJsonString(raw);
    } catch (_) {
      await prefs.remove(AppConstants.prefTerminal);
      return _terminal = null;
    }
  }

  Future<void> selectTerminal(
    TerminalModel terminal, {
    LocationModel? location,
  }) async {
    _terminal = terminal;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.prefTerminal, terminal.toJsonString());
    if (location != null) {
      await LocationService.instance.saveLocation(location);
    } else if (terminal.locationId != null && terminal.locationId! > 0) {
      final currentLocId = LocationService.instance.currentLocationId;
      if (currentLocId != terminal.locationId) {
        await LocationService.instance.saveLocation(
          LocationModel(
            id: terminal.locationId!,
            businessId: terminal.businessId,
            name: (terminal.locationName?.isNotEmpty == true)
                ? terminal.locationName!
                : 'Location #${terminal.locationId}',
            locationCode: terminal.locationCode ?? '',
          ),
        );
      }
    }
  }

  Future<void> clearTerminal({bool clearLocation = true}) async {
    _terminal = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConstants.prefTerminal);
    if (clearLocation) {
      await LocationService.instance.clearLocation();
    }
  }

  /// Resolves the active tenant `business_id` from an explicit override,
  /// the stored signed-in user, or the selected terminal.
  Future<String> _resolveBusinessId([String? businessId]) async {
    final explicit = businessId?.trim() ?? '';
    if (explicit.isNotEmpty) return explicit;
    final fromUser = (await AuthService.instance.getBusinessId())?.trim() ?? '';
    if (fromUser.isNotEmpty) return fromUser;
    final fromTerminal = _terminal?.businessId.trim() ?? '';
    if (fromTerminal.isNotEmpty) return fromTerminal;
    return '';
  }

  /// Resolves the active branch `location_id` from an explicit override,
  /// [LocationService.currentLocationId], the selected terminal, or persisted prefs.
  Future<int?> _resolveLocationId([int? locationId]) async {
    if (locationId != null && locationId > 0) return locationId;
    final inMem = LocationService.instance.currentLocationId;
    if (inMem != null && inMem > 0) return inMem;
    final fromTerminal = _terminal?.locationId;
    if (fromTerminal != null && fromTerminal > 0) return fromTerminal;
    final fromAuth = await AuthService.instance.getLocationId();
    if (fromAuth != null && fromAuth > 0) return fromAuth;
    return null;
  }

  /// Builds a backend URI with [query], `business_id`, and `location_id` when available.
  Uri _buildUri(
    String path, {
    Map<String, String> query = const {},
    String? businessId,
    int? locationId,
    bool includeLocationQuery = true,
  }) {
    final cleanBiz = businessId?.trim() ?? '';
    final effectiveLoc = (locationId != null && locationId > 0)
        ? locationId
        : (LocationService.instance.currentLocationId ?? _terminal?.locationId);
    final params = <String, String>{
      ...query,
      if (cleanBiz.isNotEmpty) 'business_id': cleanBiz,
      if (includeLocationQuery && effectiveLoc != null && effectiveLoc > 0)
        'location_id': '$effectiveLoc',
    };
    return Uri.parse('${AppConstants.baseUrl}$path').replace(
      queryParameters: params.isEmpty ? null : params,
    );
  }

  /// Builds request headers carrying `Authorization`, `X-Business-Id`, and
  /// optional `X-Location-Id` & `X-Terminal-Id`.
  Future<Map<String, String>> _requestHeaders({
    bool json = false,
    String? businessId,
    int? locationId,
    int? terminalId,
    bool includeLocationHeader = true,
  }) {
    return AuthService.instance.authHeaders(
      json: json,
      businessId: businessId,
      locationId: locationId,
      terminalId: terminalId,
      includeLocationHeader: includeLocationHeader,
    );
  }

  /// Active Sub terminals only (optionally scoped to [locationId]).
  ///
  /// The filter is applied by the server (`type=Sub`) and asserted again below.
  /// A phone must never operate as the Primary till: Primary owns the receipt
  /// and kitchen printers, which this app has no way to drive.
  Future<Map<String, dynamic>> fetchSubTerminals({
    String? businessId,
    int? locationId,
  }) async {
    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        AppConstants.terminalsEndpoint,
        query: const {'status': 'Active', 'type': 'Sub'},
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));

      final body = ApiErrorHelper.fromHttpResponse(response);

      if (body['success'] == true) {
        final raw = body['terminals'] as List<dynamic>? ?? [];
        final terminals = raw
            .map((e) => TerminalModel.fromJson(e as Map<String, dynamic>))
            .where((t) => t.isSub)
            .toList();
        return {'success': true, 'terminals': terminals};
      }

      return {
        ...body,
        'success': false,
        'message': body['message'] ?? ApiErrorHelper.somethingWentWrongMessage,
        'terminals': <TerminalModel>[],
      };
    } catch (e) {
      return ApiErrorHelper.fromException(
        e,
        extra: {'terminals': <TerminalModel>[]},
      );
    }
  }

  /// Checks whether an active Cash Register shift is currently open on the Primary Terminal
  /// for the active/requested branch location.
  Future<Map<String, dynamic>> checkCashRegisterStatus({
    int? terminalId,
    int? locationId,
    String? businessId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return {'requestSucceeded': true, 'isOpen': true, 'offline': true};
    }

    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/cash-float/status',
        query: {
          if (terminalId != null) 'terminal_id': '$terminalId',
        },
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: terminalId,
            ),
          )
          .timeout(const Duration(seconds: 10));

      final body = ApiErrorHelper.fromHttpResponse(response);
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          body['success'] == true) {
        return {
          'requestSucceeded': true,
          'isOpen': body['isOpen'] == true,
        };
      }

      return {
        ...body,
        'requestSucceeded': false,
        'isOpen': false,
        'message': body['message']?.toString() ??
            ApiErrorHelper.somethingWentWrongMessage,
      };
    } catch (e) {
      return ApiErrorHelper.fromException(
        e,
        extra: {'requestSucceeded': false, 'isOpen': false},
      );
    }
  }

  // ── Catalogue ─────────────────────────────────────
  //
  // Both of these report failure rather than swallowing it into an empty list.
  // They used to return `[]` for "the wifi dropped" and for "this shop sells
  // nothing" alike, which was survivable while every screen refetched on open.
  // It is not survivable now that the answers are *stored*: a refresh that
  // failed would overwrite a working catalogue with nothing.

  Future<CategoryFetch> fetchCategories({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return const CategoryFetch.failed('Offline Mode is active.');
    }
    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/categories',
        query: const {'all': 'true', 'limit': '200'},
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));
      final body = ApiErrorHelper.fromHttpResponse(response);
      if (body['success'] != true) {
        return CategoryFetch.failed(
          body['message']?.toString() ?? ApiErrorHelper.somethingWentWrongMessage,
        );
      }

      return CategoryFetch.ok(
        (body['categories'] as List<dynamic>? ?? [])
            .map((e) => CategoryModel.fromJson(e as Map<String, dynamic>))
            .where((c) => c.isActive)
            .toList(),
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return CategoryFetch.failed(
        err['message']?.toString() ?? ApiErrorHelper.somethingWentWrongMessage,
      );
    }
  }

  /// One page of the product catalogue, active items only — a waiter must not
  /// be able to add a discontinued item to a ticket.
  ///
  /// Paged rather than "the first 200 and hope": a shop with 5,000 products had
  /// 4,800 of them simply unreachable from this handset. The repository walks
  /// the pages to the end and stores the result.
  /// Always includes the active Sub-Terminal's `terminal_id` (query param and
  /// `X-Terminal-Id` header) and `business_id` (`business_id` query param and
  /// `X-Business-Id` header) so the backend scopes the product catalog accurately.
  Future<ProductPageFetch> fetchProductPage({
    int page = 1,
    int limit = 500,
    DateTime? updatedSince,
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return const ProductPageFetch.failed('Offline Mode is active.');
    }
    try {
      final tid = _terminal?.id;
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/products',
        query: {
          'page': '$page',
          'limit': '$limit',
          'status': 'Active',
          if (updatedSince != null)
            'updated_since': updatedSince.toUtc().toIso8601String(),
          if (tid != null && tid > 0) 'terminal_id': '$tid',
        },
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: tid,
            ),
          )
          .timeout(const Duration(seconds: 20));
      final body = ApiErrorHelper.fromHttpResponse(response);
      if (body['success'] != true) {
        return ProductPageFetch.failed(
          body['message']?.toString() ?? ApiErrorHelper.somethingWentWrongMessage,
        );
      }

      final pagination = body['pagination'];
      return ProductPageFetch.ok(
        (body['products'] as List<dynamic>? ?? [])
            .map((e) => ProductModel.fromJson(e as Map<String, dynamic>))
            .where((p) => p.isActive)
            .toList(),
        totalPages: pagination is Map
            ? (int.tryParse('${pagination['totalPages']}') ?? 1)
            : 1,
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return ProductPageFetch.failed(
        err['message']?.toString() ?? ApiErrorHelper.somethingWentWrongMessage,
      );
    }
  }

  /// Checks `product_sync_tracking` on the backend for this Sub-Terminal before
  /// proceeding with Kitchen In or Pending Order.
  Future<Map<String, dynamic>> checkProductSyncStatus({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return {
        'sync_required': false,
        'pending_count': 0,
        'reachable': true,
        'offline_mode': true,
      };
    }
    final tid = _terminal?.id;
    if (tid == null || tid <= 0) {
      return {
        'sync_required': false,
        'pending_count': 0,
        'reachable': true,
      };
    }

    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/products/sync-status',
        query: {'terminal_id': '$tid'},
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: tid,
            ),
          )
          .timeout(const Duration(seconds: 8));
      final body = ApiErrorHelper.fromHttpResponse(response);
      if (response.statusCode == 200 && body['success'] == true) {
        return {
          ...body,
          'reachable': true,
        };
      }
      return {
        ...body,
        'sync_required': false,
        'pending_count': 0,
        'reachable': false,
        'failure_reason': body['message']?.toString() ??
            ApiErrorHelper.somethingWentWrongMessage,
      };
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return {
        ...err,
        'sync_required': false,
        'pending_count': 0,
        'reachable': false,
        'failure_reason': err['message']?.toString() ??
            ApiErrorHelper.somethingWentWrongMessage,
      };
    }
  }

  /// Fetches a single product by ID from `GET /api/products/:id`.
  Future<ProductModel?> getProduct(
    int id, {
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) return null;
    try {
      final tid = _terminal?.id;
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/products/$id',
        query: {
          if (tid != null && tid > 0) 'terminal_id': '$tid',
        },
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: tid,
            ),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      final productMap = (body is Map && body['product'] is Map)
          ? body['product']
          : (body is Map && body['data'] is Map ? body['data'] : null);
      if (body is Map && body['success'] == true && productMap is Map) {
        return ProductModel.fromJson(Map<String, dynamic>.from(productMap));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Fetches the full active/non-deleted Modifier & Modifier Set catalog bundle
  /// (`GET /api/modifiers/sync-bundle`) for initial or manual full catalog sync.
  Future<ModifierSyncBundle?> getModifierSyncBundle({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return const ModifierSyncBundle();
    }
    final bizId = await _resolveBusinessId(businessId);
    if (bizId.isEmpty) return const ModifierSyncBundle();

    try {
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/modifiers/sync-bundle',
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: _terminal?.id,
            ),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 404) {
        return const ModifierSyncBundle();
      }
      if (response.statusCode != 200) {
        return null;
      }
      final body = jsonDecode(response.body);
      if (body is! Map || body['success'] != true) return null;

      final mods = (body['modifiers'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((m) => ModifierModel.fromJson(Map<String, dynamic>.from(m)))
          .where((m) => m.id > 0)
          .toList(growable: false);

      final sets = (body['modifier_sets'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((s) => ModifierSetModel.fromJson(Map<String, dynamic>.from(s)))
          .where((s) => s.id > 0)
          .toList(growable: false);

      return ModifierSyncBundle(
        modifiers: mods,
        modifierSets: sets,
        serverTime: body['server_time']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Fetches ONLY newly added, updated, and deleted products, modifiers, and
  /// modifier sets pending for this Sub-Terminal from
  /// `GET /api/products/sync-delta?terminal_id=<id>`.
  Future<Map<String, dynamic>> fetchProductSyncDelta({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return {'success': false, 'unsupported': true, 'offline_mode': true};
    }
    final tid = _terminal?.id;
    if (tid == null || tid <= 0) {
      return {'success': false, 'unsupported': true};
    }

    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/products/sync-delta',
        query: {'terminal_id': '$tid'},
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
              terminalId: tid,
            ),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 404) {
        return {'success': false, 'unsupported': true};
      }
      return ApiErrorHelper.fromHttpResponse(response);
    } catch (e) {
      return ApiErrorHelper.fromException(e);
    }
  }

  /// Confirms to the backend that THIS Sub-Terminal has fetched the latest
  /// products/modifiers from the API AND updated its local SQLite database.
  /// Removes ONLY this Sub-Terminal's ID from `product_sync_tracking`.
  Future<bool> acknowledgeProductSync({
    List<int>? productIds,
    List<int>? modifierIds,
    List<int>? modifierSetIds,
    String? syncedBefore,
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) return false;
    final tid = _terminal?.id;
    if (tid == null || tid <= 0) return true;

    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final hasExplicit =
          (productIds != null && productIds.isNotEmpty) ||
          (modifierIds != null && modifierIds.isNotEmpty) ||
          (modifierSetIds != null && modifierSetIds.isNotEmpty);

      final uri = _buildUri(
        '/api/products/sync-ack',
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .post(
            uri,
            headers: await _requestHeaders(
              json: true,
              businessId: bizId,
              locationId: locId,
              terminalId: tid,
            ),
            body: jsonEncode({
              if (bizId.isNotEmpty) 'business_id': bizId,
              if (locId != null && locId > 0) 'location_id': locId,
              'terminal_id': tid,
              if (hasExplicit) 'product_ids': productIds ?? const <int>[],
              if (hasExplicit) 'modifier_ids': modifierIds ?? const <int>[],
              if (hasExplicit)
                'modifier_set_ids': modifierSetIds ?? const <int>[],
              if (syncedBefore != null && syncedBefore.trim().isNotEmpty)
                'synced_before': syncedBefore.trim(),
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return false;
      final body = jsonDecode(response.body);
      return body is Map && body['success'] == true;
    } catch (_) {
      return false;
    }
  }

  // ── Floor plan ────────────────────────────────────

  Future<List<FloorModel>> fetchFloors({
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) return [];
    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/floors',
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['success'] != true) return [];

      return (body['floors'] as List<dynamic>? ?? [])
          .map((e) => FloorModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<TableModel>> fetchTables({
    int? floorId,
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) return [];
    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/tables',
        query: {
          if (floorId != null) 'floor_id': '$floorId',
        },
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['success'] != true) return [];

      return (body['tables'] as List<dynamic>? ?? [])
          .map((e) => TableModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> setTableStatus(
    int tableId,
    String status, {
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) return false;
    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/tables/$tableId/status',
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .put(
            uri,
            headers: await _requestHeaders(
              json: true,
              businessId: bizId,
              locationId: locId,
            ),
            body: jsonEncode({
              'status': status,
              if (bizId.isNotEmpty) 'business_id': bizId,
              if (locId != null && locId > 0) 'location_id': locId,
            }),
          )
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      return body['success'] == true;
    } catch (_) {
      return false;
    }
  }

  // ── Orders ────────────────────────────────────────

  /// The order a seated table already has open, or null when it has none.
  ///
  /// A waiter walking back to a seated table is adding to what is there, not
  /// starting again — and the orders API replaces a table's line items with
  /// whatever is sent, so a handheld that sent only the new round would delete
  /// everything the party had already ordered. This is what the composer loads
  /// its cart from so the round is an addition rather than a replacement.
  ///
  /// The response carries `kitchen_sent_items` alongside the lines: what the
  /// kitchen has already been told, which is what the Kitchen In button is a
  /// comparison against.
  /// Answers with [ActiveTableOrder.unavailable] rather than "no order" when
  /// the server cannot be reached. The two are not interchangeable here:
  /// mistaking a dropped connection for an empty table would open a cart that
  /// looks correct and, on send, wipe the food the party is waiting for.
  Future<ActiveTableOrder> fetchActiveOrderForTable(
    int tableId, {
    String? businessId,
    int? locationId,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return const ActiveTableOrder.unavailable();
    }

    try {
      final bizId = await _resolveBusinessId(businessId);
      final locId = await _resolveLocationId(locationId);
      final uri = _buildUri(
        '/api/orders',
        query: {
          'table_id': '$tableId',
          'status': 'KitchenIn',
          'order_type': 'DineIn',
          'limit': '1',
        },
        businessId: bizId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await _requestHeaders(
              businessId: bizId,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));

      final body = ApiErrorHelper.fromHttpResponse(response);
      if (body['success'] != true) {
        return ActiveTableOrder.unavailable(body['message']?.toString());
      }

      final orders = body['orders'] as List<dynamic>? ?? [];
      if (orders.isEmpty) return const ActiveTableOrder.none();

      return ActiveTableOrder.found(
        Map<String, dynamic>.from(orders.first as Map),
      );
    } catch (e) {
      final err = ApiErrorHelper.fromException(e);
      return ActiveTableOrder.unavailable(err['message']?.toString());
    }
  }

  /// Sends an order to the backend.
  ///
  /// Only `terminal_id` is sent for the terminal — the server resolves its name
  /// and type from the terminals table, so the handset cannot claim to be a
  /// station it is not. The bearer token is what records which waiter rang it.
  /// Once the row is committed the backend broadcasts `order.created`, which is
  /// how the Primary terminal learns to print the ticket.
  Future<Map<String, dynamic>> placeOrder({
    required List<CartItem> items,
    required String orderType,
    required String orderStatus,
    String? businessId,
    int? locationId,
    double? taxPercentage,
    TaxGroupModel? taxGroup,
    bool useConfiguredTaxGroup = true,
    bool? roundOffEnabled,
    String? roundOffType,
    double? roundOffValue,
    int? floorId,
    String? floorName,
    int? tableId,
    String? tableName,
    String? customerName,
    String paymentMethod = 'Cash',
    String discountType = 'none',
    double discountValue = 0,
  }) async {
    if (items.isEmpty) {
      return {'success': false, 'message': 'Add at least one item first.'};
    }

    // Same order of operations as the main POS: discount comes off the
    // subtotal first, then active Tax Group (or fallback Normal Tax) applies,
    // and finally Round-Off (Round Up / Round Down) produces the payable total.
    // Strict Mode-Based Execution: NEVER force-reload settings over HTTP when
    // Offline Mode is selected (even when internet is available).
    final isOfflineMode = AppModeController.instance.isOfflineMode;
    await SettingsService.instance.ensureLoaded(forceReload: !isOfflineMode);
    final effectiveTaxPct =
        taxPercentage ?? await SettingsService.instance.getTaxPercentage();
    final effectiveTaxGroup = taxGroup ??
        (useConfiguredTaxGroup
            ? SettingsService.instance.getActiveTaxGroupSync()
            : null);
    final roCfg = await SettingsService.instance.getRoundOffSettings();
    final effectiveRoEnabled = roundOffEnabled ?? roCfg.enabled;
    final effectiveRoType =
        (roundOffType != null && roundOffType.trim().isNotEmpty)
            ? SettingsService.normalizeRoundOffType(roundOffType)
            : roCfg.type;
    final effectiveRoValue =
        (roundOffValue != null && roundOffValue > 0)
            ? roundOffValue
            : roCfg.value;

    final pTaxEnabled = await SettingsService.instance.getProductBasedTaxEnabled();
    final availTaxes = SettingsService.instance.cachedTaxes;
    final availGroups = SettingsService.instance.cachedTaxGroups;

    final pricing = OrderPricing.computeTotals(
      subtotal: items.fold<double>(0, (sum, i) => sum + i.lineTotal),
      normalDiscountType: discountType,
      normalDiscountValue: discountValue,
      taxPercentage: effectiveTaxPct,
      taxGroup: effectiveTaxGroup,
      roundOffEnabled: effectiveRoEnabled,
      roundOffType: effectiveRoType,
      roundOffValue: effectiveRoValue,
      productBasedTaxEnabled: pTaxEnabled,
      items: items
          .map(
            (i) => OrderPricingItem.fromProduct(
              i.product,
              lineSubtotal: i.lineTotal,
              productBasedTaxEnabled: pTaxEnabled,
              availableTaxes: availTaxes,
              availableTaxGroups: availGroups,
            ),
          )
          .toList(),
    );

    final serializedItems = List<Map<String, dynamic>>.generate(items.length, (idx) {
      final base = items[idx].toOrderItem();
      if (idx < pricing.itemTaxBreakdowns.length) {
        final tb = pricing.itemTaxBreakdowns[idx];
        base['tax_breakdown'] = tb.toJson();
        if (tb.productTaxEnabled) {
          base['product_tax_enabled'] = true;
        }
      }
      return base;
    });

    if (AppModeController.instance.isOfflineMode) {
      if (orderType == typeDineIn) {
        return {
          'success': false,
          'message':
              'Primary POS Offline Mode does not support Dine-In ordering from Sub-Terminals.',
        };
      }
      final resolvedBizId = await _resolveBusinessId(businessId);
      final resolvedLocId = await _resolveLocationId(locationId);
      final user = await AuthService.instance.getStoredUser();
      final offlinePayload = <String, dynamic>{
        'client_order_uuid': AppModeController.generateUuidV4(),
        'offline_created_at': DateTime.now().toUtc().toIso8601String(),
        if (resolvedBizId.isNotEmpty) 'business_id': resolvedBizId,
        if (resolvedLocId != null && resolvedLocId > 0)
          'location_id': resolvedLocId,
        'terminal_id': _terminal?.id,
        if (_terminal != null) 'terminal_name': _terminal!.terminalName,
        if (_terminal != null) 'terminal_type': _terminal!.terminalType,
        if (user != null) 'created_by_user_id': user.id,
        if (user != null) 'created_by_username': user.username,
        'items': serializedItems,
        'product_based_tax_enabled': pTaxEnabled,
        'subtotal': pricing.subtotal,
        'discount_type': discountType,
        'discount_value': discountValue,
        'discount_amount': pricing.normalDiscountAmount,
        'tax_percentage': pricing.taxPercentage,
        'tax_amount': pricing.taxAmount,
        'tax_group_id': pricing.taxGroupId,
        if (pricing.taxGroupName != null && pricing.taxGroupName!.isNotEmpty)
          'tax_group_name': pricing.taxGroupName,
        if (pricing.taxBreakdown.isNotEmpty)
          'tax_breakdown': pricing.taxBreakdown.map((t) => t.toJson()).toList(),
        if (pricing.itemTaxBreakdowns.isNotEmpty)
          'item_tax_breakdowns':
              pricing.itemTaxBreakdowns.map((t) => t.toJson()).toList(),
        'original_amount': pricing.originalAmount,
        'round_off_amount': pricing.roundOffAmount,
        'payable_amount': pricing.payableAmount,
        'round_off_enabled': pricing.roundOffEnabled,
        'round_off_type': pricing.roundOffType,
        'round_off_value': pricing.roundOffValue,
        'grand_total': pricing.payableAmount,
        'order_status': orderStatus,
        'offline_kitchen_status':
            orderStatus == 'Completed' ? 'KitchenIn' : 'Pending',
        'requires_kitchen_prep': true,
        'order_type': orderType,
        'customer_name': customerName,
        'payment_method': paymentMethod,
      };

      final saved = await OfflineOrderSqlite.instance.saveOfflineQuickSaleOrder(
        offlinePayload,
      );
      if (resolvedBizId.isNotEmpty) {
        final trackedDeltas = <String, int>{};
        for (final item in items) {
          final selVar = item.selectedVariation;
          final tracked =
              selVar != null ? selVar.trackStock : item.product.trackStock;
          if (!tracked || item.quantity <= 0 || item.product.id <= 0) continue;
          final k = StockService.scopeKey(
            item.product.id,
            variationId: selVar?.id,
          );
          trackedDeltas[k] = (trackedDeltas[k] ?? 0) + item.quantity;
        }
        if (trackedDeltas.isNotEmpty) {
          await StockStore.instance.adjustOfflineStocksDelta(
            resolvedBizId,
            trackedDeltas,
            locationId: resolvedLocId,
          );
        }
      }
      return {
        'success': true,
        'offline': true,
        'order_id': saved['id'],
        'order_number': saved['order_number'],
        'client_order_uuid': saved['client_order_uuid'],
        'order': saved,
      };
    }

    try {
      final resolvedBizId = await _resolveBusinessId(businessId);
      final resolvedLocId = await _resolveLocationId(locationId);
      final salesCommissionEnabled =
          await SettingsService.instance.getSalesCommissionEnabled();
      final uri = _buildUri(
        '/api/orders',
        businessId: resolvedBizId,
        locationId: resolvedLocId,
      );
      final response = await client
          .post(
            uri,
            headers: await _requestHeaders(
              json: true,
              businessId: resolvedBizId,
              locationId: resolvedLocId,
              terminalId: _terminal?.id,
            ),
            body: jsonEncode({
              if (resolvedBizId.isNotEmpty) 'business_id': resolvedBizId,
              if (resolvedLocId != null && resolvedLocId > 0)
                'location_id': resolvedLocId,
              'terminal_id': _terminal?.id,
              'items': items.map((i) => i.toOrderItem()).toList(),
              'product_based_tax_enabled': pTaxEnabled,
              'subtotal': pricing.subtotal,
              'discount_type': discountType,
              'discount_value': discountValue,
              'discount_amount': pricing.normalDiscountAmount,
              'tax_percentage': pricing.taxPercentage,
              'tax_amount': pricing.taxAmount,
              'tax_group_id': pricing.taxGroupId,
              if (pricing.taxGroupName != null &&
                  pricing.taxGroupName!.isNotEmpty)
                'tax_group_name': pricing.taxGroupName,
              if (pricing.taxBreakdown.isNotEmpty)
                'tax_breakdown':
                    pricing.taxBreakdown.map((t) => t.toJson()).toList(),
              if (pricing.itemTaxBreakdowns.isNotEmpty)
                'item_tax_breakdowns':
                    pricing.itemTaxBreakdowns.map((t) => t.toJson()).toList(),
              'original_amount': pricing.originalAmount,
              'round_off_amount': pricing.roundOffAmount,
              'payable_amount': pricing.payableAmount,
              'round_off_enabled': pricing.roundOffEnabled,
              'round_off_type': pricing.roundOffType,
              'round_off_value': pricing.roundOffValue,
              'grand_total': pricing.payableAmount,
              'order_status': orderStatus,
              'order_type': orderType,
              'floor_id': floorId,
              'floor_name': floorName,
              'table_id': tableId,
              'table_name': tableName,
              'customer_name': customerName,
              'payment_method': paymentMethod,
              'sales_commission_enabled': salesCommissionEnabled,
            }),
          )
          .timeout(const Duration(seconds: 20));

      final body = ApiErrorHelper.fromHttpResponse(response);
      if (body['success'] == true && body['updated_stocks'] != null) {
        await StockStore.instance.applyServerUpdatedStocks(
          body['updated_stocks'],
          businessId: resolvedBizId,
          locationId: resolvedLocId,
        );
      }
      return body;
    } catch (e) {
      return ApiErrorHelper.fromException(e);
    }
  }
}
