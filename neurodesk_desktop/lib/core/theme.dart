import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'animations.dart';

/// NeuroDesk AI design system tokens (see design/neurodesk-design-system.html).
/// The neutral colours follow the chosen theme (light / dark / system): [dark] is set by the app
/// before it rebuilds (see main.dart), so every screen reads the right colour.
/// Purple = primary actions, AI elements, active navigation. Cyan = live agent activity only.
class AppTheme {
  static bool dark = false;

  // ── Brand ──
  static const Color primaryBlue = Color(0xFF7C5CFC); // primary accent (name kept: it is used across the app)
  static const Color brandEnd = Color(0xFF8B6DFF);
  static const Color cyanAccent = Color(0xFF36C5F0);
  // ── Status ──
  static const Color successGreen = Color(0xFF22C55E);
  static const Color warningYellow = Color(0xFFF59E0B);
  static const Color errorRed = Color(0xFFEF4444);
  static const Color infoBlue = Color(0xFF38BDF8);
  /// Kept for existing callers; the design system avoids gradients, so both ends are close.
  static const LinearGradient brandGradient = LinearGradient(colors: [primaryBlue, brandEnd], begin: Alignment.centerLeft, end: Alignment.centerRight);

  // ── Radius ──
  static const double rSm = 10, rMd = 12, rLg = 16;

  // ── Neutrals (theme-aware) ──
  /// Soft accent fill: selected nav item, AI chips.
  static Color get secondaryBlue => dark ? const Color(0xFF2A2350) : const Color(0xFFEFEAFF);
  /// Panels, sidebar, cards.
  static Color get backgroundWhite => dark ? const Color(0xFF171E2D) : const Color(0xFFFFFFFF);
  /// The content area behind the cards.
  static Color get canvas => dark ? const Color(0xFF101522) : const Color(0xFFF7F8FC);
  /// Inputs, hover, secondary surface.
  static Color get fill => dark ? const Color(0xFF202A3A) : const Color(0xFFEEF1F7);
  static Color get textDark => dark ? const Color(0xFFE8EBF3) : const Color(0xFF171B2C);
  static Color get textLight => dark ? const Color(0xFF8E97AA) : const Color(0xFF737B8C);
  static Color get borderGrey => dark ? const Color(0xFF263044) : const Color(0xFFE1E5EE);
  /// Purple for text/icons; lifted on dark surfaces to keep contrast.
  static Color get accent => dark ? const Color(0xFF8B6DFF) : primaryBlue;
  /// Cyan for live activity text/icons.
  static Color get cyan => dark ? cyanAccent : const Color(0xFF0EA5C9);
  static Color get cyanSoft => dark ? const Color(0xFF12313D) : const Color(0xFFE3F6FC);
  static List<BoxShadow> get shadow => dark
      ? const [BoxShadow(color: Color(0x4D000000), blurRadius: 2, offset: Offset(0, 1)), BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8))]
      : const [BoxShadow(color: Color(0x0F101522), blurRadius: 2, offset: Offset(0, 1)), BoxShadow(color: Color(0x0F101522), blurRadius: 16, offset: Offset(0, 4))];

  static ThemeData get lightTheme => _build(Brightness.light);
  static ThemeData get darkTheme => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final isDark = b == Brightness.dark;
    final bg = isDark ? const Color(0xFF101522) : const Color(0xFFF7F8FC);
    final surface = isDark ? const Color(0xFF171E2D) : Colors.white;
    final surface2 = isDark ? const Color(0xFF202A3A) : const Color(0xFFEEF1F7);
    final text = isDark ? const Color(0xFFE8EBF3) : const Color(0xFF171B2C);
    final subtle = isDark ? const Color(0xFF8E97AA) : const Color(0xFF737B8C);
    final line = isDark ? const Color(0xFF263044) : const Color(0xFFE1E5EE);
    final acc = isDark ? const Color(0xFF8B6DFF) : primaryBlue;
    final inverse = isDark ? const Color(0xFF2A3548) : const Color(0xFF171B2C);
    final scheme = ColorScheme(
      brightness: b,
      primary: acc,
      onPrimary: Colors.white,
      secondary: isDark ? cyanAccent : const Color(0xFF0EA5C9),
      onSecondary: Colors.white,
      error: errorRed,
      onError: Colors.white,
      surface: surface,
      onSurface: text,
      surfaceContainerHighest: surface2,
      outline: line,
      outlineVariant: line,
    );
    RoundedRectangleBorder round(double r) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(r));
    OutlineInputBorder field(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: BorderRadius.circular(rSm), borderSide: BorderSide(color: c, width: w));
    const btnPad = EdgeInsets.symmetric(vertical: 14, horizontal: 18);
    const btnText = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500);
    return ThemeData(
      brightness: b,
      primaryColor: acc,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      pageTransitionsTheme: kNeuroPageTransitions,
      colorScheme: scheme,
      dividerColor: line,
      dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
      iconTheme: IconThemeData(color: text, size: 20),
      textTheme: GoogleFonts.interTextTheme(
        TextTheme(
          displayLarge: TextStyle(color: text, fontWeight: FontWeight.w700, letterSpacing: -0.5),
          displayMedium: TextStyle(color: text, fontWeight: FontWeight.w700, letterSpacing: -0.5),
          headlineSmall: TextStyle(color: text, fontWeight: FontWeight.w600, fontSize: 24),
          titleLarge: TextStyle(color: text, fontWeight: FontWeight.w600, fontSize: 18),
          titleMedium: TextStyle(color: text, fontWeight: FontWeight.w600, fontSize: 15),
          bodyLarge: TextStyle(color: text, fontSize: 14),
          bodyMedium: TextStyle(color: text, fontSize: 14),
          bodySmall: TextStyle(color: subtle, fontSize: 12),
          labelSmall: TextStyle(color: subtle, fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(color: text, fontSize: 16, fontWeight: FontWeight.w600),
      ),
      dialogTheme: DialogThemeData(backgroundColor: surface, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rLg), side: BorderSide(color: line))),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(rLg))),
      ),
      cardTheme: CardThemeData(color: surface, surfaceTintColor: Colors.transparent, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rLg), side: BorderSide(color: line))),
      popupMenuTheme: PopupMenuThemeData(color: surface, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rMd), side: BorderSide(color: line))),
      menuTheme: MenuThemeData(style: MenuStyle(backgroundColor: WidgetStatePropertyAll(surface), surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent))),
      listTileTheme: ListTileThemeData(iconColor: subtle, textColor: text, shape: round(rSm)),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: acc, linearTrackColor: surface2, circularTrackColor: Colors.transparent),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: inverse, borderRadius: BorderRadius.circular(6)),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
        waitDuration: const Duration(milliseconds: 400),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: inverse,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        shape: round(rMd),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : subtle),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? acc : surface2),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.transparent : line),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: round(5),
        side: BorderSide(color: line, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith<Color>((s) => s.contains(WidgetState.selected) ? acc : Colors.transparent),
      ),
      radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? acc : subtle)),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: acc,
          foregroundColor: Colors.white,
          disabledBackgroundColor: acc.withValues(alpha: 0.4),
          disabledForegroundColor: Colors.white70,
          shape: round(rSm),
          padding: btnPad,
          textStyle: btnText,
          elevation: 0,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: acc, foregroundColor: Colors.white, shape: round(rSm), padding: btnPad, textStyle: btnText)),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: text,
          backgroundColor: surface,
          side: BorderSide(color: line),
          shape: round(rSm),
          padding: btnPad,
          textStyle: btnText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: acc, shape: round(rSm), textStyle: btnText)),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(shape: round(rSm))),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: acc,
        side: WidgetStateBorderSide.resolveWith((s) => s.contains(WidgetState.selected) ? BorderSide.none : BorderSide(color: line)),
        shape: round(8),
        labelStyle: TextStyle(color: text, fontWeight: FontWeight.w500, fontSize: 12.5),
        secondaryLabelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5),
        checkmarkColor: Colors.white,
        showCheckmark: false,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? acc : surface),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : subtle),
          side: WidgetStatePropertyAll(BorderSide(color: line)),
          shape: WidgetStatePropertyAll(round(rSm)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: field(line),
        enabledBorder: field(line),
        focusedBorder: field(acc, 1.5),
        errorBorder: field(errorRed),
        prefixIconColor: subtle,
        suffixIconColor: subtle,
        hintStyle: TextStyle(color: subtle),
      ),
      scrollbarTheme: ScrollbarThemeData(thumbColor: WidgetStatePropertyAll(line), radius: const Radius.circular(8)),
    );
  }
}
