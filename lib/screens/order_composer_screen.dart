import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/app_constants.dart';
import '../models/models.dart';
import '../models/tax_model.dart';
import '../services/settings_service.dart';
import '../services/stock_service.dart';
import '../state/menu_layout_preference.dart';
import '../state/product_catalog.dart';
import '../utils/kitchen_delta.dart';
import '../utils/order_pricing.dart';
import '../widgets/cart_item_note_dialog.dart';
import '../widgets/modifier_selection_dialogs.dart';
import '../widgets/out_of_stock_overlay.dart';
import '../widgets/product_image.dart';
import '../widgets/product_sync_required_dialog.dart';
import '../widgets/refresh_products_button.dart';
import '../widgets/table_pax_selection_dialog.dart';
import '../widgets/tax_breakdown_dialog.dart';
import '../widgets/variation_selection_dialog.dart';

/// The order-building screen, shared by Dining and Quick Sale.
///
/// Both flows do the same thing once a destination is known — browse the
/// catalogue, build a cart, send it — so they share this screen and differ only
/// in the header, the button label and what [onSubmit] does with the lines.
class OrderComposerScreen extends StatefulWidget {
  final String title;
  final String subtitle;
  final String submitLabel;

  /// Whether to collect a customer name. Quick sales are walk-ups with no
  /// table to identify them by; a dine-in order already has one.
  final bool askForCustomer;

  /// The order this table already has open, when it has one.
  ///
  /// Its lines are loaded into the cart, so a waiter returning to a seated
  /// table sees what the party has already ordered and can add to it, raise or
  /// lower a quantity, or take something off. The orders API replaces a table's
  /// lines with whatever is sent, so without this the round would arrive as the
  /// table's entire order and delete the rest of the meal.
  ///
  /// Its `kitchen_sent_items` are loaded too, which is what the Kitchen In
  /// button reads to decide whether it is orange.
  final Map<String, dynamic>? existingOrder;

  /// Whether the send button reads as a Kitchen In control: orange while the
  /// kitchen is owed something, grey once it is not.
  ///
  /// True for dine-in, where the same table is sent to over and over and "is
  /// there anything left to send" is a real question. A quick sale is rung once
  /// and gone, so its button stays the plain green primary action — colouring
  /// it by a state that is always the same would be noise.
  final bool kitchenInStyling;

  /// Initial guest count for a Dine-In table. When non-null, an editable
  /// `X Pax` chip is shown next to the title in the AppBar (matching `iq-pos-app`).
  final int? initialPax;

  /// Configured seating capacity for the table (`0` means unlimited).
  final int tablePax;

  /// Invoked whenever the waiter updates the guest count via the header chip.
  final ValueChanged<int>? onPaxChanged;

  /// Sends the order. Returns the backend's response map so this screen can
  /// report the order number. The caller owns the order type and status.
  final Future<Map<String, dynamic>> Function(
    List<CartItem> items,
    String? customerName,
  )
  onSubmit;

  const OrderComposerScreen({
    super.key,
    required this.title,
    required this.subtitle,
    required this.submitLabel,
    required this.onSubmit,
    this.askForCustomer = false,
    this.existingOrder,
    this.kitchenInStyling = false,
    this.initialPax,
    this.tablePax = 0,
    this.onPaxChanged,
  });

  @override
  State<OrderComposerScreen> createState() => _OrderComposerScreenState();
}

class _OrderComposerScreenState extends State<OrderComposerScreen> {
  final List<CartItem> _cart = [];
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _customerCtrl = TextEditingController();

  /// The menu comes from the shared catalogue, not from this screen.
  ///
  /// This used to fetch categories and products in `initState`, and refetch the
  /// products on every category chip and every debounced keystroke — so a
  /// waiter opening eight tables downloaded the menu eight times, and typing
  /// "chi" cost a round trip before anything appeared. All three are now local.
  final ProductCatalog _catalog = ProductCatalog.instance;
  final MenuLayoutPreference _layoutPref = MenuLayoutPreference.instance;

  int? _selectedCategoryId = kAllCategories;
  bool _isSubmitting = false;
  int _currentPax = 1;

  /// Whether the existing order has been read into the cart yet.
  ///
  /// A stored line is only a product id until there is a catalogue to look it
  /// up in, so hydration waits for one — see [_hydrateWhenReady].
  bool _hydrated = false;

  List<CategoryModel> get _categories => _catalog.categories;
  List<ProductModel> get _products =>
      _catalog.filter(categoryId: _selectedCategoryId, query: _searchCtrl.text);

  /// What the kitchen has already been told about this table, by
  /// [CartItem.kitchenKey]. Empty for a fresh table and for every quick sale.
  Map<String, int> _kitchenSent = {};

  /// Tracked scope quantities (`'<productId>:<variationId ?? 0>'`) already
  /// committed on [widget.existingOrder], used for incremental validation
  /// and remaining table capacity checks.
  Map<String, int> _committedScopeQty = {};

  final SettingsService _settings = SettingsService.instance;
  double _taxPercentage = SettingsService.instance.taxPercentageSync;
  TaxGroupModel? _activeTaxGroup =
      SettingsService.instance.getActiveTaxGroupSync();
  bool _productBasedTaxEnabled =
      SettingsService.instance.productBasedTaxEnabledSync;
  List<TaxItemModel> _availableTaxes = SettingsService.instance.cachedTaxes;
  List<TaxGroupModel> _availableTaxGroups =
      SettingsService.instance.cachedTaxGroups;
  bool _roundOffEnabled =
      SettingsService.instance.getRoundOffSettingsSync().enabled;
  String _roundOffType =
      SettingsService.instance.getRoundOffSettingsSync().type;
  double _roundOffValue =
      SettingsService.instance.getRoundOffSettingsSync().value;

  @override
  void initState() {
    super.initState();
    final rawOrderPax = widget.existingOrder?['pax'];
    final orderPax =
        rawOrderPax != null ? AppConstants.parseInt(rawOrderPax) : 0;
    _currentPax = _clampPax(
      widget.initialPax ?? (orderPax > 0 ? orderPax : 1),
    );
    _catalog.addListener(_onCatalogChanged);
    StockStore.instance.addListener(_onCatalogChanged);
    _layoutPref.addListener(_onLayoutChanged);
    _settings.syncRevision.addListener(_onSettingsChanged);
    _settings.productBasedTaxAllowedNotifier.addListener(_onProductTaxChanged);
    _settings.productBasedTaxEnabledNotifier.addListener(_onProductTaxChanged);
    _settings.taxesNotifier.addListener(_onProductTaxChanged);
    _settings.taxGroupsNotifier.addListener(_onProductTaxChanged);
    _layoutPref.ensureLoaded();
    _loadSettings();
    // Cache-first, and a no-op once the catalogue is loaded. Opening a second
    // table issues no product request at all.
    _catalog.ensureLoaded();
    StockStore.instance.loadFromSqlite();
    _hydrateWhenReady();
  }

  @override
  void dispose() {
    _catalog.removeListener(_onCatalogChanged);
    StockStore.instance.removeListener(_onCatalogChanged);
    _layoutPref.removeListener(_onLayoutChanged);
    _settings.syncRevision.removeListener(_onSettingsChanged);
    _settings.productBasedTaxAllowedNotifier
        .removeListener(_onProductTaxChanged);
    _settings.productBasedTaxEnabledNotifier
        .removeListener(_onProductTaxChanged);
    _settings.taxesNotifier.removeListener(_onProductTaxChanged);
    _settings.taxGroupsNotifier.removeListener(_onProductTaxChanged);
    _searchCtrl.dispose();
    _customerCtrl.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _loadSettings();
  }

  void _onProductTaxChanged() {
    if (!mounted) return;
    setState(() {
      _productBasedTaxEnabled = _settings.productBasedTaxEnabledSync;
      _availableTaxes = _settings.cachedTaxes;
      _availableTaxGroups = _settings.cachedTaxGroups;
    });
  }

  Future<void> _loadSettings() async {
    await _settings.ensureLoaded(forceReload: true);
    final tax = await _settings.getTaxPercentage();
    final activeGroup = await _settings.getLocalActiveTaxGroup(forceReload: true);
    final taxes = await _settings.getLocalTaxes(forceReload: true);
    final taxGroups = await _settings.getLocalTaxGroups(forceReload: true);
    final pTaxEnabled = await _settings.getProductBasedTaxEnabled();
    final roundOff = await _settings.getRoundOffSettings();
    if (!mounted) return;
    setState(() {
      _taxPercentage = tax;
      _activeTaxGroup = activeGroup;
      _productBasedTaxEnabled = pTaxEnabled;
      _availableTaxes = taxes;
      _availableTaxGroups = taxGroups;
      _roundOffEnabled = roundOff.enabled;
      _roundOffType = roundOff.type;
      _roundOffValue = roundOff.value;
    });
  }

  void _onLayoutChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onCatalogChanged() {
    if (!mounted) return;
    setState(_hydrateWhenReady);
  }

  /// Loads the table's open order into the cart, once there is a catalogue.
  ///
  /// Hydration has to happen against the *whole* catalogue rather than a
  /// filtered view, so it reads `_catalog.productById` rather than the grid's
  /// current contents — a waiter who reopened a table with a category chip
  /// still selected would otherwise get stub lines for everything outside it.
  void _hydrateWhenReady() {
    if (_hydrated) return;
    if (_catalog.status != ProductCatalogStatus.ready) return;
    _hydrated = true;
    _hydrateFromExistingOrder();
  }

  /// Loads the table's open order into the cart.
  ///
  /// Called inside the same setState as the catalogue arriving, so the screen
  /// never renders an empty cart for a table that has one — a waiter who saw
  /// "0 items" for a seated table would reasonably start the order again.
  void _hydrateFromExistingOrder() {
    final order = widget.existingOrder;
    if (order == null) return;

    _kitchenSent = kitchenSentFromOrder(order);

    _cart.clear();
    final items = order['items'] as List<dynamic>? ?? [];
    for (final raw in items) {
      if (raw is! Map) continue;
      final line = Map<String, dynamic>.from(raw);

      final productId = line['product_id'] == null
          ? null
          : AppConstants.parseInt(line['product_id']);
      final storedName = line['product_name']?.toString() ?? 'Product';
      final price = AppConstants.parseDouble(line['price']);
      final quantity = AppConstants.parseInt(line['quantity']);
      if (quantity <= 0) continue;

      final rawType = line['product_type']?.toString();
      final itemNote = normalizeItemNote(line['notes']?.toString());
      final rawBasePrice = line['base_price'] != null
          ? AppConstants.parseDouble(line['base_price'])
          : null;

      final parsedModifierEntries = <SelectedModifierEntry>[];
      if (line['modifiers'] is List) {
        for (final rawMod in line['modifiers'] as List) {
          if (rawMod is Map) {
            final entry = SelectedModifierEntry.fromJson(
              Map<String, dynamic>.from(rawMod),
            );
            if (entry.modifierName.isNotEmpty) {
              parsedModifierEntries.add(entry);
            }
          }
        }
      }

      final parsedComboSelections = <SelectedComboItemConfig>[];
      final rawCombos = line['combo_selections'] ?? line['combo_items'];
      if (rawCombos is List) {
        for (final rawCombo in rawCombos) {
          if (rawCombo is! Map) continue;
          final cm = Map<String, dynamic>.from(rawCombo);
          final incId = AppConstants.parseInt(
            cm['included_product_id'] ?? cm['product_id'] ?? cm['id'],
          );
          final incName =
              (cm['included_product_name'] ??
                      cm['product_name'] ??
                      cm['name'] ??
                      '')
                  .toString()
                  .trim();
          if (incName.isEmpty) continue;
          final incPrice = AppConstants.parseDouble(
            cm['included_product_price'] ?? cm['price'],
          );
          final liveInc = _catalog.productById(incId) ??
              ProductModel(id: incId, name: incName, price: incPrice);
          final incMods = <SelectedModifierEntry>[];
          if (cm['modifiers'] is List) {
            for (final rm in cm['modifiers'] as List) {
              if (rm is Map) {
                final me = SelectedModifierEntry.fromJson(
                  Map<String, dynamic>.from(rm),
                );
                if (me.modifierName.isNotEmpty) incMods.add(me);
              }
            }
          }
          parsedComboSelections.add(
            SelectedComboItemConfig(
              includedProduct: liveInc,
              selectedModifiers: incMods,
            ),
          );
        }
      }

      final match = productId == null ? null : _catalog.productById(productId);
      final varId = line['variation_id'] != null
          ? AppConstants.parseInt(line['variation_id'])
          : 0;
      ProductVariationModel? restoredVar;
      if (varId > 0) {
        restoredVar = match?.findVariationById(varId);
        if (restoredVar == null) {
          final parsedOpts = <VariationOptionModel>[];
          if (line['variation_options_json'] is List) {
            for (final o in line['variation_options_json'] as List) {
              if (o is Map) {
                parsedOpts.add(
                  VariationOptionModel.fromJson(Map<String, dynamic>.from(o)),
                );
              }
            }
          }
          restoredVar = ProductVariationModel(
            id: varId,
            productId: productId ?? 0,
            variationKey: '',
            combinationLabel: line['variation_label']?.toString().trim() ?? '',
            sku: line['variation_sku']?.toString() ?? '',
            barcode: line['variation_barcode']?.toString(),
            price: rawBasePrice ?? price,
            options: parsedOpts,
          );
        }
      }

      if (match == null) {
        _cart.add(
          CartItem(
            product: ProductModel(
              id: productId ?? 0,
              name: storedName,
              price: rawBasePrice ?? price,
              productType: rawType ?? 'normal',
            ),
            selectedVariation: restoredVar,
            quantity: quantity,
            customPrice: price,
            explicitBasePrice: rawBasePrice,
            isHistoricalSnapshot: true,
            historicalFormattedName: storedName,
            notes: itemNote,
          ),
        );
        continue;
      }

      if (parsedComboSelections.isNotEmpty) {
        _cart.add(
          CartItem(
            product: match,
            selectedVariation: restoredVar,
            quantity: quantity,
            customPrice: price,
            comboSelections: parsedComboSelections,
            explicitBasePrice: rawBasePrice,
            notes: itemNote,
          ),
        );
        continue;
      }

      if (parsedModifierEntries.isNotEmpty) {
        _cart.add(
          CartItem(
            product: match,
            selectedVariation: restoredVar,
            quantity: quantity,
            customPrice: price,
            modifierEntries: parsedModifierEntries,
            explicitBasePrice: rawBasePrice,
            notes: itemNote,
          ),
        );
        continue;
      }

      final legacyMods = _modifiersFromStoredName(match, storedName);
      final candidate = CartItem(
        product: match,
        selectedVariation: restoredVar,
        quantity: quantity,
        selectedModifiers: legacyMods,
        notes: itemNote,
      );
      if (candidate.formattedName != storedName ||
          (candidate.unitPrice - price).abs() >= 0.005) {
        _cart.add(
          CartItem(
            product: match,
            selectedVariation: restoredVar,
            quantity: quantity,
            customPrice: price,
            selectedModifiers: legacyMods,
            explicitBasePrice: rawBasePrice,
            isHistoricalSnapshot: true,
            historicalFormattedName: storedName,
            notes: itemNote,
          ),
        );
      } else {
        _cart.add(candidate);
      }
    }

    final committed = <String, int>{};
    for (final ci in _cart) {
      final vid = ci.selectedVariation?.id;
      final k = StockService.scopeKey(ci.product.id, variationId: vid);
      committed[k] = (committed[k] ?? 0) + ci.quantity;
    }
    _committedScopeQty = committed;
  }

  /// Rebuilds a line's chosen extras from the name the order stored.
  ///
  /// Modifiers survive a round trip only as `• Extra cheese (x2)` sub-lines
  /// inside `product_name`; the order tables have nowhere else to put them.
  /// Getting this wrong is not cosmetic — the extras are part of the line's
  /// kitchen identity, so a dish restored without them looks like a different
  /// dish and the counter's next Kitchen In would cook it twice.
  static List<ProductModifierModel> _modifiersFromStoredName(
    ProductModel product,
    String storedName,
  ) {
    // A combo's contents come from the product, not from a choice, and
    // CartItem.formattedName regenerates them.
    if (product.isCombo) return const [];

    final restored = <ProductModifierModel>[];

    for (final rawLine in storedName.split('\n').skip(1)) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('>')) continue;
      if (line.startsWith('•')) line = line.substring(1).trim();

      var count = 1;
      final match = RegExp(r'^(.*?)\s*\(x(\d+)\)$').firstMatch(line);
      if (match != null) {
        line = match.group(1)!.trim();
        count = int.tryParse(match.group(2)!) ?? 1;
      }
      if (line.isEmpty) continue;

      final known = product.modifiers.where((m) => m.name == line);
      final modifier = known.isNotEmpty
          ? known.first
          : ProductModifierModel(name: line, price: 0);

      // One entry per unit — the same shape the modifier popup produces.
      for (var i = 0; i < count; i++) {
        restored.add(modifier);
      }
    }

    return restored;
  }

  /// Redraws the grid against the catalogue already in memory.
  ///
  /// No debounce, because there is nothing to debounce any more: this used to
  /// fire a request per keystroke and wait 350ms to avoid firing several, which
  /// meant the grid lagged a third of a second behind the waiter's thumb even
  /// when the answer was three items long. Filtering 5,000 cached products is
  /// one pass over a prebuilt index, so it can simply happen per character.
  void _onSearchChanged(String _) => setState(() {});

  // ── Cart ──────────────────────────────────────────

  double get _subtotal =>
      _cart.fold<double>(0, (sum, item) => sum + item.lineTotal);

  List<OrderPricingItem> get _pricingItems => _cart
      .map(
        (item) => OrderPricingItem.fromProduct(
          item.product,
          lineSubtotal: item.lineTotal,
          productBasedTaxEnabled: _productBasedTaxEnabled,
          availableTaxes: _availableTaxes,
          availableTaxGroups: _availableTaxGroups,
        ),
      )
      .toList();

  OrderPricingBreakdown get _pricing => OrderPricing.computeTotals(
        subtotal: _subtotal,
        taxPercentage: _taxPercentage,
        taxGroup: _activeTaxGroup,
        roundOffEnabled: _roundOffEnabled,
        roundOffType: _roundOffType,
        roundOffValue: _roundOffValue,
        items: _pricingItems,
        productBasedTaxEnabled: _productBasedTaxEnabled,
      );

  double get _grandTotal => _pricing.payableAmount;
  int get _itemCount => _cart.fold<int>(0, (sum, item) => sum + item.quantity);

  /// The cart collapsed the way the kitchen counts it.
  Map<String, int> get _kitchenCurrent {
    final out = <String, int>{};
    for (final item in _cart) {
      out[item.kitchenKey] = (out[item.kitchenKey] ?? 0) + item.quantity;
    }
    return out;
  }

  /// Whether sending would tell the kitchen anything it does not already know.
  ///
  /// Drives the colour of the send button and whether pressing it does
  /// anything. On a table with no open order — and on every quick sale — the
  /// kitchen knows nothing, so any cart at all is pending.
  bool get _hasPendingKitchenWork =>
      hasPendingKitchenChanges(_kitchenCurrent, _kitchenSent);

  /// Tapping a combo opens combo configuration; tapping a product with centralized
  /// Modifier Sets or legacy modifiers opens customization; plain products add
  /// directly. Stock limits are enforced before adding.
  Future<void> _onProductTapped(
    ProductModel product, {
    ProductVariationModel? preselectedVariation,
  }) async {
    if (!StockStore.instance.isProductSellable(product)) return;

    ProductVariationModel? chosenVariation = preselectedVariation;
    if (chosenVariation == null && product.hasVariationOptions) {
      chosenVariation = await VariationSelectionDialog.show(
        context,
        product: product,
        formatCurrency: AppConstants.money,
      );
      if (chosenVariation == null || !mounted) return;
    }

    if (chosenVariation != null) {
      if (!StockStore.instance.isProductSellable(
        product,
        variation: chosenVariation,
      )) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${product.name} (${chosenVariation.displayLabel}) is unavailable.',
            ),
            backgroundColor: AppConstants.red,
          ),
        );
        return;
      }
      if (chosenVariation.trackStock) {
        final key = StockService.scopeKey(
          product.id,
          variationId: chosenVariation.id,
        );
        final committed = _committedScopeQty[key] ?? 0;
        final remaining = StockStore.instance.effectiveAvailableStock(
              product,
              variation: chosenVariation,
            ) ??
            0;
        final maxAllowed = committed + remaining;
        if (_variationQuantityOf(product.id, chosenVariation.id) >= maxAllowed) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Only $remaining available in stock for ${product.name} (${chosenVariation.displayLabel})',
              ),
              backgroundColor: AppConstants.red,
            ),
          );
          return;
        }
      }
    } else if (product.trackStock) {
      final key = StockService.scopeKey(product.id);
      final committed = _committedScopeQty[key] ?? 0;
      final remaining =
          StockStore.instance.effectiveAvailableStock(product) ?? 0;
      final maxAllowed = committed + remaining;
      if (_quantityOf(product) >= maxAllowed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Only $remaining available in stock for ${product.name}',
            ),
            backgroundColor: AppConstants.red,
          ),
        );
        return;
      }
    }

    if (product.isCombo && product.comboItems.isNotEmpty) {
      final result = await ComboModifierSelectionDialog.show(
        context,
        comboProduct: product,
        catalog: _catalog,
      );
      if (result != null && mounted) {
        _addToCart(product, comboSelections: result);
      }
      return;
    }

    final modifierSets = _catalog.getModifierSetsForProduct(product);
    if (modifierSets.isNotEmpty) {
      final displayProduct = chosenVariation != null
          ? product.copyWith(
              name: '${product.name} (${chosenVariation.displayLabel})',
              price: chosenVariation.price,
            )
          : product;
      final result = await ProductModifierSelectionDialog.show(
        context,
        product: displayProduct,
        modifierSets: modifierSets,
      );
      if (result != null && mounted) {
        _addToCart(
          product,
          selectedVariation: chosenVariation,
          modifierEntries: result,
        );
      }
      return;
    }

    if (product.isModifier && product.modifiers.isNotEmpty) {
      _openModifierPopup(product, selectedVariation: chosenVariation);
    } else {
      _addToCart(product, selectedVariation: chosenVariation);
    }
  }

  void _addToCart(
    ProductModel product, {
    ProductVariationModel? selectedVariation,
    List<ProductModifierModel>? chosenModifiers,
    List<SelectedModifierEntry>? modifierEntries,
    List<SelectedComboItemConfig>? comboSelections,
  }) {
    if (!StockStore.instance.isProductSellable(product)) return;
    if (selectedVariation != null) {
      if (!StockStore.instance.isProductSellable(
        product,
        variation: selectedVariation,
      )) {
        return;
      }
      if (selectedVariation.trackStock) {
        final key = StockService.scopeKey(
          product.id,
          variationId: selectedVariation.id,
        );
        final committed = _committedScopeQty[key] ?? 0;
        final remaining = StockStore.instance.effectiveAvailableStock(
              product,
              variation: selectedVariation,
            ) ??
            0;
        if (_variationQuantityOf(product.id, selectedVariation.id) >=
            committed + remaining) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Only $remaining available in stock for ${product.name} (${selectedVariation.displayLabel})',
              ),
              backgroundColor: AppConstants.red,
            ),
          );
          return;
        }
      }
    } else if (product.trackStock) {
      final key = StockService.scopeKey(product.id);
      final committed = _committedScopeQty[key] ?? 0;
      final remaining =
          StockStore.instance.effectiveAvailableStock(product) ?? 0;
      if (_quantityOf(product) >= committed + remaining) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Only $remaining available in stock for ${product.name}',
            ),
            backgroundColor: AppConstants.red,
          ),
        );
        return;
      }
    }

    setState(() {
      final incoming = CartItem(
        product: product,
        selectedVariation: selectedVariation,
        selectedModifiers:
            chosenModifiers ??
            (product.isModifier ? List.of(product.modifiers) : null),
        modifierEntries: modifierEntries,
        comboSelections: comboSelections,
      );

      final existing = _cart.indexWhere(
        (i) => i.signature == incoming.signature,
      );
      if (existing >= 0) {
        _cart[existing].quantity++;
      } else {
        _cart.add(incoming);
      }
    });
  }

  /// Decrements the most recently added cart line for [product] by 1,
  /// removing it if quantity reaches 0. Used by the List View `-` stepper.
  void _decrementProduct(ProductModel product) {
    setState(() {
      final idx = _cart.lastIndexWhere((i) => i.product.id == product.id);
      if (idx < 0) return;
      _cart[idx].quantity--;
      if (_cart[idx].quantity <= 0) {
        _cart.removeAt(idx);
      }
    });
  }

  /// Total of this product across every line, for the card's badge.
  int _quantityOf(ProductModel product) => _cart
      .where((i) => i.product.id == product.id)
      .fold<int>(0, (sum, i) => sum + i.quantity);

  int _variationQuantityOf(int productId, int variationId) => _cart
      .where(
        (i) => i.product.id == productId && i.selectedVariation?.id == variationId,
      )
      .fold<int>(0, (sum, i) => sum + i.quantity);

  // ── Modifier customisation ────────────────────────

  /// Lets the waiter dial each extra up or down before the item is added.
  ///
  /// Every modifier starts at one, matching the tablet POS: the common case is
  /// "as listed", and dropping something the customer does not want is faster
  /// than adding back everything they do.
  void _openModifierPopup(
    ProductModel product, {
    ProductVariationModel? selectedVariation,
  }) {
    final quantities = <String, int>{
      for (final m in product.modifiers) m.name: 1,
    };

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setPopupState) {
          final extras = product.modifiers.fold<double>(
            0,
            (sum, m) => sum + m.price * (quantities[m.name] ?? 0),
          );
          final total = (selectedVariation?.price ?? product.price) + extras;

          return AlertDialog(
            backgroundColor: AppConstants.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            title: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppConstants.violetLight,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.tune_rounded,
                    color: AppConstants.violet,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Customize ${product.name}',
                        style: GoogleFonts.inter(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.textDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                      Text(
                        'Adjust the extras below',
                        style: GoogleFonts.inter(
                          fontSize: 11.5,
                          color: AppConstants.textMedium,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'BASE PRICE  ${AppConstants.money(product.price)}',
                    style: GoogleFonts.inter(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.textMedium,
                      letterSpacing: 0.4,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: SingleChildScrollView(
                      child: Column(
                        children: product.modifiers
                            .map(
                              (mod) => _buildModifierRow(
                                mod,
                                quantities[mod.name] ?? 0,
                                (next) => setPopupState(
                                  () => quantities[mod.name] = next,
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ),
                  const Divider(height: 20, color: AppConstants.border),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Item total',
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.textDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                      Text(
                        AppConstants.money(total),
                        style: GoogleFonts.inter(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.violet,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(
                  'Cancel',
                  style: GoogleFonts.inter(color: AppConstants.textMedium).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  // One entry per unit, so a modifier taken twice is counted
                  // twice in both the price and the printed sub-line.
                  final chosen = <ProductModifierModel>[];
                  for (final mod in product.modifiers) {
                    for (var i = 0; i < (quantities[mod.name] ?? 0); i++) {
                      chosen.add(mod);
                    }
                  }
                  _addToCart(
                    product,
                    selectedVariation: selectedVariation,
                    chosenModifiers: chosen,
                  );
                },
                icon: const Icon(
                  Icons.add_shopping_cart_rounded,
                  size: 17,
                  color: Colors.white,
                ),
                label: Text(
                  'Add to Cart',
                  style: GoogleFonts.inter(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.violet,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildModifierRow(
    ProductModifierModel mod,
    int quantity,
    void Function(int) onChanged,
  ) {
    final chosen = quantity > 0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mod.name,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: chosen
                        ? AppConstants.textDark
                        : AppConstants.textLight,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                Text(
                  '+${AppConstants.money(mod.price)} each',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: chosen
                        ? AppConstants.violet
                        : AppConstants.textLight,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ],
            ),
          ),
          _qtyButton(
            Icons.remove_rounded,
            quantity > 0 ? () => onChanged(quantity - 1) : null,
          ),
          SizedBox(
            width: 30,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
          _qtyButton(Icons.add_rounded, () => onChanged(quantity + 1)),
        ],
      ),
    );
  }

  List<int> _parseSyncIds(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .map((e) => e is int ? e : int.tryParse('$e'))
        .whereType<int>()
        .where((id) => id > 0)
        .toList(growable: false);
  }

  bool _reconcileCartWithCatalog() {
    bool changed = false;
    final byId = {
      for (final p in ProductCatalog.instance.products) p.id: p,
    };
    final nextCart = <CartItem>[];
    for (final item in _cart) {
      final fresh = byId[item.product.id];
      final key = StockService.scopeKey(
        item.product.id,
        variationId: item.selectedVariation?.id,
      );
      final committed = _committedScopeQty[key] ?? 0;
      if (fresh == null ||
          !fresh.isActive ||
          (committed <= 0 && StockStore.instance.isProductOutOfStock(fresh))) {
        changed = true;
        continue;
      }
      final freshVar = item.selectedVariation != null
          ? fresh.findVariationById(item.selectedVariation!.id)
          : null;
      final nextVar = freshVar ?? item.selectedVariation;
      if (nextVar != null &&
          (!nextVar.isActive ||
              (committed <= 0 &&
                  StockStore.instance.isProductOutOfStock(
                    fresh,
                    variation: nextVar,
                  )))) {
        changed = true;
        continue;
      }
      var nextQty = item.quantity;
      if (nextVar != null) {
        if (nextVar.trackStock) {
          final maxAllowed = committed +
              (StockStore.instance.effectiveAvailableStock(
                    fresh,
                    variation: nextVar,
                  ) ??
                  0);
          if (nextQty > maxAllowed) {
            nextQty = maxAllowed;
            changed = true;
          }
        }
      } else if (fresh.trackStock) {
        final maxAllowed = committed +
            (StockStore.instance.effectiveAvailableStock(fresh) ?? 0);
        if (nextQty > maxAllowed) {
          nextQty = maxAllowed;
          changed = true;
        }
      }
      if (nextQty <= 0) {
        changed = true;
        continue;
      }
      final prevBase = item.selectedVariation?.price ?? item.product.price;
      final nextBase = nextVar?.price ?? fresh.price;
      final baseChanged = (nextBase - prevBase).abs() >= 0.005;
      if (baseChanged ||
          fresh.name != item.product.name ||
          (freshVar != null &&
              freshVar.combinationLabel != item.selectedVariation?.combinationLabel)) {
        changed = true;
      }
      final updatedPrice = item.isHistoricalSnapshot
          ? item.unitPrice
          : (baseChanged ? (item.unitPrice + (nextBase - prevBase)) : item.unitPrice);

      nextCart.add(
        CartItem(
          product: fresh,
          selectedVariation: nextVar,
          quantity: nextQty,
          customPrice: updatedPrice,
          selectedModifiers: List.from(item.selectedModifiers),
          modifierEntries: List.from(item.modifierEntries),
          comboSelections: List.from(item.comboSelections),
          isHistoricalSnapshot: item.isHistoricalSnapshot,
          historicalFormattedName: item.historicalFormattedName,
          explicitBasePrice: item.isHistoricalSnapshot
              ? item.explicitBasePrice
              : nextBase,
          notes: item.notes,
        ),
      );
    }
    setState(() {
      _cart
        ..clear()
        ..addAll(nextCart);
    });
    return changed;
  }

  Future<void> _submit() async {
    if (_cart.isEmpty) return;

    // The button is grey in this case, so this is a press on a dead control
    // rather than a mistake. Said out loud all the same — a tap that does
    // nothing and says nothing reads as a broken app.
    if (!_hasPendingKitchenWork) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('The kitchen already has everything on this table.'),
          backgroundColor: AppConstants.textDark,
        ),
      );
      return;
    }

    // Terminal-based product synchronization check before Sub-Terminal
    // Kitchen In or Pending Order submission.
    final syncGate = await checkSubTerminalProductSync(context);
    if (!mounted || syncGate == SubTerminalSyncGateResult.cancelled) return;
    if (syncGate == SubTerminalSyncGateResult.synced) {
      final changed = _reconcileCartWithCatalog();
      if (changed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Products synchronized. Cart updated with latest prices/stock — please review and submit again.',
            ),
            backgroundColor: AppConstants.green,
          ),
        );
        return;
      }
      if (_cart.isEmpty) return;
    }

    // Pre-order stock validation for Track-Stock-enabled additions ONLY.
    // Skips calling /api/stocks/validate when all cart items have Track Stock disabled.
    final trackedPayload = StockService.buildTrackedValidationPayload(
      _cart,
      existingSentByScopeKey: _committedScopeQty,
    );
    if (trackedPayload.isNotEmpty) {
      setState(() => _isSubmitting = true);
      final excludeId = widget.existingOrder?['id'] != null
          ? AppConstants.parseInt(widget.existingOrder!['id'])
          : null;
      final validation = await StockService.instance.validateTrackedItems(
        items: trackedPayload,
        excludeOrderId: (excludeId != null && excludeId > 0) ? excludeId : null,
      );
      if (!mounted) return;
      if (!validation.valid) {
        setState(() => _isSubmitting = false);
        await _showOutOfStockDialog(
          validation.message ?? 'Insufficient stock for one or more items.',
          validation.insufficientItems,
        );
        return;
      }
    }

    setState(() => _isSubmitting = true);

    final customer =
        widget.askForCustomer && _customerCtrl.text.trim().isNotEmpty
        ? _customerCtrl.text.trim()
        : null;
    final result = await widget.onSubmit(List.of(_cart), customer);

    if (!mounted) return;
    setState(() => _isSubmitting = false);

    if (result['success'] == true) {
      // Pop with the response so the caller can refresh its own view — the
      // dining screen repaints the table it just seated, for instance.
      Navigator.of(context).pop(result);
    } else if (result['sync_required'] == true) {
      final gate = await checkSubTerminalProductSync(
        context,
        forcePrompt: true,
        pendingCount: int.tryParse('${result['pending_count'] ?? 0}') ?? 0,
        message: result['message']?.toString(),
        pendingProductIds: _parseSyncIds(result['pending_product_ids']),
        pendingModifierIds: _parseSyncIds(result['pending_modifier_ids']),
        pendingModifierSetIds:
            _parseSyncIds(result['pending_modifier_set_ids']),
      );
      if (mounted && gate == SubTerminalSyncGateResult.synced) {
        _reconcileCartWithCatalog();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Products synchronized. Please tap again to submit the order.',
            ),
            backgroundColor: AppConstants.green,
          ),
        );
      }
    } else if (result['register_closed'] == true) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              const Icon(Icons.lock_outline_rounded, color: Color(0xFFD97706)),
              const SizedBox(width: 10),
              Text(
                'Cash Register Closed',
                style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 16).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
              ),
            ],
          ),
          content: Text(
            result['message']?.toString() ??
                'Cash Register is not opened for today. Please open the Cash Register from the Primary Terminal before proceeding with cash sales.',
            style: GoogleFonts.inter(fontSize: 13.5).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.green,
                foregroundColor: Colors.white,
              ),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } else if (StockService.isOutOfStockErrorResult(result)) {
      final rawIns = result['insufficient_items'] as List? ?? const [];
      final ins = rawIns
          .whereType<Map>()
          .map((e) => InsufficientStockItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
      await _showOutOfStockDialog(
        StockService.buildOutOfStockErrorMessage(result),
        ins,
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Could not send order.',
          ),
          backgroundColor: AppConstants.red,
        ),
      );
    }
  }

  Future<void> _showOutOfStockDialog(
    String message,
    List<InsufficientStockItem> items,
  ) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.inventory_2_outlined, color: AppConstants.red),
            const SizedBox(width: 10),
            Text(
              'Insufficient Stock',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 16).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message, style: GoogleFonts.inter(fontSize: 13.5).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil'])),
              if (items.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final it in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      '• ${it.displayName}: Available ${it.availableStock}, Requested ${it.requestedStock}',
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppConstants.red,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.green,
              foregroundColor: Colors.white,
            ),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  int _clampPax(int value) {
    var next = value > 0 ? value : 1;
    if (widget.tablePax > 0 && next > widget.tablePax) {
      next = widget.tablePax;
    }
    if (next < 1) next = 1;
    return next;
  }

  Future<void> _editPax() async {
    final updatedPax = await showDialog<int>(
      context: context,
      builder: (_) => TablePaxSelectionDialog(
        tableName: widget.title,
        floorName: widget.subtitle,
        tablePax: widget.tablePax,
        initialPax: _currentPax,
        isEditing: true,
      ),
    );
    if (updatedPax != null && mounted) {
      final normalized = _clampPax(updatedPax);
      setState(() => _currentPax = normalized);
      widget.onPaxChanged?.call(normalized);
    }
  }

  // ── Build ─────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.textDark,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ),
                if (widget.initialPax != null) ...[
                  const SizedBox(width: 8),
                  InkWell(
                    key: const ValueKey('order_composer_pax_chip'),
                    onTap: _editPax,
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppConstants.greenBorder),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.people_outline,
                            size: 13,
                            color: AppConstants.greenDark,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$_currentPax Pax',
                            style: GoogleFonts.inter(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppConstants.greenDark,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                          const SizedBox(width: 3),
                          const Icon(
                            Icons.edit_outlined,
                            size: 11,
                            color: AppConstants.greenDark,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            Text(
              widget.subtitle,
              style: GoogleFonts.inter(
                fontSize: 11.5,
                color: AppConstants.textLight,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
        // Same button, same corner, on every screen the catalogue reaches.
        actions: const [RefreshProductsButton()],
      ),
      body: Column(
        children: [
          _buildSearch(),
          if (_categories.isNotEmpty) _buildCategoryChips(),
          Expanded(child: _buildProductGrid()),
        ],
      ),
      bottomNavigationBar: _buildCartBar(),
    );
  }

  Widget _buildSearch() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onChanged: _onSearchChanged,
              onSubmitted: (value) {
                final match = _catalog.findScanMatchByCode(value);
                if (match != null) {
                  _searchCtrl.clear();
                  _onSearchChanged('');
                  _onProductTapped(
                    match.product,
                    preselectedVariation: match.matchedVariation,
                  );
                }
              },
              decoration: InputDecoration(
                hintText: 'Search products or scan SKU/barcode…',
                hintStyle: GoogleFonts.inter(
                  fontSize: 14,
                  color: AppConstants.textLight,
                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: AppConstants.textLight,
                ),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: AppConstants.textLight,
                        onPressed: () => setState(_searchCtrl.clear),
                      ),
                filled: true,
                fillColor: AppConstants.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 13),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: const BorderSide(
                    color: AppConstants.green,
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _buildLayoutModeToggle(),
        ],
      ),
    );
  }

  Widget _buildLayoutModeToggle() {
    final isGrid = _layoutPref.isGrid;
    return Container(
      height: 46,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _layoutToggleIconButton(
            key: const Key('menu_layout_grid_btn'),
            icon: Icons.grid_view_rounded,
            tooltip: 'Grid View',
            selected: isGrid,
            onTap: () => _layoutPref.setMode(MenuLayoutMode.grid),
          ),
          _layoutToggleIconButton(
            key: const Key('menu_layout_list_btn'),
            icon: Icons.view_list_rounded,
            tooltip: 'List View',
            selected: !isGrid,
            onTap: () => _layoutPref.setMode(MenuLayoutMode.list),
          ),
        ],
      ),
    );
  }

  Widget _layoutToggleIconButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 36,
          height: 38,
          decoration: BoxDecoration(
            color: selected ? AppConstants.greenLight : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 19,
            color: selected ? AppConstants.greenDark : AppConstants.textLight,
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryChips() {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        itemCount: _categories.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 7),
        itemBuilder: (_, index) {
          if (index == 0) {
            return _categoryChip('All', null, _selectedCategoryId == null);
          }
          final category = _categories[index - 1];
          return _categoryChip(
            category.name,
            category.id,
            _selectedCategoryId == category.id,
          );
        },
      ),
    );
  }

  Widget _categoryChip(String label, int? id, bool selected) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _selectedCategoryId = id),
      showCheckmark: false,
      labelStyle: GoogleFonts.inter(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: selected ? Colors.white : AppConstants.textMedium,
      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
      backgroundColor: AppConstants.surface,
      selectedColor: AppConstants.green,
      side: BorderSide(
        color: selected ? AppConstants.green : const Color(0xFFE5E7EB),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
    );
  }

  Widget _buildProductGrid() {
    // Only a genuinely empty screen gets the spinner. A Refresh running over a
    // catalogue that is already here leaves the menu up and shows its progress
    // in the app bar button instead.
    if (_catalog.isInitialLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppConstants.green),
      );
    }

    final products = _products;
    if (products.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.inventory_2_outlined,
              size: 38,
              color: AppConstants.textLight,
            ),
            const SizedBox(height: 12),
            Text(
              'No products found',
              style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
            const SizedBox(height: 5),
            Text(
              // An empty catalogue plus an error is a load that failed, not a
              // shop with nothing to sell — and the two send a waiter looking
              // for different problems.
              _catalog.products.isEmpty && _catalog.lastError != null
                  ? 'Could not load products. Tap ↻ to try again.'
                  : _searchCtrl.text.isEmpty
                      ? 'Nothing is active in this category.'
                      : 'Nothing matches "${_searchCtrl.text.trim()}".',
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.textMedium,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ],
        ),
      );
    }

    if (_layoutPref.isList) {
      return ListView.separated(
        key: const Key('product_list_view'),
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
        itemCount: products.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, index) => _buildProductListTile(products[index]),
      );
    }

    return GridView.builder(
      key: const Key('product_grid_view'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 0.78,
      ),
      itemCount: products.length,
      itemBuilder: (_, index) => _buildProductCard(products[index]),
    );
  }

  Widget _buildProductListTile(ProductModel product) {
    final quantity = _quantityOf(product);
    final isCombo = product.isCombo && product.comboItems.isNotEmpty;
    final hasModifierSets =
        _catalog.getModifierSetsForProduct(product).isNotEmpty;
    final isModifier =
        hasModifierSets || (product.isModifier && product.modifiers.isNotEmpty);

    return OutOfStockOverlay(
      isOutOfStock: StockStore.instance.isProductOutOfStock(product),
      compact: true,
      child: Container(
        decoration: BoxDecoration(
          color: AppConstants.surface,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: quantity > 0
                ? AppConstants.green
                : const Color(0xFFE5E7EB),
            width: quantity > 0 ? 1.6 : 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          child: InkWell(
            onTap: () => _onProductTapped(product),
            borderRadius: BorderRadius.circular(13),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  SizedBox(
                    width: 64,
                    height: 64,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: _buildProductImage(product),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                product.name,
                                style: GoogleFonts.inter(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: AppConstants.textDark,
                                ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (isCombo || isModifier || product.hasVariationOptions) ...[
                              const SizedBox(width: 6),
                              _buildTypeBadge(
                                isCombo,
                                isVariation: product.hasVariationOptions,
                                variationCount: product.variations.length,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    product.hasVariationOptions
                                        ? (product.minVariationPrice == product.maxVariationPrice
                                            ? AppConstants.money(product.minVariationPrice)
                                            : 'From ${AppConstants.money(product.minVariationPrice)}')
                                        : AppConstants.money(product.price),
                                    style: GoogleFonts.inter(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: AppConstants.green,
                                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                  ),
                                  if (isModifier) _buildCustomizeLabel(),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _qtyButton(
                                  Icons.remove_rounded,
                                  quantity > 0
                                      ? () => _decrementProduct(product)
                                      : null,
                                ),
                                SizedBox(
                                  width: 28,
                                  child: Text(
                                    '$quantity',
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.inter(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: quantity > 0
                                          ? AppConstants.textDark
                                          : AppConstants.textLight,
                                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                                  ),
                                ),
                                _qtyButton(
                                  Icons.add_rounded,
                                  product.isSellable
                                      ? () => _onProductTapped(product)
                                      : null,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProductCard(ProductModel product) {
    final quantity = _quantityOf(product);
    final isCombo = product.isCombo && product.comboItems.isNotEmpty;
    final hasModifierSets =
        _catalog.getModifierSetsForProduct(product).isNotEmpty;
    final isModifier =
        hasModifierSets || (product.isModifier && product.modifiers.isNotEmpty);

    return OutOfStockOverlay(
      isOutOfStock: StockStore.instance.isProductOutOfStock(product),
      compact: true,
      child: InkWell(
        onTap: () => _onProductTapped(product),
        borderRadius: BorderRadius.circular(13),
        child: Container(
          decoration: BoxDecoration(
            color: AppConstants.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: quantity > 0
                  ? AppConstants.green
                  : const Color(0xFFE5E7EB),
              width: quantity > 0 ? 1.7 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(12),
                      ),
                      child: _buildProductImage(product),
                    ),
                    if (isCombo)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _buildComboContents(product),
                      ),
                    if (isCombo || isModifier || product.hasVariationOptions)
                      Positioned(
                        top: 5,
                        left: 5,
                        child: _buildTypeBadge(
                          isCombo,
                          isVariation: product.hasVariationOptions,
                          variationCount: product.variations.length,
                        ),
                      ),
                    if (quantity > 0)
                      Positioned(
                        top: 5,
                        right: 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: AppConstants.green,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$quantity',
                            style: GoogleFonts.inter(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(7, 6, 7, 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      product.name,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppConstants.textDark,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          flex: 3,
                          child: Text(
                            product.hasVariationOptions
                                ? (product.minVariationPrice == product.maxVariationPrice
                                    ? AppConstants.money(product.minVariationPrice)
                                    : 'From ${AppConstants.money(product.minVariationPrice)}')
                                : AppConstants.money(product.price),
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: AppConstants.green,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isModifier) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            flex: 4,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: _buildCustomizeLabel(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTypeBadge(
    bool isCombo, {
    bool isVariation = false,
    int variationCount = 0,
  }) {
    final Color bg = isCombo
        ? AppConstants.amber
        : isVariation
            ? const Color(0xFF7C3AED)
            : AppConstants.violet;
    final String label = isCombo
        ? 'Combo'
        : isVariation
            ? '${variationCount > 0 ? '$variationCount ' : ''}Vars'
            : 'Modifier';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 8.5,
          fontWeight: FontWeight.w800,
          color: Colors.white,
          letterSpacing: 0.2,
        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
      ),
    );
  }

  Widget _buildCustomizeLabel() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: AppConstants.violetLight,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppConstants.violet.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.tune_rounded, size: 9, color: AppConstants.violet),
          const SizedBox(width: 2),
          Text(
            'Customize',
            style: GoogleFonts.inter(
              fontSize: 8.5,
              fontWeight: FontWeight.w800,
              color: AppConstants.violet,
            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
          ),
        ],
      ),
    );
  }

  /// The bundled items, listed over the bottom of the combo's image.
  Widget _buildComboContents(ProductModel product) {
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 5, 7, 5),
      decoration: BoxDecoration(
        // Scrim rather than a flat fill, so the names stay readable whatever
        // the product photo happens to be.
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.0),
            Colors.black.withValues(alpha: 0.62),
          ],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Two names plus a count: a long bundle would otherwise cover the
          // whole tile.
          ...product.comboItems
              .take(2)
              .map(
                (item) => Text(
                  '> ${item.name}',
                  style: GoogleFonts.inter(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          if (product.comboItems.length > 2)
            Text(
              '+${product.comboItems.length - 2} more',
              style: GoogleFonts.inter(
                fontSize: 9,
                fontWeight: FontWeight.w600,
                color: Colors.white.withValues(alpha: 0.85),
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
        ],
      ),
    );
  }

  Widget _buildProductImage(ProductModel product) {
    return ProductImage(
      product: product,
      fit: BoxFit.cover,
      fallback: Container(
        color: AppConstants.background,
        child: Icon(
          product.isCombo ? Icons.layers_rounded : Icons.fastfood_rounded,
          size: 30,
          color: AppConstants.textLight,
        ),
      ),
    );
  }

  Widget _buildCartBar() {
    if (_cart.isEmpty) return const SizedBox.shrink();

    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        decoration: BoxDecoration(
          color: AppConstants.surface,
          border: const Border(top: BorderSide(color: Color(0xFFE5E7EB))),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 14,
              offset: const Offset(0, -3),
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: _openCartSheet,
                borderRadius: BorderRadius.circular(9),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            '$_itemCount ${_itemCount == 1 ? "item" : "items"}',
                            style: GoogleFonts.inter(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppConstants.textMedium,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.keyboard_arrow_up_rounded,
                            size: 17,
                            color: AppConstants.textMedium,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _pricing.hasProductWiseTax
                                  ? '· Mixed Tax (${formatTaxPercentLabel(_pricing.taxPercentage)}%)'
                                  : (_pricing.hasTaxGroup
                                      ? '· ${_pricing.taxGroupName} (${formatTaxPercentLabel(_pricing.taxPercentage)}%)'
                                      : '· Tax ${formatTaxPercentLabel(_pricing.taxPercentage)}%'),
                              style: GoogleFonts.inter(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: (_pricing.hasTaxGroup ||
                                        _pricing.hasProductWiseTax)
                                    ? AppConstants.greenDark
                                    : AppConstants.textLight,
                              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        AppConstants.money(_grandTotal),
                        style: GoogleFonts.inter(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.textDark,
                          letterSpacing: -0.4,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            // Orange when the kitchen is owed something — a dish added, a
            // quantity changed either way, a line taken off — and grey when it
            // is not. Same reading as the Kitchen In button on the counter's
            // POS, because it is the same question: does the kitchen's copy of
            // this table match what is on screen?
            ElevatedButton(
              onPressed: _isSubmitting ? null : _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: !widget.kitchenInStyling
                    ? AppConstants.green
                    : _hasPendingKitchenWork
                        ? AppConstants.orange
                        : AppConstants.textLight,
                foregroundColor: Colors.white,
                disabledBackgroundColor: (widget.kitchenInStyling
                        ? AppConstants.orange
                        : AppConstants.green)
                    .withValues(alpha: 0.5),
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 15,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              child: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      widget.submitLabel,
                      style: GoogleFonts.inter(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _openCartSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        // The sheet edits the same cart the page behind it shows, so both have
        // to repaint: setModalState redraws the sheet, setState the page.
        builder: (sheetContext, setModalState) {
          void update(VoidCallback action) {
            setModalState(action);
            setState(() {});
          }

          return _buildCartSheet(sheetContext, update);
        },
      ),
    );
  }

  Widget _buildCartSheet(
    BuildContext sheetContext,
    void Function(VoidCallback) update,
  ) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(sheetContext).size.height * 0.78,
      ),
      decoration: const BoxDecoration(
        color: AppConstants.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: AppConstants.borderMedium,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 2, 18, 10),
            child: Row(
              children: [
                Text(
                  'Order',
                  style: GoogleFonts.inter(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.textDark,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
                const Spacer(),
                Text(
                  '$_itemCount ${_itemCount == 1 ? "item" : "items"}',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: AppConstants.textMedium,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: AppConstants.border),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: _cart.length,
              separatorBuilder: (_, _) => const Divider(
                height: 1,
                indent: 18,
                endIndent: 18,
                color: AppConstants.border,
              ),
              itemBuilder: (_, index) {
                final item = _cart[index];
                return _buildCartLine(item, update, sheetContext);
              },
            ),
          ),
          const Divider(height: 1, color: AppConstants.border),
          if (widget.askForCustomer)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
              child: TextField(
                controller: _customerCtrl,
                decoration: InputDecoration(
                  labelText: 'Customer name (optional)',
                  labelStyle: GoogleFonts.inter(
                    fontSize: 13,
                    color: AppConstants.textMedium,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
            child: Builder(
              builder: (_) {
                final pricing = _pricing;
                return Column(
                  children: [
                    _totalRow('Subtotal', pricing.subtotal),
                    const SizedBox(height: 5),
                    CartTaxSummaryRow(pricing: pricing),
                    if (pricing.hasRoundOff) ...[
                      const SizedBox(height: 5),
                      _totalRow('Total', pricing.originalAmount),
                      const SizedBox(height: 5),
                      _roundOffRow(
                        'Round-Off (${pricing.roundOffType})',
                        pricing.roundOffAmount,
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 9),
                        child: Divider(height: 1, color: AppConstants.border),
                      ),
                      _totalRow(
                        'Payable Amount',
                        pricing.payableAmount,
                        emphasise: true,
                      ),
                    ] else ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 9),
                        child: Divider(height: 1, color: AppConstants.border),
                      ),
                      _totalRow('Total', pricing.grandTotal, emphasise: true),
                    ],
                  ],
                );
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: _isSubmitting
                      ? null
                      : () {
                          Navigator.of(sheetContext).pop();
                          _submit();
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  child: Text(
                    widget.submitLabel,
                    style: GoogleFonts.inter(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editCartItemNote(
    CartItem item,
    void Function(VoidCallback) update,
  ) async {
    final saved = await showItemNoteDialog(
      context,
      productName: item.product.name,
      initialNote: item.notes,
    );
    if (saved == null || !mounted) return;
    final clean = normalizeItemNote(saved);
    update(() {
      item.notes = clean;
    });
    setState(() {});
  }

  Future<void> _viewCartItemNote(
    CartItem item,
    void Function(VoidCallback) update,
  ) async {
    final current = normalizeItemNote(item.notes);
    if (current == null) {
      await _editCartItemNote(item, update);
      return;
    }
    final shouldEdit = await showItemNoteViewDialog(
      context,
      productName: item.product.name,
      note: current,
    );
    if (shouldEdit == true && mounted) {
      await _editCartItemNote(item, update);
    }
  }

  Widget _buildCartLine(
    CartItem item,
    void Function(VoidCallback) update,
    BuildContext sheetContext,
  ) {
    final cleanNote = normalizeItemNote(item.notes);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () => _editCartItemNote(item, update),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.product.name,
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppConstants.textDark,
                            ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (cleanNote != null) ...[
                          const SizedBox(width: 5),
                          InkWell(
                            onTap: () => _viewCartItemNote(item, update),
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFEF3C7),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: const Color(0xFFFCD34D),
                                ),
                              ),
                              child: const Icon(
                                Icons.sticky_note_2_rounded,
                                size: 13,
                                color: Color(0xFFD97706),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  AppConstants.money(item.unitPrice),
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: AppConstants.textLight,
                  ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                ),

                CartCustomizationLinesView(item: item),
                if (cleanNote != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: ItemNoteChip(
                      note: cleanNote,
                      compact: true,
                      onTap: () => _viewCartItemNote(item, update),
                    ),
                  ),
                if (item.selectedVariation != null &&
                    item.selectedVariation!.displayLabel.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF3E8FF),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: const Color(0xFFD8B4FE)),
                      ),
                      child: Text(
                        '${item.selectedVariation!.displayLabel}${item.selectedVariation!.sku.isNotEmpty ? ' · ${item.selectedVariation!.sku}' : ''}',
                        style: GoogleFonts.inter(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF6B21A8),
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ),
                  ),
                if (_productBasedTaxEnabled && item.product.productTaxEnabled)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppConstants.greenLight,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: AppConstants.greenBorder),
                      ),
                      child: Text(
                        'Product Tax: ${item.product.productTaxBadgeLabel}',
                        style: GoogleFonts.inter(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppConstants.greenDark,
                        ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _qtyButton(Icons.remove_rounded, () {
            update(() {
              item.quantity--;
              if (item.quantity <= 0) _cart.remove(item);
            });
            // Emptying the cart from inside the sheet leaves nothing to show,
            // so the sheet closes rather than sitting there blank.
            if (_cart.isEmpty) Navigator.of(sheetContext).pop();
          }),
          SizedBox(
            width: 34,
            child: Text(
              '${item.quantity}',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
          _qtyButton(Icons.add_rounded, () {
            final selVar = item.selectedVariation;
            if (selVar != null) {
              if (selVar.trackStock) {
                final key = StockService.scopeKey(
                  item.product.id,
                  variationId: selVar.id,
                );
                final committed = _committedScopeQty[key] ?? 0;
                final remaining = StockStore.instance.effectiveAvailableStock(
                      item.product,
                      variation: selVar,
                    ) ??
                    0;
                if (_variationQuantityOf(item.product.id, selVar.id) >=
                    committed + remaining) {
                  ScaffoldMessenger.of(sheetContext).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Only $remaining available in stock for ${item.product.name} (${selVar.displayLabel})',
                      ),
                      backgroundColor: AppConstants.red,
                    ),
                  );
                  return;
                }
              }
            } else if (item.product.trackStock) {
              final key = StockService.scopeKey(item.product.id);
              final committed = _committedScopeQty[key] ?? 0;
              final remaining =
                  StockStore.instance.effectiveAvailableStock(item.product) ?? 0;
              if (_quantityOf(item.product) >= committed + remaining) {
                ScaffoldMessenger.of(sheetContext).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Only $remaining available in stock for ${item.product.name}',
                    ),
                    backgroundColor: AppConstants.red,
                  ),
                );
                return;
              }
            }
            update(() => item.quantity++);
          }),
          SizedBox(
            width: 74,
            child: Text(
              AppConstants.money(item.lineTotal),
              textAlign: TextAlign.right,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppConstants.textDark,
              ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
            ),
          ),
        ],
      ),
    );
  }

  /// A null [onTap] renders the button greyed and inert — used for "minus" at
  /// zero, where the alternative is a button that looks live but does nothing.
  Widget _qtyButton(IconData icon, VoidCallback? onTap) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: AppConstants.background,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE5E7EB)),
        ),
        child: Icon(
          icon,
          size: 16,
          color: enabled ? AppConstants.textDark : AppConstants.textLight,
        ),
      ),
    );
  }

  Widget _roundOffRow(String label, double amount) {
    final isPositive = amount > 0;
    final formatted = isPositive
        ? '+${AppConstants.money(amount)}'
        : '-${AppConstants.money(amount.abs())}';
    final amountColor = isPositive ? AppConstants.greenDark : AppConstants.red;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AppConstants.textMedium,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
        Text(
          formatted,
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: amountColor,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
      ],
    );
  }

  Widget _totalRow(String label, double value, {bool emphasise = false}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: GoogleFonts.inter(
            fontSize: emphasise ? 15 : 13,
            fontWeight: emphasise ? FontWeight.w800 : FontWeight.w500,
            color: emphasise ? AppConstants.textDark : AppConstants.textMedium,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
        Text(
          AppConstants.money(value),
          style: GoogleFonts.inter(
            fontSize: emphasise ? 17 : 13,
            fontWeight: emphasise ? FontWeight.w800 : FontWeight.w600,
            color: emphasise ? AppConstants.green : AppConstants.textDark,
          ).copyWith(fontFamilyFallback: const ['Inter', 'NotoSansTamil']),
        ),
      ],
    );
  }
}
