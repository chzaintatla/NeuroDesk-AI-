import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/features/auth/views/splash_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  // Portrait only: the app is designed for upright phones and never rotates to landscape.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await NotificationService.instance.init();
  runApp(const ProviderScope(child: NeuroDeskApp()));
}

class NeuroDeskApp extends ConsumerWidget {
  const NeuroDeskApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    return MaterialApp(
      title: 'NeuroDesk AI',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: mode, // follows the phone unless the user picked one in Profile
      debugShowCheckedModeBanner: false,
      builder: (context, child) => ThemeSync(child: child ?? const SizedBox.shrink()),
      home: const SplashScreen(),
    );
  }
}
