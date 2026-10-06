import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/features/auth/views/splash_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait only: the app is designed for upright phones and never rotates to landscape.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await NotificationService.instance.init();
  runApp(const ProviderScope(child: NeuroDeskApp()));
}

class NeuroDeskApp extends StatelessWidget {
  const NeuroDeskApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NeuroDesk AI',
      theme: AppTheme.lightTheme,
      debugShowCheckedModeBanner: false,
      home: const SplashScreen(),
    );
  }
}
