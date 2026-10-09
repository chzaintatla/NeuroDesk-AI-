import 'package:flutter/material.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';
import 'package:neurodesk/core/i18n.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  static final _pages = [
    (title: tr('Automate\nYour Desktop\nwith AI'), body: 'Let AI handle your repetitive tasks, so you can focus on what matters.', image: 'assets/images/onboarding1.png'),
    (title: tr('Work Across\nAll Your Apps'), body: 'Control apps, files, web and more using natural language.', image: 'assets/images/onboarding2.png'),
    (title: tr('Secure & Private'), body: 'Your data stays on your device with enterprise-grade security.', image: 'assets/images/onboarding3.png'),
  ];

  bool get _last => _currentPage == _pages.length - 1;

  void _finish() => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));

  void _next() {
    if (_last) return _finish();
    _pageController.nextPage(duration: kAnimMedium, curve: Curves.easeInOutCubic);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDarkTheme(context);
    return Scaffold(
      body: AuthBackground(
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: PageView.builder(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _currentPage = i),
                  itemCount: _pages.length,
                  itemBuilder: (context, i) {
                    final page = _pages[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        children: [
                          const SizedBox(height: 28),
                          FadeSlideIn(
                            key: ValueKey('t$i'),
                            child: Text(tr(page.title), textAlign: TextAlign.center, style: TextStyle(fontSize: 32, height: 1.15, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                          ),
                          const SizedBox(height: 14),
                          FadeSlideIn(
                            key: ValueKey('b$i'),
                            delay: const Duration(milliseconds: 140),
                            child: Text(tr(page.body), textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.45, color: AppTheme.textLight)),
                          ),
                          Expanded(
                            child: Center(
                              child: ScaleIn(
                                key: ValueKey('i$i'),
                                child: Floating(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 12),
                                    child: Image.asset(page.image, fit: BoxFit.contain),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _pages.length; i++)
                    AnimatedContainer(
                      duration: kAnimMedium,
                      curve: Curves.easeOutCubic,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: _currentPage == i ? 24 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: _currentPage == i ? AppTheme.primaryBlue : (dark ? const Color(0xFF3A3768) : const Color(0xFFD1D5DB)),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
                child: GradientButton(label: _last ? 'Get Started' : 'Next', onPressed: _next),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
