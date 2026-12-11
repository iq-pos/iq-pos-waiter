import 'package:flutter/material.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../state/product_catalog.dart';

double _roundMoney(double v) => (v * 100).roundToDouble() / 100;

/// Dialog for picking modifiers from centralized [ResolvedModifierSet]s attached
/// to a product, enforcing min/max selection rules and supporting duplicate
/// quantities when `maxSelection > 1`.
class ProductModifierSelectionDialog extends StatefulWidget {
  final ProductModel product;
  final List<ResolvedModifierSet> modifierSets;
  final List<SelectedModifierEntry> initialSelections;

  const ProductModifierSelectionDialog({
    super.key,
    required this.product,
    required this.modifierSets,
    this.initialSelections = const [],
  });

  static Future<List<SelectedModifierEntry>?> show(
    BuildContext context, {
    required ProductModel product,
    required List<ResolvedModifierSet> modifierSets,
    List<SelectedModifierEntry> initialSelections = const [],
  }) {
    return showDialog<List<SelectedModifierEntry>>(
      context: context,
      builder: (_) => ProductModifierSelectionDialog(
        product: product,
        modifierSets: modifierSets,
        initialSelections: initialSelections,
      ),
    );
  }

  @override
  State<ProductModifierSelectionDialog> createState() =>
      _ProductModifierSelectionDialogState();
}

class _ProductModifierSelectionDialogState
    extends State<ProductModifierSelectionDialog> {
  // Keyed by modifierSetId -> modifierId -> quantity
  final Map<int, Map<int, int>> _qtyBySet = {};

  @override
  void initState() {
    super.initState();
    for (final set in widget.modifierSets) {
      _qtyBySet[set.id] = {};
    }
    for (final entry in widget.initialSelections) {
      final sid = entry.modifierSetId;
      final mid = entry.modifierId;
      if (sid != null && mid != null && _qtyBySet.containsKey(sid)) {
        _qtyBySet[sid]![mid] = (_qtyBySet[sid]![mid] ?? 0) + entry.quantity;
      }
    }
  }

  int _selectedCountForSet(int setId) {
    final map = _qtyBySet[setId];
    if (map == null || map.isEmpty) return 0;
    return map.values.fold(0, (a, b) => a + b);
  }

  bool _isSetValid(ResolvedModifierSet set) {
    final total = _selectedCountForSet(set.id);
    if (total < set.minSelection) return false;
    if (set.maxSelection > 0 && total > set.maxSelection) return false;
    return true;
  }

  bool get _allValid => widget.modifierSets.every(_isSetValid);

  double get _extrasTotal {
    var sum = 0.0;
    for (final set in widget.modifierSets) {
      final map = _qtyBySet[set.id] ?? const {};
      for (final mod in set.modifiers) {
        final q = map[mod.id] ?? 0;
        if (q > 0) sum += mod.price * q;
      }
    }
    return _roundMoney(sum);
  }

  void _toggleOrIncrement(ResolvedModifierSet set, ModifierModel mod) {
    setState(() {
      final map = _qtyBySet.putIfAbsent(set.id, () => {});
      final currentQty = map[mod.id] ?? 0;
      if (set.maxSelection == 1) {
        if (currentQty > 0 && set.minSelection == 0) {
          map.remove(mod.id);
        } else {
          map
            ..clear()
            ..[mod.id] = 1;
        }
        return;
      }

      final total = _selectedCountForSet(set.id);
      if (total < set.maxSelection) {
        map[mod.id] = currentQty + 1;
      }
    });
  }

  void _decrement(ResolvedModifierSet set, ModifierModel mod) {
    setState(() {
      final map = _qtyBySet[set.id];
      if (map == null) return;
      final currentQty = map[mod.id] ?? 0;
      if (currentQty <= 1) {
        map.remove(mod.id);
      } else {
        map[mod.id] = currentQty - 1;
      }
    });
  }

  List<SelectedModifierEntry> _buildEntries() {
    final result = <SelectedModifierEntry>[];
    for (final set in widget.modifierSets) {
      final map = _qtyBySet[set.id] ?? const {};
      for (final mod in set.modifiers) {
        final q = map[mod.id] ?? 0;
        if (q > 0) {
          result.add(
            SelectedModifierEntry(
              modifierSetId: set.id,
              modifierSetName: set.name,
              modifierId: mod.id,
              modifierName: mod.name,
              unitPrice: mod.price,
              quantity: q,
            ),
          );
        }
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final unitTotal = _roundMoney(widget.product.price + _extrasTotal);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DialogHeader(
              title: widget.product.name,
              subtitle:
                  'Base ${AppConstants.money(widget.product.price)} · Choose customizations',
              accentColor: AppConstants.violet,
              icon: Icons.tune_rounded,
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.all(14),
                itemCount: widget.modifierSets.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, idx) {
                  final set = widget.modifierSets[idx];
                  final total = _selectedCountForSet(set.id);
                  final valid = _isSetValid(set);
                  return _ModifierSetCard(
                    set: set,
                    selectedCount: total,
                    isValid: valid,
                    qtyForModifier: (modId) => _qtyBySet[set.id]?[modId] ?? 0,
                    onTapModifier: (mod) => _toggleOrIncrement(set, mod),
                    onDecrementModifier: (mod) => _decrement(set, mod),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Item Total',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppConstants.textMedium,
                        ),
                      ),
                      Text(
                        AppConstants.money(unitTotal),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.greenDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppConstants.green,
                            disabledBackgroundColor: Colors.grey.shade300,
                          ),
                          onPressed: _allValid
                              ? () => Navigator.of(context).pop(_buildEntries())
                              : null,
                          child: const Text('Add to Order'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dialog for configuring a Combo product and per-included-item modifier sets.
class ComboModifierSelectionDialog extends StatefulWidget {
  final ProductModel comboProduct;
  final ProductCatalog catalog;
  final List<SelectedComboItemConfig> initialSelections;

  const ComboModifierSelectionDialog({
    super.key,
    required this.comboProduct,
    required this.catalog,
    this.initialSelections = const [],
  });

  static Future<List<SelectedComboItemConfig>?> show(
    BuildContext context, {
    required ProductModel comboProduct,
    required ProductCatalog catalog,
    List<SelectedComboItemConfig> initialSelections = const [],
  }) {
    return showDialog<List<SelectedComboItemConfig>>(
      context: context,
      builder: (_) => ComboModifierSelectionDialog(
        comboProduct: comboProduct,
        catalog: catalog,
        initialSelections: initialSelections,
      ),
    );
  }

  @override
  State<ComboModifierSelectionDialog> createState() =>
      _ComboModifierSelectionDialogState();
}

class _ComboModifierSelectionDialogState
    extends State<ComboModifierSelectionDialog> {
  late final List<
      ({
        ProductModel included,
        List<ResolvedModifierSet> sets,
      })> _items;

  // Keyed by includedIndex -> setId -> modifierId -> quantity
  final Map<int, Map<int, Map<int, int>>> _qtyByItem = {};

  @override
  void initState() {
    super.initState();
    _items = widget.comboProduct.comboItems.asMap().entries.map((e) {
      final idx = e.key;
      final rawItem = e.value;
      final liveItem = widget.catalog.productById(rawItem.id) ?? rawItem;
      final sets = widget.catalog.getModifierSetsForProduct(liveItem);

      final setMap = <int, Map<int, int>>{
        for (final s in sets) s.id: {},
      };
      if (idx < widget.initialSelections.length) {
        for (final entry in widget.initialSelections[idx].selectedModifiers) {
          final sid = entry.modifierSetId;
          final mid = entry.modifierId;
          if (sid != null && mid != null && setMap.containsKey(sid)) {
            setMap[sid]![mid] = (setMap[sid]![mid] ?? 0) + entry.quantity;
          }
        }
      }
      _qtyByItem[idx] = setMap;
      return (included: liveItem, sets: sets);
    }).toList(growable: false);
  }

  int _selectedCountForSet(int itemIdx, int setId) {
    final map = _qtyByItem[itemIdx]?[setId];
    if (map == null || map.isEmpty) return 0;
    return map.values.fold(0, (a, b) => a + b);
  }

  bool _isSetValid(int itemIdx, ResolvedModifierSet set) {
    final total = _selectedCountForSet(itemIdx, set.id);
    if (total < set.minSelection) return false;
    if (set.maxSelection > 0 && total > set.maxSelection) return false;
    return true;
  }

  bool get _allValid {
    for (var i = 0; i < _items.length; i++) {
      for (final set in _items[i].sets) {
        if (!_isSetValid(i, set)) return false;
      }
    }
    return true;
  }

  double get _extrasTotal {
    var sum = 0.0;
    for (var i = 0; i < _items.length; i++) {
      for (final set in _items[i].sets) {
        final map = _qtyByItem[i]?[set.id] ?? const {};
        for (final mod in set.modifiers) {
          final q = map[mod.id] ?? 0;
          if (q > 0) sum += mod.price * q;
        }
      }
    }
    return _roundMoney(sum);
  }

  void _toggleOrIncrement(
    int itemIdx,
    ResolvedModifierSet set,
    ModifierModel mod,
  ) {
    setState(() {
      final itemSets = _qtyByItem.putIfAbsent(itemIdx, () => {});
      final map = itemSets.putIfAbsent(set.id, () => {});
      final currentQty = map[mod.id] ?? 0;
      if (set.maxSelection == 1) {
        if (currentQty > 0 && set.minSelection == 0) {
          map.remove(mod.id);
        } else {
          map
            ..clear()
            ..[mod.id] = 1;
        }
        return;
      }
      final total = _selectedCountForSet(itemIdx, set.id);
      if (total < set.maxSelection) {
        map[mod.id] = currentQty + 1;
      }
    });
  }

  void _decrement(int itemIdx, ResolvedModifierSet set, ModifierModel mod) {
    setState(() {
      final map = _qtyByItem[itemIdx]?[set.id];
      if (map == null) return;
      final currentQty = map[mod.id] ?? 0;
      if (currentQty <= 1) {
        map.remove(mod.id);
      } else {
        map[mod.id] = currentQty - 1;
      }
    });
  }

  List<SelectedComboItemConfig> _buildConfigs() {
    final configs = <SelectedComboItemConfig>[];
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      final mods = <SelectedModifierEntry>[];
      for (final set in item.sets) {
        final map = _qtyByItem[i]?[set.id] ?? const {};
        for (final mod in set.modifiers) {
          final q = map[mod.id] ?? 0;
          if (q > 0) {
            mods.add(
              SelectedModifierEntry(
                modifierSetId: set.id,
                modifierSetName: set.name,
                modifierId: mod.id,
                modifierName: mod.name,
                unitPrice: mod.price,
                quantity: q,
                includedProductId: item.included.id,
                includedProductName: item.included.name,
                includedProductPrice: item.included.price,
              ),
            );
          }
        }
      }
      configs.add(
        SelectedComboItemConfig(
          includedProduct: item.included,
          selectedModifiers: mods,
        ),
      );
    }
    return configs;
  }

  @override
  Widget build(BuildContext context) {
    final unitTotal = _roundMoney(widget.comboProduct.price + _extrasTotal);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 650),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DialogHeader(
              title: widget.comboProduct.name,
              subtitle:
                  'Combo ${AppConstants.money(widget.comboProduct.price)} · ${_items.length} included item${_items.length == 1 ? '' : 's'}',
              accentColor: AppConstants.amber,
              icon: Icons.layers_rounded,
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.all(14),
                itemCount: _items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, idx) {
                  final entry = _items[idx];
                  return Container(
                    decoration: BoxDecoration(
                      color: AppConstants.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppConstants.borderMedium),
                    ),
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppConstants.amberLight,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '#${idx + 1}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: AppConstants.amber,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                entry.included.name,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: AppConstants.textDark,
                                ),
                              ),
                            ),
                            if (entry.sets.isEmpty)
                              const Text(
                                'Included',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppConstants.textMedium,
                                ),
                              ),
                          ],
                        ),
                        if (entry.sets.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          for (var s = 0; s < entry.sets.length; s++) ...[
                            if (s > 0) const SizedBox(height: 10),
                            _ModifierSetCard(
                              set: entry.sets[s],
                              selectedCount: _selectedCountForSet(
                                idx,
                                entry.sets[s].id,
                              ),
                              isValid: _isSetValid(idx, entry.sets[s]),
                              qtyForModifier: (modId) =>
                                  _qtyByItem[idx]?[entry.sets[s].id]?[modId] ??
                                  0,
                              onTapModifier: (mod) =>
                                  _toggleOrIncrement(idx, entry.sets[s], mod),
                              onDecrementModifier: (mod) =>
                                  _decrement(idx, entry.sets[s], mod),
                            ),
                          ],
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Combo Total',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppConstants.textMedium,
                        ),
                      ),
                      Text(
                        AppConstants.money(unitTotal),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.greenDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppConstants.green,
                            disabledBackgroundColor: Colors.grey.shade300,
                          ),
                          onPressed: _allValid
                              ? () => Navigator.of(context).pop(_buildConfigs())
                              : null,
                          child: const Text('Add Combo'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DialogHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final Color accentColor;
  final IconData icon;

  const _DialogHeader({
    required this.title,
    required this.subtitle,
    required this.accentColor,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: accentColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.textDark,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppConstants.textMedium,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _ModifierSetCard extends StatelessWidget {
  final ResolvedModifierSet set;
  final int selectedCount;
  final bool isValid;
  final int Function(int modifierId) qtyForModifier;
  final void Function(ModifierModel mod) onTapModifier;
  final void Function(ModifierModel mod) onDecrementModifier;

  const _ModifierSetCard({
    required this.set,
    required this.selectedCount,
    required this.isValid,
    required this.qtyForModifier,
    required this.onTapModifier,
    required this.onDecrementModifier,
  });

  @override
  Widget build(BuildContext context) {
    final isRequired = set.minSelection > 0;
    final badgeColor = !isValid && isRequired
        ? AppConstants.red
        : (isRequired ? AppConstants.violet : AppConstants.textMedium);

    return Container(
      decoration: BoxDecoration(
        color: AppConstants.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: !isValid && isRequired
              ? AppConstants.red.withValues(alpha: 0.45)
              : AppConstants.borderMedium,
        ),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  set.name,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppConstants.textDark,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${set.rulesSummary} ($selectedCount/${set.maxSelection})',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final mod in set.modifiers) ...[
            _ModifierOptionRow(
              modifier: mod,
              quantity: qtyForModifier(mod.id),
              singleSelect: set.maxSelection == 1,
              canAddMore: set.maxSelection == 1 || selectedCount < set.maxSelection,
              onTap: () => onTapModifier(mod),
              onDecrement: () => onDecrementModifier(mod),
            ),
            const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }
}

class _ModifierOptionRow extends StatelessWidget {
  final ModifierModel modifier;
  final int quantity;
  final bool singleSelect;
  final bool canAddMore;
  final VoidCallback onTap;
  final VoidCallback onDecrement;

  const _ModifierOptionRow({
    required this.modifier,
    required this.quantity,
    required this.singleSelect,
    required this.canAddMore,
    required this.onTap,
    required this.onDecrement,
  });

  @override
  Widget build(BuildContext context) {
    final selected = quantity > 0;
    return Material(
      color: selected ? AppConstants.violetLight : AppConstants.surface,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: (singleSelect || canAddMore) ? onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppConstants.violet : AppConstants.borderMedium,
            ),
          ),
          child: Row(
            children: [
              Icon(
                singleSelect
                    ? (selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded)
                    : (selected
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded),
                size: 18,
                color: selected ? AppConstants.violet : AppConstants.textMedium,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  modifier.name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: AppConstants.textDark,
                  ),
                ),
              ),
              if (modifier.price > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    '+${AppConstants.money(modifier.price)}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.violet,
                    ),
                  ),
                ),
              if (!singleSelect && selected)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _MiniQtyButton(
                      icon: Icons.remove_rounded,
                      onPressed: onDecrement,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        '$quantity',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.violet,
                        ),
                      ),
                    ),
                    _MiniQtyButton(
                      icon: Icons.add_rounded,
                      onPressed: canAddMore ? onTap : null,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniQtyButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;

  const _MiniQtyButton({required this.icon, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: onPressed == null
              ? Colors.grey.shade200
              : AppConstants.violet.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          icon,
          size: 15,
          color: onPressed == null ? Colors.grey.shade400 : AppConstants.violet,
        ),
      ),
    );
  }
}

/// Renders structured customization lines (combo items + modifiers, centralized
/// modifier entries, or legacy modifier counts) inside a cart line widget.
class CartCustomizationLinesView extends StatelessWidget {
  final CartItem item;

  const CartCustomizationLinesView({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final lines = <Widget>[];

    if (item.product.isCombo && item.comboSelections.isNotEmpty) {
      for (final ci in item.comboSelections) {
        lines.add(
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '> ${ci.includedProduct.name}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppConstants.amber,
              ),
            ),
          ),
        );
        for (final m in ci.selectedModifiers) {
          final qtySuffix = m.quantity > 1 ? ' x${m.quantity}' : '';
          final priceNote = m.unitPrice > 0
              ? ' (+${AppConstants.money(m.totalPerParentUnit)})'
              : '';
          lines.add(
            Padding(
              padding: const EdgeInsets.only(left: 10, top: 1),
              child: Text(
                '• ${m.modifierName}$qtySuffix$priceNote',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppConstants.violet,
                ),
              ),
            ),
          );
        }
      }
    } else if (item.product.isCombo &&
        item.comboSelections.isEmpty &&
        item.product.comboItems.isNotEmpty) {
      for (final ci in item.product.comboItems) {
        lines.add(
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '> ${ci.name}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppConstants.amber,
              ),
            ),
          ),
        );
      }
    } else if (item.modifierEntries.isNotEmpty) {
      for (final m in item.modifierEntries) {
        final qtySuffix = m.quantity > 1 ? ' (x${m.quantity})' : '';
        final priceNote = m.unitPrice > 0
            ? ' (+${AppConstants.money(m.totalPerParentUnit)})'
            : '';
        lines.add(
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '• ${m.modifierName}$qtySuffix$priceNote',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppConstants.violet,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        );
      }
    } else if (item.selectedModifiers.isNotEmpty) {
      for (final e in item.modifierCounts.entries) {
        final label = e.value > 1 ? '${e.key} (x${e.value})' : e.key;
        lines.add(
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '• $label',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppConstants.violet,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        );
      }
    }

    if (lines.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: lines,
    );
  }
}
