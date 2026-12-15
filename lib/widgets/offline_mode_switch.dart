import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../screens/offline_sales_history_screen.dart';
import '../services/app_mode_controller.dart';
import '../services/offline_sync_service.dart';

/// Header pill showing current Online / Offline Mode on Sub-Terminal and opening
/// the Switch POS Mode modal when tapped.
class OfflineModeSwitchButton extends StatelessWidget {
  const OfflineModeSwitchButton({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PosConnectionMode>(
      valueListenable: AppModeController.instance.modeNotifier,
      builder: (context, mode, _) {
        final isOffline = mode == PosConnectionMode.offline;
        final isSyncing = mode == PosConnectionMode.syncing;
        final fg = isOffline
            ? AppConstants.amber
            : (isSyncing ? AppConstants.indigo : AppConstants.greenDark);
        final bg = isOffline
            ? AppConstants.amberLight
            : (isSyncing ? const Color(0xFFEFF6FF) : AppConstants.greenLight);

        return ValueListenableBuilder<int>(
          valueListenable: AppModeController.instance.pendingQueueCount,
          builder: (context, pending, _) {
            final totalQ = pending + AppModeController.instance.failedQueueCount.value;
            final label = isOffline
                ? (totalQ > 0 ? 'Offline ($totalQ)' : 'Offline')
                : (isSyncing ? 'Syncing...' : 'Online');
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: InkWell(
                onTap: isSyncing
                    ? null
                    : () => showSubTerminalSwitchPosModeDialog(context),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: fg.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOffline
                            ? Icons.cloud_off_rounded
                            : (isSyncing ? Icons.sync_rounded : Icons.cloud_done_rounded),
                        size: 15,
                        color: fg,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

Future<void> showSubTerminalSwitchPosModeDialog(BuildContext context) async {
  final isOffline = AppModeController.instance.isOfflineMode;
  final queued = AppModeController.instance.pendingQueueCount.value +
      AppModeController.instance.failedQueueCount.value;

  final next = await showDialog<PosConnectionMode>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Switch POS Mode',
            style: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 17),
          ),
          const SizedBox(height: 3),
          Text(
            'How would you like to operate the POS?',
            style: GoogleFonts.inter(
              fontSize: 13,
              color: AppConstants.textMedium,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: !isOffline ? AppConstants.green : AppConstants.borderMedium,
                width: !isOffline ? 1.8 : 1,
              ),
            ),
            leading: const Icon(Icons.cloud_done_rounded, color: AppConstants.green),
            title: Text('Online Mode',
                style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
            subtitle: Text(
              isOffline && queued > 0
                  ? 'Existing mode • Syncs $queued pending Quick Sale order(s)'
                  : 'Existing mode',
              style: GoogleFonts.inter(fontSize: 12),
            ),
            onTap: () => Navigator.of(ctx).pop(
              isOffline ? PosConnectionMode.online : null,
            ),
          ),
          const SizedBox(height: 10),
          ListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: isOffline ? AppConstants.amber : AppConstants.borderMedium,
                width: isOffline ? 1.8 : 1,
              ),
            ),
            leading: const Icon(Icons.storage_rounded, color: AppConstants.amber),
            title: Text('Offline Mode',
                style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
            subtitle: Text(
              'Local SQLite • Quick Sale orders saved locally until switching Online',
              style: GoogleFonts.inter(fontSize: 12),
            ),
            onTap: () => Navigator.of(ctx).pop(
              !isOffline ? PosConnectionMode.offline : null,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const OfflineSalesHistoryScreen(),
              ),
            );
          },
          child: const Text('Offline Sales History'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );

  if (next == null || !context.mounted) return;

  if (next == PosConnectionMode.offline) {
    await AppModeController.instance.setOfflineMode();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Sub-Terminal switched to Offline Mode (Quick Sale only).',
        ),
        backgroundColor: AppConstants.amber,
      ),
    );
    return;
  }

  if (next == PosConnectionMode.online) {
    final report = await showDialog<SubOfflineSyncReport>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _SubSyncProgressDialog(),
    );
    if (!context.mounted || report == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(report.message),
        backgroundColor: report.ok ? AppConstants.greenDark : AppConstants.orange,
      ),
    );
  }
}

class _SubSyncProgressDialog extends StatefulWidget {
  const _SubSyncProgressDialog();

  @override
  State<_SubSyncProgressDialog> createState() => _SubSyncProgressDialogState();
}

class _SubSyncProgressDialogState extends State<_SubSyncProgressDialog> {
  SubOfflineSyncProgress _progress = const SubOfflineSyncProgress(
    totalOrders: 0,
    processedOrders: 0,
    syncedOrders: 0,
    failedOrders: 0,
    message: 'Starting synchronization...',
  );

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final res = await OfflineSyncService.instance.synchronizeAndSwitchOnline(
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (mounted) Navigator.of(context).pop(res);
  }

  @override
  Widget build(BuildContext context) {
    final hasProgress = _progress.totalOrders > 0;
    return AlertDialog(
      title: Text(
        'Synchronizing Offline Orders',
        style: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 16),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_progress.message, style: GoogleFonts.inter(fontSize: 13)),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: hasProgress ? _progress.fraction : null,
          ),
          if (hasProgress) ...[
            const SizedBox(height: 8),
            Text(
              'Processed ${_progress.processedOrders}/${_progress.totalOrders} '
              '(Synced: ${_progress.syncedOrders}, Failed: ${_progress.failedOrders})',
              style: GoogleFonts.inter(fontSize: 11.5, color: AppConstants.textMedium),
            ),
          ],
        ],
      ),
    );
  }
}
