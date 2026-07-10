import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/theme.dart';
import 'package:neurodesk_mobile/features/auth/views/splash_screen.dart';

void main() {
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
