import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../constants/app_constants.dart';
import '../data/offline_order_sqlite.dart';
import '../state/floor_plan_state.dart';
import '../state/product_catalog.dart';
import '../utils/api_error_helper.dart';
import 'app_mode_controller.dart';
import 'auth_service.dart';
import 'settings_service.dart';

class SubOfflineSyncProgress {
  final int totalOrders;
  final int processedOrders;
  final int syncedOrders;
  final int failedOrders;
  final String message;

  const SubOfflineSyncProgress({
    required this.totalOrders,
    required this.processedOrders,
    required this.syncedOrders,
    required this.failedOrders,
    required this.message,
  });

  double get fraction =>
      totalOrders <= 0 ? 0.0 : (processedOrders / totalOrders).clamp(0.0, 1.0);
}

class SubOfflineSyncReport {
  final bool ok;
  final bool reachedServer;
  final bool switchedToOnline;
  final int syncedCount;
  final int failedCount;
  final int removedLocalCount;
  final String message;

  const SubOfflineSyncReport({
    required this.ok,
    required this.reachedServer,
    required this.switchedToOnline,
    this.syncedCount = 0,
    this.failedCount = 0,
    this.removedLocalCount = 0,
    this.message = '',
  });
}

/// Synchronizes offline Quick Sale orders stored in Sub-Terminal's local SQLite
/// database in controlled chunks when transitioning back to Online Mode.
class OfflineSyncService {
  OfflineSyncService._();
  static final OfflineSyncService instance = OfflineSyncService._();

  @visibleForTesting
  http.Client client = http.Client();

  bool _isSyncing = false;
  bool get isSyncing => _isSyncing;

  Future<bool> checkBackendHealth() async {
    try {
      final uri = Uri.parse('${AppConstants.baseUrl}/api/health');
      final res = await client.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        return decoded is Map &&
            (decoded['ok'] == true ||
                decoded['success'] == true ||
                decoded['status']?.toString().toUpperCase() == 'OK');
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<SubOfflineSyncReport> synchronizeAndSwitchOnline({
    bool retryFailedOrders = true,
    bool switchModeOnSuccess = true,
    int chunkSize = 50,
    void Function(SubOfflineSyncProgress)? onProgress,
  }) async {
    if (_isSyncing) {
      return const SubOfflineSyncReport(
        ok: false,
        reachedServer: false,
        switchedToOnline: false,
        message: 'Synchronization is already in progress.',
      );
    }

    _isSyncing = true;
    final previousMode = AppModeController.instance.mode;
    AppModeController.instance.setSyncingMode();

    void emit(SubOfflineSyncProgress p) {
      if (onProgress != null) onProgress(p);
    }

    try {
      emit(const SubOfflineSyncProgress(
        totalOrders: 0,
        processedOrders: 0,
        syncedOrders: 0,
        failedOrders: 0,
        message: 'Checking internet connection & server availability...',
      ));

      final healthy = await checkBackendHealth();
      if (!healthy) {
        if (previousMode == PosConnectionMode.offline) {
          await AppModeController.instance.setOfflineMode();
        }
        return const SubOfflineSyncReport(
          ok: false,
          reachedServer: false,
          switchedToOnline: false,
          message:
              'Backend server is unreachable. Verify connectivity and try again.',
        );
      }

      final token = await AuthService.instance.getToken();
      final user = await AuthService.instance.getStoredUser();
      if (token == null || token.isEmpty || user == null) {
        if (previousMode == PosConnectionMode.offline) {
          await AppModeController.instance.setOfflineMode();
        }
        return const SubOfflineSyncReport(
          ok: false,
          reachedServer: true,
          switchedToOnline: false,
          message: 'Session expired. Please sign in again.',
        );
      }

      final bizId = user.businessId.trim();
      final countsBefore =
          await OfflineOrderSqlite.instance.refreshQueueCounts(businessId: bizId);
      final initialFailed = countsBefore['failed'] ?? 0;

      if (retryFailedOrders && initialFailed > 0) {
        final failedList =
            await OfflineOrderSqlite.instance.getPendingOrdersForSync(
          businessId: bizId,
          limit: 500,
          statuses: const ['failed'],
        );
        for (final r in failedList) {
          final uuid = r['client_order_uuid']?.toString() ?? '';
          if (uuid.isNotEmpty) {
            await OfflineOrderSqlite.instance.updateOrderSyncOutcome(
              clientOrderUuid: uuid,
              syncStatus: 'pending',
              syncError: null,
              businessId: bizId,
            );
          }
        }
      }

      final totalEligible =
          (countsBefore['pending'] ?? 0) + (retryFailedOrders ? initialFailed : 0);
      final safeChunk = chunkSize.clamp(1, 100);
      final confirmedUuids = <String>[];
      int processed = 0;
      int syncedCount = 0;
      int failedCount = 0;
      bool transportLost = false;
      String? abortMsg;

      while (true) {
        final chunk = await OfflineOrderSqlite.instance.getPendingOrdersForSync(
          businessId: bizId,
          limit: safeChunk,
          statuses: const ['pending'],
        );
        if (chunk.isEmpty) break;

        emit(SubOfflineSyncProgress(
          totalOrders:
              totalEligible > processed ? totalEligible : processed + chunk.length,
          processedOrders: processed,
          syncedOrders: syncedCount,
          failedOrders: failedCount,
          message:
              'Uploading Quick Sale orders (${processed + 1}–${processed + chunk.length})...',
        ));

        try {
          final uri = Uri.parse('${AppConstants.baseUrl}/api/orders/sync-batch');
          final headers = await AuthService.instance.getAuthHeaders(isJson: true);
          final res = await client
              .post(
                uri,
                headers: headers,
                body: jsonEncode({
                  if (bizId.isNotEmpty) 'business_id': bizId,
                  'reference_now_ms': DateTime.now().millisecondsSinceEpoch,
                  'orders': chunk,
                }),
              )
              .timeout(const Duration(seconds: 45));

          final body = ApiErrorHelper.fromHttpResponse(res);
          if (res.statusCode < 200 ||
              res.statusCode >= 300 ||
              body['success'] != true ||
              body['results'] is! List) {
            abortMsg =
                body['message']?.toString() ?? 'Batch upload failed on server.';
            for (final rawOrd in chunk) {
              final uuid = rawOrd['client_order_uuid']?.toString() ?? '';
              if (uuid.isNotEmpty) {
                await OfflineOrderSqlite.instance.updateOrderSyncOutcome(
                  clientOrderUuid: uuid,
                  syncStatus: 'failed',
                  syncError: abortMsg,
                  businessId: bizId,
                );
                failedCount++;
              }
            }
            processed += chunk.length;
            if (res.statusCode >= 500) {
              transportLost = true;
              break;
            }
            continue;
          }

          final resultsByUuid = <String, Map<String, dynamic>>{};
          for (final item in (body['results'] as List)) {
            if (item is Map && item['client_order_uuid'] != null) {
              resultsByUuid[item['client_order_uuid'].toString()] =
                  Map<String, dynamic>.from(item);
            }
          }

          for (final rawOrd in chunk) {
            final uuid = rawOrd['client_order_uuid']?.toString() ?? '';
            if (uuid.isEmpty) continue;
            final out = resultsByUuid[uuid];
            final st = out?['status']?.toString() ?? 'failed';
            if (st == 'synced' || st == 'already_synced') {
              await OfflineOrderSqlite.instance.updateOrderSyncOutcome(
                clientOrderUuid: uuid,
                syncStatus: 'synced',
                serverOrderId: _parseIntOrNull(out?['server_order_id']),
                serverOrderNumber: out?['order_number']?.toString(),
                businessId: bizId,
              );
              confirmedUuids.add(uuid);
              syncedCount++;
            } else {
              await OfflineOrderSqlite.instance.updateOrderSyncOutcome(
                clientOrderUuid: uuid,
                syncStatus: 'failed',
                syncError: out?['error']?.toString() ?? 'Order sync failed.',
                businessId: bizId,
              );
              failedCount++;
            }
          }

          processed += chunk.length;
        } catch (e) {
          transportLost = true;
          abortMsg = e.toString();
          break;
        }
      }

      int removedCount = 0;
      if (confirmedUuids.isNotEmpty && !transportLost) {
        emit(SubOfflineSyncProgress(
          totalOrders: totalEligible,
          processedOrders: processed,
          syncedOrders: syncedCount,
          failedOrders: failedCount,
          message:
              'Verifying ${confirmedUuids.length} synchronized order(s)...',
        ));
        const verifyChunk = 200;
        for (int i = 0; i < confirmedUuids.length; i += verifyChunk) {
          final slice = confirmedUuids.sublist(
            i,
            (i + verifyChunk).clamp(0, confirmedUuids.length),
          );
          try {
            final uri = Uri.parse('${AppConstants.baseUrl}/api/orders/verify-sync');
            final headers = await AuthService.instance.getAuthHeaders(isJson: true);
            final vRes = await client
                .post(
                  uri,
                  headers: headers,
                  body: jsonEncode({
                    if (bizId.isNotEmpty) 'business_id': bizId,
                    'client_order_uuids': slice,
                    'kds_eligible_uuids': slice,
                  }),
                )
                .timeout(const Duration(seconds: 30));
            final vBody = ApiErrorHelper.fromHttpResponse(vRes);
            if (vRes.statusCode >= 200 &&
                vRes.statusCode < 300 &&
                vBody['success'] == true) {
              final missing = <String>{
                for (final m in (vBody['missing_order_uuids'] as List? ?? const []))
                  m.toString(),
              };
              final verifiedSlice =
                  slice.where((u) => !missing.contains(u)).toList();
              removedCount += await OfflineOrderSqlite.instance
                  .removeConfirmedSyncedOrders(
                confirmedUuids: verifiedSlice,
                businessId: bizId,
              );
              for (final missUuid in missing) {
                await OfflineOrderSqlite.instance.updateOrderSyncOutcome(
                  clientOrderUuid: missUuid,
                  syncStatus: 'failed',
                  syncError: 'Missing on verification check.',
                  businessId: bizId,
                );
                failedCount++;
              }
            }
          } catch (_) {}
        }
      }

      await OfflineOrderSqlite.instance.refreshQueueCounts(businessId: bizId);

      final shouldSwitch = switchModeOnSuccess && !transportLost;
      if (shouldSwitch) {
        await AppModeController.instance.setOnlineMode();
        try {
          await Future.wait([
            SettingsService.instance.syncSettings(),
            ProductCatalog.instance.refresh(forceFull: true),
            FloorPlanState.instance.refresh(),
          ]);
        } catch (_) {}
      } else if (previousMode == PosConnectionMode.offline) {
        await AppModeController.instance.setOfflineMode();
      }

      return SubOfflineSyncReport(
        ok: !transportLost && failedCount == 0,
        reachedServer: true,
        switchedToOnline: shouldSwitch,
        syncedCount: syncedCount,
        failedCount: failedCount,
        removedLocalCount: removedCount,
        message: transportLost
            ? (abortMsg ?? 'Connection lost mid-sync.')
            : (syncedCount == 0 && totalEligible == 0
                ? 'Switched to Online Mode.'
                : 'Synced $syncedCount Quick Sale order(s) successfully.'),
      );
    } finally {
      _isSyncing = false;
    }
  }

  static int? _parseIntOrNull(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    return int.tryParse(v.toString());
  }
}
