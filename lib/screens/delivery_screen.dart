import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../data/delivery_partner_sqlite.dart';
import '../services/auth_service.dart';
import '../services/business_module_service.dart';
import '../services/delivery_partner_service.dart';

enum _DeliveryAuthStage {
  idle,
  checkingSaved,
  loginRequired,
  offlineWithSaved,
  authenticated,
}

/// Waiter app Delivery module integrating the exact Smart Order Delivery
/// Partner workflow (`DeliveryPartnerApp.jsx`):
/// - First-time phone & password sign-in saved encrypted in SQLite
/// - Silent credential validation on subsequent visits (no login screen flash)
/// - Assigned orders list with `Show Completed` toggle, pull-to-refresh, logout
/// - Order detail view with items, phone link, status workflow, and
///   **View Location** opening Google Maps navigation
class DeliveryScreen extends StatefulWidget {
  final ValueListenable<int>? activationTick;

  const DeliveryScreen({super.key, this.activationTick});

  @override
  State<DeliveryScreen> createState() => _DeliveryScreenState();
}

class _DeliveryScreenState extends State<DeliveryScreen> {
  _DeliveryAuthStage _stage = _DeliveryAuthStage.idle;
  String _businessId = '';
  int _locationId = 0;

  // Login form state
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _loginBusy = false;
  String? _loginError;

  // Authenticated partner state
  String _token = '';
  Map<String, dynamic>? _partner;
  bool _locationMapEnabled = false;
  String? _verifyError;

  // Orders state
  List<Map<String, dynamic>> _orders = [];
  bool _loadingOrders = false;
  String? _ordersError;
  bool _showCompleted = false;
  Map<String, dynamic>? _selectedOrder;
  bool _statusBusy = false;

  bool _checkInFlight = false;

  @override
  void initState() {
    super.initState();
    widget.activationTick?.addListener(_onActivated);
    _checkSavedSession();
  }

  @override
  void didUpdateWidget(covariant DeliveryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activationTick != widget.activationTick) {
      oldWidget.activationTick?.removeListener(_onActivated);
      widget.activationTick?.addListener(_onActivated);
    }
  }

  @override
  void dispose() {
    widget.activationTick?.removeListener(_onActivated);
    _phoneCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  void _onActivated() {
    if (!mounted) return;
    if (_stage == _DeliveryAuthStage.authenticated && _token.isNotEmpty) {
      _fetchOrders(includeCompleted: _showCompleted);
    } else {
      _checkSavedSession();
    }
  }

  Future<({String bizId, int locId})> _resolveBranchContext() async {
    final biz = (await AuthService.instance.getBusinessId())?.trim() ?? '';
    final loc = (await AuthService.instance.getLocationId()) ?? 0;
    return (bizId: biz, locId: loc);
  }

  Future<void> _checkSavedSession() async {
    if (_checkInFlight) return;
    _checkInFlight = true;
    try {
      final ctx = await _resolveBranchContext();
      if (!mounted) return;
      _businessId = ctx.bizId;
      _locationId = ctx.locId;

      if (_businessId.isEmpty || _locationId <= 0) {
        setState(() {
          _stage = _DeliveryAuthStage.loginRequired;
          _loginError =
              'Business or location context is missing. Please re-select your terminal.';
        });
        return;
      }

      final saved = await DeliveryPartnerSqlite.instance.getSavedCredentials(
        businessId: _businessId,
        locationId: _locationId,
      );
      if (!mounted) return;

      if (saved == null) {
        setState(() {
          _stage = _DeliveryAuthStage.loginRequired;
          _verifyError = null;
        });
        return;
      }

      // Saved credentials found: validate silently with backend without flashing login screen.
      setState(() {
        _stage = _DeliveryAuthStage.checkingSaved;
        _verifyError = null;
        _loginError = null;
      });

      final res = await DeliveryPartnerService.instance.login(
        businessId: _businessId,
        locationId: _locationId,
        phone: saved.phone,
        password: saved.password,
      );
      if (!mounted) return;

      if (res['success'] == true &&
          (res['token']?.toString().isNotEmpty ?? false)) {
        final newToken = res['token'].toString();
        final partnerMap = res['partner'] is Map
            ? Map<String, dynamic>.from(res['partner'] as Map)
            : saved.partner;
        await DeliveryPartnerSqlite.instance.updateSession(
          businessId: _businessId,
          locationId: _locationId,
          token: newToken,
          partner: partnerMap,
        );
        final mapFlag = res.containsKey('module_location_map')
            ? (res['module_location_map'] == true ||
                res['module_location_map'] == 1)
            : BusinessModuleService.instance.isLocationMapEnabled;
        setState(() {
          _token = newToken;
          _partner = partnerMap;
          _locationMapEnabled = mapFlag;
          _stage = _DeliveryAuthStage.authenticated;
        });
        await _fetchOrders(includeCompleted: _showCompleted);
        return;
      }

      if (res['authInvalid'] == true) {
        await DeliveryPartnerSqlite.instance.clearCredentials(
          businessId: _businessId,
          locationId: _locationId,
        );
        setState(() {
          _token = '';
          _partner = null;
          _orders = [];
          _selectedOrder = null;
          _stage = _DeliveryAuthStage.loginRequired;
          _loginError = res['message']?.toString() ??
              'Saved delivery partner credentials are no longer valid. Please sign in again.';
        });
        return;
      }

      // Transient network error: preserve saved credentials and allow retry.
      setState(() {
        _stage = _DeliveryAuthStage.offlineWithSaved;
        _verifyError = res['message']?.toString() ??
            'Unable to verify saved credentials right now.';
      });
    } finally {
      _checkInFlight = false;
    }
  }

  Future<void> _handleLogin() async {
    final phone = _phoneCtrl.text.trim();
    final password = _passwordCtrl.text.trim();
    if (phone.isEmpty || password.isEmpty) {
      setState(() => _loginError = 'Phone number and password are required.');
      return;
    }

    if (_businessId.isEmpty || _locationId <= 0) {
      final ctx = await _resolveBranchContext();
      _businessId = ctx.bizId;
      _locationId = ctx.locId;
    }
    if (_businessId.isEmpty || _locationId <= 0) {
      setState(() {
        _loginError =
            'Business or location context is missing. Please re-select your terminal.';
      });
      return;
    }

    setState(() {
      _loginBusy = true;
      _loginError = null;
    });

    final res = await DeliveryPartnerService.instance.login(
      businessId: _businessId,
      locationId: _locationId,
      phone: phone,
      password: password,
    );
    if (!mounted) return;

    if (res['success'] != true ||
        (res['token']?.toString().isEmpty ?? true)) {
      setState(() {
        _loginBusy = false;
        _loginError = res['message']?.toString() ?? 'Invalid credentials.';
      });
      return;
    }

    final token = res['token'].toString();
    final partnerMap = res['partner'] is Map
        ? Map<String, dynamic>.from(res['partner'] as Map)
        : null;

    await DeliveryPartnerSqlite.instance.saveCredentials(
      businessId: _businessId,
      locationId: _locationId,
      phone: phone,
      password: password,
      token: token,
      partner: partnerMap,
    );
    if (!mounted) return;

    final mapFlag = res.containsKey('module_location_map')
        ? (res['module_location_map'] == true ||
            res['module_location_map'] == 1)
        : BusinessModuleService.instance.isLocationMapEnabled;

    setState(() {
      _loginBusy = false;
      _loginError = null;
      _passwordCtrl.clear();
      _token = token;
      _partner = partnerMap;
      _locationMapEnabled = mapFlag;
      _selectedOrder = null;
      _stage = _DeliveryAuthStage.authenticated;
    });

    await _fetchOrders(includeCompleted: _showCompleted);
  }

  Future<void> _logout({String? bannerMessage}) async {
    await DeliveryPartnerSqlite.instance.clearCredentials(
      businessId: _businessId,
      locationId: _locationId,
    );
    if (!mounted) return;
    setState(() {
      _token = '';
      _partner = null;
      _orders = [];
      _locationMapEnabled = false;
      _selectedOrder = null;
      _ordersError = null;
      _loginError = bannerMessage;
      _passwordCtrl.clear();
      _stage = _DeliveryAuthStage.loginRequired;
    });
  }

  Future<void> _fetchOrders({required bool includeCompleted}) async {
    if (_token.isEmpty || _businessId.isEmpty || _locationId <= 0) return;
    setState(() {
      _loadingOrders = true;
      _ordersError = null;
    });

    final res = await DeliveryPartnerService.instance.fetchOrders(
      businessId: _businessId,
      locationId: _locationId,
      token: _token,
      includeCompleted: includeCompleted,
    );
    if (!mounted) return;

    if (res['unauthorized'] == true) {
      await _logout(bannerMessage: 'Your session expired. Please sign in again.');
      return;
    }

    if (res['success'] != true) {
      setState(() {
        _loadingOrders = false;
        _ordersError =
            res['message']?.toString() ?? 'Unable to load assigned orders.';
      });
      return;
    }

    final rawList = res['orders'] as List? ?? const [];
    final list = rawList
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    setState(() {
      _loadingOrders = false;
      _ordersError = null;
      _locationMapEnabled = res['module_location_map'] == true ||
          BusinessModuleService.instance.isLocationMapEnabled;
      _orders = list;
      if (_selectedOrder != null) {
        final selId = AppConstants.parseInt(_selectedOrder!['id']);
        final updated = list.cast<Map<String, dynamic>?>().firstWhere(
              (o) => AppConstants.parseInt(o?['id']) == selId,
              orElse: () => null,
            );
        _selectedOrder = updated ?? _selectedOrder;
      }
    });
  }

  Future<void> _advanceOrderStatus(
    Map<String, dynamic> order,
    String nextStatus,
  ) async {
    final orderId = AppConstants.parseInt(order['id']);
    if (orderId <= 0 || _statusBusy) return;

    setState(() {
      _statusBusy = true;
      _ordersError = null;
    });

    final res = await DeliveryPartnerService.instance.updateOrderStatus(
      businessId: _businessId,
      locationId: _locationId,
      token: _token,
      orderId: orderId,
      nextStatus: nextStatus,
    );
    if (!mounted) return;

    if (res['unauthorized'] == true) {
      setState(() => _statusBusy = false);
      await _logout(bannerMessage: 'Your session expired. Please sign in again.');
      return;
    }

    if (res['success'] != true) {
      setState(() {
        _statusBusy = false;
        _ordersError =
            res['message']?.toString() ?? 'Failed to update status.';
      });
      return;
    }

    final updated = res['order'] as Map<String, dynamic>?;
    setState(() {
      _statusBusy = false;
      if (updated != null) {
        _selectedOrder =
            (nextStatus == 'Completed' && !_showCompleted) ? null : updated;
      } else if (nextStatus == 'Completed' && !_showCompleted) {
        _selectedOrder = null;
      }
    });
    await _fetchOrders(includeCompleted: _showCompleted);
  }

  Future<void> _openLocation(Map<String, dynamic> order) async {
    final coords = DeliveryPartnerService.extractValidLatLng(order);
    final address = order['delivery_address']?.toString().trim();
    final opened = await DeliveryPartnerService.instance.openGoogleMaps(
      lat: coords?.lat,
      lng: coords?.lng,
      address: address,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Unable to open Google Maps on this device.',
              style: GoogleFonts.inter(color: Colors.white).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            backgroundColor: AppConstants.red,
          ),
        );
    }
  }

  Future<void> _callCustomer(String phone) async {
    final ok = await DeliveryPartnerService.instance.dialPhone(phone);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Unable to open phone dialer for $phone.',
              style: GoogleFonts.inter(color: Colors.white).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            backgroundColor: AppConstants.red,
          ),
        );
    }
  }

  ({Color bg, Color fg, Color border}) _statusStyle(String status) {
    if (status == 'Completed') {
      return (
        bg: AppConstants.greenLight,
        fg: AppConstants.greenDark,
        border: AppConstants.greenBorder,
      );
    }
    if (status == 'OutForDelivery' ||
        status == 'Started' ||
        status == 'Accepted') {
      return (
        bg: const Color(0xFFEFF6FF),
        fg: const Color(0xFF1D4ED8),
        border: const Color(0xFFBFDBFE),
      );
    }
    return (
      bg: AppConstants.amberLight,
      fg: const Color(0xFFB45309),
      border: const Color(0xFFFDE68A),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      body: SafeArea(
        child: switch (_stage) {
          _DeliveryAuthStage.idle ||
          _DeliveryAuthStage.checkingSaved =>
            _buildVerifyingView(),
          _DeliveryAuthStage.offlineWithSaved => _buildOfflineVerifyRetryView(),
          _DeliveryAuthStage.loginRequired => _buildLoginView(),
          _DeliveryAuthStage.authenticated => _buildOrdersShell(),
        },
      ),
    );
  }

  Widget _buildVerifyingView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: AppConstants.green),
            const SizedBox(height: 16),
            Text(
              'Verifying Delivery Partner session...',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppConstants.textMedium,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineVerifyRetryView() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppConstants.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppConstants.borderMedium),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: AppConstants.amberLight,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.wifi_off_rounded,
                    color: Color(0xFFB45309),
                    size: 28,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Unable to Verify Session',
                  style: GoogleFonts.inter(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                const SizedBox(height: 8),
                Text(
                  _verifyError ??
                      'Could not reach the server to verify your saved login.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    color: AppConstants.textMedium,
                    height: 1.45,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: ElevatedButton.icon(
                    onPressed: _checkSavedSession,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Try Again'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.green,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: _logout,
                  child: Text(
                    'Sign In With Different Account',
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
        ),
      ),
    );
  }

  Widget _buildLoginView() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            decoration: BoxDecoration(
              color: AppConstants.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppConstants.borderMedium),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                  decoration: const BoxDecoration(
                    color: AppConstants.greenLight,
                    border: Border(
                      bottom: BorderSide(color: AppConstants.greenBorder),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppConstants.green,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.delivery_dining_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Delivery Partner Login',
                              style: GoogleFonts.inter(
                                fontSize: 17.5,
                                fontWeight: FontWeight.w800,
                                color: AppConstants.textDark,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _businessId.isNotEmpty && _locationId > 0
                                  ? 'Business #$_businessId • Location #$_locationId'
                                  : 'Sign in with your registered partner account',
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: AppConstants.textMedium,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_loginError != null && _loginError!.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: AppConstants.redLight,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFFFECACA),
                            ),
                          ),
                          child: Text(
                            _loginError!,
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFFB91C1C),
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                        ),
                      ],
                      Text(
                        'Phone Number',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.textDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('delivery_phone_field'),
                        controller: _phoneCtrl,
                        enabled: !_loginBusy,
                        keyboardType: TextInputType.phone,
                        textInputAction: TextInputAction.next,
                        style: GoogleFonts.inter(
                          color: AppConstants.textDark,
                          fontSize: 14,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        decoration: _inputDecoration(
                          hint: 'Enter registered phone',
                          icon: Icons.phone_outlined,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Password',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.textDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('delivery_password_field'),
                        controller: _passwordCtrl,
                        enabled: !_loginBusy,
                        obscureText: _obscurePassword,
                        onSubmitted: (_) => _loginBusy ? null : _handleLogin(),
                        style: GoogleFonts.inter(
                          color: AppConstants.textDark,
                          fontSize: 14,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        decoration: _inputDecoration(
                          hint: 'Enter password',
                          icon: Icons.lock_outline_rounded,
                          suffix: IconButton(
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 19,
                              color: AppConstants.textMedium,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      SizedBox(
                        height: 46,
                        child: ElevatedButton(
                          key: const Key('delivery_sign_in_btn'),
                          onPressed: _loginBusy ? null : _handleLogin,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppConstants.green,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                            ),
                          ),
                          child: _loginBusy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  'Sign In',
                                  style: GoogleFonts.inter(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String hint,
    required IconData icon,
    Widget? suffix,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.inter(
        color: AppConstants.textLight,
        fontSize: 13.5,
      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
      prefixIcon: Icon(icon, size: 19, color: AppConstants.greenDark),
      suffixIcon: suffix,
      filled: true,
      fillColor: const Color(0xFFF8FAFC),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppConstants.borderMedium),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppConstants.green, width: 1.5),
      ),
    );
  }

  Widget _buildOrdersShell() {
    final partnerName =
        _partner?['name']?.toString().trim().isNotEmpty == true
            ? _partner!['name'].toString().trim()
            : 'Delivery Partner';
    final locLabel =
        _partner?['location_name']?.toString().trim().isNotEmpty == true
            ? _partner!['location_name'].toString().trim()
            : 'Location #$_locationId';

    return Column(
      children: [
        // Top bar matching DeliveryPartnerApp.jsx
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: const BoxDecoration(
            color: AppConstants.surface,
            border: Border(bottom: BorderSide(color: Color(0xFFE5E7EB))),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppConstants.green,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.delivery_dining_rounded,
                  color: Colors.white,
                  size: 21,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      partnerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: AppConstants.textDark,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                    Text(
                      '$locLabel • Biz #$_businessId',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        color: AppConstants.textMedium,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('delivery_refresh_btn'),
                tooltip: 'Refresh Orders',
                onPressed: _loadingOrders
                    ? null
                    : () => _fetchOrders(includeCompleted: _showCompleted),
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: AppConstants.greenDark,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('delivery_logout_btn'),
                onPressed: () => _logout(),
                icon: const Icon(Icons.logout_rounded, size: 15),
                label: const Text('Logout'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppConstants.textDark,
                  side: const BorderSide(color: AppConstants.borderMedium),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 36),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
              ),
            ],
          ),
        ),

        Expanded(
          child: _selectedOrder != null
              ? _buildOrderDetailView(_selectedOrder!)
              : _buildOrdersListView(),
        ),
      ],
    );
  }

  Widget _buildOrdersListView() {
    return RefreshIndicator(
      color: AppConstants.green,
      onRefresh: () => _fetchOrders(includeCompleted: _showCompleted),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (_ordersError != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppConstants.redLight,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFECACA)),
              ),
              child: Text(
                _ordersError!,
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFB91C1C),
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Assigned Orders (${_orders.length})',
                  style: GoogleFonts.inter(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  final next = !_showCompleted;
                  setState(() => _showCompleted = next);
                  _fetchOrders(includeCompleted: next);
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      key: const Key('delivery_show_completed_checkbox'),
                      value: _showCompleted,
                      activeColor: AppConstants.green,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      onChanged: (v) {
                        final next = v == true;
                        setState(() => _showCompleted = next);
                        _fetchOrders(includeCompleted: next);
                      },
                    ),
                    Text(
                      'Show Completed',
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppConstants.textMedium,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loadingOrders && _orders.isEmpty)
            Container(
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: AppConstants.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppConstants.borderMedium),
              ),
              child: const Column(
                children: [
                  CircularProgressIndicator(color: AppConstants.green),
                  SizedBox(height: 12),
                  Text('Loading your assigned deliveries...'),
                ],
              ),
            )
          else if (_orders.isEmpty)
            Container(
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: AppConstants.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppConstants.borderMedium),
              ),
              child: Column(
                children: [
                  const Icon(
                    Icons.local_shipping_outlined,
                    size: 36,
                    color: AppConstants.textLight,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'No assigned orders right now',
                    style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.textDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Orders assigned to you by the restaurant will appear here.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(
                      fontSize: 12.5,
                      color: AppConstants.textMedium,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ],
              ),
            )
          else
            for (final ord in _orders) _buildOrderCard(ord),
        ],
      ),
    );
  }

  Widget _buildOrderCard(Map<String, dynamic> ord) {
    final status = ord['delivery_status']?.toString() ?? 'Pending';
    final badge = _statusStyle(status);
    final total = AppConstants.parseDouble(ord['grand_total']);
    final hasGps = _locationMapEnabled &&
        DeliveryPartnerService.hasValidLatLng(ord);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppConstants.borderMedium),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _selectedOrder = ord),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      ord['order_number']?.toString() ?? 'Delivery Order',
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppConstants.textDark,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: badge.bg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: badge.border),
                    ),
                    child: Text(
                      status,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: badge.fg,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                ord['customer_name']?.toString().trim().isNotEmpty == true
                    ? ord['customer_name'].toString()
                    : 'Customer',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.textDark,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              const SizedBox(height: 3),
              Text(
                ord['delivery_address']?.toString() ?? '',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  color: AppConstants.textMedium,
                  height: 1.35,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${AppConstants.money(total)} (${ord['payment_status'] ?? 'Pending'})',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.greenDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                  if (hasGps)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.navigation_rounded,
                            size: 12,
                            color: Color(0xFF1D4ED8),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'GPS Ready',
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF1D4ED8),
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOrderDetailView(Map<String, dynamic> order) {
    final status = order['delivery_status']?.toString() ?? 'Pending';
    final badge = _statusStyle(status);
    final items = order['order_items'] is List
        ? (order['order_items'] as List).whereType<Map>().toList()
        : const <Map>[];
    final customerPhone = order['customer_phone']?.toString().trim() ?? '';
    final total = AppConstants.parseDouble(order['grand_total']);
    final showViewLocation = _locationMapEnabled &&
        DeliveryPartnerService.hasLocationTarget(order);
    final nextAction = DeliveryPartnerService.nextStatusMap[status];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_ordersError != null) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.redLight,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Text(
              _ordersError!,
              style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: const Color(0xFFB91C1C),
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('delivery_back_btn'),
            onPressed: () => setState(() => _selectedOrder = null),
            icon: const Icon(Icons.arrow_back_rounded, size: 16),
            label: const Text('Back to Assigned Orders'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppConstants.textDark,
              side: const BorderSide(color: AppConstants.borderMedium),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppConstants.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppConstants.borderMedium),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          order['order_number']?.toString() ?? 'Delivery Order',
                          style: GoogleFonts.inter(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: AppConstants.textDark,
                          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${order['payment_method'] ?? 'Cash'} • ${order['payment_status'] ?? 'Pending'}',
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            color: AppConstants.textMedium,
                          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: badge.bg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: badge.border),
                    ),
                    child: Text(
                      status,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: badge.fg,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ),
                ],
              ),
              const Divider(height: 24, color: Color(0xFFF1F5F9)),
              Text(
                order['customer_name']?.toString().trim().isNotEmpty == true
                    ? order['customer_name'].toString()
                    : 'Customer',
                style: GoogleFonts.inter(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.textDark,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              if (customerPhone.isNotEmpty) ...[
                const SizedBox(height: 6),
                InkWell(
                  onTap: () => _callCustomer(customerPhone),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.phone_rounded,
                        size: 15,
                        color: AppConstants.greenDark,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        customerPhone,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.greenDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.location_on_outlined,
                      size: 16,
                      color: AppConstants.textMedium,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      order['delivery_address']?.toString() ?? '',
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        color: AppConstants.textDark,
                        height: 1.4,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ),
                ],
              ),
              if (showViewLocation) ...[
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    key: const Key('delivery_view_location_btn'),
                    onPressed: () => _openLocation(order),
                    icon: const Icon(Icons.navigation_rounded, size: 18),
                    label: Text(
                      'View Location (Navigate in Google Maps)',
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1D4ED8),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                  ),
                ),
              ],
              const Divider(height: 24, color: Color(0xFFF1F5F9)),
              Text(
                'ORDER ITEMS',
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: AppConstants.textMedium,
                  letterSpacing: 0.4,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              const SizedBox(height: 8),
              for (final it in items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '${AppConstants.parseInt(it['quantity'], 1)}x ${it['product_name'] ?? 'Item'}',
                          style: GoogleFonts.inter(
                            fontSize: 13.5,
                            color: AppConstants.textDark,
                            fontWeight: FontWeight.w500,
                          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        ),
                      ),
                      Text(
                        AppConstants.money(AppConstants.parseDouble(it['total'])),
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.textDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 20, color: Color(0xFFF1F5F9)),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Total',
                    style: GoogleFonts.inter(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.textDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                  Text(
                    AppConstants.money(total),
                    style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.greenDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ],
              ),
              if (nextAction != null) ...[
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    key: const Key('delivery_advance_status_btn'),
                    onPressed: _statusBusy
                        ? null
                        : () => _advanceOrderStatus(order, nextAction.next),
                    icon: _statusBusy
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_circle_outline_rounded, size: 18),
                    label: Text(
                      _statusBusy ? 'Updating...' : nextAction.label,
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.green,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
