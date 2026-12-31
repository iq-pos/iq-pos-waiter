import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../models/tax_model.dart';
import '../utils/order_pricing.dart';

/// Opens a compact breakdown dialog showing every component tax in an active
/// Tax Group (matching `pos_frontend/lib/widgets/tax_breakdown_dialog.dart`).
Future<void> showCartTaxBreakdownDialog(
  BuildContext context, {
  required OrderPricingBreakdown pricing,
}) async {
  if (!pricing.hasDetailedTaxes || pricing.taxBreakdown.isEmpty) return;
  final hasPw = pricing.hasProductWiseTax;
  final subtitle = hasPw
      ? 'Mixed Cart Tax (${formatTaxPercentLabel(pricing.taxPercentage)}%)'
      : (pricing.hasTaxGroup
          ? '${pricing.taxGroupName} (${formatTaxPercentLabel(pricing.taxPercentage)}%)'
          : 'Tax Breakdown (${formatTaxPercentLabel(pricing.taxPercentage)}%)');

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppConstants.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      contentPadding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppConstants.greenLight,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.account_balance_outlined,
              size: 18,
              color: AppConstants.greenDark,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tax Breakdown',
                  style: GoogleFonts.inter(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                Text(
                  subtitle,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppConstants.greenDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: 16, color: Color(0xFFE5E7EB)),
            for (final item in pricing.taxBreakdown)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              item.label,
                              style: GoogleFonts.inter(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: AppConstants.textDark,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            ),
                          ),
                          if (item.taxSource == 'product_wise') ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: AppConstants.greenLight,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: AppConstants.greenBorder,
                                ),
                              ),
                              child: Text(
                                'Product Tax',
                                style: GoogleFonts.inter(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: AppConstants.greenDark,
                                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Text(
                      AppConstants.money(item.taxAmount),
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppConstants.textDark,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ],
                ),
              ),
            const Divider(height: 16, color: Color(0xFFE5E7EB)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Total Tax (${formatTaxPercentLabel(pricing.taxPercentage)}%)',
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                Text(
                  AppConstants.money(pricing.taxAmount),
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.greenDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        SizedBox(
          width: double.infinity,
          child: TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            style: TextButton.styleFrom(
              backgroundColor: AppConstants.greenLight,
              foregroundColor: AppConstants.greenDark,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              padding: const EdgeInsets.symmetric(vertical: 10),
            ),
            child: Text(
              'Close',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Interactive cart summary row for Tax / Tax Group in Sub Terminal:
/// - When an active Tax Group is applied, shows clickable underlined green
///   `<GroupName> (<TotalPct>%)` with info icon that opens [showCartTaxBreakdownDialog].
/// - Otherwise renders normal `Tax (<Pct>%)` fallback.
class CartTaxSummaryRow extends StatelessWidget {
  final OrderPricingBreakdown pricing;

  const CartTaxSummaryRow({super.key, required this.pricing});

  @override
  Widget build(BuildContext context) {
    final pctLabel = formatTaxPercentLabel(pricing.taxPercentage);

    if (pricing.hasDetailedTaxes && pricing.taxBreakdown.isNotEmpty) {
      final hasPw = pricing.hasProductWiseTax;
      final groupLabel = hasPw
          ? 'Mixed Tax ($pctLabel%)'
          : (pricing.hasTaxGroup
              ? '${pricing.taxGroupName} ($pctLabel%)'
              : pricing.taxBreakdown.first.label);
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: InkWell(
              key: const Key('cart_tax_group_btn'),
              onTap: () => showCartTaxBreakdownDialog(context, pricing: pricing),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        groupLabel,
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppConstants.greenDark,
                          decoration: TextDecoration.underline,
                          decorationColor: AppConstants.greenDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: AppConstants.greenDark,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            AppConstants.money(pricing.taxAmount),
            style: GoogleFonts.inter(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppConstants.textDark,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          'Tax ($pctLabel%)',
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AppConstants.textMedium,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
        Text(
          AppConstants.money(pricing.taxAmount),
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppConstants.textMedium,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
      ],
    );
  }
}
