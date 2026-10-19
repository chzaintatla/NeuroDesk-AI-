import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'animations.dart';
import 'app_colors.dart';

class AppTheme {
  // Brand
  static const Color primaryBlue = AccentColor(2); // the brand purple (name kept: it is used across the app)
  static const Color accent = Color(0xFF8B5CF6);
  static const Color successGreen = Color(0xFF1EC971);
  static const Color cardDark = Color(0xFF020B1A);
  static const LinearGradient brandGradient = LinearGradient(colors: [AccentColor(2), AccentColor(3)], begin: Alignment.centerLeft, end: Alignment.centerRight);

  // Colours that change with light / dark mode
  static const Color textDark = DynColor(0xFF111827, 0xFFF4F4FF);
  static const Color textLight = DynColor(0xFF6B7280, 0xFFA3A7C8);
  static const Color bg = DynColor(0xFFF8FAFC, 0xFF0B0A22);
  static const Color surface = DynColor(0xFFFFFFFF, 0xFF17153B);
  static const Color border = DynColor(0xFFE2E8F0, 0xFF2E2B5C);
  static const Color fill = DynColor(0xFFF1F5F9, 0xFF211F4A);
  static const Color tint = DynColor(0xFFEFF6FF, 0xFF1E1C4D);
  static const Color backgroundWhite = surface;

  /// Tests turn this off (no network fonts); the app always uses Inter.
  static bool useGoogleFonts = true;

  /// Transparent status and navigation bars; dark icons on light screens, light icons on dark ones.
  static SystemUiOverlayStyle overlayFor(Brightness b) => SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: b == Brightness.dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: b, // iOS: the brightness of what is behind the bar
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: b == Brightness.dark ? Brightness.light : Brightness.dark,
        systemNavigationBarContrastEnforced: false,
        systemStatusBarContrastEnforced: false,
      );

  static ThemeData get lightTheme => _build(Brightness.light);
  static ThemeData get darkTheme => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final dark = b == Brightness.dark;
    final text = dark ? const Color(0xFFF4F4FF) : const Color(0xFF111827);
    final subtle = dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280);
    final surfaceC = dark ? const Color(0xFF17153B) : Colors.white;
    final bgC = dark ? const Color(0xFF0B0A22) : Colors.white;
    final line = dark ? const Color(0xFF2E2B5C) : const Color(0xFFE5E7EB);
    final base = ThemeData(brightness: b);

    return ThemeData(
      brightness: b,
      primaryColor: primaryBlue,
      scaffoldBackgroundColor: bgC,
      canvasColor: bgC,
      pageTransitionsTheme: kNeuroPageTransitions,
      colorScheme: ColorScheme(
        brightness: b,
        primary: primaryBlue,
        onPrimary: Colors.white,
        secondary: accent,
        onSecondary: Colors.white,
        error: const Color(0xFFEF4444),
        onError: Colors.white,
        surface: surfaceC,
        onSurface: text,
      ),
      textTheme: (useGoogleFonts ? GoogleFonts.interTextTheme(base.textTheme) : base.textTheme).copyWith(
        displayLarge: TextStyle(color: text, fontWeight: FontWeight.w800),
        titleLarge: TextStyle(color: text, fontWeight: FontWeight.w600),
        bodyLarge: TextStyle(color: text),
        bodyMedium: TextStyle(color: subtle),
        bodySmall: TextStyle(color: subtle),
        titleMedium: TextStyle(color: text),
        labelLarge: TextStyle(color: text),
      ).apply(bodyColor: text, displayColor: text),
      iconTheme: IconThemeData(color: text),
      dividerColor: line,
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: dark ? const Color(0xFF2A2760) : const Color(0xFF111827),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surfaceC,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceC,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      cardTheme: CardThemeData(color: surfaceC, surfaceTintColor: Colors.transparent, elevation: 0),
      listTileTheme: ListTileThemeData(iconColor: subtle, textColor: text),
      popupMenuTheme: PopupMenuThemeData(color: surfaceC, surfaceTintColor: Colors.transparent),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: dark ? const Color(0xFF100E2E) : Colors.white,
        surfaceTintColor: Colors.transparent,
        indicatorColor: primaryBlue.withValues(alpha: dark ? 0.25 : 0.12),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontSize: 12,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
              color: s.contains(WidgetState.selected) ? (dark ? const Color(0xFFB9A6FF) : primaryBlue) : subtle,
            )),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? (dark ? const Color(0xFFB9A6FF) : primaryBlue) : subtle)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : const Color(0xFF9CA3AF)),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primaryBlue : (dark ? const Color(0xFF2E2B5C) : const Color(0xFFE5E7EB))),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: primaryBlue),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: primaryBlue.withValues(alpha: 0.4),
          disabledForegroundColor: Colors.white70,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          padding: const EdgeInsets.symmetric(vertical: 16),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: dark ? const Color(0xFFD7CCFF) : primaryBlue,
          side: BorderSide(color: dark ? const Color(0xFF4A44A0) : primaryBlue.withValues(alpha: 0.5)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: dark ? const Color(0xFFB9A6FF) : primaryBlue)),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: overlayFor(b),
        iconTheme: IconThemeData(color: text),
        titleTextStyle: TextStyle(color: dark ? text : const Color(0xFF1E1B4B), fontSize: 20, fontWeight: FontWeight.w700),
      ),
      // tooltips only on long-press, never on a normal tap
      tooltipTheme: const TooltipThemeData(triggerMode: TooltipTriggerMode.longPress, preferBelow: false),
      // chips: white glass + soft border when off, brand purple when on (never black outlines)
      chipTheme: ChipThemeData(
        backgroundColor: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85),
        selectedColor: const Color(0xFF6D4AFF),
        disabledColor: line,
        side: WidgetStateBorderSide.resolveWith((s) => s.contains(WidgetState.selected) ? BorderSide.none : BorderSide(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF))),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        labelStyle: TextStyle(color: dark ? const Color(0xFFD1D5F0) : const Color(0xFF4B5563), fontWeight: FontWeight.w600, fontSize: 13),
        secondaryLabelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
        checkmarkColor: Colors.white,
        showCheckmark: false,
        iconTheme: IconThemeData(color: dark ? const Color(0xFFB9A6FF) : primaryBlue, size: 18),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primaryBlue : (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85)),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : (dark ? const Color(0xFFD1D5F0) : const Color(0xFF4B5563))),
          side: WidgetStatePropertyAll(BorderSide(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF))),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF1A1842) : Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: line)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: line)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: primaryBlue, width: 2)),
        prefixIconColor: dark ? const Color(0xFFB9A6FF) : primaryBlue,
        suffixIconColor: subtle,
        hintStyle: TextStyle(color: dark ? const Color(0xFF7C7FA8) : const Color(0xFF9CA3AF)),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: BorderSide(color: line, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith<Color>((states) => states.contains(WidgetState.selected) ? primaryBlue : Colors.transparent),
      ),
    );
  }
}
