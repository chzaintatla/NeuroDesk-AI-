import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/auth/views/onboarding_screen.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/core/i18n.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _checkFirstOpen();
  }

  Future<bool> _validateToken() async {
    try {
      final response = await apiClient.get('/auth/profile');
      return response.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) return false;
      // Network error — assume token might be valid; let the app proceed
      return true;
    } catch (_) {
      return true;
    }
  }

  Future<void> _checkFirstOpen() async {
    await Future.delayed(const Duration(seconds: 2));
    if (!mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final isFirstOpen = prefs.getBool('first_open') ?? true;
    final token = prefs.getString('access_token');
    final isLoggedIn = token != null && token.isNotEmpty;
    final deviceId = prefs.getInt('paired_device_id');
    final isPaired = deviceId != null;

    Widget destination;

    if (isFirstOpen) {
      await prefs.setBool('first_open', false);
      destination = const OnboardingScreen();
    } else if (!isLoggedIn) {
      destination = const LoginScreen();
    } else {
      // Token exists — validate with server before proceeding
      final tokenValid = await _validateToken();
      if (!tokenValid) {
        final prefs2 = await SharedPreferences.getInstance();
        await prefs2.remove('access_token');
        destination = const LoginScreen();
      } else if (!isPaired) {
        destination = const QRScannerScreen();
      } else {
        destination = const MainLayout();
      }
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => destination),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The same dark artwork is used in light and dark mode.
    return Scaffold(
      backgroundColor: const Color(0xFF05041A),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset('assets/images/splash_bg.png', fit: BoxFit.cover, alignment: Alignment.bottomCenter),
          // keeps the title readable over the artwork
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.center, colors: [Color(0xB3030214), Colors.transparent]),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                SizedBox(height: MediaQuery.of(context).size.height * 0.1),
                ScaleIn(
                  child: Image.asset('assets/images/applogo.png', height: 84, errorBuilder: (_, _, _) => const Icon(Icons.psychology, size: 80, color: Colors.white)),
                ),
                const SizedBox(height: 8),
                FadeSlideIn(
                  delay: const Duration(milliseconds: 300),
                  child: const Text.rich(
                    TextSpan(children: [
                      TextSpan(text: 'NeuroDesk ', style: TextStyle(color: Colors.white)),
                      TextSpan(text: 'AI', style: TextStyle(color: Color(0xFFB07CFF))),
                    ]),
                    style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 8),
                FadeSlideIn(
                  delay: const Duration(milliseconds: 520),
                  child: Text(tr('Your AI-Powered Desktop Assistant'), style: TextStyle(color: Color(0xFFD8D4FF), fontSize: 16)),
                ),
                const Spacer(),
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 2200),
                  curve: Curves.easeInOut,
                  builder: (_, v, _) => Container(
                    width: MediaQuery.of(context).size.width * 0.78,
                    height: 5,
                    alignment: Alignment.centerLeft,
                    decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)),
                    child: FractionallySizedBox(
                      widthFactor: 0.18 + 0.82 * v,
                      child: Container(decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(10))),
                    ),
                  ),
                ),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
