import 'package:flutter/material.dart';

/// TokenTracker design system port (see repo DESIGN.md):
/// green-tinted neutrals, emerald brand accent, dark by default,
/// never pure #000/#fff.
class TTColors {
  static const Color brand = Color(0xFF059669);
  static const Color brandLight = Color(0xFF10B981);
  static const Color brandDark = Color(0xFF047857);
  static const Color success = Color(0xFF10B981);
  static const Color warning = Color(0xFFF59E0B);
  static const Color error = Color(0xFFEF4444);
  static const Color baseBlack = Color(0xFF0A0A0A);
  static const Color baseWhite = Color(0xFFFAFAFA);

  /// Heatmap levels 0..4 (matches the edge's level buckets).
  static const List<Color> heatLevels = [
    Color(0xFF1A211E), // empty, green-tinted neutral
    Color(0xFF064E3B),
    Color(0xFF047857),
    Color(0xFF059669),
    Color(0xFF34D399),
  ];
}

ThemeData buildTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: isDark ? TTColors.brandLight : TTColors.brand,
    onPrimary: TTColors.baseWhite,
    secondary: TTColors.brandDark,
    onSecondary: TTColors.baseWhite,
    surface: isDark ? const Color(0xFF101413) : TTColors.baseWhite,
    onSurface: isDark ? const Color(0xFFE7EBE9) : const Color(0xFF1C2420),
    error: TTColors.error,
    onError: TTColors.baseWhite,
    // Error banner container (refresh-failure strip). The hand-built scheme
    // has no default that adapts to brightness, so define both.
    errorContainer: isDark ? const Color(0xFF3B1D1D) : const Color(0xFFFDE7E7),
    onErrorContainer: isDark ? const Color(0xFFF2C4C4) : const Color(0xFF7A1F1F),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 1,
      color: isDark ? const Color(0xFF161B19) : TTColors.baseWhite,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isDark ? const Color(0xFF26302B) : const Color(0xFFE3E8E5),
        ),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: (isDark ? TTColors.brandDark : TTColors.brand)
          .withValues(alpha: 0.18),
      labelTextStyle: WidgetStateProperty.all(
        TextStyle(fontSize: 12, color: scheme.onSurface),
      ),
    ),
  );
}

/// Tabular figures for every numeric run, per DESIGN.md.
class TTNumber extends StatelessWidget {
  const TTNumber(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final base = style ?? const TextStyle();
    return Text(
      text,
      style: base.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
        fontFamily: 'monospace',
        fontFamilyFallback: const ['Menlo', 'SF Mono', 'Roboto Mono'],
      ),
    );
  }
}
