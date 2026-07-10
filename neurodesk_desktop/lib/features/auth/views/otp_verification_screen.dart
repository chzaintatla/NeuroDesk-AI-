import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/login_viewmodel.dart';

class OtpVerificationScreen extends ConsumerWidget {
  final String email;

  const OtpVerificationScreen({super.key, required this.email});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    final isLoading = ref.watch(authLoadingProvider);
    final otpController = TextEditingController();

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Center(
        child: Container(
          width: responsive.isWeb ? 500 : double.infinity,
          padding: EdgeInsets.all(responsive.paddingMargin40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(Icons.mark_email_read, size: responsive.iconSize1 * 1.5, color: AppTheme.primaryBlue),
              SizedBox(height: responsive.paddingMargin20),
              Text(
                'Verify Email',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: responsive.fontTitle * 0.8,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.textDark,
                ),
              ),
              SizedBox(height: responsive.paddingMargin8),
              Text(
                'We sent a 6-digit code to $email. Please enter it below.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight),
              ),
              SizedBox(height: responsive.paddingMargin40),
              
              Text('OTP Code', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
              SizedBox(height: responsive.paddingMargin8),
              TextField(
                controller: otpController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: responsive.fontTitle, letterSpacing: 8.0),
                decoration: InputDecoration(
                  counterText: "",
                  hintText: '000000',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(vertical: responsive.paddingMargin15),
                ),
              ),
              SizedBox(height: responsive.paddingMargin30),
              
              SizedBox(
                height: responsive.buttonStyle,
                child: ElevatedButton(
                  onPressed: isLoading ? null : () async {
                    final otp = otpController.text.trim();
                    if (otp.length != 6) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please enter a valid 6-digit OTP')));
                      return;
                    }
                    
                    final vm = ref.read(authViewModelProvider);
                    final error = await vm.verifyOtp(email, otp);
                    
                    if (context.mounted) {
                      if (error == null) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Verification successful! You can now login.')));
                        context.go('/login');
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
                      }
                    }
                  },
                  child: isLoading
                      ? const CircularProgressIndicator(color: AppTheme.backgroundWhite)
                      : Text('Verify & Continue', style: TextStyle(fontSize: responsive.fontButton)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
