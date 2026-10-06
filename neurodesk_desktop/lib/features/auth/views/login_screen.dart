import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../viewmodels/login_viewmodel.dart';

class LoginScreen extends ConsumerWidget {
  const LoginScreen({super.key});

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
                  // Logo and Title
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ScaleIn(child: Image.asset('assets/images/applogo.png', width: responsive.iconSize1, height: responsive.iconSize1)),
                      SizedBox(width: responsive.paddingMargin8),
                      Text(
                        'NeuroDesk AI',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textDark,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: responsive.paddingMargin8),
                  Text(
                    'Welcome back!',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: responsive.baseFontSize, color: AppTheme.textLight),
                  ),
                  SizedBox(height: responsive.paddingMargin30),
                  
                  // Email Field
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
                  
                  // Password Field
                  Text('Password', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
                  SizedBox(height: responsive.paddingMargin8),
                  TextField(
                    controller: passwordController,
                    obscureText: true,
                    decoration: InputDecoration(
                      hintText: 'Enter your password',
                      suffixIcon: const Icon(Icons.visibility_off, color: AppTheme.textLight),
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
                  
                  // Forgot Password
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {},
                      child: Text(
                        'Forgot Password?',
                        style: TextStyle(color: AppTheme.primaryBlue, fontSize: responsive.baseFontSize * 0.9),
                      ),
                    ),
                  ),
                  SizedBox(height: responsive.paddingMargin20),
                  
                  // Login Button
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
                        final emailRegex = RegExp(r"^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$");
                        if (!emailRegex.hasMatch(email)) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invalid email format')));
                          return;
                        }
                        
                        final vm = ref.read(authViewModelProvider);
                        final error = await vm.login(email, password);
                        
                        if (context.mounted) {
                          if (error == null) {
                            context.go('/connection');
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
                          : const Text('Login', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    )),
                  ),
                  SizedBox(height: responsive.paddingMargin30),
                  
                  // Sign Up
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text("Don't have an account? ", style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize)),
                      InkWell(
                        onTap: () {
                          context.push('/signup');
                        },
                        child: Text("Sign up", style: TextStyle(color: AppTheme.primaryBlue, fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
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
