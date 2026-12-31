import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import '../models/models.dart';
import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/pos_service.dart';
import '../services/session.dart';
import '../services/settings_service.dart';
import '../state/floor_plan_state.dart';

/// Sub terminal picker, shown after sign-in.
///
/// Only Sub terminals are listed. The Primary terminal owns receipt and kitchen
/// printing, which this app cannot do — letting a handset claim that role would
/// mean tickets silently never printed.
class TerminalSelectionScreen extends StatefulWidget {
  const TerminalSelectionScreen({super.key});

  @override
  State<TerminalSelectionScreen> createState() =>
      _TerminalSelectionScreenState();
}

class _TerminalSelectionScreenState extends State<TerminalSelectionScreen> {
  List<LocationModel> _locations = [];
  LocationModel? _selectedLocation;
  bool _locationsSupported = true;
  bool _noAuthorizedLocations = false;
  bool _isLoadingTerminals = false;
  List<TerminalModel> _terminals = [];
  UserModel? _user;
  bool _isLoading = true;
  bool _isSelecting = false;
  String? _error;
  int? _pendingId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
      _noAuthorizedLocations = false;
    });

    final user = await AuthService.instance.getStoredUser();
    final storedLocation = await LocationService.instance.loadStoredLocation();
    final bizId = (user?.businessId.trim().isNotEmpty == true)
        ? user!.businessId.trim()
        : PosService.instance.terminal?.businessId.trim();

    final locResult = await LocationService.instance.fetchActiveLocations(
      businessId: bizId,
    );

    if (!mounted) return;

    if (locResult.unauthorized) {
      setState(() {
        _user = user;
        _locations = [];
        _selectedLocation = null;
        _locationsSupported = true;
        _noAuthorizedLocations = true;
        _terminals = [];
        _isLoading = false;
        _error = locResult.errorMessage ??
            'Your account is not assigned to any active location. Contact your administrator.';
      });
      return;
    }

    if (locResult.supported && !locResult.requestSucceeded) {
      setState(() {
        _user = user;
        _locations = [];
        _selectedLocation = null;
        _locationsSupported = true;
        _terminals = [];
        _isLoading = false;
        _error = locResult.errorMessage ?? 'Could not load business locations.';
      });
      return;
    }

    if (locResult.supported && locResult.locations.isEmpty) {
      setState(() {
        _user = user;
        _locations = [];
        _selectedLocation = null;
        _locationsSupported = true;
        _noAuthorizedLocations = true;
        _terminals = [];
        _isLoading = false;
        _error =
            'No active business locations are assigned to your account. Contact an administrator.';
      });
      return;
    }

    LocationModel? picked;
    if (locResult.supported) {
      picked = LocationService.instance.pickInitialLocation(
        locResult.locations,
        preferredLocationId: _selectedLocation?.id ?? storedLocation?.id,
        userLocationId: user?.locationId,
        terminalLocationId: PosService.instance.terminal?.locationId,
      );
    }

    final result = await PosService.instance.fetchSubTerminals(
      businessId: bizId,
      locationId: picked?.id,
    );

    if (!mounted) return;
    setState(() {
      _user = user;
      _locationsSupported = locResult.supported;
      _locations = locResult.locations;
      _selectedLocation = picked;
      _isLoading = false;
      if (result['success'] == true) {
        _terminals = _filterTerminalsForLocation(
          (result['terminals'] as List).cast<TerminalModel>(),
          picked?.id,
        );
      } else {
        _terminals = [];
        _error = result['message'] as String?;
      }
    });
  }

  List<TerminalModel> _filterTerminalsForLocation(
    List<TerminalModel> raw,
    int? locationId,
  ) {
    if (locationId == null || locationId <= 0) return raw;
    return raw
        .where(
          (t) => t.locationId == null || t.locationId! <= 0 || t.locationId == locationId,
        )
        .toList();
  }

  Future<void> _onLocationChanged(LocationModel nextLoc) async {
    if (_selectedLocation?.id == nextLoc.id && !_isLoadingTerminals) return;
    setState(() {
      _selectedLocation = nextLoc;
      _isLoadingTerminals = true;
      _terminals = [];
      _error = null;
    });

    final bizId = (_user?.businessId.trim().isNotEmpty == true)
        ? _user!.businessId.trim()
        : nextLoc.businessId.trim();

    final result = await PosService.instance.fetchSubTerminals(
      businessId: bizId.isNotEmpty ? bizId : null,
      locationId: nextLoc.id,
    );

    if (!mounted) return;
    setState(() {
      _isLoadingTerminals = false;
      if (result['success'] == true) {
        _terminals = _filterTerminalsForLocation(
          (result['terminals'] as List).cast<TerminalModel>(),
          nextLoc.id,
        );
      } else {
        _terminals = [];
        _error = result['message'] as String?;
      }
    });
  }

  LocationModel? _resolveEffectiveLocation(TerminalModel terminal) {
    if (_selectedLocation != null) return _selectedLocation;
    if (terminal.locationId != null && terminal.locationId! > 0) {
      for (final loc in _locations) {
        if (loc.id == terminal.locationId) return loc;
      }
      final biz = terminal.businessId.isNotEmpty
          ? terminal.businessId
          : (_user?.businessId ?? '');
      return LocationModel(
        id: terminal.locationId!,
        businessId: biz,
        name: (terminal.locationName?.isNotEmpty == true)
            ? terminal.locationName!
            : 'Location #${terminal.locationId}',
        locationCode: terminal.locationCode ?? '',
      );
    }
    return null;
  }

  Future<void> _select(TerminalModel terminal) async {
    setState(() {
      _isSelecting = true;
      _pendingId = terminal.id;
    });

    final effectiveLoc = _resolveEffectiveLocation(terminal);
    final resolvedBizId = (_user?.businessId.trim().isNotEmpty == true)
        ? _user!.businessId.trim()
        : (terminal.businessId.trim().isNotEmpty
            ? terminal.businessId.trim()
            : (effectiveLoc?.businessId.trim() ?? ''));

    final cashStatus = await PosService.instance.checkCashRegisterStatus(
      terminalId: terminal.id,
      locationId: effectiveLoc?.id ?? terminal.locationId,
      businessId: resolvedBizId.isNotEmpty ? resolvedBizId : null,
    );
    if (!mounted) return;

    if (cashStatus['requestSucceeded'] != true) {
      setState(() {
        _isSelecting = false;
        _pendingId = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cashStatus['message']?.toString() ??
                'Unable to verify Cash Register status. Check your connection.',
            style: GoogleFonts.inter(fontWeight: FontWeight.w600).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
          backgroundColor: AppConstants.red,
        ),
      );
      return;
    }

    if (cashStatus['isOpen'] != true) {
      await PosService.instance.clearTerminal(clearLocation: false);
      if (!mounted) return;
      setState(() {
        _isSelecting = false;
        _pendingId = null;
      });
      final closedMsg = effectiveLoc != null
          ? 'Cash Register is not opened for ${effectiveLoc.displayLabel} today. Please open the Cash Register from this branch\'s Primary Terminal before proceeding.'
          : 'Cash Register is not opened for today. Please open the Cash Register from the Primary Terminal before proceeding.';
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                const Icon(Icons.lock_outline_rounded, color: Color(0xFFD97706)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Cash Register Closed',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 16).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ),
              ],
            ),
            content: Text(
              closedMsg,
              style: GoogleFonts.inter(fontSize: 13.5, height: 1.45).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.green,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: Text('Understood', style: GoogleFonts.inter(fontWeight: FontWeight.w600).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil'])),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (effectiveLoc != null && resolvedBizId.isNotEmpty) {
      await switchLocationCacheIfNeeded(resolvedBizId, effectiveLoc.id);
    }
    await PosService.instance.selectTerminal(terminal, location: effectiveLoc);
    unawaited(FloorPlanState.instance.syncTableStatusesOnLaunch());
    try {
      await SettingsService.instance
          .syncSettings(
            businessId: resolvedBizId.isNotEmpty ? resolvedBizId : null,
            locationId: effectiveLoc?.id,
          )
          .timeout(const Duration(seconds: 6));
    } catch (_) {}
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed('/home');
  }

  Future<void> _logout() async {
    await signOut();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 28, 22, 20),
              child: Column(
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: AppConstants.green,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Icon(Icons.tablet_mac_rounded,
                        color: Colors.white, size: 29),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Select Terminal',
                    style: GoogleFonts.inter(
                      fontSize: 23,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.textDark,
                      letterSpacing: -0.4,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Choose the sub terminal you are working from',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      color: AppConstants.textMedium,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ],
              ),
            ),
            if (_locationsSupported && _locations.isNotEmpty)
              _buildLocationSelector(),
            Expanded(child: _buildBody()),
            _buildFooter(),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationSelector() {
    final currentId = _selectedLocation?.id ?? _locations.first.id;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: AppConstants.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE5E7EB)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.storefront_outlined,
                  size: 15,
                  color: AppConstants.indigo,
                ),
                const SizedBox(width: 6),
                Text(
                  'Business Location',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textMedium,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ],
            ),
            const SizedBox(height: 6),
            DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                key: const ValueKey('subterminal_location_dropdown'),
                value: currentId,
                isExpanded: true,
                isDense: true,
                icon: const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: AppConstants.textMedium,
                ),
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.textDark,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                items: _locations.map((loc) {
                  return DropdownMenuItem<int>(
                    value: loc.id,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            loc.displayLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (loc.isDefault) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppConstants.green.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'Default',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: AppConstants.green,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                }).toList(),
                onChanged: (_isLoading || _isSelecting)
                    ? null
                    : (newId) {
                        if (newId == null) return;
                        final match = _locations.firstWhere(
                          (l) => l.id == newId,
                          orElse: () => _locations.first,
                        );
                        _onLocationChanged(match);
                      },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading || _isLoadingTerminals) {
      return const Center(
          child: CircularProgressIndicator(color: AppConstants.green));
    }

    if (_noAuthorizedLocations) {
      return _buildMessage(
        icon: Icons.lock_person_outlined,
        color: AppConstants.orange,
        title: 'No Authorized Locations',
        message: _error ??
            'Your account is not assigned to any active business location.',
      );
    }

    if (_error != null) {
      return _buildMessage(
        icon: Icons.wifi_off_rounded,
        color: AppConstants.red,
        title: 'Could not load terminals',
        message: _error!,
      );
    }

    if (_terminals.isEmpty) {
      final branchMsg = _selectedLocation != null
          ? 'No active Sub terminals are assigned to ${_selectedLocation!.displayLabel}. An administrator can add one in the Terminal Management portal, then reload.'
          : 'This business has no active Sub terminals. An administrator can add '
              'one in the Terminal Management portal, then reload.';
      return _buildMessage(
        icon: Icons.tablet_rounded,
        color: AppConstants.orange,
        title: 'No sub terminals',
        message: branchMsg,
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      color: AppConstants.green,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
        itemCount: _terminals.length,
        separatorBuilder: (_, _) => const SizedBox(height: 11),
        itemBuilder: (_, index) => _buildCard(_terminals[index]),
      ),
    );
  }

  Widget _buildCard(TerminalModel terminal) {
    final isPending = _isSelecting && _pendingId == terminal.id;

    return InkWell(
      // Guarded so a double tap cannot push /home twice.
      onTap: _isSelecting ? null : () => _select(terminal),
      borderRadius: BorderRadius.circular(15),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppConstants.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: isPending ? AppConstants.green : const Color(0xFFE5E7EB),
            width: isPending ? 1.8 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AppConstants.indigo.withValues(alpha: 0.11),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.tablet_mac_rounded,
                  color: AppConstants.indigo, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    terminal.terminalName,
                    style: GoogleFonts.inter(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.textDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppConstants.indigo.withValues(alpha: 0.11),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Sub',
                          style: GoogleFonts.inter(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.indigo,
                          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          terminal.locationName?.isNotEmpty == true
                              ? '${terminal.terminalCode} · ${terminal.locationName}'
                              : (_selectedLocation != null
                                  ? '${terminal.terminalCode} · ${_selectedLocation!.name}'
                                  : terminal.terminalCode),
                          style: GoogleFonts.robotoMono(
                            fontSize: 11.5,
                            color: AppConstants.textLight,
                          ).copyWith(fontFamilyFallback: const ['Roboto Mono', 'NotoSansTamil']),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (isPending)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppConstants.green),
              )
            else
              const Icon(Icons.arrow_forward_ios_rounded,
                  size: 15, color: AppConstants.textLight),
          ],
        ),
      ),
    );
  }

  Widget _buildMessage({
    required IconData icon,
    required Color color,
    required String title,
    required String message,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: color),
            const SizedBox(height: 14),
            Text(
              title,
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 7),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.textMedium,
                height: 1.5,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('Reload'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppConstants.green,
                side: const BorderSide(color: AppConstants.green),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter() {
    // Otherwise a waiter who signed in as the wrong person is stuck here.
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              _user == null ? 'Signed in' : 'Signed in as ${_user!.username}',
              style: GoogleFonts.inter(
                  fontSize: 13, color: AppConstants.textMedium).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: _logout,
            child: Text(
              'Sign out',
              style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppConstants.green,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
        ],
      ),
    );
  }
}
