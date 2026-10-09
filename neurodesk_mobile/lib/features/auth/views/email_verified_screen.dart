import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/widgets/success_burst.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';
import 'package:neurodesk/core/i18n.dart';

/// Shown once the emailed code has been accepted.
class EmailVerifiedScreen extends StatefulWidget {
  const EmailVerifiedScreen({super.key});

  @override
  State<EmailVerifiedScreen> createState() => _EmailVerifiedScreenState();
}

class _EmailVerifiedScreenState extends State<EmailVerifiedScreen> {
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: AuthBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                children: [
                  const Spacer(flex: 2),
                  const SuccessBurst(),
                  const SizedBox(height: 18),
                  FadeSlideIn(delay: const Duration(milliseconds: 250), child: Text(tr('Email Verified!'), style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                  const SizedBox(height: 12),
                  FadeSlideIn(
                    delay: const Duration(milliseconds: 380),
                    child: Text(tr('Your email has been successfully verified. You can now sign in to your account.'), textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.45, color: AppTheme.textLight)),
                  ),
                  const Spacer(flex: 3),
                  GradientButton(label: tr('Continue to Sign In'), onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()))),
                  const SizedBox(height: 28),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
