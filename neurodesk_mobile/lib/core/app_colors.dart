import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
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
