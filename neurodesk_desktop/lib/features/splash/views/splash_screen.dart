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

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Stack(children: [
 const Positioned.fill(child: AnimatedBackdrop()),
 Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: staggerList([
            ScaleIn(child: PulseGlow(color: AppTheme.primaryBlue, child: Image.asset('assets/images/applogo.png', width: 120, height: 120))),
            SizedBox(height: responsive.paddingMargin20),
            Text(tr('NeuroDesk AI'),
              style: TextStyle(
                fontSize: responsive.fontTitle * 0.7,
                fontWeight: FontWeight.bold,
                color: AppTheme.textDark,
              ),
            ),
            SizedBox(height: responsive.paddingMargin8),
            Text(tr('Your Personal AI Assistant'),
              style: TextStyle(fontSize: responsive.fontLabel, color: AppTheme.textLight),
            ),
            SizedBox(height: responsive.paddingMargin40 * 1.5),
            SizedBox(
              width: 200,
              child: LinearProgressIndicator(
                backgroundColor: AppTheme.borderGrey,
                valueColor: AlwaysStoppedAnimation<Color>(AppTheme.primaryBlue),
              ),
            ),
            SizedBox(height: responsive.paddingMargin15),
            Text(_status, style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight)),
          ]),
        ),
      ),
 ]),
    );
  }
}
