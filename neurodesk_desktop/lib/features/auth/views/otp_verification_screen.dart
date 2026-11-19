import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../viewmodels/login_viewmodel.dart';
import '../../../core/i18n.dart';

class OtpVerificationScreen extends ConsumerStatefulWidget {
  final String email;

  /// false: confirms a new account's email. true: the code from "Forgot password".
  final bool reset;

  const OtpVerificationScreen({super.key, required this.email, this.reset = false});

  @override
  ConsumerState<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends ConsumerState<OtpVerificationScreen> {
  static const _expirySeconds = 300; // matches the server's OTP_EXPIRE_MINUTES (5)
  static const _resendWaitSeconds = 60; // matches the server's resend cooldown

  final _controllers = List.generate(6, (_) => TextEditingController());
  final _focusNodes = List.generate(6, (_) => FocusNode());
  Timer? _timer;
  int _expiresIn = _expirySeconds;
  int _resendIn = _resendWaitSeconds;
  bool _resending = false;
  bool _verifying = false;
  int _failures = 0;

  String get _email => widget.email;
  String get _code => _controllers.map((c) => c.text).join();

  @override
  void initState() {
    super.initState();
    _startTimers();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusNodes.first.requestFocus());
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final c in _controllers) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  void _startTimers() {
    _timer?.cancel();
    setState(() {
      _expiresIn = _expirySeconds;
      _resendIn = _resendWaitSeconds;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() {
        if (_expiresIn > 0) _expiresIn--;
        if (_resendIn > 0) _resendIn--;
      });
    });
  }

  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  void _onChanged(int i, String value) {
    var digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.length > 1 && digits.length < 4) digits = digits.substring(digits.length - 1); // typed over a filled box
    if (digits.length > 1) {
      // Pasted a whole code: spread it across the boxes.
      for (var k = 0; k < 6; k++) {
        _controllers[k].text = k < digits.length ? digits[k] : '';
      }
      _focusNodes[(digits.length - 1).clamp(0, 5)].requestFocus();
      setState(() {});
      return;
    }
    _controllers[i].text = digits;
    if (digits.isNotEmpty && i < 5) _focusNodes[i + 1].requestFocus();
    setState(() {});
  }

  KeyEventResult _onKey(int i, KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.backspace && _controllers[i].text.isEmpty && i > 0) {
      _controllers[i - 1].clear();
      _focusNodes[i - 1].requestFocus();
      setState(() {});
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _verify() async {
    if (_code.length != 6) {
      setState(() => _failures++);
      showStatusSnackBar(context, 'Please enter all 6 digits of your verification code', kind: StatusKind.failed);
      return;
    }
    setState(() => _verifying = true);
    final vm = ref.read(authViewModelProvider);
    if (widget.reset) {
      final result = await vm.verifyResetCode(_email, _code);
      if (!mounted) return;
      setState(() => _verifying = false);
      if (result.error == null && result.token != null) {
        context.go('/new-password', extra: {'email': _email, 'token': result.token});
      } else {
        setState(() => _failures++);
        showStatusSnackBar(context, result.error ?? 'Invalid code', kind: StatusKind.failed);
      }
      return;
    }
    final error = await vm.verifyOtp(_email, _code);
    if (!mounted) return;
    setState(() => _verifying = false);
    if (error == null) {
      showStatusSnackBar(context, 'Email verified! You can now sign in.');
      context.go('/login');
    } else {
      setState(() => _failures++);
      showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
  }

  Future<void> _resend() async {
    setState(() => _resending = true);
    final vm = ref.read(authViewModelProvider);
    final error = widget.reset ? await vm.forgotPassword(_email) : await vm.resendOtp(_email);
    if (!mounted) return;
    setState(() => _resending = false);
    if (error == null) {
      for (final c in _controllers) {
        c.clear();
      }
      _focusNodes.first.requestFocus();
      _startTimers();
      showStatusSnackBar(context, 'A new 6-digit code is on its way to your email.');
    } else {
      showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthShell(
      maxFormWidth: 520,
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
                child: Stack(alignment: Alignment.center, children: [
                  Icon(Icons.mail_rounded, size: 46, color: p.accent),
                  Positioned(
                    right: 16,
                    bottom: 16,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle, border: Border.all(color: p.card, width: 2)),
                      child: const Icon(Icons.check, size: 12, color: Colors.white),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 20),
          AuthTitle(lead: 'Verify Your', accent: 'Email', p: p),
          const SizedBox(height: 12),
          Text(widget.reset ? 'We have sent a 6-digit password reset code to' : 'We have sent a 6-digit verification code to',
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15)),
          const SizedBox(height: 4),
          Text(_email, textAlign: TextAlign.center, style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 30),
          Shake(
            trigger: _failures,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [for (var i = 0; i < 6; i++) Padding(padding: EdgeInsets.only(left: i == 0 ? 0 : 12), child: _box(i, p))],
            ),
          ),
          const SizedBox(height: 14),
          Text(tr('Enter the 6-digit code sent to your email'), textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 13.5)),
          const SizedBox(height: 22),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            decoration: BoxDecoration(color: p.softCard, borderRadius: BorderRadius.circular(16)),
            child: Row(children: [
              Icon(Icons.schedule_rounded, color: p.accent, size: 28),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.rich(TextSpan(children: [
                    TextSpan(text: _expiresIn > 0 ? 'Code expires in ' : 'Code expired. '),
                    if (_expiresIn > 0) TextSpan(text: _mmss(_expiresIn), style: TextStyle(color: p.accent)),
                  ]), style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(_expiresIn > 0 ? 'For your security, this code will expire in 5 minutes.' : 'Request a new code to continue.',
                      style: TextStyle(color: p.body, fontSize: 13)),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 22),
          Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text("Didn't receive the code? ", style: TextStyle(color: p.body, fontSize: 14.5)),
            if (_resending)
              Text(tr('Sending...'), style: TextStyle(color: p.accent, fontWeight: FontWeight.w700))
            else if (_resendIn > 0)
              Text('Resend in ${_resendIn}s', style: TextStyle(color: p.hint, fontWeight: FontWeight.w700))
            else
              InkWell(onTap: _resend, child: Text(tr('Resend Code'), style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, decoration: TextDecoration.underline))),
          ]),
          const SizedBox(height: 22),
          Row(children: [
            Expanded(flex: 2, child: OutlineActionButton(text: 'Back', icon: Icons.arrow_back_rounded, p: p, onPressed: () => context.go(widget.reset ? '/forgot-password' : '/signup'))),
            const SizedBox(width: 14),
            Expanded(flex: 3, child: GradientButton(text: 'Verify Code', loading: _verifying, onPressed: _verify)),
          ]),
        ]),
      ),
    );
  }

  Widget _box(int i, AuthPalette p) {
    final filled = _controllers[i].text.isNotEmpty;
    return SizedBox(
      width: 58,
      height: 64,
      child: Focus(
        onKeyEvent: (_, e) => _onKey(i, e),
        child: TextField(
          controller: _controllers[i],
          focusNode: _focusNodes[i],
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (v) => _onChanged(i, v),
          style: TextStyle(color: p.title, fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3),
          cursorColor: p.accent,
          decoration: InputDecoration(
            counterText: '',
            filled: true,
            fillColor: p.fieldFill,
            contentPadding: EdgeInsets.zero,
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: filled ? p.accent : p.fieldBorder, width: filled ? 1.6 : 1)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: p.accent, width: 2)),
          ),
        ),
      ),
    );
  }
}
