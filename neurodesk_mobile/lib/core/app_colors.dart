import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the app is currently drawn in dark mode. Set by [ThemeSync] before every frame.
class AppColors {
  AppColors._();
  static bool dark = false;
}

/// A colour that has a light and a dark value and reads the current one when it is painted.
///
/// The app has many `const` widgets that use these colours (`const TextStyle(color: AppTheme.textDark)`).
/// A plain const colour cannot change with the theme, so these are const objects whose value is looked up
/// at paint time; [ThemeSync] rebuilds the whole tree once when the theme flips so every widget repaints.
class DynColor extends Color {
  final int lightValue;
  final int darkValue;
  const DynColor(this.lightValue, this.darkValue) : super(lightValue);

  int get _v => AppColors.dark ? darkValue : lightValue;

  @override
  int get value => _v;
  @override
  int toARGB32() => _v;
  @override
  double get a => ((_v >> 24) & 0xFF) / 255.0;
  @override
  double get r => ((_v >> 16) & 0xFF) / 255.0;
  @override
  double get g => ((_v >> 8) & 0xFF) / 255.0;
  @override
  double get b => (_v & 0xFF) / 255.0;
  @override
  double get opacity => a;
  @override
  int get alpha => (_v >> 24) & 0xFF;
  @override
  int get red => (_v >> 16) & 0xFF;
  @override
  int get green => (_v >> 8) & 0xFF;
  @override
  int get blue => _v & 0xFF;

  @override
  bool operator ==(Object other) => other is Color && other.toARGB32() == _v;
  @override
  int get hashCode => _v.hashCode;
}

/// light / dark / follow the phone. Default: follow the phone.
class ThemeModeController extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  @override
  ThemeMode build() {
    _load();
    return ThemeMode.system;
  }

  Future<void> _load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      state = ThemeMode.values.firstWhere((m) => m.name == saved, orElse: () => ThemeMode.system);
    } catch (_) {}
  }

  Future<void> set(ThemeMode mode) async {
    state = mode;
    try {
      await (await SharedPreferences.getInstance()).setString(_key, mode.name);
    } catch (_) {}
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(ThemeModeController.new);

/// Keeps [AppColors.dark] in step with the theme the app is actually showing and repaints everything when it changes.
class ThemeSync extends StatefulWidget {
  final Widget child;
  const ThemeSync({super.key, required this.child});

  @override
  State<ThemeSync> createState() => _ThemeSyncState();
}

class _ThemeSyncState extends State<ThemeSync> {
  bool? _applied;

  void _rebuildAll(Element e) {
    e.markNeedsBuild();
    e.visitChildren(_rebuildAll);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final first = _applied == null;
    if (_applied != dark) {
      AppColors.dark = dark;
      _applied = dark;
      if (!first) {
        // const widgets are skipped by a normal rebuild; mark every element dirty once
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted) _rebuildAll(context as Element);
        });
      }
    }
    return widget.child;
  }
}

/// The five accent gradients the user can pick in Profile > Theme. Each has four slots: the main gradient's
/// start and end (kBrandGradient) and the brand colour with its lighter partner (AppTheme.primaryBlue,
/// AppTheme.brandGradient).
const accentPalettes = <(String, List<int>)>[
  ('Purple-Blue', [0xFF7C3AED, 0xFF4F46E5, 0xFF6D4AFF, 0xFF9B5CFF]),
  ('Cyan-Teal', [0xFF06B6D4, 0xFF0D9488, 0xFF0891B2, 0xFF22D3EE]),
  ('Pink-Orange', [0xFFEC4899, 0xFFF97316, 0xFFDB2777, 0xFFFB923C]),
  ('Green-Lime', [0xFF16A34A, 0xFF65A30D, 0xFF15803D, 0xFF84CC16]),
  ('Indigo-Violet', [0xFF4338CA, 0xFF8B5CF6, 0xFF4F46E5, 0xFFA78BFA]),
];

/// A brand colour that follows the chosen accent, read when it is painted (like [DynColor]), so the
/// app's `const` gradients change too. [ThemeSync]-style repaint happens when the accent changes.
class AccentColor extends Color {
  final int slot;
  const AccentColor(this.slot) : super(0xFF6D4AFF);

  static int index = 0;
  int get _v => accentPalettes[index.clamp(0, accentPalettes.length - 1)].$2[slot];

  @override
  int get value => _v;
  @override
  int toARGB32() => _v;
  @override
  double get a => ((_v >> 24) & 0xFF) / 255.0;
  @override
  double get r => ((_v >> 16) & 0xFF) / 255.0;
  @override
  double get g => ((_v >> 8) & 0xFF) / 255.0;
  @override
  double get b => (_v & 0xFF) / 255.0;
  @override
  double get opacity => a;
  @override
  int get alpha => (_v >> 24) & 0xFF;
  @override
  int get red => (_v >> 16) & 0xFF;
  @override
  int get green => (_v >> 8) & 0xFF;
  @override
  int get blue => _v & 0xFF;

  @override
  bool operator ==(Object other) => other is Color && other.toARGB32() == _v;
  @override
  int get hashCode => _v.hashCode;
}

class AccentController extends Notifier<int> {
  static const _key = 'accent_index';

  @override
  int build() {
    _load();
    return 0;
  }

  Future<void> _load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getInt(_key);
      if (saved != null && saved >= 0 && saved < accentPalettes.length) state = saved;
    } catch (_) {}
  }

  Future<void> set(int i) async {
    state = i;
    try {
      await (await SharedPreferences.getInstance()).setInt(_key, i);
    } catch (_) {}
  }
}

final accentProvider = NotifierProvider<AccentController, int>(AccentController.new);
