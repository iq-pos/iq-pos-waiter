import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import 'account_screen.dart';
import 'dining_screen.dart';
import 'quick_sale_screen.dart';

/// Bottom-nav host: Dining, Quick Sale, Account.
///
/// Three tabs and nothing else. Everything a Sub terminal is allowed to do is
/// order-taking, so there is no reason for the handset to carry the tablet's
/// inventory, reports or printer screens.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  // Kept alive in an IndexedStack so switching tabs does not throw away the
  // dining screen's loaded floor plan and refetch it every time.
  final List<Widget> _tabs = const [
    DiningScreen(),
    QuickSaleScreen(),
    AccountScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      body: IndexedStack(index: _index, children: _tabs),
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
          selectedIndex: _index,
          onDestinationSelected: (value) => setState(() => _index = value),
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
            ),
          ),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.table_restaurant_outlined,
                  color: AppConstants.textMedium),
              selectedIcon: Icon(Icons.table_restaurant_rounded,
                  color: AppConstants.greenDark),
              label: 'Dining',
            ),
            NavigationDestination(
              icon: Icon(Icons.shopping_bag_outlined,
                  color: AppConstants.textMedium),
              selectedIcon: Icon(Icons.shopping_bag_rounded,
                  color: AppConstants.greenDark),
              label: 'Quick Sale',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline_rounded,
                  color: AppConstants.textMedium),
              selectedIcon:
                  Icon(Icons.person_rounded, color: AppConstants.greenDark),
              label: 'Account',
            ),
          ],
        ),
      ),
    );
  }
}
