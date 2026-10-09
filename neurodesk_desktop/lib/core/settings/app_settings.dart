import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App-wide choices made in Settings and kept between runs: theme and language.
class AppSettings {
  final ThemeMode themeMode;
  final String language; // 'en' | 'ur'

  const AppSettings({this.themeMode = ThemeMode.system, this.language = 'en'});

  AppSettings copyWith({ThemeMode? themeMode, String? language}) =>
      AppSettings(themeMode: themeMode ?? this.themeMode, language: language ?? this.language);

  static const supportedLanguages = {'en': 'English', 'ur': 'اردو (Urdu)'};

  static AppSettings fromPrefs(SharedPreferences prefs) {
    final mode = switch (prefs.getString('theme_mode')) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system };
    final lang = prefs.getString('language') ?? 'en';
    return AppSettings(themeMode: mode, language: supportedLanguages.containsKey(lang) ? lang : 'en');
  }
}

/// Read once in main() before the app starts, so the first frame already has the right theme.
final initialSettingsProvider = Provider<AppSettings>((_) => const AppSettings());

class AppSettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.read(initialSettingsProvider);

  Future<void> setThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('theme_mode', mode.name);
  }

  Future<void> setLanguage(String code) async {
    if (!AppSettings.supportedLanguages.containsKey(code)) return;
    state = state.copyWith(language: code);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('language', code);
  }
}

final appSettingsProvider = NotifierProvider<AppSettingsNotifier, AppSettings>(AppSettingsNotifier.new);

/// The brightness actually in use: the chosen theme, or Windows' own setting for "system".
final platformBrightnessProvider = NotifierProvider<_PlatformBrightness, Brightness>(_PlatformBrightness.new);

class _PlatformBrightness extends Notifier<Brightness> {
  @override
  Brightness build() => WidgetsBinding.instance.platformDispatcher.platformBrightness;
  void update(Brightness b) => state = b;
}

final isDarkProvider = Provider<bool>((ref) {
  final mode = ref.watch(appSettingsProvider).themeMode;
  if (mode == ThemeMode.system) return ref.watch(platformBrightnessProvider) == Brightness.dark;
  return mode == ThemeMode.dark;
});
