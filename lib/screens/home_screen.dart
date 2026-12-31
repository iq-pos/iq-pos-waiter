import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import '../models/business_module_config.dart';
import '../services/business_module_service.dart';
import 'account_screen.dart';
import 'delivery_screen.dart';
import 'dining_screen.dart';
import 'quick_sale_screen.dart';

enum _WaiterTab { dining, quickSale, delivery, account }

/// Bottom-nav host dynamically showing enabled business modules:
/// - **Dining** (only when `module_dine_in` is enabled)
/// - **Quick Sale** (always available)
/// - **Delivery** (only when `module_food_delivery` is enabled)
/// - **Account** (always available)
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  _WaiterTab _activeTab = _WaiterTab.dining;
  final ValueNotifier<int> _deliveryActivationTick = ValueNotifier<int>(0);

  late final DiningScreen _diningScreen = const DiningScreen();
  late final QuickSaleScreen _quickSaleScreen = const QuickSaleScreen();
  late final DeliveryScreen _deliveryScreen = DeliveryScreen(
    activationTick: _deliveryActivationTick,
  );
  late final AccountScreen _accountScreen = const AccountScreen();

  @override
  void initState() {
    super.initState();
    unawaited(BusinessModuleService.instance.initialize(forceRefresh: false));
  }

  @override
  void dispose() {
    _deliveryActivationTick.dispose();
    super.dispose();
  }

  List<_WaiterTab> _visibleTabs(BusinessModuleConfig cfg) => [
        if (cfg.isDineInEnabled) _WaiterTab.dining,
        _WaiterTab.quickSale,
        if (cfg.isFoodDeliveryEnabled) _WaiterTab.delivery,
        _WaiterTab.account,
      ];

  Widget _widgetForTab(_WaiterTab tab) {
    switch (tab) {
      case _WaiterTab.dining:
        return _diningScreen;
      case _WaiterTab.quickSale:
        return _quickSaleScreen;
      case _WaiterTab.delivery:
        return _deliveryScreen;
      case _WaiterTab.account:
        return _accountScreen;
    }
  }

  NavigationDestination _destinationForTab(_WaiterTab tab) {
    switch (tab) {
      case _WaiterTab.dining:
        return const NavigationDestination(
          icon: Icon(
            Icons.table_restaurant_outlined,
            color: AppConstants.textMedium,
          ),
          selectedIcon: Icon(
            Icons.table_restaurant_rounded,
            color: AppConstants.greenDark,
          ),
          label: 'Dining',
        );
      case _WaiterTab.quickSale:
        return const NavigationDestination(
          icon: Icon(
            Icons.shopping_bag_outlined,
            color: AppConstants.textMedium,
          ),
          selectedIcon: Icon(
            Icons.shopping_bag_rounded,
            color: AppConstants.greenDark,
          ),
          label: 'Quick Sale',
        );
      case _WaiterTab.delivery:
        return const NavigationDestination(
          icon: Icon(
            Icons.delivery_dining_outlined,
            color: AppConstants.textMedium,
          ),
          selectedIcon: Icon(
            Icons.delivery_dining_rounded,
            color: AppConstants.greenDark,
          ),
          label: 'Delivery',
        );
      case _WaiterTab.account:
        return const NavigationDestination(
          icon: Icon(
            Icons.person_outline_rounded,
            color: AppConstants.textMedium,
          ),
          selectedIcon: Icon(
            Icons.person_rounded,
            color: AppConstants.greenDark,
          ),
          label: 'Account',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<BusinessModuleConfig>(
      valueListenable: BusinessModuleService.instance.configNotifier,
      builder: (context, moduleConfig, _) {
        final tabs = _visibleTabs(moduleConfig);
        final resolvedTab = tabs.contains(_activeTab) ? _activeTab : tabs.first;
        final selectedIndex = tabs.indexOf(resolvedTab);

        return Scaffold(
          backgroundColor: AppConstants.background,
          body: IndexedStack(
            index: selectedIndex,
            children: [for (final t in tabs) _widgetForTab(t)],
          ),
          bottomNavigationBar: Container(
            decoration: BoxDecoration(
              color: AppConstants.surface,
              border: const Border(top: BorderSide(color: Color(0xFFE5E7EB))),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: NavigationBar(
              selectedIndex: selectedIndex,
              onDestinationSelected: (idx) {
                if (idx < 0 || idx >= tabs.length) return;
                final picked = tabs[idx];
                setState(() => _activeTab = picked);
                if (picked == _WaiterTab.delivery) {
                  _deliveryActivationTick.value++;
                }
              },
              backgroundColor: Colors.transparent,
              elevation: 0,
              indicatorColor: AppConstants.green.withValues(alpha: 0.14),
              labelTextStyle: WidgetStateProperty.resolveWith(
                (states) => GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: states.contains(WidgetState.selected)
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: states.contains(WidgetState.selected)
                      ? AppConstants.greenDark
                      : AppConstants.textMedium,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              destinations: [
                for (final t in tabs) _destinationForTab(t),
              ],
            ),
          ),
        );
      },
    );
  }
}
