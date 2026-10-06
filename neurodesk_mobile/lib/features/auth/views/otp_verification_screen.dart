import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/core/widgets/double_back_exit_wrapper.dart';

class OtpVerificationScreen extends ConsumerStatefulWidget {
  final String email;
  const OtpVerificationScreen({super.key, required this.email});

  @override
  ConsumerState<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends ConsumerState<OtpVerificationScreen> {
  static const _resendCooldown = 60; // matches the server's resend wait
  final _otpController = TextEditingController();
  Timer? _timer;
  int _secondsLeft = _resendCooldown; // a code was just sent when this screen opened
  bool _resending = false;
  int _failures = 0;

  @override
  void initState() {
    super.initState();
    _startCooldown();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _otpController.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _secondsLeft = _resendCooldown);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _secondsLeft--);
      if (_secondsLeft <= 0) t.cancel();
    });
  }

  Future<void> _resend() async {
    setState(() => _resending = true);
    final error = await ref.read(authViewModelProvider.notifier).resendOtp(widget.email);
    if (!mounted) return;
    setState(() => _resending = false);
    if (error == null) {
      _startCooldown();
      showStatusSnackBar(context, 'A new code has been sent to your email.');
    } else {
      showStatusSnackBar(context, error, kind: StatusKind.failed);
    }
  }

  void _verifyOtp() async {
    final otp = _otpController.text.trim();
    if (otp.isNotEmpty) {
      final success = await ref.read(authViewModelProvider.notifier).verifyOtp(widget.email, otp);
      if (success && mounted) {
        showStatusSnackBar(context, 'Email verified! Please login.');
        Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
      } else if (mounted) {
        final error = ref.read(authViewModelProvider).error;
        setState(() => _failures++);
        showStatusSnackBar(context, error ?? 'Verification failed', kind: StatusKind.failed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authViewModelProvider);

    return DoubleBackExitWrapper(child: Scaffold(
      appBar: AppBar(
        title: const Text("Verify Email"),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Stack(
        children: [
        const Positioned.fill(child: AnimatedBackdrop()),
        Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: staggerList([
            Center(child: ScaleIn(child: Floating(child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), shape: BoxShape.circle),
              child: const Icon(Icons.mark_email_read_outlined, size: 48, color: AppTheme.primaryBlue),
            )))),
            const SizedBox(height: 24),
            Text('Enter OTP', style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 32)),
            const SizedBox(height: 8),
            Text('We sent a verification code to ${widget.email}', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 32),
            Shake(trigger: _failures, child: TextFormField(
              controller: _otpController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                hintText: '123456',
                prefixIcon: Icon(Icons.security),
              ),
            )),
            const SizedBox(height: 32),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: authState.isLoading ? null : _verifyOtp,
                child: authState.isLoading 
                    ? const CircularProgressIndicator(color: Colors.white)
                    : const Text('Verify', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: TextButton(
                onPressed: (_secondsLeft > 0 || _resending) ? null : _resend,
                child: Text(
                  _resending
                      ? 'Sending...'
                      : _secondsLeft > 0
                          ? 'Resend code in ${_secondsLeft}s'
                          : "Didn't get a code? Resend",
                ),
              ),
            ),
          ]),
        ),
      ),
        ],
      ),
    ));
  }
}
