import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/shell.dart';
import '../../core/widgets.dart';

final _passwordRule = RegExp(r'^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$');
const _passwordHint = 'At least 8 characters with an uppercase letter, a lowercase letter, a digit and one of @\$!%*?&';

class _AuthCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  const _AuthCard({required this.title, this.subtitle, required this.child});
  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: DashCard(padding: const EdgeInsets.all(28), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            if (subtitle != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(subtitle!, style: const TextStyle(color: C.subtle))),
            const SizedBox(height: 22),
            child,
          ]))),
        ),
      );
}

String? validateEmail(String? v) => (v == null || !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v.trim())) ? 'Enter a valid e-mail address' : null;

class LoginPage extends ConsumerStatefulWidget {
  final String? next;
  const LoginPage({super.key, this.next});
  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController(), _pass = TextEditingController();
  bool busy = false, hide = true;
  String? error;

  Future<void> _go() async {
    if (!_form.currentState!.validate()) return;
    setState(() { busy = true; error = null; });
    try {
      await ref.read(sessionProvider.notifier).signIn(_email.text, _pass.text);
      if (!mounted) return;
      final s = ref.read(sessionProvider);
      context.go(widget.next ?? (s.isStaff ? '/admin' : '/app'));
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _AuthCard(
        title: 'Welcome back', subtitle: 'Sign in to manage your account.',
        child: Form(key: _form, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextFormField(controller: _email, autofillHints: const [AutofillHints.email], keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'E-mail'), validator: _email_),
          const SizedBox(height: 14),
          TextFormField(controller: _pass, obscureText: hide, autofillHints: const [AutofillHints.password], onFieldSubmitted: (_) => _go(),
              decoration: InputDecoration(labelText: 'Password', suffixIcon: IconButton(tooltip: hide ? 'Show password' : 'Hide password', icon: Icon(hide ? Icons.visibility_outlined : Icons.visibility_off_outlined), onPressed: () => setState(() => hide = !hide))),
              validator: (v) => (v == null || v.isEmpty) ? 'Enter your password' : null),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.error))),
          const SizedBox(height: 18),
          SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : _go, child: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Sign in'))),
          const SizedBox(height: 8),
          Wrap(alignment: WrapAlignment.spaceBetween, children: [TextButton(onPressed: () => context.go('/forgot-password'), child: const Text('Forgot password?')), TextButton(onPressed: () => context.go('/register'), child: const Text('Create account'))]),
        ])),
      );
  String? _email_(String? v) => validateEmail(v);
}

class RegisterPage extends ConsumerStatefulWidget {
  const RegisterPage({super.key});
  @override
  ConsumerState<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends ConsumerState<RegisterPage> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController(), _email = TextEditingController(), _pass = TextEditingController(), _code = TextEditingController();
  bool busy = false, verifying = false;
  String? error;

  Future<void> _register() async {
    if (!_form.currentState!.validate()) return;
    setState(() { busy = true; error = null; });
    try {
      await ref.read(apiProvider).post('/auth/register', json: {'name': _name.text.trim(), 'email': _email.text.trim(), 'password': _pass.text});
      setState(() => verifying = true);
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _verify() async {
    setState(() { busy = true; error = null; });
    try {
      await ref.read(apiProvider).post('/auth/verify-otp', json: {'email': _email.text.trim(), 'otp': _code.text.trim()});
      await ref.read(sessionProvider.notifier).signIn(_email.text, _pass.text);
      if (mounted) context.go('/app');
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => verifying
      ? _AuthCard(title: 'Check your e-mail', subtitle: 'We sent a verification code to ${_email.text.trim()}.', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: _code, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Verification code'), onSubmitted: (_) => _verify()),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.error))),
          const SizedBox(height: 16),
          SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : _verify, child: const Text('Verify and continue'))),
          TextButton(onPressed: () async {
            try { await ref.read(apiProvider).post('/auth/resend-otp', json: {'email': _email.text.trim()}); if (mounted) toast(context, 'A new code was sent.'); } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
          }, child: const Text('Send a new code')),
        ]))
      : _AuthCard(title: 'Create your account', subtitle: 'Free to create. Choose a plan any time.', child: Form(key: _form, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Full name'), validator: (v) => (v == null || v.trim().length < 2) ? 'Enter your name' : null),
          const SizedBox(height: 14),
          TextFormField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'E-mail'), validator: _email_),
          const SizedBox(height: 14),
          TextFormField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password', helperText: _passwordHint, helperMaxLines: 2), validator: (v) => (v == null || !_passwordRule.hasMatch(v)) ? _passwordHint : null),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.error))),
          const SizedBox(height: 18),
          SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : _register, child: const Text('Create account'))),
          const SizedBox(height: 8),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [const Text('Have an account?', style: TextStyle(color: C.subtle)), TextButton(onPressed: () => context.go('/login'), child: const Text('Sign in'))]),
          const Text('By creating an account you agree to the Terms and Privacy policy.', style: TextStyle(color: C.subtle, fontSize: 12)),
        ])));
  String? _email_(String? v) => validateEmail(v);
}

class ForgotPasswordPage extends ConsumerStatefulWidget {
  const ForgotPasswordPage({super.key});
  @override
  ConsumerState<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends ConsumerState<ForgotPasswordPage> {
  final _email = TextEditingController(), _code = TextEditingController(), _pass = TextEditingController();
  int step = 0;
  String? token, error;
  bool busy = false;

  Future<void> _run(Future<void> Function() f) async {
    setState(() { busy = true; error = null; });
    try { await f(); } on ApiError catch (e) { setState(() => error = e.message); } finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    final titles = ['Reset your password', 'Enter the code', 'Choose a new password'];
    return _AuthCard(title: titles[step], subtitle: step == 0 ? 'We will e-mail you a reset code.' : null, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (step == 0) TextField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'E-mail')),
      if (step == 1) TextField(controller: _code, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Reset code')),
      if (step == 2) TextField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'New password', helperText: _passwordHint, helperMaxLines: 2)),
      if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: C.error))),
      const SizedBox(height: 16),
      SizedBox(width: double.infinity, child: FilledButton(
        onPressed: busy ? null : () => _run(() async {
          if (step == 0) { await api.post('/auth/forgot-password', json: {'email': _email.text.trim()}); setState(() => step = 1); }
          else if (step == 1) { final r = await api.post('/auth/verify-reset-code', json: {'email': _email.text.trim(), 'code': _code.text.trim()}); token = r['reset_token'] as String; setState(() => step = 2); }
          else {
            if (!_passwordRule.hasMatch(_pass.text)) throw ApiError(_passwordHint);
            await api.post('/auth/reset-password', json: {'email': _email.text.trim(), 'reset_token': token, 'new_password': _pass.text});
            if (mounted) { toast(context, 'Password updated. Please sign in.'); context.go('/login'); }
          }
        }),
        child: Text(step == 0 ? 'Send code' : step == 1 ? 'Verify code' : 'Update password'),
      )),
      TextButton(onPressed: () => context.go('/login'), child: const Text('Back to sign in')),
    ]));
  }
}

class SplashPage extends StatelessWidget {
  const SplashPage({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Logo(size: 44)));
}
