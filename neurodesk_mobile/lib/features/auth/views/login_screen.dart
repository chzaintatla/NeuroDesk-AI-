import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/views/register_screen.dart';
import 'package:neurodesk/features/auth/views/forgot_password_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';
import 'package:neurodesk/core/i18n.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _remember = true;
  int _failures = 0;

  @override
  void initState() {
    super.initState();
    _loadRemembered();
  }

  Future<void> _loadRemembered() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('remembered_email');
    if (email != null && mounted) _emailController.text = email;
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final email = _emailController.text.trim();
    final success = await ref.read(authViewModelProvider.notifier).login(email, _passwordController.text);

    if (success && mounted) {
      final prefs = await SharedPreferences.getInstance();
      _remember ? await prefs.setString('remembered_email', email) : await prefs.remove('remembered_email');
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const QRScannerScreen()));
    } else if (mounted) {
      final error = ref.read(authViewModelProvider).error;
      setState(() => _failures++);
      showStatusSnackBar(context, error ?? 'Login failed', kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authViewModelProvider);
    final dark = isDarkTheme(context);
    final link = dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue;

    return DoubleBackExitWrapper(
      child: Scaffold(
        resizeToAvoidBottomInset: true,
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
                      const Center(child: BrandHeader()),
                      const SizedBox(height: 36),
                      Text(tr('Welcome Back'), textAlign: TextAlign.center, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      const SizedBox(height: 6),
                      Text(tr('Sign in to your account'), textAlign: TextAlign.center, style: TextStyle(fontSize: 15.5, color: AppTheme.textLight)),
                      const SizedBox(height: 28),
                      AuthField(controller: _emailController, hint: 'Enter your email', icon: Icons.mail_outline, keyboard: TextInputType.emailAddress, action: TextInputAction.next),
                      const SizedBox(height: 16),
                      Shake(
                        trigger: _failures,
                        child: AuthField(
                          controller: _passwordController,
                          hint: 'Enter your password',
                          icon: Icons.lock_outline,
                          obscure: _obscurePassword,
                          action: TextInputAction.done,
                          suffix: IconButton(
                            icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          SizedBox(width: 24, height: 24, child: Checkbox(value: _remember, onChanged: (v) => setState(() => _remember = v ?? true))),
                          const SizedBox(width: 8),
                          Text(tr('Remember me'), style: TextStyle(color: AppTheme.textDark, fontSize: 14)),
                          const Spacer(),
                          GestureDetector(
                            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ForgotPasswordScreen())),
                            child: Text(tr('Forgot password?'), style: TextStyle(color: link, fontWeight: FontWeight.w700, fontSize: 14)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      GradientButton(label: tr('Sign In'), loading: authState.isLoading, onPressed: _login),
                      const SizedBox(height: 28),
                      SwitchLine(
                        text: "Don't have an account?",
                        action: 'Sign up',
                        onTap: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const RegisterScreen())),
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
