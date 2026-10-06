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

    final isLoading = ref.watch(authLoadingProvider);
    final nameController = TextEditingController();
    final emailController = TextEditingController();
    final passwordController = TextEditingController();

    return Scaffold(
      backgroundColor: AppTheme.backgroundWhite,
      body: Stack(children: [
 const Positioned.fill(child: AnimatedBackdrop()),
 Center(
        child: Container(
          width: responsive.isWeb ? 500 : double.infinity,
          padding: EdgeInsets.all(responsive.paddingMargin40),
          child: Column(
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
                      fontSize: responsive.fontTitle * 0.6,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.textDark,
                    ),
                  ),
                ],
              ),
              SizedBox(height: responsive.paddingMargin40),
              
              Text('Name', style: TextStyle(fontWeight: FontWeight.bold, fontSize: responsive.baseFontSize)),
              SizedBox(height: responsive.paddingMargin8),
              TextField(
                controller: nameController,
                decoration: InputDecoration(
                  hintText: 'Enter your full name',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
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
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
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
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
                ),
              ),
              SizedBox(height: responsive.paddingMargin30),
              
              SizedBox(
                height: responsive.buttonStyle,
                child: PressScale(child: ElevatedButton(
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
                        // Account created — go to OTP verification screen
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
                      ? const CircularProgressIndicator(color: AppTheme.backgroundWhite)
                      : Text('Sign Up', style: TextStyle(fontSize: responsive.fontButton)),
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
 ]),
    );
  }
}
