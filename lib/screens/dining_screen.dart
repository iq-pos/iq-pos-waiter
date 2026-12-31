import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../services/floor_table_service.dart';
import '../services/pos_service.dart';
import '../services/settings_service.dart';
import '../state/floor_plan_state.dart';
import '../utils/api_error_helper.dart';
import '../widgets/table_pax_selection_dialog.dart';
import 'order_composer_screen.dart';

/// Dine-In floor & table grid backed by SQLite ([FloorPlanState]) and
/// silently refreshed via the existing `/api/floors/statuses` API on open,
/// app resume, and floor switch (or full `/api/floors` + `/api/tables` via Refresh).
class DiningScreen extends StatefulWidget {
  const DiningScreen({super.key});

  @override
  State<DiningScreen> createState() => _DiningScreenState();
}

class _DiningScreenState extends State<DiningScreen>
    with WidgetsBindingObserver {
  final FloorPlanState _floorPlan = FloorPlanState.instance;
  int? _selectedFloorId;
  bool _openingTable = false;
  bool _paxDialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncSelectedFloor();
    _floorPlan.addListener(_onFloorPlanChanged);
    unawaited(_initFloorPlan());
  }

  Future<void> _initFloorPlan() async {
    await _floorPlan.ensureLoaded();
    if (!mounted) return;
    _syncSelectedFloor();
    // Immediately refresh floor & table statuses in the background without
    // showing a loading spinner or rebuilding the entire screen.
    unawaited(
      _floorPlan.refreshStatusesInBackground(
        skipIfRecentlySynced: _floorPlan.hasTriggeredLaunchStatusSync,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_floorPlan.refreshStatusesInBackground());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _floorPlan.removeListener(_onFloorPlanChanged);
    super.dispose();
  }

  void _syncSelectedFloor() {
    final floors = _floorPlan.floors;
    if (floors.isEmpty) {
      _selectedFloorId = null;
      return;
    }
    if (_selectedFloorId == null ||
        !floors.any((f) => f.id == _selectedFloorId)) {
      _selectedFloorId = floors.first.id;
    }
  }

  void _onFloorPlanChanged() {
    if (!mounted) return;
    _syncSelectedFloor();
    setState(() {});
  }

  void _selectFloor(int floorId) {
    if (_selectedFloorId != floorId) {
      setState(() => _selectedFloorId = floorId);
    }
    // Always call the existing Floor/Table Status API in the background when
    // switching floors so statuses update instantly without reloading the screen.
    unawaited(_floorPlan.refreshStatusesInBackground());
  }

  Future<void> _refreshTables() async {
    final ok = await _floorPlan.refresh();
    if (!mounted) return;
    if (!ok && _floorPlan.lastError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_floorPlan.lastError!),
          backgroundColor: AppConstants.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  FloorModel? _floorForTable(TableModel table) {
    for (final f in _floorPlan.floors) {
      if (f.id == table.floorId) return f;
    }
    return null;
  }

  List<TableModel> get _visibleTables {
    final floors = _floorPlan.floors;
    if (floors.isEmpty) return const [];
    final effectiveFloorId =
        (_selectedFloorId != null && floors.any((f) => f.id == _selectedFloorId))
            ? _selectedFloorId!
            : floors.first.id;
    return _floorPlan.tablesForFloor(effectiveFloorId);
  }

  /// Resolves the table's seating capacity directly from locally stored data
  /// (zero network calls), matching `iq-pos-app`.
  Future<int> _resolveTablePax(TableModel table) async {
    int resolvedPax = table.pax;
    if (resolvedPax <= 0) {
      final cachedTable = _floorPlan.tableById(table.id);
      if (cachedTable != null && cachedTable.pax > 0) {
        resolvedPax = cachedTable.pax;
      } else {
        try {
          final localTables = await SettingsService.instance.getLocalTables();
          for (final t in localTables) {
            if (t.id == table.id && t.pax > 0) {
              resolvedPax = t.pax;
              break;
            }
          }
        } catch (_) {}
      }
    }
    return resolvedPax;
  }

  Future<void> _openTable(TableModel table) async {
    if (_openingTable || _paxDialogOpen) return;
    if (table.isPaymentCompleted) {
      await _showCloseTableSheet(table);
      return;
    }

    final floor = _floorForTable(table);
    final floorName = floor?.name ?? table.floorName;
    final resolvedPax = await _resolveTablePax(table);
    if (!mounted) return;

    int? selectedPax;
    if (!table.isInKitchen) {
      _paxDialogOpen = true;
      try {
        selectedPax = await showDialog<int>(
          context: context,
          barrierDismissible: false,
          builder: (_) => TablePaxSelectionDialog(
            tableName: table.tableName,
            floorName: floorName,
            tablePax: resolvedPax,
            initialPax: 1,
            isEditing: false,
          ),
        );
      } finally {
        _paxDialogOpen = false;
      }
      if (selectedPax == null || !mounted) return;
    }

    setState(() => _openingTable = true);

    ActiveTableOrder active;
    try {
      active = await PosService.instance.fetchActiveOrderForTable(table.id);
    } finally {
      if (mounted) {
        setState(() => _openingTable = false);
      }
    }

    if (!mounted) return;
    if (!active.available) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            active.errorMessage ?? ApiErrorHelper.internetUnavailableMessage,
          ),
          backgroundColor: AppConstants.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final rawOrderPax = active.order?['pax'];
    final existingPax =
        rawOrderPax != null ? AppConstants.parseInt(rawOrderPax) : 0;
    int currentPax = existingPax > 0 ? existingPax : (selectedPax ?? 1);
    if (resolvedPax > 0 && currentPax > resolvedPax) {
      currentPax = resolvedPax;
    }
    if (currentPax < 1) {
      currentPax = 1;
    }

    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => OrderComposerScreen(
          title: table.tableName,
          subtitle: floorName ?? '',
          submitLabel: 'Kitchen In',
          kitchenInStyling: true,
          existingOrder: active.order,
          initialPax: currentPax,
          tablePax: resolvedPax,
          onPaxChanged: (nextPax) => currentPax = nextPax,
          onSubmit: (items, customerName) => PosService.instance.placeOrder(
            items: items,
            orderType: PosService.typeDineIn,
            orderStatus: PosService.statusKitchenIn,
            floorId: table.floorId,
            floorName: floorName,
            tableId: table.id,
            tableName: table.tableName,
            pax: currentPax,
            customerName: customerName,
          ),
        ),
      ),
    );

    if (!mounted) return;
    if (result != null && result['success'] == true) {
      await PosService.instance.setTableStatus(table.id, 'Reserved');
      final rawOrder =
          result['order'] is Map ? result['order'] as Map : const {};
      final parsedId = AppConstants.parseInt(
        result['order_id'] ?? result['id'] ?? rawOrder['id'],
      );
      final orderNum = (result['order_number'] ?? rawOrder['order_number'])
          ?.toString();

      await _floorPlan.onTableOrderPlaced(
        tableId: table.id,
        orderId: parsedId > 0 ? parsedId : null,
        orderNumber: orderNum,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Sent to kitchen for ${table.tableName}.'),
          backgroundColor: AppConstants.greenDark,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tables = _visibleTables;
    final floors = _floorPlan.floors;

    return Scaffold(
      backgroundColor: AppConstants.background,
      appBar: AppBar(
        backgroundColor: AppConstants.surface,
        elevation: 0,
        title: Text(
          'Dine-In',
          style: GoogleFonts.inter(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
        actions: [
          _TableRefreshCard(onRefresh: _refreshTables),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (floors.isNotEmpty) _buildFloorPills(floors),
              Expanded(
                child: _floorPlan.isInitialLoading && tables.isEmpty
                    ? const Center(
                        child: CircularProgressIndicator(
                          color: AppConstants.green,
                        ),
                      )
                    : RefreshIndicator(
                        color: AppConstants.green,
                        onRefresh: _refreshTables,
                        child: tables.isEmpty
                            ? ListView(
                                physics:
                                    const AlwaysScrollableScrollPhysics(),
                                children: [
                                  SizedBox(
                                    height: MediaQuery.sizeOf(context).height *
                                        0.55,
                                    child: _buildEmpty(
                                      icon: Icons.table_restaurant_rounded,
                                      title: _floorPlan.lastError != null
                                          ? 'Unable to Load Tables'
                                          : 'No Tables Found',
                                      message: _floorPlan.lastError ??
                                          'Pull down or tap Refresh to load tables from the server.',
                                    ),
                                  ),
                                ],
                              )
                            : GridView.builder(
                                padding: const EdgeInsets.all(14),
                                physics:
                                    const AlwaysScrollableScrollPhysics(),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: 11,
                                  mainAxisSpacing: 11,
                                  childAspectRatio: 1.0,
                                ),
                                itemCount: tables.length,
                                itemBuilder: (_, index) =>
                                    _buildTableCard(tables[index]),
                              ),
                      ),
              ),
            ],
          ),
          if (_openingTable)
            Container(
              color: Colors.black26,
              child: const Center(
                child: CircularProgressIndicator(color: AppConstants.green),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFloorPills(List<FloorModel> floors) {
    return Container(
      height: 50,
      color: AppConstants.surface,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        children: [
          for (var i = 0; i < floors.length; i++)
            Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 8),
              child: _floorChip(label: floors[i].name, floorId: floors[i].id),
            ),
        ],
      ),
    );
  }

  Widget _floorChip({required String label, required int floorId}) {
    final effectiveSelectedId = _selectedFloorId ??
        (_floorPlan.floors.isNotEmpty ? _floorPlan.floors.first.id : null);
    final selected = effectiveSelectedId == floorId;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => _selectFloor(floorId),
      selectedColor: AppConstants.greenLight,
      backgroundColor: AppConstants.background,
      labelStyle: GoogleFonts.inter(
        fontSize: 12.5,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? AppConstants.greenDark : AppConstants.textMedium,
      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
      side: BorderSide(
        color: selected ? AppConstants.greenBorder : AppConstants.borderMedium,
      ),
    );
  }

  Future<void> _showCloseTableSheet(TableModel table) async {
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFEF4444), width: 2),
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                size: 30,
                color: Color(0xFFEF4444),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFFEE2E2),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'Paid',
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFFB91C1C),
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${table.tableName} — Paid',
              style: GoogleFonts.inter(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 6),
            Text(
              'Payment is complete. Clear the table and tap Close Table to mark it Available again.',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.textMedium,
                height: 1.4,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                key: ValueKey('waiter_close_table_btn_${table.id}'),
                onPressed: () => Navigator.of(ctx).pop(true),
                icon: const Icon(
                  Icons.cleaning_services_rounded,
                  size: 18,
                  color: Colors.white,
                ),
                label: Text(
                  'Close Table',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.green,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(
                'Cancel',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppConstants.textMedium,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() => _openingTable = true);
    try {
      final res =
          await FloorTableService.instance.updateTableStatus(table.id, 'Available');
      if (!mounted) return;
      if (res['success'] == true) {
        await _floorPlan.onTableReleased(tableId: table.id);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${table.tableName} is now Available.'),
            backgroundColor: AppConstants.greenDark,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message']?.toString() ?? 'Failed to close table.'),
            backgroundColor: AppConstants.orange,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _openingTable = false);
      }
    }
  }

  Widget _buildTableCard(TableModel table) {
    final Color accent;
    final Color bg;
    final String label;

    if (table.isInKitchen) {
      accent = AppConstants.orange;
      bg = const Color(0xFFFFFBEB);
      label = 'Occupied';
    } else if (table.isPaymentCompleted) {
      accent = const Color(0xFFEF4444);
      bg = const Color(0xFFFEF2F2);
      label = 'Paid';
    } else if (table.isReserved) {
      accent = const Color(0xFF2563EB);
      bg = const Color(0xFFEFF6FF);
      label = 'Reserved';
    } else {
      accent = AppConstants.green;
      bg = AppConstants.greenLight;
      label = 'Free';
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openTable(table),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.45)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.table_restaurant_rounded,
                size: table.pax > 0 ? 22 : 26,
                color: accent,
              ),
              SizedBox(height: table.pax > 0 ? 4 : 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  table.tableName,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              if (table.pax > 0) ...[
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '${table.pax} Pax',
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: AppConstants.textDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmpty({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 34),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: AppConstants.textLight),
            const SizedBox(height: 13),
            Text(
              title,
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.textMedium,
                height: 1.5,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
      ),
    );
  }
}

class _TableRefreshCard extends StatefulWidget {
  final Future<void> Function() onRefresh;

  const _TableRefreshCard({required this.onRefresh});

  @override
  State<_TableRefreshCard> createState() => _TableRefreshCardState();
}

class _TableRefreshCardState extends State<_TableRefreshCard>
    with SingleTickerProviderStateMixin {
  bool _isBusy = false;
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _handleRefresh() async {
    if (_isBusy) return;
    setState(() => _isBusy = true);
    _spin.repeat();

    try {
      await widget.onRefresh();
    } finally {
      if (mounted) {
        _spin.stop();
        _spin.reset();
        setState(() => _isBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(right: 14),
        child: Tooltip(
          message: _isBusy ? 'Refreshing tables…' : 'Refresh tables',
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: _isBusy ? null : _handleRefresh,
              borderRadius: BorderRadius.circular(10),
              child: Ink(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppConstants.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE5E7EB)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RotationTransition(
                      turns: _spin,
                      child: Icon(
                        Icons.refresh_rounded,
                        size: 17,
                        color:
                            _isBusy ? AppConstants.green : AppConstants.textDark,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Refresh',
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color:
                            _isBusy ? AppConstants.green : AppConstants.textDark,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
