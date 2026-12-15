import '../models/models.dart';
import '../models/tax_model.dart';

/// Optional line item metadata used to compute deterministic per-item tax
/// breakdowns matching pos_frontend and pos_backend.
class OrderPricingItem {
  final int? itemId;
  final int? productId;
  final double lineSubtotal;
  final bool productTaxEnabled;
  final String? productTaxType;
  final int? productTaxId;
  final int? productTaxGroupId;
  final String? productTaxName;
  final double? productTaxPercentage;
  final List<TaxItemModel>? productTaxComponents;

  const OrderPricingItem({
    this.itemId,
    this.productId,
    required this.lineSubtotal,
    this.productTaxEnabled = false,
    this.productTaxType,
    this.productTaxId,
    this.productTaxGroupId,
    this.productTaxName,
    this.productTaxPercentage,
    this.productTaxComponents,
  });

  factory OrderPricingItem.fromProduct(
    ProductModel product, {
    int? itemId,
    required double lineSubtotal,
    bool productBasedTaxEnabled = true,
    List<TaxItemModel> availableTaxes = const [],
    List<TaxGroupModel> availableTaxGroups = const [],
  }) {
    if (!productBasedTaxEnabled || !product.productTaxEnabled) {
      return OrderPricingItem(
        itemId: itemId,
        productId: product.id > 0 ? product.id : null,
        lineSubtotal: lineSubtotal,
      );
    }

    final rawType = (product.productTaxType ?? '').trim();
    final typeLower = rawType.toLowerCase();
    final pTid = product.productTaxId;
    final pGid = product.productTaxGroupId;
    List<TaxItemModel> comps = const [];

    if (typeLower == 'tax_group' && pGid != null && pGid > 0) {
      TaxGroupModel? matchedGroup;
      for (final g in availableTaxGroups) {
        if (g.id == pGid) {
          matchedGroup = g;
          break;
        }
      }
      if (matchedGroup != null) {
        final active = matchedGroup.taxes
            .where((t) => t.status != 'Inactive')
            .toList(growable: false);
        comps = active.isNotEmpty
            ? active
            : [
                TaxItemModel(
                  id: null,
                  name: matchedGroup.name,
                  percentage: 0.0,
                ),
              ];
      }
    } else if (typeLower == 'tax' && pTid != null && pTid > 0) {
      TaxItemModel? matchedTax;
      for (final t in availableTaxes) {
        if (t.id == pTid) {
          matchedTax = t;
          break;
        }
      }
      if (matchedTax != null) {
        comps = [matchedTax];
      }
    }

    if (comps.isEmpty) {
      final pct = (product.productTaxPercentage ?? 0.0).clamp(0.0, 100.0);
      final cleanName = product.productTaxName?.trim() ?? '';
      final name = cleanName.isNotEmpty
          ? cleanName
          : (pct <= 0.0 ? 'Exempt (0%)' : 'Product Tax');
      comps = [
        TaxItemModel(
          id: (typeLower == 'tax' && pTid != null && pTid > 0) ? pTid : null,
          name: name,
          percentage: pct,
        ),
      ];
    }

    return OrderPricingItem(
      itemId: itemId,
      productId: product.id > 0 ? product.id : null,
      lineSubtotal: lineSubtotal,
      productTaxEnabled: true,
      productTaxType: rawType.isNotEmpty
          ? rawType
          : (pGid != null ? 'tax_group' : (pTid != null ? 'tax' : 'custom')),
      productTaxId: pTid,
      productTaxGroupId: pGid,
      productTaxName: product.productTaxName ?? comps.first.name,
      productTaxPercentage: product.productTaxPercentage ??
          comps.fold<double>(0.0, (s, c) => s + c.percentage),
      productTaxComponents: comps,
    );
  }
}

/// Breakdown of all order pricing components (subtotal, discounts, tax group /
/// fallback normal tax, and round-off adjustments) matching pos_frontend.
class OrderPricingBreakdown {
  final double subtotal;
  final double normalDiscountAmount;
  final double taxableSubtotal;
  final double taxPercentage;
  final double taxAmount;
  final int? taxGroupId;
  final String? taxGroupName;
  final List<OrderTaxBreakdownItem> taxBreakdown;
  final List<ItemTaxBreakdown> itemTaxBreakdowns;
  final double totalIncludingGst;
  final double grandTotal;
  final double originalAmount;
  final bool roundOffEnabled;
  final String roundOffType;
  final double roundOffValue;
  final double roundOffAmount;
  final double payableAmount;

  const OrderPricingBreakdown({
    required this.subtotal,
    required this.normalDiscountAmount,
    required this.taxableSubtotal,
    required this.taxPercentage,
    required this.taxAmount,
    this.taxGroupId,
    this.taxGroupName,
    this.taxBreakdown = const [],
    this.itemTaxBreakdowns = const [],
    required this.totalIncludingGst,
    required this.grandTotal,
    this.originalAmount = 0.0,
    this.roundOffEnabled = false,
    this.roundOffType = 'Round Up',
    this.roundOffValue = 0.05,
    this.roundOffAmount = 0.0,
    this.payableAmount = 0.0,
  });

  bool get hasTaxGroup =>
      taxGroupName != null &&
      taxGroupName!.trim().isNotEmpty &&
      taxBreakdown.isNotEmpty;

  bool get hasProductWiseTax =>
      taxBreakdown.any((t) => t.taxSource == 'product_wise');

  bool get hasDetailedTaxes =>
      hasProductWiseTax ||
      hasTaxGroup ||
      taxBreakdown.length > 1 ||
      (taxBreakdown.length == 1 && !taxBreakdown.first.isDefault);

  bool get hasRoundOff => roundOffEnabled && roundOffAmount.abs() > 0.0001;

  OrderPricingBreakdown withRoundOff({
    required bool enabled,
    required String type,
    required double value,
  }) {
    final ro = OrderPricing.computeRoundOff(
      amount: grandTotal,
      enabled: enabled,
      type: type,
      value: value,
    );
    return OrderPricingBreakdown(
      subtotal: subtotal,
      normalDiscountAmount: normalDiscountAmount,
      taxableSubtotal: taxableSubtotal,
      taxPercentage: taxPercentage,
      taxAmount: taxAmount,
      taxGroupId: taxGroupId,
      taxGroupName: taxGroupName,
      taxBreakdown: taxBreakdown,
      itemTaxBreakdowns: itemTaxBreakdowns,
      totalIncludingGst: totalIncludingGst,
      grandTotal: grandTotal,
      originalAmount: ro.originalAmount,
      roundOffEnabled: enabled,
      roundOffType: type,
      roundOffValue: value,
      roundOffAmount: ro.roundOffAmount,
      payableAmount: ro.payableAmount,
    );
  }
}

/// Unified client-side pricing & tax calculation helper aligned with
/// `pos_frontend/lib/utils/order_pricing.dart` and `pos_backend`.
class OrderPricing {
  OrderPricing._();

  static double round2(double value) {
    if (!value.isFinite) return 0.0;
    return (value * 100 + (value >= 0 ? 1e-9 : -1e-9)).roundToDouble() / 100.0;
  }

  /// Splits [totalPaise] across [weights] using Largest Remainder Method so
  /// allocated item paise always sum strictly to [totalPaise].
  static List<int> allocateProportionalPaise(int totalPaise, List<double> weights) {
    if (weights.isEmpty) return const [];
    final n = weights.length;
    if (totalPaise <= 0) return List<int>.filled(n, 0);

    final totalWeight = weights.fold<double>(0.0, (s, w) => s + (w > 0 ? w : 0.0));
    if (totalWeight <= 0) {
      final base = totalPaise ~/ n;
      var rem = totalPaise - (base * n);
      return List<int>.generate(n, (i) {
        final extra = rem > 0 ? 1 : 0;
        if (rem > 0) rem--;
        return base + extra;
      });
    }

    final exacts = weights.map((w) {
      final safe = w > 0 ? w : 0.0;
      return totalPaise * (safe / totalWeight);
    }).toList();

    final floors = exacts.map((e) => e.floor()).toList();
    var allocated = floors.fold<int>(0, (s, v) => s + v);
    var remainder = totalPaise - allocated;

    final indices = List<int>.generate(n, (i) => i);
    indices.sort((a, b) {
      final diff = (exacts[b] - floors[b]) - (exacts[a] - floors[a]);
      if (diff.abs() > 1e-12) return diff > 0 ? 1 : -1;
      return a.compareTo(b);
    });

    var k = 0;
    while (remainder > 0 && k < n) {
      floors[indices[k]] += 1;
      remainder--;
      k++;
    }
    return floors;
  }

  static double computeNormalDiscount({
    required double subtotal,
    required String discountType,
    required double discountValue,
  }) {
    if (!subtotal.isFinite || subtotal <= 0) return 0.0;
    if (!discountValue.isFinite || discountValue <= 0) return 0.0;
    if (discountType == 'percentage') {
      final raw = subtotal * (discountValue / 100.0);
      return round2(raw.clamp(0.0, subtotal));
    }
    if (discountType == 'fixed') {
      return round2(discountValue.clamp(0.0, subtotal));
    }
    return 0.0;
  }

  static double _roundPct(double val) => (val * 10000).round() / 10000.0;

  static List<TaxItemModel> _resolveItemComponents(OrderPricingItem item) {
    if (item.productTaxComponents != null &&
        item.productTaxComponents!.isNotEmpty) {
      final out = <TaxItemModel>[];
      final seen = <String>{};
      for (final comp in item.productTaxComponents!) {
        final pct = comp.percentage.isFinite && comp.percentage > 0
            ? _roundPct(comp.percentage)
            : 0.0;
        final name = comp.name.trim().isEmpty
            ? (pct <= 0.0 ? 'Exempt (0%)' : 'Product Tax')
            : comp.name.trim();
        final dedupKey = (comp.id != null && comp.id! > 0)
            ? 'id:${comp.id}'
            : '${name.toLowerCase()}:${pct.toStringAsFixed(4)}';
        if (seen.contains(dedupKey)) continue;
        seen.add(dedupKey);
        out.add(TaxItemModel(id: comp.id, name: name, percentage: pct));
      }
      if (out.isNotEmpty) return out;
    }
    final pct = (item.productTaxPercentage != null &&
            item.productTaxPercentage!.isFinite &&
            item.productTaxPercentage! > 0)
        ? _roundPct(item.productTaxPercentage!)
        : 0.0;
    final cleanName = item.productTaxName?.trim() ?? '';
    final name = cleanName.isNotEmpty
        ? cleanName
        : (pct <= 0.0 ? 'Exempt (0%)' : 'Product Tax');
    return [
      TaxItemModel(
        id: (item.productTaxType?.toLowerCase() == 'tax' &&
                item.productTaxId != null &&
                item.productTaxId! > 0)
            ? item.productTaxId
            : null,
        name: name,
        percentage: pct,
      ),
    ];
  }

  /// Computes order-level component tax breakdown (active Tax Group OR Normal Tax
  /// fallback OR Mixed Product-Based + Fallback) and deterministic per-item tax allocation.
  static ({
    double taxPercentage,
    double taxAmount,
    int? taxGroupId,
    String? taxGroupName,
    List<OrderTaxBreakdownItem> taxBreakdown,
    List<ItemTaxBreakdown> itemTaxBreakdowns,
  }) computeMultiTaxBreakdown({
    required double taxableSubtotal,
    double fallbackTaxPercentage = 0.0,
    TaxGroupModel? taxGroup,
    List<OrderPricingItem> items = const [],
    bool? productBasedTaxEnabled,
  }) {
    final tSub = round2(taxableSubtotal > 0 ? taxableSubtotal : 0.0);
    final activeGroupTaxes =
        (taxGroup != null && taxGroup.status != 'Inactive')
            ? taxGroup.taxes.where((t) => t.status != 'Inactive').toList()
            : const <TaxItemModel>[];

    final hasGroup = taxGroup != null && activeGroupTaxes.isNotEmpty;
    final allowProductTax = productBasedTaxEnabled != false;
    final hasAnyProductWiseItem =
        allowProductTax && items.any((it) => it.productTaxEnabled);

    if (hasAnyProductWiseItem) {
      final weights = items
          .map((i) => i.lineSubtotal.isFinite && i.lineSubtotal > 0
              ? i.lineSubtotal
              : 0.0)
          .toList();
      final totalTaxablePaise = (tSub * 100).round();
      final itemTaxablePaise = allocateProportionalPaise(totalTaxablePaise, weights);

      final perItemComps = List<List<OrderTaxBreakdownItem>>.generate(
        items.length,
        (_) => <OrderTaxBreakdownItem>[],
      );

      final fbComps = <OrderTaxBreakdownItem>[];
      if (hasGroup) {
        final seenKeys = <String>{};
        for (final comp in activeGroupTaxes) {
          final pct = comp.percentage.isFinite && comp.percentage > 0
              ? _roundPct(comp.percentage)
              : 0.0;
          final compName = comp.name.trim().isEmpty ? 'Tax' : comp.name.trim();
          final dedupKey = comp.id != null && comp.id! > 0
              ? 'id:${comp.id}'
              : '${compName.toLowerCase()}:${pct.toStringAsFixed(4)}';
          if (seenKeys.contains(dedupKey)) continue;
          seenKeys.add(dedupKey);
          fbComps.add(
            OrderTaxBreakdownItem(
              id: comp.id,
              name: compName,
              percentage: pct,
              taxAmount: 0.0,
              taxSource: 'tax_group',
            ),
          );
        }
      } else {
        final tPct = fallbackTaxPercentage.isFinite && fallbackTaxPercentage > 0
            ? _roundPct(fallbackTaxPercentage)
            : 0.0;
        if (tPct > 0) {
          fbComps.add(
            OrderTaxBreakdownItem(
              id: null,
              name: 'Tax',
              percentage: tPct,
              taxAmount: 0.0,
              isDefault: true,
              taxSource: 'overall',
            ),
          );
        }
      }

      final pwIndices = <int>[];
      final fbIndices = <int>[];
      final pwCompsByIdx = <int, List<TaxItemModel>>{};
      for (int i = 0; i < items.length; i++) {
        if (items[i].productTaxEnabled) {
          pwIndices.add(i);
          pwCompsByIdx[i] = _resolveItemComponents(items[i]);
        } else {
          fbIndices.add(i);
        }
      }

      final bucketMap = <String, OrderTaxBreakdownItem>{};
      void addBucket(String key, OrderTaxBreakdownItem entry) {
        final ex = bucketMap[key];
        if (ex == null) {
          bucketMap[key] = entry;
        } else {
          bucketMap[key] = ex.copyWith(
            taxAmount: round2(ex.taxAmount + entry.taxAmount),
          );
        }
      }

      if (fbIndices.isNotEmpty) {
        final fbItemWeights =
            fbIndices.map((idx) => itemTaxablePaise[idx] / 100.0).toList();
        final fbPoolTaxable = round2(
          fbIndices.fold<double>(0.0, (s, idx) => s + itemTaxablePaise[idx] / 100.0),
        );
        for (final comp in fbComps) {
          final poolCompTax = round2(fbPoolTaxable * (comp.percentage / 100.0));
          final allocPaise = allocateProportionalPaise(
            (poolCompTax * 100).round(),
            fbItemWeights,
          );
          for (int j = 0; j < fbIndices.length; j++) {
            final idx = fbIndices[j];
            final amt = round2(allocPaise[j] / 100.0);
            perItemComps[idx].add(
              comp.copyWith(taxAmount: amt),
            );
          }
          addBucket(comp.componentKey, comp.copyWith(taxAmount: poolCompTax));
        }
      }

      if (pwIndices.isNotEmpty) {
        final subGroups = <String, ({TaxItemModel comp, List<int> indices})>{};
        for (final idx in pwIndices) {
          for (final comp in pwCompsByIdx[idx]!) {
            final entryObj = OrderTaxBreakdownItem(
              id: comp.id,
              name: comp.name,
              percentage: comp.percentage,
              taxAmount: 0.0,
              taxSource: 'product_wise',
            );
            final key = entryObj.componentKey;
            subGroups.putIfAbsent(
              key,
              () => (comp: comp, indices: <int>[]),
            );
            subGroups[key]!.indices.add(idx);
          }
        }
        for (final g in subGroups.entries) {
          final bucketWeights =
              g.value.indices.map((idx) => itemTaxablePaise[idx] / 100.0).toList();
          final bucketTaxable = round2(
            g.value.indices.fold<double>(0.0, (s, idx) => s + itemTaxablePaise[idx] / 100.0),
          );
          final bucketTax = round2(bucketTaxable * (g.value.comp.percentage / 100.0));
          final allocPaise = allocateProportionalPaise(
            (bucketTax * 100).round(),
            bucketWeights,
          );
          for (int j = 0; j < g.value.indices.length; j++) {
            final idx = g.value.indices[j];
            perItemComps[idx].add(
              OrderTaxBreakdownItem(
                id: g.value.comp.id,
                name: g.value.comp.name,
                percentage: g.value.comp.percentage,
                taxAmount: round2(allocPaise[j] / 100.0),
                taxSource: 'product_wise',
              ),
            );
          }
          addBucket(
            g.key,
            OrderTaxBreakdownItem(
              id: g.value.comp.id,
              name: g.value.comp.name,
              percentage: g.value.comp.percentage,
              taxAmount: bucketTax,
              taxSource: 'product_wise',
            ),
          );
        }
      }

      final breakdownList = bucketMap.values.toList(growable: false);
      final totalTax = round2(
        breakdownList.fold<double>(0.0, (s, b) => s + b.taxAmount),
      );
      final effectivePct =
          tSub > 0 ? _roundPct((totalTax / tSub) * 100.0) : 0.0;
      final itemBreakdowns = List<ItemTaxBreakdown>.generate(items.length, (i) {
        final item = items[i];
        final comps = perItemComps[i];
        final sumItemTax = round2(
          comps.fold<double>(0.0, (s, c) => s + c.taxAmount),
        );
        return ItemTaxBreakdown(
          itemId: item.itemId,
          productId: item.productId,
          source: item.productTaxEnabled
              ? 'product_wise'
              : (hasGroup ? 'tax_group' : 'overall'),
          productTaxEnabled: item.productTaxEnabled,
          productTaxType: item.productTaxEnabled ? item.productTaxType : null,
          productTaxId: item.productTaxEnabled ? item.productTaxId : null,
          productTaxGroupId:
              item.productTaxEnabled ? item.productTaxGroupId : null,
          productTaxName: item.productTaxEnabled ? item.productTaxName : null,
          productTaxPercentage:
              item.productTaxEnabled ? item.productTaxPercentage : null,
          taxGroupId: (!item.productTaxEnabled && hasGroup) ? taxGroup.id : null,
          taxGroupName:
              (!item.productTaxEnabled && hasGroup) ? taxGroup.name.trim() : null,
          taxableAmount: itemTaxablePaise[i] / 100.0,
          taxAmount: sumItemTax,
          taxes: comps,
        );
      });

      return (
        taxPercentage: effectivePct,
        taxAmount: totalTax,
        taxGroupId: fbIndices.isNotEmpty && hasGroup ? taxGroup.id : null,
        taxGroupName:
            fbIndices.isNotEmpty && hasGroup ? taxGroup.name.trim() : null,
        taxBreakdown: List.unmodifiable(breakdownList),
        itemTaxBreakdowns: List.unmodifiable(itemBreakdowns),
      );
    }

    final List<OrderTaxBreakdownItem> breakdown = [];
    int totalTaxPaise = 0;
    double effectiveTaxPercentage = 0.0;
    int? taxGroupId;
    String? taxGroupName;

    if (hasGroup) {
      taxGroupId = taxGroup.id;
      taxGroupName = taxGroup.name.trim();
      double rateSum = 0.0;
      final seenKeys = <String>{};
      for (final comp in activeGroupTaxes) {
        final pct = comp.percentage.isFinite && comp.percentage > 0
            ? comp.percentage
            : 0.0;
        final compName = comp.name.trim().isEmpty ? 'Tax' : comp.name.trim();
        final dedupKey = comp.id != null && comp.id! > 0
            ? 'id:${comp.id}'
            : '${compName.toLowerCase()}:${pct.toStringAsFixed(4)}';
        if (seenKeys.contains(dedupKey)) continue;
        seenKeys.add(dedupKey);
        rateSum += pct;
        final compTaxAmt = round2(tSub * (pct / 100.0));
        totalTaxPaise += (compTaxAmt * 100).round();
        breakdown.add(
          OrderTaxBreakdownItem(
            id: comp.id,
            name: compName,
            percentage: pct,
            taxAmount: compTaxAmt,
          ),
        );
      }
      effectiveTaxPercentage = (rateSum * 10000).round() / 10000.0;
    } else {
      final tPct = fallbackTaxPercentage.isFinite && fallbackTaxPercentage > 0
          ? fallbackTaxPercentage
          : 0.0;
      effectiveTaxPercentage = tPct;
      final defaultTaxAmt = round2(tSub * (tPct / 100.0));
      totalTaxPaise = (defaultTaxAmt * 100).round();
      if (tPct > 0 || defaultTaxAmt > 0) {
        breakdown.add(
          OrderTaxBreakdownItem(
            id: null,
            name: 'Tax',
            percentage: tPct,
            taxAmount: defaultTaxAmt,
            isDefault: true,
          ),
        );
      }
    }

    final totalTaxAmount = round2(totalTaxPaise / 100.0);

    // Deterministic per-item tax allocation in integer paise.
    final itemBreakdowns = <ItemTaxBreakdown>[];
    if (items.isNotEmpty) {
      final weights = items
          .map((i) => i.lineSubtotal.isFinite && i.lineSubtotal > 0
              ? i.lineSubtotal
              : 0.0)
          .toList();
      final totalTaxablePaise = (tSub * 100).round();
      final itemTaxablePaise = allocateProportionalPaise(totalTaxablePaise, weights);

      final itemCompPaise = breakdown
          .map(
            (b) => allocateProportionalPaise(
              (b.taxAmount * 100).round(),
              weights,
            ),
          )
          .toList();

      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        int itemTaxSumPaise = 0;
        final perItemComps = <OrderTaxBreakdownItem>[];
        for (var cIdx = 0; cIdx < breakdown.length; cIdx++) {
          final comp = breakdown[cIdx];
          final amtPaise = itemCompPaise[cIdx][i];
          itemTaxSumPaise += amtPaise;
          perItemComps.add(
            OrderTaxBreakdownItem(
              id: comp.id,
              name: comp.name,
              percentage: comp.percentage,
              taxAmount: amtPaise / 100.0,
              isDefault: comp.isDefault,
            ),
          );
        }
        itemBreakdowns.add(
          ItemTaxBreakdown(
            itemId: item.itemId,
            productId: item.productId,
            taxableAmount: itemTaxablePaise[i] / 100.0,
            taxAmount: itemTaxSumPaise / 100.0,
            taxes: perItemComps,
          ),
        );
      }
    }

    return (
      taxPercentage: effectiveTaxPercentage,
      taxAmount: totalTaxAmount,
      taxGroupId: taxGroupId,
      taxGroupName: taxGroupName,
      taxBreakdown: List.unmodifiable(breakdown),
      itemTaxBreakdowns: List.unmodifiable(itemBreakdowns),
    );
  }

  /// Calculates Round-Up or Round-Down adjustment using integer cents arithmetic
  /// matching `pos_frontend` and `pos_backend/utils/roundOffCalculator.js`.
  static ({double originalAmount, double roundOffAmount, double payableAmount})
      computeRoundOff({
    required double amount,
    required bool enabled,
    required String type,
    required double value,
  }) {
    if (!amount.isFinite || amount <= 0) {
      return (originalAmount: 0.0, roundOffAmount: 0.0, payableAmount: 0.0);
    }
    final orig = round2(amount);
    if (!enabled) {
      return (originalAmount: orig, roundOffAmount: 0.0, payableAmount: orig);
    }
    final step = (value.isFinite && value > 0) ? value : 0.05;
    final amountCents = (orig * 100).round();
    final rawStepCents = (step * 100).round();
    final stepCents = rawStepCents > 0 ? rawStepCents : 1;

    int roundedCents;
    if (type.toLowerCase().contains('down')) {
      roundedCents = (amountCents / stepCents).floor() * stepCents;
    } else {
      roundedCents = (amountCents / stepCents).ceil() * stepCents;
    }

    final diffCents = roundedCents - amountCents;
    return (
      originalAmount: amountCents / 100.0,
      roundOffAmount: diffCents / 100.0,
      payableAmount: roundedCents / 100.0,
    );
  }

  /// Full order total computation matching `pos_frontend` (`OrderPricing.computeTotals`):
  /// discount -> taxable subtotal -> Tax Group OR Normal Tax -> pre-round grand total -> Round-Off (Up/Down).
  static OrderPricingBreakdown computeTotals({
    required double subtotal,
    String normalDiscountType = 'none',
    double normalDiscountValue = 0.0,
    required double taxPercentage,
    TaxGroupModel? taxGroup,
    bool roundOffEnabled = false,
    String roundOffType = 'Round Up',
    double roundOffValue = 0.05,
    List<OrderPricingItem> items = const [],
    bool? productBasedTaxEnabled,
  }) {
    final s = round2(subtotal > 0 ? subtotal : 0.0);
    final normalDisc = computeNormalDiscount(
      subtotal: s,
      discountType: normalDiscountType,
      discountValue: normalDiscountValue,
    );
    final afterNormal = round2((s - normalDisc).clamp(0.0, double.infinity));

    final taxResult = computeMultiTaxBreakdown(
      taxableSubtotal: afterNormal,
      fallbackTaxPercentage: taxPercentage,
      taxGroup: taxGroup,
      items: items,
      productBasedTaxEnabled: productBasedTaxEnabled,
    );

    final totalWithTax = round2(afterNormal + taxResult.taxAmount);

    final ro = computeRoundOff(
      amount: totalWithTax,
      enabled: roundOffEnabled,
      type: roundOffType,
      value: roundOffValue,
    );

    return OrderPricingBreakdown(
      subtotal: s,
      normalDiscountAmount: normalDisc,
      taxableSubtotal: afterNormal,
      taxPercentage: taxResult.taxPercentage,
      taxAmount: taxResult.taxAmount,
      taxGroupId: taxResult.taxGroupId,
      taxGroupName: taxResult.taxGroupName,
      taxBreakdown: taxResult.taxBreakdown,
      itemTaxBreakdowns: taxResult.itemTaxBreakdowns,
      totalIncludingGst: totalWithTax,
      grandTotal: roundOffEnabled ? ro.payableAmount : totalWithTax,
      originalAmount: ro.originalAmount,
      roundOffEnabled: roundOffEnabled,
      roundOffType: roundOffType,
      roundOffValue: roundOffValue,
      roundOffAmount: ro.roundOffAmount,
      payableAmount: ro.payableAmount,
    );
  }
}
