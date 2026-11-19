import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/i18n.dart';

class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  String _status = 'Initializing Agent...';

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    await Future.delayed(const Duration(milliseconds: 800));
    _setStatus('Loading preferences...');
    await Future.delayed(const Duration(milliseconds: 600));

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');

    _setStatus('Checking authentication...');
    await Future.delayed(const Duration(milliseconds: 600));

    if (!mounted) return;
    final hasToken = token != null && token.isNotEmpty;
    final isFirstOpen = prefs.getBool('first_open') ?? true;

    if (hasToken) {
      _setStatus('Starting desktop agent...');
      await Future.delayed(const Duration(milliseconds: 500));
    }
    
    if (!mounted) return;

    if (isFirstOpen) {
      await prefs.setBool('first_open', false);
      if (!mounted) return;
      context.go('/onboarding');
    } else if (hasToken) {
      context.go('/dashboard');
    } else {
      context.go('/login');
    }
  }

  void _setStatus(String msg) {
    if (mounted) setState(() => _status = msg);
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    // Brand splash: always Deep Midnight, whichever theme is chosen.
    return Scaffold(
      backgroundColor: const Color(0xFF101522),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: staggerList([
            ScaleIn(child: PulseGlow(color: AppTheme.primaryBlue, child: Image.asset('assets/images/applogo.png', width: 120, height: 120))),
            SizedBox(height: responsive.paddingMargin20),
            Text(tr('NeuroDesk AI'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: Color(0xFFE8EBF3))),
            const SizedBox(height: 6),
            Text(tr('Your Personal AI Assistant'), style: const TextStyle(fontSize: 13, color: Color(0xFF8E97AA))),
            const SizedBox(height: 36),
            SizedBox(
              width: 140,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: const LinearProgressIndicator(minHeight: 3, backgroundColor: Color(0xFF202A3A), valueColor: AlwaysStoppedAnimation<Color>(AppTheme.cyanAccent)),
              ),
            ),
            const SizedBox(height: 14),
            Text(tr(_status), style: const TextStyle(fontSize: 12, color: Color(0xFF8E97AA))),
          ]),
        ),
      ),
    );
  }
}
