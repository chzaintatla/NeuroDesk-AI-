import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_mobile/core/theme.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';
import 'package:neurodesk_mobile/core/network/network_config.dart';
import 'package:neurodesk_mobile/features/auth/views/onboarding_screen.dart';
import 'package:neurodesk_mobile/features/auth/views/login_screen.dart';
import 'package:neurodesk_mobile/features/auth/views/server_config_screen.dart';
import 'package:neurodesk_mobile/features/dashboard/views/main_layout.dart';
import 'package:neurodesk_mobile/features/dashboard/views/qr_scanner_screen.dart';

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
    final serverConfigured = await isServerUrlConfigured();
    final token = prefs.getString('access_token');
    final isLoggedIn = token != null && token.isNotEmpty;
    final deviceId = prefs.getInt('paired_device_id');
    final isPaired = deviceId != null;

    Widget destination;

    if (!serverConfigured) {
      // No server URL — must configure first
      if (isFirstOpen) await prefs.setBool('first_open', false);
      destination = const ServerConfigScreen();
    } else if (isFirstOpen) {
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

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => destination),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.cardDark,
      body: SafeArea(
        child: Column(
          children: [
            const Spacer(flex: 2),
            Image.asset(
              'assets/images/app_logo.png',
              height: 180,
            ),
            const SizedBox(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'NeuroDesk ',
                  style: Theme.of(context).textTheme.displayLarge?.copyWith(
                        color: Colors.white,
                        fontSize: 40,
                      ),
                ),
                Text(
                  'AI',
                  style: Theme.of(context).textTheme.displayLarge?.copyWith(
                        color: AppTheme.primaryBlue,
                        fontSize: 40,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Think. Command. Done.',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Colors.white,
                    fontSize: 20,
                  ),
            ),
            const Spacer(flex: 3),
            SizedBox(
              width: 180,
              height: 6,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: const LinearProgressIndicator(
                  color: AppTheme.primaryBlue,
                  backgroundColor: Colors.white24,
                ),
              ),
            ),
            const SizedBox(height: 64),
          ],
        ),
      ),
    );
  }
}
