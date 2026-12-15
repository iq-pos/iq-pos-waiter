import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../constants/app_constants.dart';
import '../data/floor_table_repository.dart';
import '../models/floor_table_model.dart';
import '../state/floor_plan_state.dart';
import '../utils/api_error_helper.dart';
import 'app_mode_controller.dart';
import 'auth_service.dart';
import 'pos_service.dart';

class FloorTableService {
  FloorTableService._();
  static final FloorTableService instance = FloorTableService._();

  http.Client? _clientOverride;

  http.Client get client => _clientOverride ?? PosService.instance.httpClient;

  @visibleForTesting
  set client(http.Client value) => _clientOverride = value;

  Future<String> _resolveBusinessId() async {
    try {
      final user = await AuthService.instance.getStoredUser();
      final fromUser = user?.businessId.trim() ?? '';
      if (fromUser.isNotEmpty) return fromUser;
    } catch (_) {}
    return PosService.instance.terminal?.businessId.trim() ?? '';
  }

  Future<int?> _resolveLocationId() async {
    try {
      final locId = await AuthService.instance.getLocationId();
      if (locId != null && locId > 0) return locId;
    } catch (_) {}
    final termLoc = PosService.instance.terminal?.locationId;
    return (termLoc != null && termLoc > 0) ? termLoc : null;
  }

  Uri _buildUri(
    String path, {
    required String businessId,
    int? locationId,
    Map<String, String> extraQuery = const {},
  }) {
    final params = <String, String>{
      ...extraQuery,
      if (businessId.isNotEmpty) 'business_id': businessId,
      if (locationId != null && locationId > 0) 'location_id': '$locationId',
    };
    return Uri.parse('${AppConstants.baseUrl}$path').replace(
      queryParameters: params.isEmpty ? null : params,
    );
  }

  Future<Map<String, dynamic>> getFloors({bool forceApi = false}) async {
    final locId = await _resolveLocationId();
    final offlineMode = AppModeController.instance.isOfflineMode;
    if (!forceApi || offlineMode) {
      final state = FloorPlanState.instance;
      if (state.isReady && state.floors.isNotEmpty) {
        return {'success': true, 'floors': state.floors};
      }
      final bId = await _resolveBusinessId();
      if (bId.isNotEmpty) {
        final cached = await FloorTableRepository.instance.loadCached(
          bId,
          locationId: locId,
        );
        if (cached.floors.isNotEmpty) {
          return {'success': true, 'floors': cached.floors};
        }
      }
      if (offlineMode) {
        return {'success': true, 'offline': true, 'floors': <FloorModel>[]};
      }
    }

    try {
      final businessId = await _resolveBusinessId();
      final uri = _buildUri(
        '/api/floors',
        businessId: businessId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await AuthService.instance.getAuthHeaders(
              businessId: businessId.isNotEmpty ? businessId : null,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));
      final body = ApiErrorHelper.fromHttpResponse(response);

      if (body['success'] == true) {
        final rawList = body['floors'] as List<dynamic>? ?? [];
        final floors = rawList
            .whereType<Map>()
            .map((item) => FloorModel.fromJson(Map<String, dynamic>.from(item)))
            .toList();
        return {'success': true, 'floors': floors};
      }
      return {
        ...body,
        'floors': <FloorModel>[],
      };
    } catch (e) {
      if (!forceApi || AppModeController.instance.isOfflineMode) {
        final businessId = await _resolveBusinessId();
        if (businessId.isNotEmpty) {
          final cached = await FloorTableRepository.instance.loadCached(
            businessId,
            locationId: locId,
          );
          if (cached.floors.isNotEmpty) {
            return {'success': true, 'floors': cached.floors};
          }
        }
      }
      return ApiErrorHelper.fromException(
        e,
        extra: {'floors': <FloorModel>[]},
      );
    }
  }

  Future<Map<String, dynamic>> getTables({
    int? floorId,
    bool forceApi = false,
  }) async {
    final locId = await _resolveLocationId();
    final offlineMode = AppModeController.instance.isOfflineMode;
    if (!forceApi || offlineMode) {
      final state = FloorPlanState.instance;
      if (state.isReady && state.tables.isNotEmpty) {
        return {
          'success': true,
          'tables':
              floorId == null ? state.tables : state.tablesForFloor(floorId),
        };
      }
      final bId = await _resolveBusinessId();
      if (bId.isNotEmpty) {
        final cached = await FloorTableRepository.instance.loadCached(
          bId,
          locationId: locId,
        );
        if (cached.tables.isNotEmpty) {
          return {
            'success': true,
            'tables': floorId == null
                ? cached.tables
                : cached.tablesForFloor(floorId),
          };
        }
      }
      if (offlineMode) {
        return {'success': true, 'offline': true, 'tables': <TableModel>[]};
      }
    }

    try {
      final businessId = await _resolveBusinessId();
      final uri = _buildUri(
        '/api/tables',
        businessId: businessId,
        locationId: locId,
        extraQuery: {
          if (floorId != null) 'floor_id': '$floorId',
        },
      );
      final response = await client
          .get(
            uri,
            headers: await AuthService.instance.getAuthHeaders(
              businessId: businessId.isNotEmpty ? businessId : null,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 15));
      final body = ApiErrorHelper.fromHttpResponse(response);

      if (body['success'] == true) {
        final rawList = body['tables'] as List<dynamic>? ?? [];
        final tables = rawList
            .whereType<Map>()
            .map((item) => TableModel.fromJson(Map<String, dynamic>.from(item)))
            .toList();
        return {'success': true, 'tables': tables};
      }
      return {
        ...body,
        'tables': <TableModel>[],
      };
    } catch (e) {
      if (!forceApi || AppModeController.instance.isOfflineMode) {
        final businessId = await _resolveBusinessId();
        if (businessId.isNotEmpty) {
          final cached = await FloorTableRepository.instance.loadCached(
            businessId,
            locationId: locId,
          );
          if (cached.tables.isNotEmpty) {
            return {
              'success': true,
              'tables': floorId == null
                  ? cached.tables
                  : cached.tablesForFloor(floorId),
            };
          }
        }
      }
      return ApiErrorHelper.fromException(
        e,
        extra: {'tables': <TableModel>[]},
      );
    }
  }

  /// Lightweight app-launch API (`GET /api/floors/statuses?business_id=...&location_id=...`).
  Future<Map<String, dynamic>> getFloorTableStatuses({
    String? businessIdOverride,
    int? locationIdOverride,
  }) async {
    if (AppModeController.instance.isOfflineMode) {
      return {
        'success': true,
        'offline': true,
        'floors': FloorPlanState.instance.floors,
        'tables': FloorPlanState.instance.tables,
      };
    }
    try {
      final businessId = (businessIdOverride != null && businessIdOverride.trim().isNotEmpty)
          ? businessIdOverride.trim()
          : await _resolveBusinessId();
      final locId = (locationIdOverride != null && locationIdOverride > 0)
          ? locationIdOverride
          : await _resolveLocationId();
      final uri = _buildUri(
        '/api/floors/statuses',
        businessId: businessId,
        locationId: locId,
      );
      final response = await client
          .get(
            uri,
            headers: await AuthService.instance.getAuthHeaders(
              businessId: businessId.isNotEmpty ? businessId : null,
              locationId: locId,
            ),
          )
          .timeout(const Duration(seconds: 10));
      final body = ApiErrorHelper.fromHttpResponse(response);

      if (body['success'] != true) {
        return {
          ...body,
          'floors': <FloorModel>[],
          'tables': <TableModel>[],
        };
      }

      final rawFloors = body['floors'] as List<dynamic>? ?? const [];
      final floors = <FloorModel>[];
      final tables = <TableModel>[];

      for (final rawF in rawFloors) {
        if (rawF is! Map) continue;
        final floorMap = Map<String, dynamic>.from(rawF);
        final floor = FloorModel.fromJson(floorMap);
        floors.add(floor);

        final rawTables = floorMap['tables'] as List<dynamic>? ?? const [];
        for (final rawT in rawTables) {
          if (rawT is! Map) continue;
          final tableMap = Map<String, dynamic>.from(rawT);
          tableMap['floor_id'] ??= floor.id;
          tableMap['floor_name'] ??= floor.name;
          tables.add(TableModel.fromJson(tableMap));
        }
      }

      return {
        'success': true,
        'floors': floors,
        'tables': tables,
      };
    } catch (e) {
      return ApiErrorHelper.fromException(
        e,
        extra: {
          'floors': <FloorModel>[],
          'tables': <TableModel>[],
        },
      );
    }
  }

  Future<Map<String, dynamic>> updateTableStatus(
    int id,
    String status,
  ) async {
    if (AppModeController.instance.isOfflineMode) {
      await FloorPlanState.instance.onTableStatusChanged(
        tableId: id,
        status: status,
      );
      return {'success': true, 'offline': true};
    }
    try {
      final businessId = await _resolveBusinessId();
      final locId = await _resolveLocationId();
      final uri = _buildUri(
        '/api/tables/$id/status',
        businessId: businessId,
        locationId: locId,
      );
      final response = await client
          .put(
            uri,
            headers: await AuthService.instance.getAuthHeaders(
              isJson: true,
              businessId: businessId.isNotEmpty ? businessId : null,
              locationId: locId,
            ),
            body: jsonEncode({
              'status': status,
              if (businessId.isNotEmpty) 'business_id': businessId,
              if (locId != null && locId > 0) 'location_id': locId,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final body = ApiErrorHelper.fromHttpResponse(response);
      if (body['success'] == true) {
        await FloorPlanState.instance.onTableStatusChanged(
          tableId: id,
          status: status,
        );
      }
      return body;
    } catch (e) {
      return ApiErrorHelper.fromException(e);
    }
  }
}
