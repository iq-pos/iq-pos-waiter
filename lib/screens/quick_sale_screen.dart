import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import '../services/pos_service.dart';
import '../widgets/refresh_products_button.dart';
import 'order_composer_screen.dart';

/// Walk-up orders with no table.
///
/// A landing card rather than the catalogue itself: the composer keeps its cart
/// in its own route, so pushing it fresh each time means an abandoned order
/// cannot leak into the next customer's.
class QuickSaleScreen extends StatefulWidget {
  const QuickSaleScreen({super.key});

  @override
  State<QuickSaleScreen> createState() => _QuickSaleScreenState();
}

class _QuickSaleScreenState extends State<QuickSaleScreen> {
  String? _lastOrderNumber;

  Future<void> _startOrder() async {
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => OrderComposerScreen(
          title: 'Quick Sale',
          subtitle: 'Walk-in order',
          submitLabel: 'Place Order',
          askForCustomer: true,
          onSubmit: (items, customer) => PosService.instance.placeOrder(
            items: items,
            orderType: PosService.typeQuickSale,
            // Pending, not Completed: payment happens at the counter, and the
            // Primary terminal closes and prints it from Sales History.
            orderStatus: PosService.statusPending,
            customerName: customer,
          ),
        ),
      ),
    );

    if (!mounted || result == null) return;

    setState(() => _lastOrderNumber = result['order_number']?.toString());

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Order ${result['order_number'] ?? ''} sent.'),
        backgroundColor: AppConstants.green,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      appBar: AppBar(
        title: Text('Quick Sale',
            style:
                GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w800).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil'])),
        // Reachable from here too: the catalogue this syncs is what the
        // composer opens onto, and a waiter told about a new special should not
        // have to start an order to be able to pull it down.
        actions: const [
          RefreshProductsButton(),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  color: AppConstants.green.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: const Icon(Icons.shopping_bag_rounded,
                    size: 37, color: AppConstants.green),
              ),
              const SizedBox(height: 22),
              Text(
                'Start a quick sale',
                style: GoogleFonts.inter(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppConstants.textDark,
                  letterSpacing: -0.4,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              const SizedBox(height: 7),
              Text(
                'For takeaway and counter orders that are not tied to a table.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  color: AppConstants.textMedium,
                  height: 1.5,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
              const SizedBox(height: 26),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _startOrder,
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: Text('New Order',
                      style: GoogleFonts.inter(
                          fontSize: 15.5, fontWeight: FontWeight.w700).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil'])),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              if (_lastOrderNumber != null) ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 11),
                  decoration: BoxDecoration(
                    color: AppConstants.greenLight,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppConstants.greenBorder),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.check_circle_rounded,
                          size: 17, color: AppConstants.greenDark),
                      const SizedBox(width: 9),
                      Flexible(
                        child: Text(
                          'Last order sent: $_lastOrderNumber',
                          style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppConstants.greenDark,
                          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
