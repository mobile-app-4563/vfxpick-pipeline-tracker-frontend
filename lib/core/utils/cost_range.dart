/// Client Approved Cost filter: an inclusive min / max within one currency.
///
/// The column is free text, so the backend reads the amount out of each cell
/// (`production/grid_filters.py`) and skips cells that hold no single amount.
library;

/// Currency choice that selects rows without a currency.
const String blankCurrency = 'Blank';

/// A typed bound as a number ("1,200.50" is 1200.5), or null.
double? parseCostBound(String text) {
  final value = double.tryParse(text.trim().replaceAll(',', ''));
  return value == null || !value.isFinite ? null : value;
}

/// Why the range can't be applied, or null when it is fine (or empty).
String? costRangeError(String min, String max, String? currency) {
  final hasMin = min.trim().isNotEmpty;
  final hasMax = max.trim().isNotEmpty;
  if (!hasMin && !hasMax) return null;
  final low = parseCostBound(min);
  final high = parseCostBound(max);
  if (hasMin && low == null) return 'Minimum cost must be a number.';
  if (hasMax && high == null) return 'Maximum cost must be a number.';
  if (low != null && high != null && low > high) {
    return 'Minimum cost cannot be greater than maximum cost.';
  }
  if (currency == null || currency.trim().isEmpty) {
    return 'Choose a currency: costs in different currencies are not compared.';
  }
  return null;
}

/// The `cost` part of the grid's `filters` parameter, or null without a bound.
Map<String, String>? costFilterPayload(
  String min,
  String max,
  String? currency,
) {
  final low = min.trim();
  final high = max.trim();
  if (low.isEmpty && high.isEmpty) return null;
  return {
    if (low.isNotEmpty) 'min': low,
    if (high.isNotEmpty) 'max': high,
    'currency': currency ?? '',
  };
}

/// "USD 100 – 500", "USD ≥ 100", "No currency ≤ 500".
String costRangeLabel(Map<dynamic, dynamic> cost) {
  final raw = (cost['currency'] ?? '').toString();
  final currency = raw == blankCurrency ? 'No currency' : raw;
  final min = cost['min'];
  final max = cost['max'];
  if (min != null && max != null) return '$currency $min – $max';
  return min != null ? '$currency ≥ $min' : '$currency ≤ $max';
}
