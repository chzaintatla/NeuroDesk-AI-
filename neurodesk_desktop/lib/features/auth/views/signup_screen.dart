import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../viewmodels/login_viewmodel.dart';

class SignupScreen extends ConsumerStatefulWidget {
  const SignupScreen({super.key});

  @override
  ConsumerState<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends ConsumerState<SignupScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  int _failures = 0;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  static final _emailRegex = RegExp(r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$');
  bool get _minLength => _password.text.length >= 8;
  bool get _lettersNumbers => RegExp(r'[a-zA-Z]').hasMatch(_password.text) && RegExp(r'\d').hasMatch(_password.text);
  bool get _special => RegExp(r'[@$!%*?&]').hasMatch(_password.text);

  void _fail(String message) {
    setState(() => _failures++);
    showStatusSnackBar(context, message, kind: StatusKind.failed);
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    final email = _email.text.trim();
    final password = _password.text;
    if (name.isEmpty) return _fail('Please enter your full name');
    if (!_emailRegex.hasMatch(email)) return _fail('Please enter a valid email address');
    if (!(_minLength && _lettersNumbers && _special)) return _fail('Password must meet all the requirements below');

    final error = await ref.read(authViewModelProvider).signup(name, email, password);
    if (!mounted) return;
    if (error == null) {
      context.go('/verify-otp', extra: email);
    } else {
      _fail(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loading = ref.watch(authLoadingProvider);
    return AuthShell(
      builder: (p) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: staggerList([
          AuthTitle(lead: 'Create Your', accent: 'Account', p: p),
          const SizedBox(height: 10),
          Text('Join NeuroDesk AI and unlock the power of AI on your desktop.',
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15, height: 1.4)),
          const SizedBox(height: 26),
          SocialButtons(p: p, onTap: () => showStatusSnackBar(context, 'Social sign-in is coming soon. Please use email for now.', kind: StatusKind.loading)),
          const SizedBox(height: 18),
          OrDivider(p: p),
          const SizedBox(height: 18),
          AuthField(label: 'Full Name', hint: 'Enter your full name', icon: Icons.person_outline, controller: _name, p: p, action: TextInputAction.next),
          const SizedBox(height: 16),
          AuthField(
              label: 'Email Address',
              hint: 'Enter your email address',
              icon: Icons.mail_outline,
              controller: _email,
              p: p,
              keyboardType: TextInputType.emailAddress,
              action: TextInputAction.next),
          const SizedBox(height: 16),
          Shake(
            trigger: _failures,
            child: AuthField(
              label: 'Password',
              hint: 'Create a strong password',
              icon: Icons.lock_outline,
              controller: _password,
              p: p,
              obscure: _obscure,
              onToggleObscure: () => setState(() => _obscure = !_obscure),
              onChanged: (_) => setState(() {}),
              action: TextInputAction.done,
              onSubmitted: (_) => loading ? null : _submit(),
            ),
          ),
          const SizedBox(height: 12),
          _Requirement('At least 8 characters', _minLength, p),
          _Requirement('Use letters and numbers', _lettersNumbers, p),
          _Requirement('Use a special character (e.g. !@#\$)', _special, p),
          const SizedBox(height: 20),
          GradientButton(text: 'Create Account', loading: loading, onPressed: _submit),
          const SizedBox(height: 18),
          Wrap(alignment: WrapAlignment.center, children: [
            Text('Already have an account? ', style: TextStyle(color: p.body, fontSize: 15)),
            InkWell(
              onTap: () => context.go('/login'),
              child: Text('Sign in', style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 15)),
            ),
          ]),
          const SizedBox(height: 14),
          Text.rich(
            TextSpan(style: TextStyle(color: p.body, fontSize: 12.5, height: 1.4), children: [
              const TextSpan(text: 'By creating an account, you agree to our '),
              TextSpan(text: 'Terms of Service', style: TextStyle(color: p.accent, fontWeight: FontWeight.w600)),
              const TextSpan(text: ' and '),
              TextSpan(text: 'Privacy Policy', style: TextStyle(color: p.accent, fontWeight: FontWeight.w600)),
              const TextSpan(text: '.'),
            ]),
            textAlign: TextAlign.center,
          ),
        ]),
      ),
    );
  }
}

class _Requirement extends StatelessWidget {
  final String text;
  final bool met;
  final AuthPalette p;
  const _Requirement(this.text, this.met, this.p);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        AnimatedSwitcher(
          duration: kAnimFast,
          transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
          child: met
              ? Icon(Icons.check_circle, key: const ValueKey('y'), size: 18, color: p.ok)
              : Icon(Icons.radio_button_unchecked, key: const ValueKey('n'), size: 18, color: p.hint),
        ),
        const SizedBox(width: 10),
        Flexible(child: Text(text, style: TextStyle(color: met ? p.title : p.body, fontSize: 13.5))),
      ]),
    );
  }
}
