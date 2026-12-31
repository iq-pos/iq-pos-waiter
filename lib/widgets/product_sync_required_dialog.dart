import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../services/pos_service.dart';
import '../state/product_catalog.dart';
import '../utils/api_error_helper.dart';

enum SubTerminalSyncGateResult {
  upToDate,
  synced,
  cancelled,
}

List<int> _parseIntList(dynamic raw) {
  if (raw is! List) return const [];
  final ids = <int>[];
  for (final item in raw) {
    final parsed = item is int ? item : int.tryParse('$item');
    if (parsed != null && parsed > 0) {
      ids.add(parsed);
    }
  }
  return List.unmodifiable(ids);
}

Future<SubTerminalSyncGateResult> checkSubTerminalProductSync(
  BuildContext context, {
  int? pendingCount,
  String? message,
  List<int>? pendingProductIds,
  List<int>? pendingModifierIds,
  List<int>? pendingModifierSetIds,
  bool forcePrompt = false,
}) async {
  int count = pendingCount ?? 0;
  String? promptMessage = message;
  List<int> productIds = pendingProductIds ?? const [];
  bool hasModifierChanges =
      (pendingModifierIds?.isNotEmpty ?? false) ||
      (pendingModifierSetIds?.isNotEmpty ?? false);

  if (!forcePrompt) {
    final status = await PosService.instance.checkProductSyncStatus();
    if (status['reachable'] == false &&
        (PosService.instance.terminal?.id ?? 0) > 0) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              status['failure_reason']?.toString().isNotEmpty == true
                  ? status['failure_reason'].toString()
                  : ApiErrorHelper.somethingWentWrongMessage,
            ),
            backgroundColor: AppConstants.red,
          ),
        );
      }
      return SubTerminalSyncGateResult.cancelled;
    }

    if (status['sync_required'] != true) {
      return SubTerminalSyncGateResult.upToDate;
    }

    count = int.tryParse('${status['pending_count'] ?? 0}') ?? 0;
    promptMessage = status['message']?.toString();
    productIds = _parseIntList(status['pending_product_ids']);
    final modIds = _parseIntList(status['pending_modifier_ids']);
    final setIds = _parseIntList(status['pending_modifier_set_ids']);
    hasModifierChanges = modIds.isNotEmpty || setIds.isNotEmpty;
  }

  if (!context.mounted) return SubTerminalSyncGateResult.cancelled;

  final updated = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SubTerminalProductSyncDialog(
      pendingCount: count,
      message: promptMessage,
      pendingProductIds: productIds,
      hasModifierChanges: hasModifierChanges,
    ),
  );

  return updated == true
      ? SubTerminalSyncGateResult.synced
      : SubTerminalSyncGateResult.cancelled;
}

class _SubTerminalProductSyncDialog extends StatefulWidget {
  final int pendingCount;
  final String? message;
  final List<int> pendingProductIds;
  final bool hasModifierChanges;

  const _SubTerminalProductSyncDialog({
    this.pendingCount = 0,
    this.message,
    this.pendingProductIds = const [],
    this.hasModifierChanges = false,
  });

  @override
  State<_SubTerminalProductSyncDialog> createState() =>
      _SubTerminalProductSyncDialogState();
}

class _SubTerminalProductSyncDialogState
    extends State<_SubTerminalProductSyncDialog> {
  bool _syncing = false;
  String? _error;

  Future<void> _handleUpdateProducts() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _error = null;
    });

    final useTargetedProducts =
        !widget.hasModifierChanges && widget.pendingProductIds.isNotEmpty;

    final ok = useTargetedProducts
        ? await ProductCatalog.instance.syncUpdatedProducts(
            widget.pendingProductIds,
          )
        : await ProductCatalog.instance.syncPendingUpdates();

    if (!mounted) return;

    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _syncing = false;
        _error = ProductCatalog.instance.lastError ??
            'Failed to synchronize products. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final badgeText = widget.pendingCount > 0
        ? '${widget.pendingCount} ${widget.pendingCount == 1 ? 'update' : 'updates'} pending'
        : 'Updates pending';

    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0xFFEFF9EF),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: const Color(0xFFBEF2BC)),
            ),
            child: const Icon(
              Icons.sync_rounded,
              color: AppConstants.green,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Product Synchronization Required',
                  style: GoogleFonts.inter(
                    fontWeight: FontWeight.w800,
                    fontSize: 15.5,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                const SizedBox(height: 5),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFFFED7AA)),
                  ),
                  child: Text(
                    badgeText,
                    style: GoogleFonts.inter(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFFB45309),
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.message?.trim().isNotEmpty == true
                ? widget.message!
                : 'Some products or modifiers have been updated in the Admin Panel. Please synchronize the latest changes before submitting the order.',
            style: GoogleFonts.inter(
              fontSize: 13.5,
              height: 1.45,
              color: const Color(0xFF4B5563),
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppConstants.red,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ],
      ),
      actions: [
        OutlinedButton(
          onPressed: _syncing ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton.icon(
          key: const Key('subterminal_sync_update_btn'),
          onPressed: _syncing ? null : _handleUpdateProducts,
          icon: _syncing
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.refresh_rounded, size: 17, color: Colors.white),
          label: Text(_syncing ? 'Updating…' : 'Update Products'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppConstants.green,
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );
  }
}
