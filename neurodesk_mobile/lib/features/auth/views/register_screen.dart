import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/auth/views/otp_verification_screen.dart';
import 'package:neurodesk/features/auth/utils/password_validator.dart' show passwordValidationMessage, emailRegExp;
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';
import 'package:neurodesk/core/i18n.dart';

class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    final name = _nameController.text.trim();
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (name.isEmpty) return showStatusSnackBar(context, tr('Please enter your full name.'), kind: StatusKind.failed);
    if (!emailRegExp.hasMatch(email)) return showStatusSnackBar(context, tr('That email address does not look right.'), kind: StatusKind.failed);
    final problem = passwordValidationMessage(password);
    if (problem.isNotEmpty) return showStatusSnackBar(context, problem, kind: StatusKind.failed);

    final success = await ref.read(authViewModelProvider.notifier).register(name, email, password);
    if (!mounted) return;
    if (success) {
      showStatusSnackBar(context, tr('Account created! Enter the code we emailed you.'));
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => OtpVerificationScreen(email: email)));
    } else {
      showStatusSnackBar(context, ref.read(authViewModelProvider).error ?? 'Registration failed', kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authViewModelProvider);
    final pw = _passwordController.text;
    final rules = [
      ('At least 8 characters', pw.length >= 8),
      ('Upper and lower case letters and a number', RegExp(r'[a-z]').hasMatch(pw) && RegExp(r'[A-Z]').hasMatch(pw) && RegExp(r'\d').hasMatch(pw)),
      (r'A special character (@$!%*?&)', RegExp(r'[@$!%*?&]').hasMatch(pw)),
    ];

    return DoubleBackExitWrapper(
      child: Scaffold(
        body: AuthBackground(
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: staggerList([
                      const SizedBox(height: 8),
                      const Center(child: AccentTitle('Create Your', 'Account')),
                      const SizedBox(height: 10),
                      Text(tr('Join NeuroDesk Ai and unlock the power of AI on your desktop.'), textAlign: TextAlign.center, style: TextStyle(fontSize: 15, height: 1.4, color: AppTheme.textLight)),
                      const SizedBox(height: 26),
                      AuthField(label: tr('Full Name'), controller: _nameController, hint: 'Enter your full name', icon: Icons.person_outline, action: TextInputAction.next),
                      const SizedBox(height: 16),
                      AuthField(label: tr('Email Address'), controller: _emailController, hint: 'Enter your email', icon: Icons.mail_outline, keyboard: TextInputType.emailAddress, action: TextInputAction.next),
                      const SizedBox(height: 16),
                      AuthField(
                        label: tr('Password'),
                        controller: _passwordController,
                        hint: 'Create a strong password',
                        icon: Icons.lock_outline,
                        obscure: _obscure,
                        onChanged: (_) => setState(() {}),
                        suffix: IconButton(icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined), onPressed: () => setState(() => _obscure = !_obscure)),
                      ),
                      const SizedBox(height: 12),
                      for (final r in rules)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(children: [
                            AnimatedSwitcher(
                              duration: kAnimFast,
                              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                              child: Icon(r.$2 ? Icons.check_circle : Icons.check, key: ValueKey(r.$2), size: 18, color: r.$2 ? AppTheme.successGreen : AppTheme.textLight.withValues(alpha: 0.6)),
                            ),
                            const SizedBox(width: 8),
                            Expanded(child: Text(tr(r.$1), style: TextStyle(fontSize: 13.5, color: r.$2 ? AppTheme.textDark : AppTheme.textLight))),
                          ]),
                        ),
                      const SizedBox(height: 22),
                      GradientButton(label: tr('Create Account'), loading: authState.isLoading, onPressed: _register),
                      const SizedBox(height: 24),
                      SwitchLine(
                        text: 'Already have an account?',
                        action: 'Sign in',
                        onTap: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen())),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
