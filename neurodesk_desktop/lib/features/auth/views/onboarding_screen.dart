import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/onboarding_viewmodel.dart';

class OnboardingData {
  final String title;
  final String description;
  final String imagePath;

  OnboardingData({required this.title, required this.description, required this.imagePath});
}

class OnboardingScreen extends ConsumerWidget {
  const OnboardingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentPage = ref.watch(onboardingPageIndexProvider);
    final PageController pageController = PageController(initialPage: currentPage);

    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    final List<OnboardingData> pages = [
      OnboardingData(
        title: "Welcome to\nNeuroDesk Ai",
        description: "Control your desktop from anywhere with the power of AI.",
        imagePath: 'assets/images/onboarding1.png',
      ),
      OnboardingData(
        title: "Smart Automation",
        description: "Open apps, manage files, browse the web, send emails and do much more - just by typing or speaking.",
        imagePath: 'assets/images/onboarding2.png',
      ),
      OnboardingData(
        title: "AI That Learns You",
        description: "NeuroDesk Ai remembers your habits and preferences to become smarter every day.",
        imagePath: 'assets/images/onboarding3.png',
      ),
      OnboardingData(
        title: "Secure & Private",
        description: "Your data stays safe and private with end-to-end encryption and secure connection.",
        imagePath: 'assets/images/onboarding4.png',
      ),
    ];

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Stack(children: [
 const Positioned.fill(child: AnimatedBackdrop()),
 Center(
        child: Container(
          width: responsive.isWeb ? 800 : double.infinity, // Constrain width on wide screens
          padding: EdgeInsets.all(responsive.paddingMargin40),
          child: Column(
            children: staggerList([
              Expanded(
                child: PageView.builder(
                  controller: pageController,
                  onPageChanged: (index) {
                    ref.read(onboardingPageIndexProvider.notifier).setIndex(index);
                  },
                  itemCount: pages.length,
                  itemBuilder: (context, index) {
                    return _buildPage(context, pages[index], responsive);
                  },
                ),
              ),
              // Page Indicators
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  pages.length,
                  (index) => Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: currentPage == index ? 12 : 8,
                    height: currentPage == index ? 12 : 8,
                    decoration: BoxDecoration(
                      color: currentPage == index ? AppTheme.primaryBlue : AppTheme.borderGrey,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
              SizedBox(height: responsive.paddingMargin30),
              // Next / Get Started Button
              SizedBox(
                width: double.infinity, // Full width inside the constrained container
                height: responsive.buttonStyle,
                child: PressScale(child: ElevatedButton(
                  onPressed: () {
                    if (currentPage < pages.length - 1) {
                      pageController.nextPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut,
                      );
                    } else {
                      context.go('/login');
                    }
                  },
                  child: Text(
                    currentPage == pages.length - 1 ? "Get Started" : "Next",
                    style: TextStyle(fontSize: responsive.fontButton),
                  ),
                )),
              ),
            ]),
          ),
        ),
      ),
 ]),
    );
  }

  Widget _buildPage(BuildContext context, OnboardingData data, ResponsiveLayout responsive) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          data.title,
          style: TextStyle(
            fontSize: responsive.fontTitle * 0.8,
            fontWeight: FontWeight.w600,
            color: AppTheme.textDark,
          ),
        ),
        SizedBox(height: responsive.paddingMargin20),
        Text(
          data.description,
          style: TextStyle(
            fontSize: responsive.fontLabel,
            color: AppTheme.textLight,
          ),
        ),
        SizedBox(height: responsive.paddingMargin40 * 2),
        Center(
          child: Image.asset(
            data.imagePath,
            height: responsive.containerWidth * 0.6,
            fit: BoxFit.contain,
          ),
        ),
      ],
    );
  }
}
