import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../viewmodels/login_viewmodel.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  static const _rememberKey = 'remembered_email';
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  bool _remember = true;
  int _failures = 0;

  @override
  void initState() {
    super.initState();
    _loadRemembered();
  }

  Future<void> _loadRemembered() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_rememberKey);
      if (saved != null && mounted) setState(() => _email.text = saved);
    } catch (_) {}
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  static final _emailRegex = RegExp(r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$');

  void _fail(String message) {
    setState(() => _failures++);
    showStatusSnackBar(context, message, kind: StatusKind.failed);
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    if (!_emailRegex.hasMatch(email)) return _fail('Please enter a valid email address');
    if (_password.text.isEmpty) return _fail('Please enter your password');

    final error = await ref.read(authViewModelProvider).login(email, _password.text);
    if (!mounted) return;
    if (error != null) return _fail(error);

    try {
      final prefs = await SharedPreferences.getInstance();
      _remember ? await prefs.setString(_rememberKey, email) : await prefs.remove(_rememberKey);
    } catch (_) {}
    if (mounted) context.go('/connection');
  }

  @override
  Widget build(BuildContext context) {
    final loading = ref.watch(authLoadingProvider);
    return AuthShell(
      builder: (p) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: staggerList([
          AuthTitle(lead: 'Welcome', accent: 'Back', p: p),
          const SizedBox(height: 10),
          Text('Sign in to your NeuroDesk AI account',
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15)),
          const SizedBox(height: 28),
          SocialButtons(
              p: p,
              githubFirst: false,
              onTap: () => showStatusSnackBar(context, 'Social sign-in is coming soon. Please use email for now.', kind: StatusKind.loading)),
          const SizedBox(height: 20),
          OrDivider(p: p),
          const SizedBox(height: 20),
          AuthField(
              label: 'Email Address',
              hint: 'Enter your email address',
              icon: Icons.mail_outline,
              controller: _email,
              p: p,
              keyboardType: TextInputType.emailAddress,
              action: TextInputAction.next),
          const SizedBox(height: 18),
          Shake(
            trigger: _failures,
            child: AuthField(
              label: 'Password',
              hint: 'Enter your password',
              icon: Icons.lock_outline,
              controller: _password,
              p: p,
              obscure: _obscure,
              onToggleObscure: () => setState(() => _obscure = !_obscure),
              action: TextInputAction.done,
              onSubmitted: (_) => loading ? null : _submit(),
            ),
          ),
          const SizedBox(height: 14),
          Row(children: [
            InkWell(
              onTap: () => setState(() => _remember = !_remember),
              borderRadius: BorderRadius.circular(6),
              child: Row(children: [
                AnimatedContainer(
                  duration: kAnimFast,
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: _remember ? kPurple : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: _remember ? kPurple : p.fieldBorder, width: 1.5),
                  ),
                  child: _remember ? const Icon(Icons.check, size: 15, color: Colors.white) : null,
                ),
                const SizedBox(width: 10),
                Text('Remember me', style: TextStyle(color: p.label, fontSize: 14)),
              ]),
            ),
            const Spacer(),
            InkWell(
              onTap: () => showStatusSnackBar(context, 'Password reset is coming soon.', kind: StatusKind.loading),
              child: Text('Forgot password?', style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 14)),
            ),
          ]),
          const SizedBox(height: 22),
          GradientButton(text: 'Sign In', loading: loading, onPressed: _submit),
          const SizedBox(height: 22),
          Wrap(alignment: WrapAlignment.center, children: [
            Text("Don't have an account? ", style: TextStyle(color: p.body, fontSize: 15)),
            InkWell(
              onTap: () => context.go('/signup'),
              child: Text('Sign up', style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 15)),
            ),
          ]),
        ]),
      ),
    );
  }
}
