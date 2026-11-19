import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../viewmodels/login_viewmodel.dart';
import '../../../core/i18n.dart';

/// Step 1 of "Forgot password": ask for the account email and send a 6-digit reset code.
class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  ConsumerState<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends ConsumerState<ForgotPasswordScreen> {
  final _email = TextEditingController();
  bool _sending = false;
  int _failures = 0;

  static final _emailRegex = RegExp(r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$');

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final email = _email.text.trim();
    if (!_emailRegex.hasMatch(email)) {
      setState(() => _failures++);
      showStatusSnackBar(context, 'Please enter a valid email address', kind: StatusKind.failed);
      return;
    }
    setState(() => _sending = true);
    final error = await ref.read(authViewModelProvider).forgotPassword(email);
    if (!mounted) return;
    setState(() => _sending = false);
    if (error == null) {
      context.go('/reset-code', extra: email);
    } else {
      setState(() => _failures++);
      showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthShell(
      maxFormWidth: 480,
      builder: (p) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: staggerList([
          Center(
            child: ScaleIn(
              child: Container(
                width: 92,
                height: 92,
                decoration: BoxDecoration(
                  color: p.softCard,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [BoxShadow(color: kPurple.withValues(alpha: 0.15), blurRadius: 24, offset: const Offset(0, 10))],
                ),
                child: Icon(Icons.lock_reset_rounded, size: 46, color: p.accent),
              ),
            ),
          ),
          const SizedBox(height: 20),
          AuthTitle(lead: 'Forgot', accent: 'Password?', p: p),
          const SizedBox(height: 12),
          Text("Enter the email address for your account and we'll send you a 6-digit code to reset your password.",
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15, height: 1.45)),
          const SizedBox(height: 30),
          Shake(
            trigger: _failures,
            child: AuthField(
              label: tr('Email Address'),
              hint: 'Enter your email address',
              icon: Icons.mail_outline,
              controller: _email,
              p: p,
              keyboardType: TextInputType.emailAddress,
              action: TextInputAction.done,
              onSubmitted: (_) => _sending ? null : _send(),
            ),
          ),
          const SizedBox(height: 24),
          GradientButton(text: 'Send Verification Code', loading: _sending, onPressed: _send),
          const SizedBox(height: 18),
          Center(
            child: TextButton.icon(
              onPressed: () => context.go('/login'),
              icon: Icon(Icons.arrow_back_rounded, size: 18, color: p.accent),
              label: Text(tr('Back to Sign In'), style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 15)),
            ),
          ),
        ]),
      ),
    );
  }
}
