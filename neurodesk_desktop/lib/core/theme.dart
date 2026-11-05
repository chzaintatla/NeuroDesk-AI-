import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'animations.dart';

/// App colours. The neutral ones follow the chosen theme (light / dark / system): [dark] is set by
/// the app before it rebuilds (see main.dart), so every screen reads the right colour.
/// Same palette as the mobile app (purple brand, indigo-tinted dark mode).
class AppTheme {
  static bool dark = false;

  static const Color primaryBlue = Color(0xFF6D4AFF); // the brand purple (name kept: it is used across the app)
  static const Color brandEnd = Color(0xFF9B5CFF);
  static const Color successGreen = Color(0xFF1EC971);
  static const Color warningYellow = Color(0xFFFBBF24);
  static const Color errorRed = Color(0xFFEF4444);
  static const LinearGradient brandGradient = LinearGradient(colors: [primaryBlue, brandEnd], begin: Alignment.centerLeft, end: Alignment.centerRight);

  static Color get secondaryBlue => dark ? const Color(0xFF2A2468) : const Color(0xFFEDE9FE);
  static Color get backgroundWhite => dark ? const Color(0xFF17153B) : const Color(0xFFFFFFFF);
  /// The content area behind the cards.
  static Color get canvas => dark ? const Color(0xFF0B0A22) : const Color(0xFFF8FAFC);
  static Color get fill => dark ? const Color(0xFF211F4A) : const Color(0xFFF1F5F9);
  static Color get textDark => dark ? const Color(0xFFF4F4FF) : const Color(0xFF111827);
  static Color get textLight => dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280);
  static Color get borderGrey => dark ? const Color(0xFF2E2B5C) : const Color(0xFFE2E8F0);
  /// Links and accents on dark backgrounds need a lighter purple to stay readable.
  static Color get accent => dark ? const Color(0xFFB9A6FF) : primaryBlue;

  static ThemeData get lightTheme => _build(Brightness.light);
  static ThemeData get darkTheme => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final isDark = b == Brightness.dark;
    final bg = isDark ? const Color(0xFF0B0A22) : const Color(0xFFF8FAFC);
    final surface = isDark ? const Color(0xFF17153B) : Colors.white;
    final text = isDark ? const Color(0xFFF4F4FF) : const Color(0xFF111827);
    final subtle = isDark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280);
    final line = isDark ? const Color(0xFF2E2B5C) : const Color(0xFFE2E8F0);
    final lightAccent = isDark ? const Color(0xFFB9A6FF) : primaryBlue;
    final scheme = ColorScheme(
      brightness: b,
      primary: primaryBlue,
      onPrimary: Colors.white,
      secondary: const Color(0xFF8B5CF6),
      onSecondary: Colors.white,
      error: errorRed,
      onError: Colors.white,
      surface: surface,
      onSurface: text,
    );
    RoundedRectangleBorder round(double r) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(r));
    OutlineInputBorder field(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));
    return ThemeData(
      brightness: b,
      primaryColor: primaryBlue,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      pageTransitionsTheme: kNeuroPageTransitions,
      colorScheme: scheme,
      dividerColor: line,
      iconTheme: IconThemeData(color: text),
      textTheme: GoogleFonts.interTextTheme(
        TextTheme(
          displayLarge: TextStyle(color: text, fontWeight: FontWeight.w800),
          displayMedium: TextStyle(color: text, fontWeight: FontWeight.w800),
          titleLarge: TextStyle(color: text, fontWeight: FontWeight.w600),
          titleMedium: TextStyle(color: text),
          bodyLarge: TextStyle(color: text),
          bodyMedium: TextStyle(color: text),
          bodySmall: TextStyle(color: subtle),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(color: text, fontSize: 18, fontWeight: FontWeight.w700),
      ),
      dialogTheme: DialogThemeData(backgroundColor: surface, surfaceTintColor: Colors.transparent, shape: round(24)),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      cardTheme: CardThemeData(color: surface, surfaceTintColor: Colors.transparent, elevation: 0, shape: round(18)),
      popupMenuTheme: PopupMenuThemeData(color: surface, surfaceTintColor: Colors.transparent, shape: round(14)),
      listTileTheme: ListTileThemeData(iconColor: subtle, textColor: text),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: primaryBlue),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: isDark ? const Color(0xFF2A2760) : const Color(0xFF111827), borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
        waitDuration: const Duration(milliseconds: 400),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFF2A2760) : const Color(0xFF111827),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
        shape: round(14),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : const Color(0xFF9CA3AF)),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primaryBlue : line),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: round(5),
        side: BorderSide(color: line, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith<Color>((s) => s.contains(WidgetState.selected) ? primaryBlue : Colors.transparent),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: primaryBlue.withValues(alpha: 0.4),
          disabledForegroundColor: Colors.white70,
          shape: round(14),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
          elevation: 0,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: primaryBlue, shape: round(14), padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24))),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: isDark ? const Color(0xFFD7CCFF) : primaryBlue,
          side: BorderSide(color: isDark ? const Color(0xFF4A44A0) : primaryBlue.withValues(alpha: 0.5)),
          shape: round(14),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 22),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: lightAccent, shape: round(12))),
      chipTheme: ChipThemeData(
        backgroundColor: (isDark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85),
        selectedColor: primaryBlue,
        side: WidgetStateBorderSide.resolveWith((s) => s.contains(WidgetState.selected) ? BorderSide.none : BorderSide(color: isDark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF))),
        shape: round(14),
        labelStyle: TextStyle(color: isDark ? const Color(0xFFD1D5F0) : const Color(0xFF4B5563), fontWeight: FontWeight.w600, fontSize: 13),
        secondaryLabelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
        checkmarkColor: Colors.white,
        showCheckmark: false,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primaryBlue : surface),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : subtle),
          side: WidgetStatePropertyAll(BorderSide(color: line)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? const Color(0xFF1A1842) : Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: field(line),
        enabledBorder: field(line),
        focusedBorder: field(primaryBlue, 2),
        prefixIconColor: lightAccent,
        suffixIconColor: subtle,
        hintStyle: TextStyle(color: isDark ? const Color(0xFF7C7FA8) : const Color(0xFF9CA3AF)),
      ),
    );
  }
}
