import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'animations.dart';

class AppTheme {
  static const Color primaryBlue = Color(0xFF0056D2);
  static const Color secondaryBlue = Color(0xFFE8F0FE);
  static const Color backgroundWhite = Color(0xFFFFFFFF);
  static const Color textDark = Color(0xFF1E1E1E);
  static const Color textLight = Color(0xFF757575);
  static const Color borderGrey = Color(0xFFE0E0E0);
  static const Color successGreen = Color(0xFF34A853);
  static const Color warningYellow = Color(0xFFFBBC05);
  static const Color errorRed = Color(0xFFEA4335);

  static ThemeData get lightTheme {
    return ThemeData(
      primaryColor: primaryBlue,
      scaffoldBackgroundColor: backgroundWhite,
      pageTransitionsTheme: kNeuroPageTransitions,
      colorScheme: const ColorScheme.light(
        primary: primaryBlue,
        secondary: secondaryBlue,
        background: backgroundWhite,
        error: errorRed,
      ),
      textTheme: GoogleFonts.interTextTheme(
        const TextTheme(
          displayLarge: TextStyle(color: textDark, fontWeight: FontWeight.bold),
          displayMedium: TextStyle(color: textDark, fontWeight: FontWeight.bold),
          bodyLarge: TextStyle(color: textDark),
          bodyMedium: TextStyle(color: textDark),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: backgroundWhite,
        foregroundColor: textDark,
        elevation: 0,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: backgroundWhite,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),
    );
  }
}
