import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../services/app_update_service.dart';

enum _UpdateUiPhase {
  checking,
  upToDate,
  updateAvailable,
  downloading,
  installing,
  installLaunched,
  error,
}

/// Launch-time App Update Check screen shown before login / terminal / home.
///
/// Checks the installed app version against the latest GitHub release of
/// `iq-pos/iq-pos-waiter`. When an update is available, the user can tap
/// **Update** to download and install the newer APK, or **Skip** to enter
/// the app immediately.
class AppUpdateScreen extends StatefulWidget {
  final AppUpdateService? service;
  final String? resolvedNextRoute;
  final Future<String> Function()? resolveNextRoute;
  final FutureOr<void> Function(String route)? onNavigateNext;
  final bool autoContinueWhenUpToDate;

  const AppUpdateScreen({
    super.key,
    this.service,
    this.resolvedNextRoute,
    this.resolveNextRoute,
    this.onNavigateNext,
    this.autoContinueWhenUpToDate = true,
  });

  @override
  State<AppUpdateScreen> createState() => _AppUpdateScreenState();
}

class _AppUpdateScreenState extends State<AppUpdateScreen>
    with WidgetsBindingObserver {
  late final AppUpdateService _service;

  _UpdateUiPhase _phase = _UpdateUiPhase.checking;
  AppUpdateCheckResult? _checkResult;
  AppDownloadProgress _downloadProgress =
      const AppDownloadProgress(receivedBytes: 0, totalBytes: 0);
  AppUpdateErrorKind? _errorKind;
  String _errorMessage = '';
  String? _downloadedApkPath;
  bool _isNavigating = false;
  bool _isRequestingPermission = false;
  bool _skippedByUser = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service = widget.service ?? AppUpdateService.instance;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runUpdateCheck();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissionOnResume();
    }
  }

  Future<void> _checkPermissionOnResume() async {
    if (!mounted || _isRequestingPermission) return;
    if (_phase != _UpdateUiPhase.error ||
        _errorKind != AppUpdateErrorKind.installPermissionDenied ||
        _downloadedApkPath == null) {
      return;
    }

    final allowed = await _service.canRequestPackageInstalls();
    if (!mounted || !allowed) return;
    if (_phase != _UpdateUiPhase.error ||
        _errorKind != AppUpdateErrorKind.installPermissionDenied) {
      return;
    }
    await _retryApkInstall();
  }

  Future<void> _runUpdateCheck() async {
    if (!mounted || _service.isDownloading || _skippedByUser) return;
    setState(() {
      _phase = _UpdateUiPhase.checking;
      _errorKind = null;
      _errorMessage = '';
    });

    final result = await _service.checkForUpdate();
    if (!mounted || _skippedByUser) return;

    _checkResult = result;

    if (result.isUpToDate) {
      setState(() => _phase = _UpdateUiPhase.upToDate);
      if (widget.autoContinueWhenUpToDate) {
        await _handleContinueToApp();
      }
      return;
    }

    if (result.hasUpdate) {
      setState(() => _phase = _UpdateUiPhase.updateAvailable);
      return;
    }

    setState(() {
      _phase = _UpdateUiPhase.error;
      _errorKind = result.errorKind ?? AppUpdateErrorKind.apiFailure;
      _errorMessage = result.errorMessage ?? 'Unable to check for updates.';
    });
  }

  Future<void> _startUpdateDownload() async {
    final release = _checkResult?.release;
    if (release == null) return;
    if (_phase == _UpdateUiPhase.downloading || _service.isDownloading) return;

    setState(() {
      _phase = _UpdateUiPhase.downloading;
      _downloadProgress = AppDownloadProgress(
        receivedBytes: 0,
        totalBytes: release.apkAsset.sizeBytes,
      );
      _errorKind = null;
      _errorMessage = '';
    });

    final outcome = await _service.downloadAndInstallUpdate(
      release: release,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() {
          _downloadProgress = progress;
        });
      },
      onDownloaded: (localPath) {
        _downloadedApkPath = localPath;
        if (!mounted) return;
        setState(() {
          _phase = _UpdateUiPhase.installing;
        });
      },
    );

    if (!mounted) return;
    _handleInstallOutcome(outcome);
  }

  Future<void> _retryApkInstall() async {
    final apkPath = _downloadedApkPath;
    if (apkPath == null || apkPath.isEmpty) {
      await _startUpdateDownload();
      return;
    }

    setState(() {
      _phase = _UpdateUiPhase.installing;
      _errorKind = null;
      _errorMessage = '';
    });

    final outcome = await _service.installExistingApk(apkPath);
    if (!mounted) return;
    _handleInstallOutcome(outcome);
  }

  Future<void> _grantInstallPermissionAndRetry() async {
    if (_isRequestingPermission) return;
    setState(() => _isRequestingPermission = true);
    bool granted = false;
    try {
      granted = await _service.requestInstallPermission();
    } finally {
      if (mounted) {
        setState(() => _isRequestingPermission = false);
      }
    }
    if (!mounted) return;
    if (granted) {
      await _retryApkInstall();
    } else {
      setState(() {
        _phase = _UpdateUiPhase.error;
        _errorKind = AppUpdateErrorKind.installPermissionDenied;
        _errorMessage =
            'Installation permission is still disabled. Please enable "Install unknown apps" for IQ Waiter and try again.';
      });
    }
  }

  void _handleInstallOutcome(AppInstallOutcome outcome) {
    if (outcome.apkFilePath != null && outcome.apkFilePath!.isNotEmpty) {
      _downloadedApkPath = outcome.apkFilePath;
    }

    if (outcome.success) {
      setState(() {
        _phase = _UpdateUiPhase.installLaunched;
        _errorKind = null;
        _errorMessage = '';
      });
      return;
    }

    setState(() {
      _phase = _UpdateUiPhase.error;
      _errorKind = outcome.errorKind ?? AppUpdateErrorKind.installFailure;
      _errorMessage = outcome.message ?? 'Update failed. Please retry.';
    });
  }

  Future<void> _handleContinueToApp() async {
    if (_isNavigating) return;
    _skippedByUser = true;
    setState(() => _isNavigating = true);

    try {
      var target = widget.resolvedNextRoute ?? '';
      if (target.isEmpty && widget.resolveNextRoute != null) {
        target = await widget.resolveNextRoute!();
      }
      if (target.isEmpty) {
        target = '/login';
      }

      if (!mounted) return;
      if (widget.onNavigateNext != null) {
        await widget.onNavigateNext!(target);
        return;
      }
      Navigator.of(context).pushNamedAndRemoveUntil(target, (_) => false);
    } finally {
      if (mounted) {
        setState(() => _isNavigating = false);
      }
    }
  }

  void _handleErrorRetry() {
    if (_downloadedApkPath != null &&
        (_errorKind == AppUpdateErrorKind.installPermissionDenied ||
            _errorKind == AppUpdateErrorKind.installFailure)) {
      _retryApkInstall();
      return;
    }
    if (_checkResult?.hasUpdate == true &&
        (_errorKind == AppUpdateErrorKind.downloadFailure ||
            _errorKind == AppUpdateErrorKind.insufficientStorage ||
            _errorKind == AppUpdateErrorKind.noInternet)) {
      _startUpdateDownload();
      return;
    }
    _runUpdateCheck();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 640;

    return Scaffold(
      backgroundColor: AppConstants.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24,
              vertical: compact ? 16 : 28,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildLogoHeader(compact),
                  SizedBox(height: compact ? 18 : 24),
                  _buildStatusCard(compact),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogoHeader(bool compact) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: compact ? 60 : 72,
          height: compact ? 60 : 72,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(
            'assets/images/iq_waiter_logo_transparent_corners.png',
            fit: BoxFit.contain,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'IQ POS Mobile',
          style: GoogleFonts.inter(
            fontSize: compact ? 20 : 23,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
            letterSpacing: -0.4,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
      ],
    );
  }

  Widget _buildStatusCard(bool compact) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 22 : 26),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppConstants.borderMedium),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: switch (_phase) {
        _UpdateUiPhase.checking => _buildCheckingContent(),
        _UpdateUiPhase.upToDate => _buildUpToDateContent(),
        _UpdateUiPhase.updateAvailable => _buildUpdateAvailableContent(),
        _UpdateUiPhase.downloading => _buildDownloadingContent(),
        _UpdateUiPhase.installing => _buildInstallingContent(),
        _UpdateUiPhase.installLaunched => _buildInstallLaunchedContent(),
        _UpdateUiPhase.error => _buildErrorContent(),
      },
    );
  }

  Widget _buildCheckingContent() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: const BoxDecoration(
            color: AppConstants.greenLight,
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: AppConstants.green,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Checking for Updates...',
          style: GoogleFonts.inter(
            fontSize: 19,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'Checking whether a newer version of IQ Waiter is available.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
            height: 1.45,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        _buildSkipButton(
          key: const Key('update_checking_skip_btn'),
          label: 'Skip',
        ),
      ],
    );
  }

  Widget _buildUpToDateContent() {
    final installed = _checkResult?.installedVersion ?? '—';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusIconBadge(
          icon: Icons.check_circle_rounded,
          iconColor: AppConstants.greenDark,
          bgColor: AppConstants.greenLight,
        ),
        const SizedBox(height: 18),
        Text(
          'App Up-to-Date',
          style: GoogleFonts.inter(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        _versionPill(
          label: 'Installed Version',
          value: 'v$installed',
          accent: AppConstants.greenDark,
          bgColor: AppConstants.greenLight,
        ),
        const SizedBox(height: 14),
        Text(
          'You are running the latest version of IQ Waiter.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
            height: 1.45,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 22),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            key: const Key('update_continue_btn'),
            onPressed: _isNavigating ? null : _handleContinueToApp,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
            child: _isNavigating
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    'Continue',
                    style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildUpdateAvailableContent() {
    final installed = _checkResult?.installedVersion ?? '—';
    final release = _checkResult?.release;
    final latest = release?.version.formatted ?? '—';
    final apkSize = release?.apkAsset.sizeBytes ?? 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusIconBadge(
          icon: Icons.system_update_rounded,
          iconColor: AppConstants.greenDark,
          bgColor: AppConstants.greenLight,
        ),
        const SizedBox(height: 18),
        Text(
          'New Update Available!',
          style: GoogleFonts.inter(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _versionPill(
              label: 'Installed',
              value: 'v$installed',
              accent: AppConstants.textMedium,
              bgColor: AppConstants.background,
            ),
            const Icon(
              Icons.arrow_forward_rounded,
              size: 18,
              color: AppConstants.green,
            ),
            _versionPill(
              label: 'Latest',
              value: 'v$latest',
              accent: AppConstants.greenDark,
              bgColor: AppConstants.greenLight,
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          'A newer version of IQ Waiter is ready to install. You can update now or skip to continue.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
            height: 1.45,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        if (apkSize > 0) ...[
          const SizedBox(height: 10),
          Text(
            'Package size: ${AppDownloadProgress.formatBytes(apkSize)}',
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppConstants.textLight,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
        ],
        if (release != null && release.releaseNotes.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppConstants.borderMedium),
            ),
            constraints: const BoxConstraints(maxHeight: 110),
            child: SingleChildScrollView(
              child: Text(
                release.releaseNotes,
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  color: AppConstants.textMedium,
                  height: 1.4,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
            ),
          ),
        ],
        const SizedBox(height: 22),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            key: const Key('update_now_btn'),
            onPressed: _isNavigating ? null : _startUpdateDownload,
            icon: const Icon(Icons.download_rounded, size: 20),
            label: Text(
              'Update',
              style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
          ),
        ),
        const SizedBox(height: 10),
        _buildSkipButton(
          key: const Key('update_skip_btn'),
          label: 'Skip',
        ),
      ],
    );
  }

  Widget _buildDownloadingContent() {
    final pct = _downloadProgress.percentage;
    final fraction = _downloadProgress.fraction;
    final latest = _checkResult?.release?.version.formatted ?? '';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusIconBadge(
          icon: Icons.downloading_rounded,
          iconColor: AppConstants.greenDark,
          bgColor: AppConstants.greenLight,
        ),
        const SizedBox(height: 18),
        Text(
          'Downloading Update...',
          style: GoogleFonts.inter(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        if (latest.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            'Version v$latest',
            style: GoogleFonts.inter(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppConstants.greenDark,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _downloadProgress.formattedSize,
              style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppConstants.textMedium,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            Text(
              '$pct%',
              key: const Key('download_percentage_text'),
              style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: AppConstants.greenDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(
            key: const Key('download_progress_indicator'),
            value: fraction,
            minHeight: 10,
            backgroundColor: AppConstants.greenLight,
            valueColor: const AlwaysStoppedAnimation<Color>(
              AppConstants.green,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Please keep IQ Waiter open while the update package downloads.',
          style: GoogleFonts.inter(
            fontSize: 12.5,
            color: AppConstants.textLight,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildInstallingContent() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: const BoxDecoration(
            color: AppConstants.greenLight,
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: AppConstants.green,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Preparing Installer...',
          style: GoogleFonts.inter(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'Download complete. Launching Android APK installer.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildInstallLaunchedContent() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusIconBadge(
          icon: Icons.install_mobile_rounded,
          iconColor: AppConstants.greenDark,
          bgColor: AppConstants.greenLight,
        ),
        const SizedBox(height: 18),
        Text(
          'Install Update',
          style: GoogleFonts.inter(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'Confirm the Android installation prompt to update IQ Waiter over your existing app without losing local data.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
            height: 1.45,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 22),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: _retryApkInstall,
            icon: const Icon(Icons.refresh_rounded, size: 19),
            label: Text(
              'Open Installer Again',
              style: GoogleFonts.inter(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
          ),
        ),
        const SizedBox(height: 10),
        _buildSkipButton(
          key: const Key('update_install_skip_btn'),
          label: 'Skip for Now',
        ),
      ],
    );
  }

  Widget _buildErrorContent() {
    final kind = _errorKind ?? AppUpdateErrorKind.apiFailure;
    final isPermission = kind == AppUpdateErrorKind.installPermissionDenied;
    final isStorage = kind == AppUpdateErrorKind.insufficientStorage;
    final isOffline = kind == AppUpdateErrorKind.noInternet;

    final title = switch (kind) {
      AppUpdateErrorKind.noInternet => 'No Internet Connection',
      AppUpdateErrorKind.apiFailure => 'Update Check Failed',
      AppUpdateErrorKind.invalidReleaseInfo => 'Invalid Release Information',
      AppUpdateErrorKind.noApkAsset => 'No APK Asset Found',
      AppUpdateErrorKind.downloadFailure => 'Download Failed',
      AppUpdateErrorKind.insufficientStorage => 'Insufficient Storage',
      AppUpdateErrorKind.installPermissionDenied =>
        'Install Permission Required',
      AppUpdateErrorKind.installFailure => 'Installation Failed',
    };

    final icon = switch (kind) {
      AppUpdateErrorKind.noInternet => Icons.wifi_off_rounded,
      AppUpdateErrorKind.insufficientStorage => Icons.sd_storage_rounded,
      AppUpdateErrorKind.installPermissionDenied =>
        Icons.admin_panel_settings_rounded,
      _ => Icons.error_outline_rounded,
    };

    final accent =
        (isPermission || isStorage || isOffline) ? AppConstants.orange : AppConstants.red;
    final softBg = (isPermission || isStorage || isOffline)
        ? AppConstants.amberLight
        : AppConstants.redLight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusIconBadge(icon: icon, iconColor: accent, bgColor: softBg),
        const SizedBox(height: 18),
        Text(
          title,
          style: GoogleFonts.inter(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          _errorMessage,
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppConstants.textMedium,
            height: 1.45,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 22),
        if (isPermission) ...[
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              key: const Key('update_grant_permission_btn'),
              onPressed: _isRequestingPermission
                  ? null
                  : _grantInstallPermissionAndRetry,
              icon: _isRequestingPermission
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.settings_rounded, size: 19),
              label: Text(
                'Grant Install Permission',
                style: GoogleFonts.inter(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.green,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            key: const Key('update_retry_btn'),
            onPressed: _handleErrorRetry,
            icon: const Icon(Icons.refresh_rounded, size: 19),
            label: Text(
              'Retry',
              style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  isPermission ? AppConstants.textDark : AppConstants.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
          ),
        ),
        const SizedBox(height: 10),
        _buildSkipButton(
          key: const Key('update_skip_continue_btn'),
          label: 'Skip & Continue',
        ),
      ],
    );
  }

  Widget _buildSkipButton({
    required Key key,
    String label = 'Skip',
  }) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        key: key,
        onPressed: _isNavigating ? null : _handleContinueToApp,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppConstants.textMedium,
          side: const BorderSide(color: AppConstants.borderMedium),
          padding: const EdgeInsets.symmetric(vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: _isNavigating
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: AppConstants.textMedium,
                ),
              )
            : Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
      ),
    );
  }

  Widget _statusIconBadge({
    required IconData icon,
    required Color iconColor,
    required Color bgColor,
  }) {
    return Container(
      width: 68,
      height: 68,
      decoration: BoxDecoration(color: bgColor, shape: BoxShape.circle),
      child: Icon(icon, size: 36, color: iconColor),
    );
  }

  Widget _versionPill({
    required String label,
    required String value,
    required Color accent,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppConstants.textLight,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: GoogleFonts.inter(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: accent,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
        ],
      ),
    );
  }
}
