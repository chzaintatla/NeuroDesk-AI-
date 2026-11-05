// Renders the redesigned screens in light and dark mode to PNG files and fails on any layout error.
// Output folder: the SHOT_DIR environment variable (default: build/shots).
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/auth/views/email_verified_screen.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/auth/views/onboarding_screen.dart';
import 'package:neurodesk/features/auth/views/otp_verification_screen.dart';
import 'package:neurodesk/features/auth/views/register_screen.dart';
import 'package:neurodesk/features/auth/views/splash_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/chat/views/chat_screen.dart';
import 'package:neurodesk/features/history/views/history_screen.dart';
import 'package:neurodesk/features/tasks/task_screens.dart';
import 'package:neurodesk/features/tools/views/create_task_screen.dart';
import 'package:neurodesk/features/tools/views/tools_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screen.dart';
import 'package:neurodesk/features/profile/views/edit_profile_screen.dart';
import 'package:neurodesk/features/profile/views/account_info_screen.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart';
import 'package:neurodesk/features/profile/views/neuro_memory_screen.dart';
import 'package:neurodesk/features/profile/views/defaults_screen.dart';
import 'package:neurodesk/features/profile/views/email_accounts_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/core/i18n.dart' as i18n;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../apps_schedules_test.dart' show FakeServer;

final _shotDir = Platform.environment['SHOT_DIR'] ?? 'build/shots';

Future<void> _loadFont(String family, String path) async {
  final bytes = await File(path).readAsBytes();
  final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

void main() {
  late FakeServer server;
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? 'C:/flutter/src/flutter';

  setUpAll(() async {
    AppTheme.useGoogleFonts = false;
    // permission_handler has no platform in tests: answer 'granted' (1)
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/permissions/methods'), (call) async => call.method == 'checkPermissionStatus' ? 1 : null);
    await _loadFont('Roboto', '$sdk/bin/cache/artifacts/material_fonts/roboto-regular.ttf');
    // Urdu glyphs for the right-to-left runs (Roboto has none); Arial ships with Windows
    if (File('C:/Windows/Fonts/arial.ttf').existsSync()) await _loadFont('UrduTest', 'C:/Windows/Fonts/arial.ttf');
    await _loadFont('MaterialIcons', '$sdk/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
    await Directory(_shotDir).create(recursive: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({'paired_device_id': 1, 'access_token': 't', 'first_open': false, 'notif_prompted': true});
    server = FakeServer();
    final now = DateTime.now().toUtc();
    String ts(int minutesAgo) => now.subtract(Duration(minutes: minutesAgo)).toIso8601String();
    server.routes['GET /auth/profile'] = (o) => {'id': 123, 'name': 'Zain Ul Abidin', 'email': 'zain@example.com', 'created_at': '2024-01-10T08:00:00Z'};
    server.routes['GET /devices/'] = (o) => [
          {'id': 1, 'device_name': 'ZAIN-PC', 'os': 'Windows 11', 'user_id': 1}
        ];
    server.routes['GET /commands/history'] = (o) => [
          {'id': 3, 'user_id': 1, 'device_id': 1, 'command': 'Open VS Code', 'status': 'completed', 'created_at': ts(2), 'result': 'Opened'},
          {'id': 2, 'user_id': 1, 'device_id': 1, 'command': 'Organize Downloads folder by file type and date', 'status': 'completed', 'created_at': ts(25), 'result': 'ok'},
          {'id': 1, 'user_id': 1, 'device_id': 1, 'command': 'Web Research: best laptops 2026', 'status': 'failed', 'created_at': ts(70), 'result': 'x'},
        ];
    server.routes['GET /notifications/'] = (o) => [
          {'id': 1, 'title': 'Task completed', 'message': 'Open VS Code', 'kind': 'task', 'is_read': false, 'created_at': ts(2)},
          {'id': 2, 'title': 'Approval needed', 'message': 'Shut down', 'kind': 'permission', 'is_read': false, 'created_at': ts(5)},
          {'id': 3, 'title': 'Schedule ran', 'message': 'Standup', 'kind': 'schedule', 'is_read': true, 'created_at': ts(50)},
        ];
    server.routes['GET /actions/catalog'] = (o) => {'groups': []};
    Map<String, dynamic> m(int id, String role, String text, {String type = 'text', int? cmd, String? st, String? command}) => {
          'id': id, 'conversation_id': 5, 'role': role, 'content': text, 'message_type': type, 'command_id': cmd,
          if (cmd != null) 'command_status': st, 'meta': command == null ? {} : {'command': command}, 'created_at': ts(30 - id),
        };
    server.routes['GET /conversations'] = (o) => [
          {'id': 5, 'title': 'VS Code project setup', 'preview': 'Opened Visual Studio Code', 'last_message_at': ts(3), 'is_archived': false},
          {'id': 4, 'title': 'Backend development', 'preview': 'Run the FastAPI server', 'last_message_at': ts(120), 'is_archived': false},
          {'id': 3, 'title': 'Browser automation', 'preview': 'Open YouTube in Chrome', 'last_message_at': DateTime.now().toUtc().subtract(const Duration(days: 1)).toIso8601String(), 'is_archived': false},
          {'id': 2, 'title': 'File organization', 'preview': 'Find zain cv.pdf', 'last_message_at': DateTime.now().toUtc().subtract(const Duration(days: 4)).toIso8601String(), 'is_archived': false},
          {'id': 1, 'title': 'Email automation', 'preview': 'Draft a reply', 'last_message_at': DateTime.now().toUtc().subtract(const Duration(days: 20)).toIso8601String(), 'is_archived': false},
        ];
    server.routes['GET /conversations/5'] = (o) => {'id': 5, 'title': 'VS Code project setup', 'preview': '', 'is_archived': false};
    server.routes['GET /conversations/5/messages?limit=50'] = (o) => {
          'has_more': false,
          'messages': [
            m(1, 'user', 'Open VS Code'),
            m(2, 'assistant', 'On it: Open VS Code', type: 'task', cmd: 1, st: 'completed', command: 'Open VS Code'),
            m(3, 'assistant', 'Opened Visual Studio Code', type: 'result', cmd: 1),
            m(4, 'user', 'Open my NeuroDesk project'),
            m(5, 'assistant', 'On it: Open my NeuroDesk project', type: 'task', cmd: 2, st: 'running', command: 'Open my NeuroDesk project'),
          ],
        };
    server.routes['GET /commands/1/result'] = (o) => {'command_id': 1, 'status': 'completed', 'output': '', 'started_at': ts(3), 'ended_at': DateTime.now().toUtc().subtract(const Duration(minutes: 2)).subtract(const Duration(seconds: 36)).toIso8601String()};
    server.routes['GET /commands/1'] = (o) => {'id': 1, 'command': 'Open VS Code and create project'};
    server.routes['GET /commands/2/result'] = (o) => {'command_id': 2, 'status': 'running', 'output': ''};
    server.routes['GET /commands/3/result'] = (o) => {'command_id': 3, 'status': 'completed', 'output': ''}; // the home screen's newest task
    server.routes['GET /habits/summary'] = (o) => {'top_habits': []};
    server.routes['GET /commands/2'] = (o) => {'id': 2, 'command': 'Open VS Code and create a new project folder'};
    server.routes['GET /preferences'] = (o) => {'auto_screenshot': 'on', 'preferred_browser': 'chrome', 'preferred_profile:chrome': 'Profile 2'};
    server.routes['GET /memory/'] = (o) => [{'id': 1, 'key': '', 'content': r'My FYP project is in F:\Fyp', 'tags': []}];
    server.routes['GET /habits/'] = (o) => [{'id': 1, 'habit': 'Open VS Code', 'frequency': 7, 'last_used': ts(10)}];
    server.routes['GET /permissions/settings'] = (o) => [for (final c in ['files', 'applications', 'browser', 'email', 'terminal', 'system']) {'category': c, 'mode': 'ask_every_time'}];
    server.routes['GET /permissions/audit-log?limit=100'] = (o) => [{'id': 1, 'action': 'permission_check', 'result': 'allowed', 'category': 'applications', 'created_at': ts(5)}];
    ApiClient().useAdapterForTesting(server);
  });

  Future<void> shoot(WidgetTester t, String name, Widget screen, {required ThemeMode mode, void Function(ProviderContainer)? seed, Future<void> Function(WidgetTester)? act, String lang = 'en', Size size = const Size(390, 844)}) async {
    i18n.lang = lang;
    addTearDown(() => i18n.lang = 'en');
    t.view.physicalSize = Size(size.width * 2, size.height * 2);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final key = GlobalKey();
    // a fixed PC status: screenshots stay the same, and no status poll outlives the test
    final container = ProviderContainer(overrides: [pcStatusProvider.overrideWith(_FixedPcStatus.new), pendingApprovalsProvider.overrideWith(_NoApprovals.new)]);
    addTearDown(container.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Consumer(builder: (context, ref, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme.copyWith(textTheme: AppTheme.lightTheme.textTheme.apply(fontFamily: lang == 'ur' ? 'UrduTest' : 'Roboto')),
          darkTheme: AppTheme.darkTheme.copyWith(textTheme: AppTheme.darkTheme.textTheme.apply(fontFamily: lang == 'ur' ? 'UrduTest' : 'Roboto')),
          themeMode: mode,
          locale: Locale(lang),
          supportedLocales: const [Locale('en'), Locale('ur')],
          localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
          builder: (context, child) => Directionality(textDirection: TextDirection.ltr, child: ThemeSync(child: RepaintBoundary(key: key, child: child!))),
          home: screen,
        );
      }),
    ));
    await t.runAsync(() async {
      for (final a in ['splash_bg', 'home_bg', 'onboarding1', 'onboarding2', 'onboarding3', 'applogo']) {
        await precacheImage(AssetImage('assets/images/$a.png'), t.element(find.byType(Scaffold).first));
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    if (seed != null) seed(container);
    if (act != null) await act(t);
    await t.pump(const Duration(milliseconds: 1500));
    await t.pump(const Duration(milliseconds: 1500));
    // the fake server answers on real time: let it, then let the entrance animations finish
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await t.pump(const Duration(milliseconds: 2000));
    await t.pump(const Duration(milliseconds: 2000));
    final problem = t.takeException();
    await t.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_shotDir/$name.png').writeAsBytes(data!.buffer.asUint8List());
    });
    expect(problem, isNull, reason: '$name should lay out without errors');
  }

  // ignore: unused_element
  void seedChat(ProviderContainer c) {
    final vm = c.read(chatViewModelProvider.notifier);
    vm.addMessage(ChatMessage(text: 'Open VS Code and create a new project folder', isUser: true, timestamp: '10:30'));
    vm.addMessage(ChatMessage(text: "On it! Open VS Code and create a new project folder", isUser: false, timestamp: '10:30', isTask: true, taskStatus: 'Completed', commandId: 1, command: 'Open VS Code and create a new project folder'));
    vm.addMessage(ChatMessage(text: 'Open Chrome', isUser: true, timestamp: '10:31'));
    vm.addMessage(ChatMessage(text: 'On it! Open Chrome', isUser: false, timestamp: '10:31', isTask: true, taskStatus: 'Running', commandId: 2, command: 'Open Chrome'));
  }

  void openSaved(ProviderContainer c) => c.read(conversationControllerProvider.notifier).open(5);
  final seeds = <String, void Function(ProviderContainer)>{'chat': openSaved, 'chat_drawer': openSaved};

  final screens = <String, Widget Function()>{
    'chat': () => const ChatScreen(),
    'chat_drawer': () => const ChatScreen(),
    'tools': () => const ToolsScreen(),
    'create_task': () => const CreateTaskScreen(),
    'executing': () => const ExecutionScreen(commandId: 2, command: 'Opening VS Code and creating a new project folder'),
    'task_done': () => const TaskResultScreen(commandId: 1, command: 'Open VS Code and create project'),
    'history': () => const HistoryScreen(),
    'profile': () => const ProfileScreen(),
    'edit_profile': () => const EditProfileScreen(),
    'account_info': () => const AccountInfoScreen(),
    'settings': () => const SettingsScreen(),
    'notif_prefs': () => const NotificationPrefsScreen(),
    'drawer': () => const MainLayout(),
    'splash': () => const SplashScreen(),
    'onboarding': () => const OnboardingScreen(),
    'login': () => const LoginScreen(),
    'register': () => const RegisterScreen(),
    'otp': () => const OtpVerificationScreen(email: 'zain@example.com'),
    'verified': () => const EmailVerifiedScreen(),
    'home': () => const MainLayout(),
    'about': () => const AboutScreen(),
    'neuro_memory': () => const NeuroMemoryScreen(),
    'defaults': () => const DefaultsScreen(),
    'email_accounts': () => const EmailAccountsScreen(),
    'language': () => const LanguageScreen(),
    'privacy': () => const DataPrivacyScreen(),
    'help': () => const HelpScreen(),
    'subscription': () => const SubscriptionScreen(),
    'preferences': () => const PreferencesScreen(),
    'activity_log': () => const ActivityLogScreen(),
  };

  // every screen: light and dark, English and Urdu (right-to-left) on a normal phone; then a small phone
  final variants = <(ThemeMode, String, Size)>[
    for (final mode in [ThemeMode.light, ThemeMode.dark])
      for (final lang in ['en', 'ur']) (mode, lang, const Size(390, 844)),
    (ThemeMode.light, 'en', const Size(320, 568)),
    (ThemeMode.dark, 'ur', const Size(320, 568)),
  ];
  for (final (mode, lang, size) in variants) {
    for (final e in screens.entries) {
      final tag = '${e.key}_${mode.name}_${lang}_${size.width.toInt()}';
      testWidgets(tag, (t) async {
        await shoot(t, tag, e.value(), mode: mode, lang: lang, size: size, seed: seeds[e.key], act: (e.key == 'drawer' || e.key == 'chat_drawer') ? (t) async { t.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer(); await t.pump(const Duration(milliseconds: 600)); } : null);
        // leave the splash's navigation timer and others to finish
        await t.pump(const Duration(seconds: 6));
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 3));
      });
    }
  }
}

class _FixedPcStatus extends PcStatusController {
  @override
  PcStatus build() => const PcStatus('online');
}

/// No approvals waiting, and no network or timers: the screens are photographed as they look when idle.
class _NoApprovals extends PendingApprovals {
  @override
  PendingState build() => const PendingState();
  @override
  Future<void> refresh() async {}
}
