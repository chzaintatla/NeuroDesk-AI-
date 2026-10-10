import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/features/auth/views/email_verified_screen.dart';
import 'package:neurodesk/features/auth/views/register_screen.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';
import 'package:neurodesk/core/i18n.dart';

class OtpVerificationScreen extends ConsumerStatefulWidget {
  final String email;
  const OtpVerificationScreen({super.key, required this.email});

  @override
  ConsumerState<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends ConsumerState<OtpVerificationScreen> {
  static const _resendCooldown = 60; // matches the server's resend wait
  static const _codeLifetime = 5 * 60; // matches OTP_EXPIRE_MINUTES on the server
  final _codeController = TextEditingController();
  final _focus = FocusNode();
  Timer? _timer;
  int _resendLeft = _resendCooldown;
  int _expiresLeft = _codeLifetime;
  bool _resending = false;
  int _failures = 0;

  @override
  void initState() {
    super.initState();
    _startTimers();
    _codeController.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeController.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startTimers() {
    _timer?.cancel();
    setState(() {
      _resendLeft = _resendCooldown;
      _expiresLeft = _codeLifetime;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() {
        if (_resendLeft > 0) _resendLeft--;
        if (_expiresLeft > 0) _expiresLeft--;
      });
      if (_resendLeft <= 0 && _expiresLeft <= 0) t.cancel();
    });
  }

  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  Future<void> _resend() async {
    setState(() => _resending = true);
    final error = await ref.read(authViewModelProvider.notifier).resendOtp(widget.email);
    if (!mounted) return;
    setState(() => _resending = false);
    if (error == null) {
      _codeController.clear();
      _startTimers();
      showStatusSnackBar(context, tr('A new code has been sent to your email.'));
    } else {
      showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
  }

  Future<void> _verify() async {
    final otp = _codeController.text.trim();
    if (otp.length != 6) return;
    final ok = await ref.read(authViewModelProvider.notifier).verifyOtp(widget.email, otp);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const EmailVerifiedScreen()));
    } else {
      setState(() => _failures++);
      _codeController.clear();
      showStatusSnackBar(context, ref.read(authViewModelProvider).error ?? 'Verification failed', kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authViewModelProvider);
    final dark = isDarkTheme(context);
    final code = _codeController.text;
    final accent = dark ? const Color(0xFFB9A6FF) : AppTheme.primaryBlue;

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
                      Center(
                        child: ScaleIn(
                          child: Floating(
                            child: Container(
                              width: 92,
                              height: 92,
                              decoration: BoxDecoration(
                                gradient: AppTheme.brandGradient,
                                borderRadius: BorderRadius.circular(26),
                                boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.4), blurRadius: 24, offset: const Offset(0, 10))],
                              ),
                              child: const Icon(Icons.mark_email_read_rounded, color: Colors.white, size: 48),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(tr('Verify Your Email'), textAlign: TextAlign.center, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      const SizedBox(height: 8),
                      Text(tr('We have sent a 6-digit code to'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight, fontSize: 15)),
                      const SizedBox(height: 2),
                      Text(tr(widget.email), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark, fontSize: 15.5, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 24),
                      Shake(
                        trigger: _failures,
                        child: GestureDetector(
                          onTap: () => _focus.requestFocus(),
                          child: Stack(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  // Flexible: on a narrow phone the six boxes shrink instead of running off the screen
                                  for (var i = 0; i < 6; i++)
                                    Flexible(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: AnimatedContainer(
                                      duration: kAnimFast,
                                      width: 48,
                                      height: 58,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: dark ? const Color(0xFF16143A) : Colors.white.withValues(alpha: 0.9),
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(color: i == code.length.clamp(0, 5) ? AppTheme.primaryBlue : AppTheme.border, width: i == code.length.clamp(0, 5) ? 2 : 1.2),
                                      ),
                                      child: Text(tr(i < code.length ? code[i] : ''), style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                                    ))),
                                ],
                              ),
                              // The real input sits invisibly on top so paste, autofill and the keyboard all work.
                              Positioned.fill(
                                child: Opacity(
                                  opacity: 0.0,
                                  child: TextField(
                                    controller: _codeController,
                                    focusNode: _focus,
                                    keyboardType: TextInputType.number,
                                    autofillHints: const [AutofillHints.oneTimeCode],
                                    inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                                    showCursor: false,
                                    enableInteractiveSelection: false,
                                    onChanged: (v) {
                                      if (v.length == 6) _verify();
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(tr('Enter the 6-digit code sent to your email'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight, fontSize: 13.5)),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: dark ? const Color(0xFF16143A) : Colors.white.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppTheme.border),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
                              child: Icon(Icons.access_time_filled_rounded, color: accent),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text.rich(TextSpan(children: [
                                    TextSpan(text: _expiresLeft > 0 ? 'Code expires in ' : 'Code expired', style: TextStyle(color: AppTheme.textDark)),
                                    if (_expiresLeft > 0) TextSpan(text: _mmss(_expiresLeft), style: TextStyle(color: accent)),
                                  ]), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                                  const SizedBox(height: 2),
                                  Text(tr('For your security, this code will expire in 5 minutes.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12.5, height: 1.3)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Center(
                        child: TextButton(
                          onPressed: (_resendLeft > 0 || _resending) ? null : _resend,
                          child: Text(
                            _resending ? 'Sending...' : _resendLeft > 0 ? 'Resend Code (${_mmss(_resendLeft)})' : 'Resend Code',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      GradientButton(label: tr('Verify Code'), loading: auth.isLoading, onPressed: code.length == 6 ? _verify : null),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 52,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.arrow_back, size: 20),
                          label: Text(tr('Back'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                          onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const RegisterScreen())),
                        ),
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
