import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../viewmodels/login_viewmodel.dart';
import '../../../core/i18n.dart';

/// Final step of "Forgot password": choose the new password (the emailed code was already checked).
class NewPasswordScreen extends ConsumerStatefulWidget {
  final String email;
  final String token;
  const NewPasswordScreen({super.key, required this.email, required this.token});

  @override
  ConsumerState<NewPasswordScreen> createState() => _NewPasswordScreenState();
}

class _NewPasswordScreenState extends ConsumerState<NewPasswordScreen> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  int _failures = 0;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _minLength => _password.text.length >= 8;
  bool get _lettersNumbers => RegExp(r'[a-z]').hasMatch(_password.text) && RegExp(r'[A-Z]').hasMatch(_password.text) && RegExp(r'\d').hasMatch(_password.text);
  bool get _special => RegExp(r'[@$!%*?&]').hasMatch(_password.text);
  bool get _matches => _confirm.text.isNotEmpty && _confirm.text == _password.text;

  void _fail(String message) {
    setState(() => _failures++);
    showStatusSnackBar(context, message, kind: StatusKind.failed);
  }

  Future<void> _save() async {
    if (widget.token.isEmpty) {
      showStatusSnackBar(context, 'This reset session has expired. Please start again.', kind: StatusKind.failed);
      context.go('/forgot-password');
      return;
    }
    if (!(_minLength && _lettersNumbers && _special)) return _fail('Password must meet all the requirements below');
    if (!_matches) return _fail('The two passwords do not match');

    setState(() => _saving = true);
    final error = await ref.read(authViewModelProvider).resetPassword(widget.email, widget.token, _password.text);
    if (!mounted) return;
    setState(() => _saving = false);
    if (error == null) {
      showStatusSnackBar(context, 'Password updated. Please sign in with your new password.');
      context.go('/login');
    } else {
      _fail(error);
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
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: [BoxShadow(color: kPurple.withValues(alpha: 0.15), blurRadius: 24, offset: const Offset(0, 10))],
                ),
                child: Icon(Icons.verified_user_rounded, size: 46, color: p.accent),
              ),
            ),
          ),
          const SizedBox(height: 20),
          AuthTitle(lead: 'Create New', accent: 'Password', p: p),
          const SizedBox(height: 12),
          Text('Your code is verified. Choose a new password for ${widget.email}.',
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15, height: 1.45)),
          const SizedBox(height: 26),
          Shake(
            trigger: _failures,
            child: Column(children: [
              AuthField(
                label: tr('New Password'),
                hint: 'Create a strong password',
                icon: Icons.lock_outline,
                controller: _password,
                p: p,
                obscure: _obscure,
                onToggleObscure: () => setState(() => _obscure = !_obscure),
                onChanged: (_) => setState(() {}),
                action: TextInputAction.next,
              ),
              const SizedBox(height: 16),
              AuthField(
                label: tr('Confirm Password'),
                hint: 'Re-enter your new password',
                icon: Icons.lock_outline,
                controller: _confirm,
                p: p,
                obscure: _obscure,
                onChanged: (_) => setState(() {}),
                action: TextInputAction.done,
                onSubmitted: (_) => _saving ? null : _save(),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          _Rule('At least 8 characters', _minLength, p),
          _Rule('Upper and lower case letters, and a number', _lettersNumbers, p),
          _Rule('A special character (e.g. !@#\$)', _special, p),
          _Rule('Both passwords match', _matches, p),
          const SizedBox(height: 22),
          GradientButton(text: 'Reset Password', loading: _saving, onPressed: _save),
          const SizedBox(height: 14),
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

class _Rule extends StatelessWidget {
  final String text;
  final bool met;
  final AuthPalette p;
  const _Rule(this.text, this.met, this.p);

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
