import '../constants/app_constants.dart';

// ══════════════════════════════════════════════════════
//  KITCHEN DELTA
//
//  What the kitchen still has to be told about a table, worked out by
//  subtracting what it already knows from what has been ordered.
//
//  Mirrors `lib/utils/kitchen_delta.dart` in the tablet POS. The two apps write
//  to the same order and read the same kitchen state, so they have to key lines
//  identically — a handheld that computed a different identity for the same
//  dish would make the counter's next Kitchen In reprint a round the kitchen
//  already has.
//
//  The handheld never prints: the Primary terminal owns the printers, and it
//  works out and prints this same delta when the order broadcast reaches it.
//  What this is for here is the Kitchen In button — telling the waiter whether
//  there is anything left to send.
// ══════════════════════════════════════════════════════

/// Identity of one kitchen line — see the tablet POS's `kitchenItemKey`, which
/// this must match character for character, and `itemKeyFor` in the backend's
/// orderController.js, which hashes the same string.
String kitchenItemKey(
  int? productId,
  String formattedName,
  double price, {
  String? notes,
}) {
  final cleanName = formattedName.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final cleanNotes = (notes ?? '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  final base = '${productId ?? 0}|$cleanName|${price.toStringAsFixed(2)}';
  return cleanNotes.isNotEmpty ? '$base|note:$cleanNotes' : base;
}

/// Quantities the kitchen has been told about, from the `kitchen_sent_items`
/// the orders API attaches to an order.
Map<String, int> kitchenSentFromOrder(Map<String, dynamic> order) {
  final raw = order['kitchen_sent_items'];
  if (raw is! List) return {};

  final out = <String, int>{};
  for (final entry in raw) {
    if (entry is! Map) continue;
    final line = Map<String, dynamic>.from(entry);

    final productId = line['product_id'] == null
        ? null
        : AppConstants.parseInt(line['product_id']);
    final name = line['product_name']?.toString() ?? 'Product';
    final rawNotes = line['notes']?.toString().trim();
    final price = AppConstants.parseDouble(line['price']);
    final quantity = AppConstants.parseInt(line['quantity']);

    final key = kitchenItemKey(
      productId,
      name,
      price,
      notes: (rawNotes != null && rawNotes.isNotEmpty) ? rawNotes : null,
    );
    out[key] = (out[key] ?? 0) + quantity;
  }
  return out;
}

/// Whether a cart holds anything the kitchen has not been told about.
///
/// True for a dish added, a quantity moved in either direction, and a line
/// deleted. False once the two states match — including after a change is
/// made and undone, which is why this is a comparison rather than an
/// "edited since" flag.
bool hasPendingKitchenChanges(
  Map<String, int> currentQuantities,
  Map<String, int> sentQuantities,
) {
  for (final entry in currentQuantities.entries) {
    if (entry.value > (sentQuantities[entry.key] ?? 0)) return true;
  }
  for (final entry in sentQuantities.entries) {
    if (entry.value > (currentQuantities[entry.key] ?? 0)) return true;
  }
  return false;
}
