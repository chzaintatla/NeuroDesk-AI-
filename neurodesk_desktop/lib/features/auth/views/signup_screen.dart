import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/login_viewmodel.dart';

class SignupScreen extends ConsumerWidget {
  const SignupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    final screenSize = MediaQuery.of(context).size;
    final cardWidth = screenSize.width > 600 ? 460.0 : screenSize.width * 0.9;
    final buttonHeight = (screenSize.height * 0.06).clamp(48.0, 56.0);

    final isLoading = ref.watch(authLoadingProvider);
    final nameController = TextEditingController();
    final emailController = TextEditingController();
    final passwordController = TextEditingController();

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Stack(children: [
        const Positioned.fill(child: AnimatedBackdrop()),
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
            child: Container(
              width: cardWidth,
              padding: EdgeInsets.all(responsive.paddingMargin30),
              decoration: BoxDecoration(
                color: AppTheme.backgroundWhite.withOpacity(0.92),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppTheme.borderGrey.withOpacity(0.6)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: staggerList([
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.memory, size: responsive.iconSize1, color: AppTheme.primaryBlue),
                      SizedBox(width: responsive.paddingMargin8),
                      Text(
                        'Create Account',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textDark,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: responsive.paddingMargin30),
                  
                  Text('Name', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
                  SizedBox(height: responsive.paddingMargin8),
                  TextField(
                    controller: nameController,
                    decoration: InputDecoration(
                      hintText: 'Enter your full name',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15, vertical: 14),
                    ),
                  ),
                  SizedBox(height: responsive.paddingMargin20),
                  
                  Text('Email', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
                  SizedBox(height: responsive.paddingMargin8),
                  TextField(
                    controller: emailController,
                    decoration: InputDecoration(
                      hintText: 'Enter your email',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15, vertical: 14),
                    ),
                  ),
                  SizedBox(height: responsive.paddingMargin20),
                  
                  Text('Password', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
                  SizedBox(height: responsive.paddingMargin8),
                  TextField(
                    controller: passwordController,
                    obscureText: true,
                    decoration: InputDecoration(
                      hintText: 'Create a strong password',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppTheme.borderGrey),
                      ),
                      contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15, vertical: 14),
                    ),
                  ),
                  SizedBox(height: responsive.paddingMargin30),
                  
                  SizedBox(
                    height: buttonHeight,
                    child: PressScale(child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: isLoading ? null : () async {
                        final email = emailController.text;
                        final password = passwordController.text;
                        final name = nameController.text;
                        
                        final emailRegex = RegExp(r"^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$");
                        if (!emailRegex.hasMatch(email)) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invalid email format')));
                          return;
                        }
                        
                        final passwordRegex = RegExp(r"^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$");
                        if (!passwordRegex.hasMatch(password)) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password must contain upper, lower, digit, special char, and 8+ chars')));
                          return;
                        }
                        
                        final vm = ref.read(authViewModelProvider);
                        final error = await vm.signup(name, email, password);

                        if (context.mounted) {
                          if (error == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Account created! Enter the verification code sent to your email.')),
                            );
                            context.go('/verify-otp', extra: email);
                          } else {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
                          }
                        }
                      },
                      child: isLoading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(color: AppTheme.backgroundWhite, strokeWidth: 2.5),
                            )
                          : const Text('Sign Up', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    )),
                  ),
                  SizedBox(height: responsive.paddingMargin30),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text("Already have an account? ", style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize)),
                      InkWell(
                        onTap: () {
                          context.pop();
                        },
                        child: Text("Login", style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
                      ),
                    ],
                  ),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
