import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'core/theme.dart';
import 'core/settings/app_settings.dart';
import 'core/i18n.dart' as i18n;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/config/app_config.dart';
import 'core/config/agent_key.dart';
import 'core/routing/app_router.dart';
import 'features/agent/viewmodels/agent_provider.dart';
import 'features/agent/services/python_agent_launcher.dart';

void main(List<String> args) async {
  // Windows starts the app at sign-in with --autostart; the "Start with Windows" switch opts out
  // (the same flag file the agent checks, see AgentProcessController).
  if (args.contains('--autostart') && Platform.isWindows) {
    final base = Platform.environment['LOCALAPPDATA'] ?? Platform.environment['USERPROFILE'] ?? '.';
    if (File('$base${Platform.pathSeparator}NeuroDesk${Platform.pathSeparator}autostart.off').existsSync()) exit(0);
  }
  WidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.fromPrefs(await SharedPreferences.getInstance());
  runApp(
    ProviderScope(
      overrides: [initialSettingsProvider.overrideWithValue(settings)],
      child: const NeuroDeskApp(),
    ),
  );
}

class NeuroDeskApp extends ConsumerStatefulWidget {
  const NeuroDeskApp({super.key});

  @override
  ConsumerState<NeuroDeskApp> createState() => _NeuroDeskAppState();
}

class _NeuroDeskAppState extends ConsumerState<NeuroDeskApp> with WidgetsBindingObserver {
  // Kept here: `ref` cannot be used in dispose(), and the agent must still be stopped when the app closes.
  late final _agentLauncher = ref.read(pythonAgentLauncherProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _agentLauncher; // read now, while ref is usable
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  /// Windows switched between light and dark: follow it when the theme is set to "System".
  @override
  void didChangePlatformBrightness() {
    ref.read(platformBrightnessProvider.notifier).update(WidgetsBinding.instance.platformDispatcher.platformBrightness);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _agentLauncher.stop();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    // Auto-start local agent server
    final info = NetworkInfo();
    final ip = await info.getWifiIP() ?? '127.0.0.1';
    await ref.read(agentProvider.notifier).startServer(ip);

    // Auto-start the Python multi-step plan executor (neurodesk_agent), if it
    // isn't already running. Best-effort: single-step commands work fine
    // without it, so a failure here is logged, not fatal.
    unawaited(ref.read(pythonAgentLauncherProvider).ensureRunning());
    ref.read(pythonAgentLauncherProvider).startWatchdog(); // and restart it if it stops while the app is open

    // If already logged in, register device and connect WebSocket
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token != null && token.isNotEmpty) {
      await _registerAndConnect(token);
    }
  }

  Future<void> _registerAndConnect(String token) async {
    try {
      const baseUrl = AppConfig.backendUrl;
      final prefs = await SharedPreferences.getInstance();
      // Try to get existing devices
      final listResp = await http.get(
        Uri.parse('$baseUrl/devices/'),
        headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
      );

      int? deviceId;

      if (listResp.statusCode == 200) {
        final devices = jsonDecode(listResp.body) as List;
        // Look for a Windows desktop device
        final desktop = devices.where((d) => d['os'] == 'Windows').toList();
        if (desktop.isNotEmpty) {
          deviceId = desktop.first['id'] as int;
          // Update status to online
          await http.put(
            Uri.parse('$baseUrl/devices/$deviceId'),
            headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
            body: jsonEncode({'status': 'online'}),
          );
        }
      }

      if (deviceId == null) {
        // Register this desktop
        final regResp = await http.post(
          Uri.parse('$baseUrl/devices/register'),
          headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
          body: jsonEncode({'device_name': 'NeuroDesk Agent', 'os': 'Windows', 'status': 'online'}),
        );
        if (regResp.statusCode == 200) {
          deviceId = jsonDecode(regResp.body)['id'] as int;
        }
      }

      if (deviceId != null) {
        // Save device id for other features
        await prefs.setInt('device_id', deviceId);
        // Connect WebSocket and start listening for remote commands
        ref.read(agentProvider.notifier).connectToBackend(deviceId);
        unawaited(_pushSystemInventory(baseUrl, token, deviceId));
      }
    } catch (e) {
      debugPrint('[Bootstrap] Error: $e');
    }
  }

  /// Best-effort system-discovery pass: ask the local Python agent for an OS/
  /// hardware/installed-apps snapshot and push it to the backend's
  /// system_inventory table. Retries a few times since this races the Python
  /// agent's own startup (PythonAgentLauncher.ensureRunning takes up to 15s
  /// on a cold start) — gives up quietly if it's still not up after that.
  Future<void> _pushSystemInventory(String baseUrl, String token, int deviceId) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        final discoverResp = await http
            .get(Uri.parse('http://127.0.0.1:8002/system/discover'), headers: AgentKey.headers())
            .timeout(const Duration(seconds: 10));
        if (discoverResp.statusCode != 200) return;

        final inventory = jsonDecode(discoverResp.body) as Map<String, dynamic>;
        await http.put(
          Uri.parse('$baseUrl/devices/$deviceId/inventory'),
          headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
          body: jsonEncode(inventory),
        );
        debugPrint('[Bootstrap] System inventory pushed for device $deviceId');
        return;
      } catch (e) {
        if (attempt == 4) {
          debugPrint('[Bootstrap] Inventory push skipped after retries: $e');
          return;
        }
        await Future.delayed(const Duration(seconds: 4));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final goRouter = ref.watch(routerProvider);
    final dark = ref.watch(isDarkProvider);
    final language = ref.watch(appSettingsProvider).language;
    AppTheme.dark = dark; // set before the screens below build, so they read this theme's colours and words
    i18n.lang = language;
    return MaterialApp.router(
      title: 'NeuroDesk AI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      routerConfig: goRouter,
      locale: Locale(language),
      supportedLocales: const [Locale('en'), Locale('ur')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      // a theme or language change rebuilds every screen (their colours and words are read while building)
      // the layout stays left-to-right in every language: only the words change, never where things are
      builder: (context, child) => Directionality(
        textDirection: TextDirection.ltr,
        child: KeyedSubtree(key: ValueKey('$dark/$language'), child: child ?? const SizedBox()),
      ),
    );
  }
}
