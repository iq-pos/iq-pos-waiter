import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../services/app_mode_controller.dart';
import '../services/pos_service.dart';
import '../state/floor_plan_state.dart';
import '../utils/api_error_helper.dart';
import '../widgets/offline_mode_switch.dart';
import 'order_composer_screen.dart';

/// Dine-In floor & table grid backed by SQLite ([FloorPlanState]) and refreshed
/// on launch via `/api/floors/statuses` or on demand via `/api/floors` + `/api/tables`.
class DiningScreen extends StatefulWidget {
  const DiningScreen({super.key});

  @override
  State<DiningScreen> createState() => _DiningScreenState();
}

class _DiningScreenState extends State<DiningScreen> {
  final FloorPlanState _floorPlan = FloorPlanState.instance;
  int? _selectedFloorId;
  bool _openingTable = false;

  @override
  void initState() {
    super.initState();
    _floorPlan.addListener(_onFloorPlanChanged);
    _floorPlan.ensureLoaded();
  }

  @override
  void dispose() {
    _floorPlan.removeListener(_onFloorPlanChanged);
    super.dispose();
  }

  void _onFloorPlanChanged() {
    if (!mounted) return;
    if (_selectedFloorId != null &&
        !_floorPlan.floors.any((f) => f.id == _selectedFloorId)) {
      _selectedFloorId = null;
    }
    setState(() {});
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
    if (_selectedFloorId == null) return _floorPlan.tables;
    return _floorPlan.tablesForFloor(_selectedFloorId!);
  }

  Future<void> _openTable(TableModel table) async {
    if (AppModeController.instance.isOfflineMode) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              const Icon(Icons.table_restaurant_outlined, color: AppConstants.amber),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Dine-In Not Available',
                  style: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ),
            ],
          ),
          content: Text(
            'Primary POS Offline Mode does not support Dine-In ordering from Sub-Terminals.\n\nPlease switch to Online Mode to use Dine-In functionality.',
            style: GoogleFonts.inter(
              fontSize: 13.5,
              color: AppConstants.textMedium,
              height: 1.45,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                showSubTerminalSwitchPosModeDialog(context);
              },
              child: const Text('Switch Mode'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.green,
                foregroundColor: Colors.white,
              ),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (_openingTable) return;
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

    final floor = _floorForTable(table);
    final floorName = floor?.name ?? table.floorName;

    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => OrderComposerScreen(
          title: table.tableName,
          subtitle: floorName ?? '',
          submitLabel: 'Kitchen In',
          kitchenInStyling: true,
          existingOrder: active.order,
          onSubmit: (items, customerName) => PosService.instance.placeOrder(
            items: items,
            orderType: PosService.typeDineIn,
            orderStatus: PosService.statusKitchenIn,
            floorId: table.floorId,
            floorName: floorName,
            tableId: table.id,
            tableName: table.tableName,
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
          ),
        ),
        actions: [
          const OfflineModeSwitchButton(),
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
          _floorChip(label: 'All', floorId: null),
          for (final floor in floors)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: _floorChip(label: floor.name, floorId: floor.id),
            ),
        ],
      ),
    );
  }

  Widget _floorChip({required String label, required int? floorId}) {
    final selected = _selectedFloorId == floorId;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _selectedFloorId = floorId),
      selectedColor: AppConstants.greenLight,
      backgroundColor: AppConstants.background,
      labelStyle: GoogleFonts.inter(
        fontSize: 12.5,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? AppConstants.greenDark : AppConstants.textMedium,
      ),
      side: BorderSide(
        color: selected ? AppConstants.greenBorder : AppConstants.borderMedium,
      ),
    );
  }

  Widget _buildTableCard(TableModel table) {
    final Color accent;
    final Color bg;
    final String label;

    if (table.isInKitchen) {
      accent = AppConstants.orange;
      bg = const Color(0xFFFFFBEB);
      label = 'Occupied';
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
              Icon(Icons.table_restaurant_rounded, size: 26, color: accent),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  table.tableName,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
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
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.textMedium,
                height: 1.5,
              ),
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
                      ),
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
