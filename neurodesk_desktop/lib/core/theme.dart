import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'animations.dart';

/// App colours. The neutral ones follow the chosen theme (light / dark / system): [dark] is set by
/// the app before it rebuilds (see main.dart), so every screen reads the right colour.
class AppTheme {
  static bool dark = false;

  static const Color primaryBlue = Color(0xFF0056D2);
  static const Color successGreen = Color(0xFF34A853);
  static const Color warningYellow = Color(0xFFFBBC05);
  static const Color errorRed = Color(0xFFEA4335);

  static Color get secondaryBlue => dark ? const Color(0xFF1C2B44) : const Color(0xFFE8F0FE);
  static Color get backgroundWhite => dark ? const Color(0xFF181C22) : const Color(0xFFFFFFFF);
  /// The content area behind the cards.
  static Color get canvas => dark ? const Color(0xFF111418) : const Color(0xFFF8F9FA);
  static Color get textDark => dark ? const Color(0xFFE6E8EB) : const Color(0xFF1E1E1E);
  static Color get textLight => dark ? const Color(0xFF9AA1AA) : const Color(0xFF757575);
  static Color get borderGrey => dark ? const Color(0xFF2E343D) : const Color(0xFFE0E0E0);
  /// Links and accents on dark backgrounds need a lighter blue to stay readable.
  static Color get accent => dark ? const Color(0xFF7AA7FF) : primaryBlue;

  static ThemeData get lightTheme => _build(Brightness.light);
  static ThemeData get darkTheme => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final isDark = b == Brightness.dark;
    final bg = isDark ? const Color(0xFF181C22) : const Color(0xFFFFFFFF);
    final text = isDark ? const Color(0xFFE6E8EB) : const Color(0xFF1E1E1E);
    final scheme = isDark
        ? const ColorScheme.dark(primary: Color(0xFF7AA7FF), secondary: Color(0xFF1C2B44), surface: Color(0xFF181C22), error: errorRed)
        : const ColorScheme.light(primary: primaryBlue, secondary: Color(0xFFE8F0FE), surface: Color(0xFFFFFFFF), error: errorRed);
    return ThemeData(
      brightness: b,
      primaryColor: primaryBlue,
      scaffoldBackgroundColor: bg,
      pageTransitionsTheme: kNeuroPageTransitions,
      colorScheme: scheme,
      dividerColor: isDark ? const Color(0xFF2E343D) : const Color(0xFFE0E0E0),
      textTheme: GoogleFonts.interTextTheme(
        TextTheme(
          displayLarge: TextStyle(color: text, fontWeight: FontWeight.bold),
          displayMedium: TextStyle(color: text, fontWeight: FontWeight.bold),
          bodyLarge: TextStyle(color: text),
          bodyMedium: TextStyle(color: text),
          titleMedium: TextStyle(color: text),
        ),
      ),
      appBarTheme: AppBarTheme(backgroundColor: bg, foregroundColor: text, elevation: 0),
      dialogTheme: DialogThemeData(backgroundColor: bg),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),
    );
  }
}
