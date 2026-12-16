import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../services/app_mode_controller.dart';
import '../services/stock_service.dart';
import '../state/product_catalog.dart';

// ══════════════════════════════════════════════════════
//  REFRESH / SYNC BUTTON
//
//  The one way to make the handset go and ask the server for the menu.
//
//      [ ↻ ] ──▶ Product API ──▶ Local Product DB
//                                      │
//                             ┌────────┴────────┐
//                        Quick Sale          Dining
//
//  An AppBar action rather than something inside the product grid. The tablet
//  POS has a single fixed header to put this in; the handset does not, so the
//  equivalent is one shared widget appearing in the bar of every screen the
//  catalogue reaches. Wherever a waiter is standing when they hear "we've added
//  a special", the button is in the same corner.
//
//  Everything on screen stays put while it runs. The old products are still the
//  best answer available until better ones arrive — and if they never do, they
//  are still the best answer, so a failure leaves them alone and says so.
// ══════════════════════════════════════════════════════

class RefreshProductsButton extends StatefulWidget {
  /// Run alongside a successful product sync.
  ///
  /// For screens with their own data next to the catalogue — Dining's floor
  /// plan — so one press refreshes what the waiter is actually looking at
  /// rather than leaving two refresh buttons in one bar.
  final Future<void> Function()? alsoRefresh;

  const RefreshProductsButton({super.key, this.alsoRefresh});

  @override
  State<RefreshProductsButton> createState() => _RefreshProductsButtonState();
}

class _RefreshProductsButtonState extends State<RefreshProductsButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  /// Set while [RefreshProductsButton.alsoRefresh] runs. The catalogue tracks
  /// its own sync, but a screen's extra reload is invisible to it, and a button
  /// that goes idle while work is still running invites a second press.
  bool _busyLocally = false;

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (AppModeController.instance.isOfflineMode) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Offline Mode is active. Switch to Online Mode to refresh products.',
            style: GoogleFonts.inter(color: Colors.white, fontSize: 13.5),
          ),
          backgroundColor: AppConstants.amber,
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    final catalog = ProductCatalog.instance;

    // The catalogue refuses a second concurrent sync on its own; this stops the
    // tap from even getting that far.
    if (catalog.isRefreshing || _busyLocally) return;

    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busyLocally = true);

    final ok = await catalog.refresh(forceFull: true);
    if (ok) {
      await StockStore.instance.loadFromSqlite();
      unawaited(StockStore.instance.refreshFromServer());
      await widget.alsoRefresh?.call();
    }

    if (!mounted) return;
    setState(() => _busyLocally = false);

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Products updated.'
              : catalog.lastError ??
                  'Unable to refresh products. Please try again.',
          style: GoogleFonts.inter(color: Colors.white, fontSize: 13.5),
        ),
        backgroundColor: ok ? AppConstants.greenDark : AppConstants.red,
        duration: Duration(seconds: ok ? 2 : 4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ProductCatalog.instance,
      builder: (context, _) {
        final busy = ProductCatalog.instance.isRefreshing || _busyLocally;

        if (busy && !_spin.isAnimating) {
          _spin.repeat();
        } else if (!busy && _spin.isAnimating) {
          _spin.stop();
          _spin.reset();
        }

        return IconButton(
          // Null while syncing: this is what stops a second request, and it
          // greys the icon so the reason is visible rather than mysterious.
          onPressed: busy ? null : _refresh,
          tooltip: busy ? 'Refreshing products…' : 'Refresh products',
          icon: RotationTransition(
            turns: _spin,
            child: const Icon(Icons.refresh_rounded),
          ),
        );
      },
    );
  }
}
