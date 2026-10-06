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

    final isLoading = ref.watch(authLoadingProvider);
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
              // Logo and Title
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ScaleIn(child: Image.asset('assets/images/applogo.png', width: responsive.iconSize1, height: responsive.iconSize1)),
                  SizedBox(width: responsive.paddingMargin8),
                  Text(
                    'NeuroDesk AI',
                    style: TextStyle(
                      fontSize: responsive.fontTitle * 0.6,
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
              SizedBox(height: responsive.paddingMargin40),
              
              // Email Field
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
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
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
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
                    borderSide: const BorderSide(color: AppTheme.borderGrey),
                  ),
                  contentPadding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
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
                height: responsive.buttonStyle,
                child: PressScale(child: ElevatedButton(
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
                      ? const CircularProgressIndicator(color: AppTheme.backgroundWhite)
                      : Text('Login', style: TextStyle(fontSize: responsive.fontButton)),
                )),
              ),
              SizedBox(height: responsive.paddingMargin30),
              
              // Social Login section
              Row(
                children: [
                  const Expanded(child: Divider(color: AppTheme.borderGrey)),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: responsive.paddingMargin15),
                    child: Text('or continue with', style: TextStyle(color: AppTheme.textLight, fontSize: responsive.baseFontSize * 0.9)),
                  ),
                  const Expanded(child: Divider(color: AppTheme.borderGrey)),
                ],
              ),
              SizedBox(height: responsive.paddingMargin20),
              
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _socialButton(Icons.g_mobiledata, responsive),
                  SizedBox(width: responsive.paddingMargin15),
                  _socialButton(Icons.window, responsive),
                  SizedBox(width: responsive.paddingMargin15),
                  _socialButton(Icons.apple, responsive),
                ],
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
 ]),
    );
  }

  Widget _socialButton(IconData icon, ResponsiveLayout responsive) {
    return Container(
      width: 60,
      height: 50,
      decoration: BoxDecoration(
        border: Border.all(color: AppTheme.borderGrey),
        borderRadius: BorderRadius.circular(responsive.borderRadius / 2),
      ),
      child: Center(
        child: Icon(icon, color: AppTheme.textDark),
      ),
    );
  }
}
