import '../models/models.dart';

/// Canonical key identifying a product + its customization & unit price.
///
/// Legacy signature kept for existing modifier-product callers & tests.
String cartSignature(
  ProductModel product,
  List<ProductModifierModel> modifiers,
  double unitPrice, {
  int? variationId,
  String? notes,
}) {
  final names = modifiers.map((m) => m.name).toList()..sort();
  final cleanNote = notes?.trim() ?? '';
  final noteSuffix = cleanNote.isNotEmpty ? '|N:$cleanNote' : '';
  if (variationId != null && variationId > 0) {
    return '${product.id}|V$variationId|${names.join(',')}|${unitPrice.toStringAsFixed(2)}$noteSuffix';
  }
  return '${product.id}|${names.join(',')}|${unitPrice.toStringAsFixed(2)}$noteSuffix';
}

/// Extended cart signature supporting Product Variations, centralized Modifier Sets
/// (including duplicate modifier quantities), and per-included-item Combo selections.
String cartSignatureV2({
  required ProductModel product,
  required double unitPrice,
  int? variationId,
  List<ProductModifierModel> legacyModifiers = const [],
  List<SelectedModifierEntry> modifierEntries = const [],
  List<SelectedComboItemConfig> comboSelections = const [],
  String? notes,
}) {
  if (modifierEntries.isEmpty && comboSelections.isEmpty) {
    return cartSignature(
      product,
      legacyModifiers,
      unitPrice,
      variationId: variationId,
      notes: notes,
    );
  }

  final parts = <String>[
    if (variationId != null && variationId > 0) 'V$variationId',
  ];
  if (comboSelections.isNotEmpty) {
    for (var i = 0; i < comboSelections.length; i++) {
      final ci = comboSelections[i];
      final modParts = ci.selectedModifiers
          .map(
            (m) =>
                '${m.includedProductId ?? ci.includedProduct.id}:${m.modifierSetId ?? 0}:${m.modifierId ?? 0}:${m.modifierName}x${m.quantity}@${m.unitPrice.toStringAsFixed(2)}',
          )
          .toList()
        ..sort();
      parts.add('C$i:${ci.includedProduct.id}[${modParts.join(',')}]');
    }
  } else {
    final modParts = modifierEntries
        .map(
          (m) =>
              '${m.modifierSetId ?? 0}:${m.modifierId ?? 0}:${m.modifierName}x${m.quantity}@${m.unitPrice.toStringAsFixed(2)}',
        )
        .toList()
      ..sort();
    parts.add('M[${modParts.join(',')}]');
  }

  final cleanNote = notes?.trim() ?? '';
  final noteSuffix = cleanNote.isNotEmpty ? '|N:$cleanNote' : '';
  return '${product.id}|${parts.join(';')}|${unitPrice.toStringAsFixed(2)}$noteSuffix';
}

/// Format canonical `product_name` multiline text matching backend & kitchen printers.
String formatOrderItemDisplayName({
  required ProductModel product,
  String? variationLabel,
  required List<SelectedModifierEntry> modifierEntries,
  required List<SelectedComboItemConfig> comboSelections,
  required String Function(double) formatPrice,
}) {
  final trimmedVar = variationLabel?.trim() ?? '';
  final baseTitle =
      trimmedVar.isNotEmpty ? '${product.name} ($trimmedVar)' : product.name;
  final buf = StringBuffer(baseTitle);
  if (product.isCombo && (comboSelections.isNotEmpty || product.comboItems.isNotEmpty)) {
    if (comboSelections.isNotEmpty) {
      for (final ci in comboSelections) {
        buf.write('\n> ${ci.includedProduct.name}');
        for (final m in ci.selectedModifiers) {
          final qtySuffix = m.quantity > 1 ? ' x${m.quantity}' : '';
          final priceNote = m.unitPrice > 0
              ? ' (+${formatPrice(m.totalPerParentUnit)})'
              : '';
          buf.write('\n  • ${m.modifierName}$qtySuffix$priceNote');
        }
      }
    } else {
      for (final ci in product.comboItems) {
        buf.write('\n> ${ci.name}');
      }
    }
    return buf.toString();
  }

  if (modifierEntries.isNotEmpty) {
    for (final m in modifierEntries) {
      final qtySuffix = m.quantity > 1 ? ' (x${m.quantity})' : '';
      final priceNote = m.unitPrice > 0
          ? ' (+${formatPrice(m.totalPerParentUnit)})'
          : '';
      buf.write('\n• ${m.modifierName}$qtySuffix$priceNote');
    }
  }
  return buf.toString();
}

/// Serializes normal-product modifiers (either structured [modifierEntries]
/// or legacy [selectedModifiers]) into backend order payload JSON.
List<Map<String, dynamic>>? buildOrderItemModifiersPayload({
  required bool isCombo,
  required List<SelectedModifierEntry> modifierEntries,
  required List<ProductModifierModel> selectedModifiers,
}) {
  if (isCombo) return null;
  if (modifierEntries.isNotEmpty) {
    return modifierEntries.map((m) => m.toOrderJson()).toList();
  }
  if (selectedModifiers.isEmpty) return null;

  final counts = <String, ({ProductModifierModel mod, int qty})>{};
  for (final m in selectedModifiers) {
    final prev = counts[m.name];
    counts[m.name] = (mod: m, qty: (prev?.qty ?? 0) + 1);
  }
  return counts.values.map((e) {
    final modId = e.mod.id;
    return {
      if (modId != null && modId > 0) 'modifier_id': modId,
      'modifier_name': e.mod.name,
      'unit_price': e.mod.price,
      'quantity': e.qty,
    };
  }).toList();
}
