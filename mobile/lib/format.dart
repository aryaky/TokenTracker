import 'dart:math' as math;

String formatTokens(int n) {
  if (n < 10000) return n.toString();
  if (n < 1000000) {
    final k = n / 1000;
    return k >= 100 ? '${k.round()}K' : '${(k * 10).round() / 10}K';
  }
  if (n < 1000000000) {
    final m = n / 1000000;
    return m >= 100 ? '${m.round()}M' : '${(m * 10).round() / 10}M';
  }
  final b = n / 1000000000;
  return '${(b * 10).round() / 10}B';
}

String formatCost(double? usd) {
  if (usd == null) return '—';
  if (usd >= 1000) return '\$${(usd / 1000 * 10).round() / 10}k';
  if (usd >= 1) return '\$${usd.toStringAsFixed(usd >= 100 ? 0 : 2)}';
  return '\$${usd.toStringAsFixed(2)}';
}

/// Clamp big-metric font so it never clips at 360px (DESIGN.md).
double bigMetricFontSize(double maxWidth, int textLength) {
  const max = 40.0, min = 22.0;
  final perChar = maxWidth / math.max(textLength, 1);
  return (perChar * 1.7).clamp(min, max).toDouble();
}
