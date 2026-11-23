import 'package:flutter/material.dart';

/// The NeuroDesk palette, taken from the mobile app (neurodesk_mobile/lib/core/theme.dart and app_colors.dart, dark mode).
class C {
  C._();
  static const bg = Color(0xFF0B0A22);
  static const surface = Color(0xFF17153B);
  static const fill = Color(0xFF211F4A);
  static const border = Color(0xFF2E2B5C);
  static const text = Color(0xFFF4F4FF);
  static const subtle = Color(0xFFA3A7C8);
  static const primary = Color(0xFF6D4AFF);
  static const accent = Color(0xFF8B5CF6);
  static const light = Color(0xFFB9A6FF);
  static const success = Color(0xFF1EC971);
  static const warning = Color(0xFFF4B740);
  static const error = Color(0xFFEF4444);
  static const gradient = LinearGradient(colors: [primary, accent], begin: Alignment.centerLeft, end: Alignment.centerRight);
}

ThemeData buildTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  OutlineInputBorder b(Color c) => OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c));
  return base.copyWith(
    scaffoldBackgroundColor: C.bg,
    colorScheme: const ColorScheme.dark(primary: C.primary, secondary: C.accent, surface: C.surface, error: C.error, onSurface: C.text),
    textTheme: base.textTheme.apply(bodyColor: C.text, displayColor: C.text),
    cardTheme: CardThemeData(color: C.surface, elevation: 0, margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: C.border))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: const Color(0xFF1A1842), hintStyle: const TextStyle(color: Color(0xFF7C7FA8)),
      labelStyle: const TextStyle(color: C.subtle),
      border: b(C.border), enabledBorder: b(C.border), focusedBorder: b(C.primary), errorBorder: b(C.error), focusedErrorBorder: b(C.error),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: C.primary, foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: C.light, side: const BorderSide(color: Color(0xFF4A44A0)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: C.light)),
    dividerTheme: const DividerThemeData(color: C.border, space: 1),
    dialogTheme: DialogThemeData(backgroundColor: C.surface, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    snackBarTheme: SnackBarThemeData(backgroundColor: C.fill, contentTextStyle: const TextStyle(color: C.text), behavior: SnackBarBehavior.floating),
    chipTheme: base.chipTheme.copyWith(backgroundColor: C.fill, side: const BorderSide(color: C.border), labelStyle: const TextStyle(color: C.text)),
  );
}
