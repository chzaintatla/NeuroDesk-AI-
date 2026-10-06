import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';

/// "Forgot password" in three steps: email a code -> enter the code -> choose a new password.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  static const _resendWait = 60; // matches the server's resend cooldown

  int _step = 0; // 0 email, 1 code, 2 new password
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  int _failures = 0;
  int _resendIn = 0;
  Timer? _timer;
  String? _token;

  static final _emailRegex = RegExp(r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$');

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _minLength => _password.text.length >= 8;
  bool get _mixedCase => RegExp(r'[a-z]').hasMatch(_password.text) && RegExp(r'[A-Z]').hasMatch(_password.text) && RegExp(r'\d').hasMatch(_password.text);
  bool get _special => RegExp(r'[@$!%*?&]').hasMatch(_password.text);
  bool get _matches => _confirm.text.isNotEmpty && _confirm.text == _password.text;

  void _fail(String message) {
    setState(() => _failures++);
    showStatusSnackBar(context, message, kind: StatusKind.failed);
  }

  String _errorOf(Object e) {
    if (e is DioException) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      if (detail is String) return detail;
      return 'Cannot reach the server. Check your connection and try again.';
    }
    return e.toString();
  }

  void _startResendTimer() {
    _timer?.cancel();
    setState(() => _resendIn = _resendWait);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _resendIn--);
      if (_resendIn <= 0) t.cancel();
    });
  }

  Future<void> _sendCode({bool resend = false}) async {
    final email = _email.text.trim();
    if (!_emailRegex.hasMatch(email)) return _fail('Please enter a valid email address');
    setState(() => _busy = true);
    try {
      await apiClient.post('/auth/forgot-password', body: {'email': email});
      if (!mounted) return;
      _code.clear();
      _startResendTimer();
      setState(() => _step = 1);
      showStatusSnackBar(context, resend ? 'A new code is on its way.' : 'We sent a 6-digit code to $email.');
    } catch (e) {
      if (mounted) _fail(_errorOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyCode() async {
    final code = _code.text.trim();
    if (code.length != 6) return _fail('Please enter the 6-digit code');
    setState(() => _busy = true);
    try {
      final res = await apiClient.post('/auth/verify-reset-code', body: {'email': _email.text.trim(), 'code': code});
      if (!mounted) return;
      _token = (res.data as Map)['reset_token'] as String?;
      setState(() => _step = 2);
    } catch (e) {
      if (mounted) _fail(_errorOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _savePassword() async {
    if (!(_minLength && _mixedCase && _special)) return _fail('Password must meet all the requirements below');
    if (!_matches) return _fail('The two passwords do not match');
    setState(() => _busy = true);
    try {
      await apiClient.post('/auth/reset-password', body: {
        'email': _email.text.trim(),
        'reset_token': _token,
        'new_password': _password.text,
      });
      if (!mounted) return;
      showStatusSnackBar(context, 'Password updated. Please sign in with your new password.');
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
    } catch (e) {
      if (mounted) _fail(_errorOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _back() {
    if (_step == 0) {
      Navigator.of(context).pop();
    } else {
      setState(() => _step--);
    }
  }

  @override
  Widget build(BuildContext context) {
    final titles = ['Forgot Password?', 'Enter the Code', 'New Password'];
    final subtitles = [
      "Enter your account email and we'll send you a 6-digit code to reset your password.",
      'We sent a 6-digit code to ${_email.text.trim()}. It expires in 5 minutes.',
      'Your code is verified. Choose a new password.',
    ];
    final icons = [Icons.lock_reset_rounded, Icons.mark_email_read_outlined, Icons.verified_user_outlined];

    return Scaffold(
      appBar: AppBar(leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: _back)),
      body: Stack(
        children: [
          const Positioned.fill(child: AnimatedBackdrop()),
          SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: AnimatedSwitcher(
              duration: kAnimMedium,
              transitionBuilder: (child, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0.05, 0), end: Offset.zero).animate(a), child: child)),
              child: Column(
                key: ValueKey(_step),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: ScaleIn(
                      child: Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), shape: BoxShape.circle),
                        child: Icon(icons[_step], size: 44, color: AppTheme.primaryBlue),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(titles[_step], style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 30)),
                  const SizedBox(height: 8),
                  Text(subtitles[_step], style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 15)),
                  const SizedBox(height: 28),
                  ..._stepBody(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _stepBody() {
    switch (_step) {
      case 0:
        return [
          const Text('Email', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          const SizedBox(height: 8),
          TextFormField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(hintText: 'you@example.com', prefixIcon: Icon(Icons.email_outlined)),
          ),
          const SizedBox(height: 28),
          _primary('Send Code', _sendCode),
        ];
      case 1:
        return [
          Shake(
            trigger: _failures,
            child: TextFormField(
              controller: _code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: const TextStyle(fontSize: 28, letterSpacing: 10, fontWeight: FontWeight.w700),
              decoration: const InputDecoration(counterText: '', hintText: '000000'),
            ),
          ),
          const SizedBox(height: 24),
          _primary('Verify Code', _verifyCode),
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: (_resendIn > 0 || _busy) ? null : () => _sendCode(resend: true),
              child: Text(_resendIn > 0 ? 'Resend code in ${_resendIn}s' : "Didn't get a code? Resend"),
            ),
          ),
        ];
      default:
        return [
          Shake(
            trigger: _failures,
            child: Column(children: [
              TextFormField(
                controller: _password,
                obscureText: _obscure,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'New password',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _confirm,
                obscureText: _obscure,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: 'Confirm new password', prefixIcon: Icon(Icons.lock_outline)),
              ),
            ]),
          ),
          const SizedBox(height: 14),
          _rule('At least 8 characters', _minLength),
          _rule('Upper and lower case letters, and a number', _mixedCase),
          _rule('A special character (e.g. !@#\$)', _special),
          _rule('Both passwords match', _matches),
          const SizedBox(height: 24),
          _primary('Reset Password', _savePassword),
        ];
    }
  }

  Widget _primary(String text, VoidCallback onPressed) {
    return PressScale(
      child: SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: _busy ? null : onPressed,
          child: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
              : Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        ),
      ),
    );
  }

  Widget _rule(String text, bool met) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        AnimatedSwitcher(
          duration: kAnimFast,
          transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
          child: met
              ? const Icon(Icons.check_circle, key: ValueKey('y'), size: 18, color: AppTheme.successGreen)
              : const Icon(Icons.radio_button_unchecked, key: ValueKey('n'), size: 18, color: Color(0xFF9CA3AF)),
        ),
        const SizedBox(width: 10),
        Flexible(child: Text(text, style: TextStyle(color: met ? AppTheme.textDark : AppTheme.textLight, fontSize: 13.5))),
      ]),
    );
  }
}
