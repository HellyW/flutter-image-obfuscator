import 'package:material_ui/material_ui.dart';

/// Design tokens for the modernised UI.
///
/// One visual language across platforms: an ambient gradient backdrop,
/// liquid-glass controls floating above scrolling content (real
/// UIGlassEffect on iOS 26+, frosted fallback elsewhere), and clean solid
/// surfaces for the images themselves. A single cyan-to-violet accent
/// family, consistent radii / spacing / type scale, light and dark.
abstract final class AppTokens {
  /// Primary accent (cyan-teal) and its gradient partner (violet).
  static const accent = Color(0xFF0097B7);
  static const accentBright = Color(0xFF00C2D8);
  static const accentViolet = Color(0xFF6C5CE7);
  static const accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accentBright, accent, accentViolet],
  );

  static const radiusStage = 28.0;
  static const radiusCard = 24.0;
  static const radiusControl = 18.0;
  static const radiusChip = 999.0;

  static const spaceXs = 4.0;
  static const spaceSm = 8.0;
  static const spaceMd = 12.0;
  static const spaceLg = 16.0;
  static const spaceXl = 24.0;
  static const spaceXxl = 32.0;

  /// Horizontal page inset; content is centred with a max width on
  /// tablets / wide windows.
  static const pageInset = 20.0;
  static const contentMaxWidth = 720.0;

  static const motionFast = Duration(milliseconds: 180);
  static const motionNormal = Duration(milliseconds: 320);
  static const motionCurve = Curves.easeOutCubic;
}

/// Brightness-aware surface colours that sit above the ambient backdrop.
abstract final class AppColors {
  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  /// Clean solid surface for content (image stage, result cards).
  static Color surface(BuildContext context) => isDark(context)
      ? const Color(0xFF171B24).withValues(alpha: 0.92)
      : Colors.white.withValues(alpha: 0.88);

  static Color surfaceMuted(BuildContext context) => isDark(context)
      ? const Color(0xFF1F2531).withValues(alpha: 0.9)
      : const Color(0xFFF4F6FA).withValues(alpha: 0.92);

  static Color hairline(BuildContext context) => isDark(context)
      ? Colors.white.withValues(alpha: 0.09)
      : const Color(0xFF0B1220).withValues(alpha: 0.07);

  static Color label(BuildContext context) =>
      isDark(context) ? const Color(0xFFF5F7FA) : const Color(0xFF10151F);

  static Color secondaryLabel(BuildContext context) =>
      isDark(context) ? const Color(0xFF9AA6B8) : const Color(0xFF5B6B82);

  static List<BoxShadow> softShadow(BuildContext context) => [
    BoxShadow(
      color: isDark(context)
          ? Colors.black.withValues(alpha: 0.35)
          : const Color(0xFF1B2A4A).withValues(alpha: 0.10),
      blurRadius: 28,
      offset: const Offset(0, 10),
    ),
  ];
}

ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: AppTokens.accent,
        brightness: brightness,
      ).copyWith(
        primary: dark ? AppTokens.accentBright : AppTokens.accent,
        surface: dark ? const Color(0xFF0B0E14) : const Color(0xFFF2F4F8),
        onSurface: dark ? const Color(0xFFF5F7FA) : const Color(0xFF10151F),
        onSurfaceVariant: dark
            ? const Color(0xFF9AA6B8)
            : const Color(0xFF5B6B82),
      );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    visualDensity: VisualDensity.standard,
  );

  final textTheme = base.textTheme.copyWith(
    displaySmall: base.textTheme.displaySmall?.copyWith(
      fontSize: 34,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.6,
      color: scheme.onSurface,
    ),
    headlineSmall: base.textTheme.headlineSmall?.copyWith(
      fontSize: 22,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.3,
      color: scheme.onSurface,
    ),
    titleMedium: base.textTheme.titleMedium?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      color: scheme.onSurface,
    ),
    titleSmall: base.textTheme.titleSmall?.copyWith(
      fontSize: 14.5,
      fontWeight: FontWeight.w600,
      color: scheme.onSurface,
    ),
    bodyMedium: base.textTheme.bodyMedium?.copyWith(
      fontSize: 15,
      height: 1.45,
      color: scheme.onSurface,
    ),
    bodySmall: base.textTheme.bodySmall?.copyWith(
      fontSize: 13,
      height: 1.45,
      color: scheme.onSurfaceVariant,
    ),
    labelLarge: base.textTheme.labelLarge?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
      color: scheme.onSurfaceVariant,
    ),
  );

  return base.copyWith(
    textTheme: textTheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: dark
          ? const Color(0xFF171B24)
          : Colors.white.withValues(alpha: 0.9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        side: BorderSide(
          color: dark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0xFF0B1220).withValues(alpha: 0.06),
        ),
      ),
      margin: EdgeInsets.zero,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      errorBorder: InputBorder.none,
      focusedErrorBorder: InputBorder.none,
      hintStyle: TextStyle(color: scheme.onSurfaceVariant),
      helperStyle: textTheme.bodySmall,
      contentPadding: EdgeInsets.zero,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF232A38) : const Color(0xFF141A26),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
    ),
    dividerTheme: DividerThemeData(
      color: dark
          ? Colors.white.withValues(alpha: 0.08)
          : const Color(0xFF0B1220).withValues(alpha: 0.07),
      space: 1,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.primary.withValues(alpha: 0.16),
      circularTrackColor: scheme.primary.withValues(alpha: 0.16),
    ),
  );
}
