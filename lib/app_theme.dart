import 'package:flutter/material.dart';

class AppTheme {
  AppTheme._();

  // Dark mode. The palette below is read through getters, so flipping
  // [isDark] and rebuilding the tree (ThemeController does both) repaints
  // every screen without touching them. The dark values are the ones the
  // sleep screen already used while asleep.
  static bool isDark = false;

  // Colors
  static const Color primaryOrange = Color(0xFFFF8C42);
  static const Color lightOrange = Color(0xFFFFB366);

  /// Headings and strong text.
  static Color get darkBrown =>
      isDark ? const Color(0xFFEADBD0) : const Color(0xFF2D1B14);

  /// Secondary text, icons.
  static Color get mediumBrown =>
      isDark ? const Color(0xFFA08B7D) : const Color(0xFF8B4513);

  /// Body text.
  static Color get lightBrown =>
      isDark ? const Color(0xFFCDB8AA) : const Color(0xFF4A3429);

  /// Page background.
  static Color get creamBackground =>
      isDark ? const Color(0xFF120D0B) : const Color(0xFFFFF8F3);

  /// Soft orange fill for chips and highlights.
  static Color get lightPeach =>
      isDark ? const Color(0xFF3A2519) : const Color(0xFFFFE4D6);

  /// Card / sheet / field surface. Text and icons drawn on orange use
  /// Colors.white instead, which stays white in both modes.
  static Color get white =>
      isDark ? const Color(0xFF1F1714) : Colors.white;

  /// Snackbar fill: stays dark in both modes so its light text reads.
  static Color get snackBar =>
      isDark ? const Color(0xFF3A2C25) : const Color(0xFF2D1B14);

  /// A pale tinted fill (error box, callout): [light] as designed in
  /// light mode, a dark tint of [accent] in dark mode.
  static Color pale(Color light, Color accent) => isDark
      ? Color.alphaBlend(accent.withValues(alpha: 0.18), white)
      : light;

  // Gradients
  static const LinearGradient primaryGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [primaryOrange, lightOrange],
  );

  // Borders — every decorative border in the app uses one of these two.
  // (State borders — focus rings, error banners, selection highlights —
  // keep their own semantic colors.)
  static Color get borderOrange => primaryOrange.withValues(alpha: 0.25);
  static Color get borderBrown => mediumBrown.withValues(alpha: 0.3);

  // Shadows (an orange glow reads as a smudge on dark surfaces, so it
  // fades to almost nothing there).
  static double get _shadowScale => isDark ? 0.3 : 1.0;

  static List<BoxShadow> get cardShadow => [
        BoxShadow(
          color: primaryOrange.withValues(alpha: 0.08 * _shadowScale),
          blurRadius: 15,
          offset: const Offset(0, 6),
        ),
      ];

  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: primaryOrange.withValues(alpha: 0.1 * _shadowScale),
          blurRadius: 10,
          offset: const Offset(0, 4),
        ),
      ];

  static List<BoxShadow> get accentShadow => [
        BoxShadow(
          color: primaryOrange.withValues(alpha: 0.3 * _shadowScale),
          blurRadius: 8,
          offset: const Offset(0, 4),
        ),
      ];

  static List<BoxShadow> get imageShadow => [
        BoxShadow(
          color: primaryOrange.withValues(alpha: 0.2 * _shadowScale),
          blurRadius: 20,
          offset: const Offset(0, 8),
        ),
      ];

  // Border Radius
  static const double radiusLarge = 20.0;
  static const double radiusMedium = 16.0;
  static const double radiusSmall = 12.0;
  static const double radiusXSmall = 8.0;
  static const double radiusTiny = 6.0;

  // Text Styles
  static TextStyle get headingLarge => TextStyle(
    fontSize: 32,
    fontWeight: FontWeight.bold,
    color: darkBrown,
    letterSpacing: -0.5,
  );

  static TextStyle get headingMedium => TextStyle(
    fontSize: 24,
    fontWeight: FontWeight.bold,
    color: darkBrown,
  );

  static TextStyle get sectionTitle => TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.bold,
    color: darkBrown,
  );

  static TextStyle get bodyText => TextStyle(
    fontSize: 16,
    color: lightBrown,
    height: 1.5,
  );

  static TextStyle get caption => TextStyle(
    fontSize: 12,
    color: mediumBrown,
    fontWeight: FontWeight.w600,
  );

  static TextStyle get valueBold => TextStyle(
    fontSize: 16,
    color: darkBrown,
    fontWeight: FontWeight.bold,
  );

  // Theme Data
  static ThemeData get themeData => isDark ? _darkTheme : _lightTheme;

  // Light mode is the theme the app always had, unchanged.
  static ThemeData get _lightTheme => ThemeData(
        primarySwatch: Colors.orange,
        fontFamily: 'Inter',
        visualDensity: VisualDensity.adaptivePlatformDensity,
        scaffoldBackgroundColor: creamBackground,
        appBarTheme: AppBarTheme(
          backgroundColor: creamBackground,
          elevation: 0,
          iconTheme: IconThemeData(color: darkBrown),
          titleTextStyle: TextStyle(
            color: darkBrown,
            fontSize: 20,
            fontWeight: FontWeight.bold,
            fontFamily: 'Inter',
          ),
        ),
        bottomNavigationBarTheme: _bottomNavTheme,
        floatingActionButtonTheme: _fabTheme,
      );

  static BottomNavigationBarThemeData get _bottomNavTheme =>
      BottomNavigationBarThemeData(
        backgroundColor: white,
        selectedItemColor: primaryOrange,
        unselectedItemColor: mediumBrown.withValues(alpha: 0.5),
        type: BottomNavigationBarType.fixed,
        elevation: 0,
        // Six fixed items leave ~53dp each on a 320dp screen, so the
        // labels run a point smaller than the default. The matching
        // selectedFontSize/unselectedFontSize live on the widget in
        // home_shell.dart - BottomNavigationBarThemeData has no such
        // fields, and they are what actually reserves the row height.
        selectedLabelStyle: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 11,
        ),
      );

  static const FloatingActionButtonThemeData _fabTheme =
      FloatingActionButtonThemeData(
    backgroundColor: primaryOrange,
    foregroundColor: Colors.white,
  );

  static ThemeData get _darkTheme {
    const brightness = Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryOrange,
      brightness: brightness,
    ).copyWith(
      primary: primaryOrange,
      onPrimary: Colors.white,
      surface: white,
      onSurface: darkBrown,
      onSurfaceVariant: mediumBrown,
      surfaceContainerLowest: white,
      surfaceContainerLow: white,
      surfaceContainer: white,
      surfaceContainerHigh: white,
      surfaceContainerHighest: lightPeach,
      outline: mediumBrown.withValues(alpha: 0.5),
      outlineVariant: borderBrown,
    );
    return ThemeData(
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: 'Inter',
      visualDensity: VisualDensity.adaptivePlatformDensity,
      scaffoldBackgroundColor: creamBackground,
      canvasColor: creamBackground,
      cardColor: white,
      dialogTheme: DialogThemeData(backgroundColor: white),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: white,
        modalBackgroundColor: white,
      ),
      popupMenuTheme: PopupMenuThemeData(color: white),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: snackBar,
        contentTextStyle: TextStyle(color: darkBrown),
      ),
      textTheme: ThemeData(brightness: brightness)
          .textTheme
          .apply(bodyColor: darkBrown, displayColor: darkBrown),
      iconTheme: IconThemeData(color: mediumBrown),
      appBarTheme: AppBarTheme(
        backgroundColor: creamBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: darkBrown),
        titleTextStyle: TextStyle(
          color: darkBrown,
          fontSize: 20,
          fontWeight: FontWeight.bold,
          fontFamily: 'Inter',
        ),
      ),
      bottomNavigationBarTheme: _bottomNavTheme,
      floatingActionButtonTheme: _fabTheme,
    );
  }

  // Common Decorations
  static BoxDecoration get cardDecoration => BoxDecoration(
        color: white,
        borderRadius: BorderRadius.circular(radiusLarge),
        boxShadow: cardShadow,
      );
}
