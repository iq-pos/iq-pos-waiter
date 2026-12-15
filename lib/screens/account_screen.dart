import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import '../models/models.dart';
import '../models/tax_model.dart';
import '../services/app_mode_controller.dart';
import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/pos_service.dart';
import '../services/session.dart';
import '../services/settings_service.dart';
import '../state/menu_layout_preference.dart';
import '../widgets/offline_mode_switch.dart';
import '../widgets/refresh_products_button.dart';
import 'offline_sales_history_screen.dart';

/// Who is signed in, which terminal this is, and the way out.
///
/// Intentionally thin. Profile editing, printing and terminal management all
/// live on the main POS and the portal — a waiter's handset does not need them.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  UserModel? _user;
  bool _isSyncingSettings = false;
  String? _syncSettingsFeedback;
  bool _syncSettingsOk = true;
  DateTime? _lastSyncedSettingsAt;
  double _syncedTax = 5.0;
  int _syncedTaxCount = 0;
  int _syncedTaxGroupCount = 0;
  TaxGroupModel? _syncedActiveTaxGroup;
  bool _productBasedTaxAllowed = false;
  bool _productBasedTaxEnabled = false;
  String _taxMode = 'overall_tax_only';
  ({bool enabled, String type, double value}) _syncedRoundOff = (
    enabled: true,
    type: SettingsService.kRoundOffTypeUp,
    value: 0.05,
  );
  int _syncedFloorCount = 0;
  int _syncedTableCount = 0;
  int _syncedPaymentMethodCount = 0;

  @override
  void initState() {
    super.initState();
    MenuLayoutPreference.instance.ensureLoaded();
    SettingsService.instance.syncRevision.addListener(_onSettingsRevision);
    _load();
    _loadSettingsStatus();
  }

  @override
  void dispose() {
    SettingsService.instance.syncRevision.removeListener(_onSettingsRevision);
    super.dispose();
  }

  void _onSettingsRevision() {
    if (!mounted) return;
    _loadSettingsStatus();
  }

  Future<void> _load() async {
    final user = await AuthService.instance.getStoredUser();
    if (!mounted) return;
    setState(() => _user = user);
  }

  Future<void> _loadSettingsStatus() async {
    final svc = SettingsService.instance;
    await svc.ensureLoaded(forceReload: true);
    final lastAt = await svc.getLastSyncedSettingsAt();
    final tax = await svc.getTaxPercentage();
    final taxes = await svc.getLocalTaxes(forceReload: true);
    final taxGroups = await svc.getLocalTaxGroups(forceReload: true);
    final activeGroup = await svc.getLocalActiveTaxGroup(forceReload: true);
    final pTaxEnabled = await svc.getProductBasedTaxEnabled();
    final ro = await svc.getRoundOffSettings();
    final floors = await svc.getLocalFloors(forceReload: true);
    final tables = await svc.getLocalTables(forceReload: true);
    final paymentMethods = await svc.getLocalPaymentMethods(forceReload: true);
    if (!mounted) return;
    setState(() {
      _lastSyncedSettingsAt = lastAt;
      _syncedTax = tax;
      _syncedTaxCount = taxes.length;
      _syncedTaxGroupCount = taxGroups.length;
      _syncedActiveTaxGroup = activeGroup;
      _productBasedTaxAllowed = svc.productBasedTaxAllowedSync;
      _productBasedTaxEnabled = pTaxEnabled;
      _taxMode = svc.taxModeSync;
      _syncedRoundOff = ro;
      _syncedFloorCount = floors.length;
      _syncedTableCount = tables.length;
      _syncedPaymentMethodCount = paymentMethods.length;
    });
  }

  Future<void> _syncSettingsNow() async {
    if (AppModeController.instance.isOfflineMode) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Offline Mode is active. Switch to Online Mode to sync settings.',
            style: GoogleFonts.inter(color: Colors.white, fontSize: 13.5),
          ),
          backgroundColor: AppConstants.amber,
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    if (_isSyncingSettings) return;
    setState(() {
      _isSyncingSettings = true;
      _syncSettingsFeedback = null;
    });

    final res = await SettingsService.instance.syncSettings();
    if (!mounted) return;

    final ok = res['success'] == true;
    setState(() {
      _isSyncingSettings = false;
      _syncSettingsOk = ok;
      _syncSettingsFeedback = ok
          ? 'Settings synced and saved locally.'
          : (res['message']?.toString() ?? 'Unable to sync settings.');
    });

    if (ok) {
      await _loadSettingsStatus();
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _syncSettingsFeedback!,
          style: GoogleFonts.inter(color: Colors.white, fontSize: 13.5),
        ),
        backgroundColor: ok ? AppConstants.greenDark : AppConstants.red,
        duration: Duration(seconds: ok ? 2 : 4),
      ),
    );
  }

  Future<void> _confirmSwitchTerminal() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppConstants.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Switch terminal or branch?',
            style: GoogleFonts.inter(
                fontWeight: FontWeight.w700, color: AppConstants.textDark)),
        content: Text(
          'You can choose a different Sub terminal or switch to another '
          'authorized Business Location.',
          style: GoogleFonts.inter(
              fontSize: 13.5, color: AppConstants.textMedium, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel',
                style: GoogleFonts.inter(color: AppConstants.textMedium)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Switch',
                style: GoogleFonts.inter(
                    color: AppConstants.green, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await leaveTerminalSession(clearLocation: false);
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/terminal', (_) => false);
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppConstants.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Sign out?',
            style: GoogleFonts.inter(
                fontWeight: FontWeight.w700, color: AppConstants.textDark)),
        content: Text(
          'This clears your session and the selected terminal. You will pick '
          'a terminal again next time you sign in.',
          style: GoogleFonts.inter(
              fontSize: 13.5, color: AppConstants.textMedium, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel',
                style: GoogleFonts.inter(color: AppConstants.textMedium)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Sign Out',
                style: GoogleFonts.inter(
                    color: AppConstants.red, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await signOut();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final terminal = PosService.instance.terminal;

    return Scaffold(
      backgroundColor: AppConstants.background,
      appBar: AppBar(
        title: Text('Account',
            style:
                GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w800)),
        actions: const [
          OfflineModeSwitchButton(),
          RefreshProductsButton(),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _buildProfileCard(),
          const SizedBox(height: 14),
          _buildProductSyncCard(),
          const SizedBox(height: 14),
          _buildMenuLayoutCard(),
          const SizedBox(height: 14),
          _buildSyncSettingsCard(),
          const SizedBox(height: 14),
          if (terminal != null) _buildTerminalCard(terminal),
          const SizedBox(height: 14),
          _buildOfflineModeCard(),
          const SizedBox(height: 14),
          _buildLogoutButton(),
        ],
      ),
    );
  }

  Widget _buildOfflineModeCard() {
    return ValueListenableBuilder<PosConnectionMode>(
      valueListenable: AppModeController.instance.modeNotifier,
      builder: (context, mode, _) {
        final isOffline = mode == PosConnectionMode.offline;
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppConstants.surface,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: isOffline
                  ? AppConstants.amber.withValues(alpha: 0.45)
                  : const Color(0xFFE5E7EB),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isOffline
                        ? Icons.cloud_off_rounded
                        : Icons.cloud_done_rounded,
                    color: isOffline ? AppConstants.amber : AppConstants.green,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isOffline ? 'POS Mode: Offline (Quick Sale)' : 'POS Mode: Online',
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppConstants.textDark,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => showSubTerminalSwitchPosModeDialog(context),
                    child: const Text('Change Mode'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ValueListenableBuilder<int>(
                valueListenable: AppModeController.instance.pendingQueueCount,
                builder: (_, pending, _) {
                  final failed = AppModeController.instance.failedQueueCount.value;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Pending: $pending • Failed: $failed',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          color: AppConstants.textMedium,
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const OfflineSalesHistoryScreen(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.history_rounded, size: 16),
                        label: const Text('Offline Sales History'),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProfileCard() {
    final name = _user?.username ?? 'Signed in';
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: AppConstants.green,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Center(
              child: Text(
                initial,
                style: GoogleFonts.inter(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: GoogleFonts.inter(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppConstants.textDark),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                if ((_user?.email ?? '').isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(_user!.email,
                      style: GoogleFonts.inter(
                          fontSize: 13, color: AppConstants.textMedium),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ],
                if ((_user?.businessId ?? '').isNotEmpty) ...[
                  const SizedBox(height: 6),
                  ValueListenableBuilder<LocationModel?>(
                    valueListenable: LocationService.instance.currentNotifier,
                    builder: (context, activeLoc, _) {
                      final locText = activeLoc?.displayLabel ??
                          PosService.instance.terminal?.locationName;
                      return Text(
                        (locText != null && locText.isNotEmpty)
                            ? 'Business ${_user!.businessId} · $locText'
                            : 'Business ${_user!.businessId}',
                        style: GoogleFonts.inter(
                            fontSize: 11.5, color: AppConstants.textLight),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProductSyncCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: AppConstants.green.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.restaurant_menu_rounded,
              color: AppConstants.green,
              size: 20,
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Product Catalogue',
                  style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'Sync products & categories with main POS',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: AppConstants.textMedium,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          const RefreshProductsButton(),
        ],
      ),
    );
  }

  Widget _buildSyncSettingsCard() {
    final hasSynced = _lastSyncedSettingsAt != null;

    String syncedAtLabel() {
      final dt = _lastSyncedSettingsAt;
      if (dt == null) return 'Never synced';
      final local = dt.toLocal();
      final h = local.hour.toString().padLeft(2, '0');
      final m = local.minute.toString().padLeft(2, '0');
      final d = local.day.toString().padLeft(2, '0');
      final mo = local.month.toString().padLeft(2, '0');
      return 'Last synced: $d/$mo/${local.year} $h:$m';
    }

    String taxLabel() {
      if (!hasSynced) return '—';
      final suffix = (_productBasedTaxAllowed && _productBasedTaxEnabled)
          ? ' + Product Tax'
          : '';
      if (_syncedActiveTaxGroup != null) {
        final pct = formatTaxPercentLabel(
          _syncedActiveTaxGroup!.effectivePercentage,
        );
        return '${_syncedActiveTaxGroup!.name} ($pct%)$suffix';
      }
      final fallbackPct = formatTaxPercentLabel(_syncedTax);
      if (_syncedTaxGroupCount > 0) {
        return '$fallbackPct% fallback · $_syncedTaxGroupCount group${_syncedTaxGroupCount == 1 ? '' : 's'}$suffix';
      }
      if (_syncedTaxCount > 0) {
        return '$fallbackPct% · $_syncedTaxCount tax${_syncedTaxCount == 1 ? '' : 'es'}$suffix';
      }
      return '$fallbackPct%$suffix';
    }

    String roundOffLabel() {
      if (!hasSynced) return '—';
      if (!_syncedRoundOff.enabled) return 'Disabled';
      return '${_syncedRoundOff.type} (${_syncedRoundOff.value.toStringAsFixed(2)})';
    }

    return Container(
      key: const Key('account_sync_settings_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: AppConstants.green.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.sync_rounded,
                  color: AppConstants.green,
                  size: 20,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Sync Settings',
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppConstants.textDark,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Download taxes, tax groups, round-off, floors & payment types',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: AppConstants.textMedium,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _syncStatusChip(
                icon: Icons.receipt_long_rounded,
                label: 'Taxes',
                value: taxLabel(),
                synced: hasSynced,
              ),
              if (_productBasedTaxAllowed)
                _syncStatusChip(
                  icon: Icons.percent_rounded,
                  label: 'Tax Mode',
                  value: hasSynced
                      ? SettingsService.formatTaxModeLabel(_taxMode)
                      : '—',
                  synced: hasSynced,
                ),
              _syncStatusChip(
                icon: Icons.price_change_outlined,
                label: 'Round-Off',
                value: roundOffLabel(),
                synced: hasSynced,
              ),
              _syncStatusChip(
                icon: Icons.domain_rounded,
                label: 'Floors',
                value: hasSynced ? '$_syncedFloorCount' : '—',
                synced: hasSynced,
              ),
              _syncStatusChip(
                icon: Icons.table_bar_rounded,
                label: 'Tables',
                value: hasSynced ? '$_syncedTableCount' : '—',
                synced: hasSynced,
              ),
              _syncStatusChip(
                icon: Icons.payments_rounded,
                label: 'Payment Types',
                value: hasSynced ? '$_syncedPaymentMethodCount' : '—',
                synced: hasSynced,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                hasSynced
                    ? Icons.check_circle_outline_rounded
                    : Icons.info_outline_rounded,
                size: 14,
                color: hasSynced
                    ? AppConstants.greenDark
                    : AppConstants.textLight,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  syncedAtLabel(),
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: hasSynced
                        ? AppConstants.greenDark
                        : AppConstants.textLight,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (_syncSettingsFeedback != null) ...[
            const SizedBox(height: 8),
            Text(
              _syncSettingsFeedback!,
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _syncSettingsOk ? AppConstants.greenDark : AppConstants.red,
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton.icon(
              key: const Key('account_sync_settings_btn'),
              onPressed: _isSyncingSettings ? null : _syncSettingsNow,
              icon: _isSyncingSettings
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sync_rounded, size: 18),
              label: Text(
                _isSyncingSettings ? 'Syncing Settings…' : 'Sync Settings',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.green,
                foregroundColor: Colors.white,
                disabledBackgroundColor:
                    AppConstants.green.withValues(alpha: 0.55),
                disabledForegroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _syncStatusChip({
    required IconData icon,
    required String label,
    required String value,
    required bool synced,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: synced ? AppConstants.greenLight : AppConstants.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: synced ? AppConstants.greenBorder : const Color(0xFFE5E7EB),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: synced ? AppConstants.greenDark : AppConstants.textLight,
          ),
          const SizedBox(width: 6),
          Text(
            '$label: ',
            style: GoogleFonts.inter(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppConstants.textMedium,
            ),
          ),
          Flexible(
            child: Text(
              value,
              style: GoogleFonts.inter(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: synced ? AppConstants.greenDark : AppConstants.textLight,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuLayoutCard() {
    return ListenableBuilder(
      listenable: MenuLayoutPreference.instance,
      builder: (context, _) {
        final mode = MenuLayoutPreference.instance.mode;
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppConstants.surface,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppConstants.green.withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      mode == MenuLayoutMode.grid
                          ? Icons.grid_view_rounded
                          : Icons.view_list_rounded,
                      color: AppConstants.green,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Menu Layout',
                          style: GoogleFonts.inter(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.textDark,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Choose Grid View (3 columns) or List View',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: AppConstants.textMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _buildLayoutOption(
                      key: const Key('account_layout_grid_btn'),
                      label: 'Grid View',
                      icon: Icons.grid_view_rounded,
                      selected: mode == MenuLayoutMode.grid,
                      onTap: () => MenuLayoutPreference.instance
                          .setMode(MenuLayoutMode.grid),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildLayoutOption(
                      key: const Key('account_layout_list_btn'),
                      label: 'List View',
                      icon: Icons.view_list_rounded,
                      selected: mode == MenuLayoutMode.list,
                      onTap: () => MenuLayoutPreference.instance
                          .setMode(MenuLayoutMode.list),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLayoutOption({
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? AppConstants.greenLight : AppConstants.background,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: selected ? AppConstants.green : const Color(0xFFE5E7EB),
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18,
              color: selected ? AppConstants.greenDark : AppConstants.textMedium,
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color:
                      selected ? AppConstants.greenDark : AppConstants.textDark,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTerminalCard(TerminalModel terminal) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: ValueListenableBuilder<LocationModel?>(
        valueListenable: LocationService.instance.currentNotifier,
        builder: (context, activeLoc, _) {
          final branchLabel = activeLoc?.displayLabel ??
              ((terminal.locationName?.isNotEmpty == true)
                  ? ((terminal.locationCode?.isNotEmpty == true)
                      ? '${terminal.locationName} (${terminal.locationCode})'
                      : terminal.locationName!)
                  : null);
          return Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: AppConstants.indigo.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.tablet_mac_rounded,
                    color: AppConstants.indigo, size: 20),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Terminal',
                        style: GoogleFonts.inter(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppConstants.textLight,
                            letterSpacing: 0.3)),
                    const SizedBox(height: 2),
                    Text(terminal.terminalName,
                        style: GoogleFonts.inter(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.textDark),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text('${terminal.terminalCode} · Sub terminal',
                        style: GoogleFonts.inter(
                            fontSize: 12, color: AppConstants.textMedium)),
                    if (branchLabel != null && branchLabel.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          const Icon(
                            Icons.storefront_outlined,
                            size: 13.5,
                            color: AppConstants.green,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              branchLabel,
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppConstants.green,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _confirmSwitchTerminal,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppConstants.indigo,
                  side: BorderSide(
                    color: AppConstants.indigo.withValues(alpha: 0.35),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: Text(
                  'Switch',
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLogoutButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        onPressed: _confirmLogout,
        icon: const Icon(Icons.logout_rounded, size: 19),
        label: Text('Logout',
            style:
                GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w700)),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppConstants.red,
          backgroundColor: AppConstants.redLight,
          side: BorderSide(color: AppConstants.red.withValues(alpha: 0.3)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }
}
