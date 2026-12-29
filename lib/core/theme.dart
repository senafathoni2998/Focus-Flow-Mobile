import 'package:flutter/material.dart';

/// The colours of the web (`palette.ts`), by hand: what Material would derive from
/// a seed is something else.
///
/// `primary` is the colour of primary TEXT and icons, which is not the same in the
/// light and in the dark. What is filled, under white, is [AppColors.fill] in both.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.fill,
    required this.onFill,
    required this.success,
    required this.onSuccess,
    required this.warning,
  });

  final Color fill;
  final Color onFill;
  final Color success;
  final Color onSuccess;
  final Color warning;

  static const AppColors light = AppColors(
    fill: Color(0xFF0277B3),
    onFill: Color(0xFFFFFFFF),
    success: Color(0xFF15803D),
    onSuccess: Color(0xFFFFFFFF),
    warning: Color(0xFFB45309),
  );

  static const AppColors dark = AppColors(
    fill: Color(0xFF0277B3),
    onFill: Color(0xFFFFFFFF),
    success: Color(0xFF4ADE80),
    onSuccess: Color(0xFF061B26),
    warning: Color(0xFFFBBF24),
  );

  static AppColors of(BuildContext context) =>
      Theme.of(context).extension<AppColors>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(AppColors? other, double t) => t < 0.5 || other == null ? this : other;
}

/// Material 3 theme. Light + dark.
///
/// Intentionally avoids version-fragile APIs (color alpha helpers whose names
/// changed across Flutter releases, and the CardTheme/CardThemeData migration)
/// so this compiles cleanly on a broad range of recent Flutter SDKs. Cards are
/// styled per-widget instead of via a global card theme.
class AppTheme {
  static const ColorScheme _light = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF03649A),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFE0F2FE),
    onPrimaryContainer: Color(0xFF082F49),
    secondary: Color(0xFF456072),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFE0F2FE),
    onSecondaryContainer: Color(0xFF03649A),
    tertiary: Color(0xFF2C4B5F),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFE8F1F7),
    onTertiaryContainer: Color(0xFF082F49),
    error: Color(0xFFB91C1C),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF991B1B),
    // The page, the cards on it, and the soft fill of fields and tracks.
    surface: Color(0xFFF2F8FC),
    onSurface: Color(0xFF082F49),
    onSurfaceVariant: Color(0xFF456072),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFFFFFFF),
    surfaceContainer: Color(0xFFFFFFFF),
    surfaceContainerHigh: Color(0xFFFFFFFF),
    surfaceContainerHighest: Color(0xFFE8F1F7),
    outline: Color(0xFF4E6878),
    outlineVariant: Color(0xFFD3E2EB),
    inverseSurface: Color(0xFF082F49),
    onInverseSurface: Color(0xFFF2F8FC),
    inversePrimary: Color(0xFF6BCDFA),
    surfaceTint: Color(0x00000000),
  );

  static const ColorScheme _dark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF6BCDFA),
    onPrimary: Color(0xFF061B26),
    primaryContainer: Color(0xFF0D4260),
    onPrimaryContainer: Color(0xFFE9F5FC),
    secondary: Color(0xFFAFC8D6),
    onSecondary: Color(0xFF061B26),
    secondaryContainer: Color(0xFF0D4260),
    onSecondaryContainer: Color(0xFFE9F5FC),
    tertiary: Color(0xFFAFC8D6),
    onTertiary: Color(0xFF061B26),
    tertiaryContainer: Color(0xFF113546),
    onTertiaryContainer: Color(0xFFE9F5FC),
    error: Color(0xFFFCA5A5),
    onError: Color(0xFF061B26),
    errorContainer: Color(0xFF4A2023),
    onErrorContainer: Color(0xFFFCA5A5),
    surface: Color(0xFF061B26),
    onSurface: Color(0xFFE9F5FC),
    onSurfaceVariant: Color(0xFFAFC8D6),
    surfaceContainerLowest: Color(0xFF0A2836),
    surfaceContainerLow: Color(0xFF0A2836),
    surfaceContainer: Color(0xFF0A2836),
    surfaceContainerHigh: Color(0xFF0A2836),
    surfaceContainerHighest: Color(0xFF113546),
    outline: Color(0xFF97B3C2),
    outlineVariant: Color(0xFF1C4053),
    inverseSurface: Color(0xFFE9F5FC),
    onInverseSurface: Color(0xFF082F49),
    inversePrimary: Color(0xFF03649A),
    surfaceTint: Color(0x00000000),
  );

  static ThemeData light() => _base(_light, AppColors.light);
  static ThemeData dark() => _base(_dark, AppColors.dark);

  /// The shape of a card: a line around it, on the tinted page.
  static RoundedRectangleBorder card(ColorScheme scheme) => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      );

  /// For `FilledButton.tonal`, which would otherwise take after the filled one.
  static ButtonStyle tonal(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      backgroundColor: scheme.secondaryContainer,
      foregroundColor: scheme.onSecondaryContainer,
    );
  }

  static ThemeData _base(ColorScheme scheme, AppColors colors) {
    OutlineInputBorder field(Color line, [double width = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: line, width: width),
        );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[colors],
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 1,
        centerTitle: false,
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        // One border for all states, so that a field that asks for none has none.
        border: WidgetStateInputBorder.resolveWith((Set<WidgetState> states) {
          final bool focused = states.contains(WidgetState.focused);
          if (states.contains(WidgetState.error)) return field(scheme.error, focused ? 2 : 1);
          return focused ? field(scheme.primary, 2) : field(scheme.outlineVariant);
        }),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.fill,
          foregroundColor: colors.onFill,
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.fill,
        foregroundColor: colors.onFill,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.fill,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        indicatorColor: scheme.secondaryContainer,
      ),
      // The chosen one has the soft fill AND a line of its colour: the fill alone
      // can hardly be told from a card.
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        selectedColor: scheme.secondaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: WidgetStateBorderSide.resolveWith((Set<WidgetState> states) => BorderSide(
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.outlineVariant)),
      ),
      // Two lines of text would touch the border.
      segmentedButtonTheme: const SegmentedButtonThemeData(
        style: ButtonStyle(
          padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.all(8)),
        ),
      ),
      listTileTheme: const ListTileThemeData(minVerticalPadding: 10),
    );
  }
}
