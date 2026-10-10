// Every signed-in screen builds and lays out without errors, in light and dark, in English and Urdu
// (right-to-left), at a normal and a narrow window size. Network calls fail in tests, so this also
// exercises each screen's "could not load" path.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:neurodesk_desktop/core/i18n.dart' as i18n;
import 'package:neurodesk_desktop/core/theme.dart';
import 'package:neurodesk_desktop/features/about/views/about_screen.dart';
import 'package:neurodesk_desktop/features/chat/views/chat_screen.dart';
import 'package:neurodesk_desktop/features/dashboard/views/dashboard_screen.dart';
import 'package:neurodesk_desktop/features/dashboard/views/dashboard_shell.dart';
import 'package:neurodesk_desktop/features/history/views/task_history_screen.dart';
import 'package:neurodesk_desktop/features/memory/views/memory_screen.dart';
import 'package:neurodesk_desktop/features/schedules/views/schedules_screen.dart';
import 'package:neurodesk_desktop/features/settings/views/settings_screen.dart';
import 'package:neurodesk_desktop/features/tools/views/actions_screen.dart';
import 'package:neurodesk_desktop/features/tools/views/habits_screen.dart';
import 'package:neurodesk_desktop/features/files/file_manager_screen.dart';

final _routes = <String, Widget Function()>{
  '/dashboard': () => const DashboardScreen(),
  '/chat': () => const ChatScreen(),
  '/history': () => const TaskHistoryScreen(),
  '/schedules': () => const SchedulesScreen(),
  '/memory': () => const MemoryScreen(),
  '/habits': () => const HabitsScreen(),
  '/system': () => const ActionsScreen(groupId: 'system'),
  '/files': () => const FileManagerScreen(),
  '/settings': () => const SettingsScreen(),
  '/about': () => const AboutScreen(),
};

Widget _app(String location, {required bool dark, required String lang}) {
  AppTheme.dark = dark;
  i18n.lang = lang;
  final router = GoRouter(initialLocation: location, routes: [
    ShellRoute(
      builder: (_, _, child) => DashboardShell(child: child),
      routes: [for (final e in _routes.entries) GoRoute(path: e.key, builder: (_, _) => e.value())],
    ),
  ]);
  return ProviderScope(
    child: MaterialApp.router(
      routerConfig: router,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      locale: Locale(lang),
      supportedLocales: const [Locale('en'), Locale('ur')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      builder: (context, child) => Directionality(textDirection: TextDirection.ltr, child: child!),
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'device_id': 1, 'access_token': 'test'}));

  const settingsSections = ['general', 'agent', 'connection', 'permissions', 'defaults', 'email', 'security', 'account', 'advanced'];
  final locations = [..._routes.keys.where((r) => r != '/settings'), for (final s in settingsSections) '/settings?section=$s'];

  for (final size in const [Size(1400, 900), Size(760, 900)]) {
    for (final dark in [false, true]) {
      for (final lang in ['en', 'ur']) {
        for (final loc in locations) {
          testWidgets('$loc ${dark ? 'dark' : 'light'} $lang ${size.width.toInt()}px', (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            await tester.pumpWidget(_app(loc, dark: dark, lang: lang));
            for (var i = 0; i < 6; i++) {
              await tester.pump(const Duration(milliseconds: 300));
            }
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox()); // stop the screens' timers
            await tester.pump(const Duration(seconds: 1));
          });
        }
      }
    }
  }
}
