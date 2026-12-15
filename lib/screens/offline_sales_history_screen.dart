import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../data/offline_order_sqlite.dart';
import '../services/app_mode_controller.dart';
import '../services/auth_service.dart';
import '../services/offline_sync_service.dart';

/// Displays locally queued offline Quick Sale orders stored on this Sub-Terminal.
class OfflineSalesHistoryScreen extends StatefulWidget {
  const OfflineSalesHistoryScreen({super.key});

  @override
  State<OfflineSalesHistoryScreen> createState() =>
      _OfflineSalesHistoryScreenState();
}

class _OfflineSalesHistoryScreenState extends State<OfflineSalesHistoryScreen> {
  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;
  String _statusFilter = 'All';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final bizId = await AuthService.instance.getBusinessId();
    final locId = await AuthService.instance.getLocationId();
    final res = await OfflineOrderSqlite.instance.getOfflineOrdersHistory(
      businessId: bizId,
      locationId: locId,
      syncStatus: _statusFilter == 'All' ? null : _statusFilter,
      page: 1,
      limit: 50,
    );
    if (!mounted) return;
    setState(() {
      _orders = (res['orders'] as List<Map<String, dynamic>>?) ?? [];
      _loading = false;
    });
  }

  Future<void> _syncPendingNow() async {
    final report = await OfflineSyncService.instance.synchronizeAndSwitchOnline(
      retryFailedOrders: true,
      switchModeOnSuccess: AppModeController.instance.isOnlineMode ? false : true,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(report.message),
        backgroundColor: report.ok ? AppConstants.greenDark : AppConstants.orange,
      ),
    );
    await _load();
  }

  void _showDetailModal(Map<String, dynamic> order) {
    final items = (order['items'] as List?)?.whereType<Map>().toList() ?? const [];
    final total = _d(order['grand_total']);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          order['offline_order_number']?.toString() ??
              order['order_number']?.toString() ??
              'Offline Order',
          style: GoogleFonts.inter(fontWeight: FontWeight.w800),
        ),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'QuickSale • ${order['payment_method'] ?? 'Cash'} • Status: ${order['sync_status'] ?? 'pending'}',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  color: AppConstants.textMedium,
                ),
              ),
              if ((order['sync_error']?.toString() ?? '').isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  order['sync_error'].toString(),
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: AppConstants.red,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const Divider(height: 20),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: items.length,
                  itemBuilder: (_, idx) {
                    final it = items[idx];
                    final q = it['quantity'] ?? 1;
                    final p = _d(it['price']);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$q x ${it['product_name'] ?? 'Product'}',
                              style: GoogleFonts.inter(fontSize: 13),
                            ),
                          ),
                          Text(
                            '\$${(p * (q is num ? q.toDouble() : 1)).toStringAsFixed(2)}',
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const Divider(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Total', style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
                  Text(
                    '\$${total.toStringAsFixed(2)}',
                    style: GoogleFonts.inter(
                      fontWeight: FontWeight.w800,
                      color: AppConstants.greenDark,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.green,
              foregroundColor: Colors.white,
            ),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  static double _d(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '0') ?? 0.0;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      appBar: AppBar(
        title: Text(
          'Offline Sales History',
          style: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: 'Sync Pending Orders',
            onPressed: _syncPendingNow,
            icon: const Icon(Icons.sync_rounded),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Row(
              children: [
                for (final st in const [
                  ('All', 'All'),
                  ('pending', 'Pending'),
                  ('failed', 'Failed'),
                  ('synced', 'Synced'),
                ]) ...[
                  ChoiceChip(
                    label: Text(st.$2),
                    selected: _statusFilter == st.$1,
                    onSelected: (_) {
                      _statusFilter = st.$1;
                      _load();
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _orders.isEmpty
                    ? Center(
                        child: Text(
                          'No offline Quick Sale orders found.',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            color: AppConstants.textMedium,
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(14),
                        itemCount: _orders.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final o = _orders[idx];
                          final status = o['sync_status']?.toString() ?? 'pending';
                          final isFailed = status == 'failed';
                          final isSynced = status == 'synced';
                          final chipColor = isSynced
                              ? AppConstants.greenDark
                              : (isFailed ? AppConstants.red : AppConstants.amber);
                          return Card(
                            elevation: 0,
                            color: AppConstants.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: const BorderSide(color: AppConstants.borderMedium),
                            ),
                            child: ListTile(
                              onTap: () => _showDetailModal(o),
                              title: Text(
                                o['offline_order_number']?.toString() ??
                                    o['order_number']?.toString() ??
                                    'Order',
                                style: GoogleFonts.inter(fontWeight: FontWeight.w700),
                              ),
                              subtitle: Text(
                                'QuickSale • ${o['payment_method'] ?? 'Cash'} • ${(o['items'] as List?)?.length ?? 0} item(s)',
                                style: GoogleFonts.inter(fontSize: 12),
                              ),
                              trailing: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '\$${_d(o['grand_total']).toStringAsFixed(2)}',
                                    style: GoogleFonts.inter(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: chipColor.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      status.toUpperCase(),
                                      style: GoogleFonts.inter(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: chipColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
