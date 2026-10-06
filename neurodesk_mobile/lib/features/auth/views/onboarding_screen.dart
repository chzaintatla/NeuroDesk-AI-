import 'package:flutter/material.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  final List<Map<String, String>> _onboardingData = [
    {
      'title': 'Control Your Computer\nFrom Anywhere',
      'description': 'Manage your desktop using simple natural language commands.',
      'image': 'assets/images/onboarding1.png',
    },
    {
      'title': 'Your Personal\nAI Assistant',
      'description': 'Ask NeuroDesk AI to install software, manage files and automate tasks.',
      'image': 'assets/images/onboarding2.png',
    },
    {
      'title': 'Automate\nDaily Work',
      'description': 'Open apps, browse websites, send emails and schedule tasks automatically.',
      'image': 'assets/images/onboarding3.png',
    },
  ];

  void _nextPage() {
    if (_currentPage < _onboardingData.length - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    } else {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    }
  }

  Widget _buildDots() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(
        _onboardingData.length,
        (index) => AnimatedContainer(
          duration: kAnimMedium,
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          width: _currentPage == index ? 24 : 8,
          height: 8,
          decoration: BoxDecoration(
            color: _currentPage == index ? AppTheme.primaryBlue : const Color(0xFFD1D5DB),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
    );
  }

  Widget _buildPage(int index) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 40.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Spacer(),
          if (_onboardingData[index].containsKey('image'))
            Expanded(
              child: Center(
                child: ScaleIn(child: Floating(child: Image.asset(
                  _onboardingData[index]['image']!,
                  fit: BoxFit.contain,
                ))),
              ),
            ),
          const SizedBox(height: 48),
          FadeSlideIn(delay: const Duration(milliseconds: 150), child: _buildCenteredTitle(_onboardingData[index]['title']!)),
          const SizedBox(height: 16),
          FadeSlideIn(
            delay: const Duration(milliseconds: 280),
            child: Text(
              _onboardingData[index]['description']!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 16),
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _buildCenteredTitle(String title) {
    return Text(
      title,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 28),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                onPageChanged: (index) {
                  setState(() {
                    _currentPage = index;
                  });
                },
                itemCount: _onboardingData.length,
                itemBuilder: (context, index) {
                  return _buildPage(index);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(builder: (_) => const LoginScreen()),
                      );
                    },
                    child: const Text('Skip', style: TextStyle(color: AppTheme.textDark, fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  _buildDots(),
                  PressScale(child: ElevatedButton(
                    onPressed: _nextPage,
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                    ),
                    child: Text(_currentPage == _onboardingData.length - 1 ? 'Get Started' : 'Next', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  )),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

}
