import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../services/stock_service.dart';

/// Touch-friendly modal dialog for picking product variations (Size × Colour)
/// on handheld Sub-Terminals.
class VariationSelectionDialog extends StatefulWidget {
  final ProductModel product;
  final String Function(double) formatCurrency;

  const VariationSelectionDialog({
    super.key,
    required this.product,
    required this.formatCurrency,
  });

  static Future<ProductVariationModel?> show(
    BuildContext context, {
    required ProductModel product,
    required String Function(double) formatCurrency,
  }) {
    return showDialog<ProductVariationModel>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VariationSelectionDialog(
        product: product,
        formatCurrency: formatCurrency,
      ),
    );
  }

  @override
  State<VariationSelectionDialog> createState() =>
      _VariationSelectionDialogState();
}

class _VariationSelectionDialogState extends State<VariationSelectionDialog> {
  late final List<_SubAttrGroup> _groups;
  final Map<int, int> _selectedOptionByAttr = {};

  @override
  void initState() {
    super.initState();
    _groups = _buildGroups(widget.product);
    final def = widget.product.defaultVariation;
    if (def != null) {
      for (final o in def.options) {
        _selectedOptionByAttr[o.attributeId] = o.optionId;
      }
    }
    for (final g in _groups) {
      if (!_selectedOptionByAttr.containsKey(g.attributeId) &&
          g.options.isNotEmpty) {
        _selectedOptionByAttr[g.attributeId] = g.options.first.optionId;
      }
    }
  }

  List<_SubAttrGroup> _buildGroups(ProductModel product) {
    final map = <int, _SubAttrGroup>{};
    for (final a in product.variationAttributes) {
      map[a.id] = _SubAttrGroup(
        attributeId: a.id,
        attributeName: a.name,
        options: [],
      );
    }
    for (final v in product.variations) {
      if (!v.isActive) continue;
      for (final o in v.options) {
        final g = map.putIfAbsent(
          o.attributeId,
          () => _SubAttrGroup(
            attributeId: o.attributeId,
            attributeName: o.attributeName.isNotEmpty
                ? o.attributeName
                : 'Option ${o.attributeId}',
            options: [],
          ),
        );
        if (!g.options.any((ex) => ex.optionId == o.optionId)) {
          g.options.add(o);
        }
      }
    }
    return map.values.where((g) => g.options.isNotEmpty).toList(growable: false);
  }

  ProductVariationModel? get _matchedVariation {
    final active = widget.product.activeVariations;
    if (_groups.isEmpty) {
      return active.isNotEmpty ? active.first : null;
    }
    for (final v in active) {
      final allMatch = _groups.every((g) {
        final selOptId = _selectedOptionByAttr[g.attributeId];
        return v.options.any(
          (o) => o.attributeId == g.attributeId && o.optionId == selOptId,
        );
      });
      if (allMatch) return v;
    }
    return null;
  }

  bool _isOptionReachable(int attributeId, int optionId) {
    return widget.product.activeVariations.any((v) {
      final hasThis = v.options.any(
        (o) => o.attributeId == attributeId && o.optionId == optionId,
      );
      if (!hasThis) return false;
      for (final entry in _selectedOptionByAttr.entries) {
        if (entry.key == attributeId) continue;
        final matchesOther = v.options.any(
          (o) => o.attributeId == entry.key && o.optionId == entry.value,
        );
        if (!matchesOther) return false;
      }
      return true;
    });
  }

  static Color? _parseHexColor(String? hex) {
    if (hex == null || hex.trim().isEmpty) return null;
    var raw = hex.trim().replaceFirst('#', '');
    if (raw.length == 3) {
      raw = raw.split('').map((c) => '$c$c').join();
    }
    if (raw.length == 6) raw = 'FF$raw';
    final parsed = int.tryParse(raw, radix: 16);
    return parsed != null ? Color(parsed) : null;
  }

  @override
  Widget build(BuildContext context) {
    final matched = _matchedVariation;
    final canAdd = matched != null &&
        StockStore.instance.isProductSellable(widget.product, variation: matched);
    final isMatchedOos = matched != null &&
        StockStore.instance.isProductOutOfStock(widget.product, variation: matched);
    final matchedStock = matched != null
        ? StockStore.instance.effectiveAvailableStock(
            widget.product,
            variation: matched,
          )
        : null;

    return AlertDialog(
      backgroundColor: AppConstants.surface,
      surfaceTintColor: AppConstants.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: const Color(0xFFF3E8FF),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Icon(
              Icons.style_rounded,
              color: Color(0xFF7C3AED),
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.product.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(null),
            icon: const Icon(Icons.close, size: 19),
          ),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final group in _groups) ...[
                Text(
                  group.attributeName,
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: group.options.map((opt) {
                    final sel =
                        _selectedOptionByAttr[group.attributeId] == opt.optionId;
                    final reachable = _isOptionReachable(
                      group.attributeId,
                      opt.optionId,
                    );
                    final swatch = _parseHexColor(opt.colorHex);
                    return InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() {
                        _selectedOptionByAttr[group.attributeId] = opt.optionId;
                      }),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: sel
                              ? const Color(0xFF7C3AED)
                              : const Color(0xFFF9FAFB),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: sel
                                ? const Color(0xFF6D28D9)
                                : const Color(0xFFD1D5DB),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (swatch != null) ...[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: swatch,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: sel ? Colors.white : Colors.black26,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                            ],
                            Text(
                              opt.optionName,
                              style: GoogleFonts.inter(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: sel
                                    ? Colors.white
                                    : reachable
                                        ? AppConstants.textDark
                                        : AppConstants.textLight,
                                decoration: reachable
                                    ? null
                                    : TextDecoration.lineThrough,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
              ],
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: matched == null || !matched.isSellable
                      ? const Color(0xFFFEF2F2)
                      : const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: matched == null || !canAdd
                        ? const Color(0xFFFECACA)
                        : const Color(0xFFBBF7D0),
                  ),
                ),
                child: matched == null
                    ? Text(
                        'Combination unavailable',
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: AppConstants.red,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  matched.displayLabel,
                                  style: GoogleFonts.inter(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                ),
                                Text(
                                  'SKU: ${matched.sku} • ${isMatchedOos ? 'Out of Stock' : matched.trackStock ? '${matchedStock ?? 0} left' : 'Unlimited'}',
                                  style: GoogleFonts.inter(
                                    fontSize: 11,
                                    color: isMatchedOos
                                        ? AppConstants.red
                                        : AppConstants.textMedium,
                                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            widget.formatCurrency(matched.price),
                            style: GoogleFonts.inter(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: AppConstants.green,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: canAdd ? () => Navigator.of(context).pop(matched) : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF7C3AED),
            foregroundColor: Colors.white,
          ),
          child: Text(canAdd ? 'Add Variation' : 'Unavailable'),
        ),
      ],
    );
  }
}

class _SubAttrGroup {
  final int attributeId;
  final String attributeName;
  final List<VariationOptionModel> options;

  _SubAttrGroup({
    required this.attributeId,
    required this.attributeName,
    required this.options,
  });
}
