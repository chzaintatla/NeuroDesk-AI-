import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/auth_repository.dart';

class AuthLoadingNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  
  void setLoading(bool value) => state = value;
}

final authLoadingProvider = NotifierProvider<AuthLoadingNotifier, bool>(() {
  return AuthLoadingNotifier();
});

class AuthViewModel {
  final Ref ref;
  AuthViewModel(this.ref);

  Future<String?> login(String email, String password) async {
    ref.read(authLoadingProvider.notifier).setLoading(true);
    String? error;
    if (email.isNotEmpty && password.isNotEmpty) {
      error = await authRepository.login(email, password);
    } else {
      error = "Email and password are required";
    }
    ref.read(authLoadingProvider.notifier).setLoading(false);
    return error;
  }

  Future<String?> signup(String name, String email, String password) async {
    ref.read(authLoadingProvider.notifier).setLoading(true);
    String? error;
    if (name.isNotEmpty && email.isNotEmpty && password.isNotEmpty) {
      error = await authRepository.register(name, email, password);
    } else {
      error = "All fields are required";
    }
    ref.read(authLoadingProvider.notifier).setLoading(false);
    return error;
  }

  Future<String?> resendOtp(String email) => authRepository.resendOtp(email);

  Future<String?> forgotPassword(String email) => authRepository.forgotPassword(email);

  Future<({String? error, String? token})> verifyResetCode(String email, String code) =>
      authRepository.verifyResetCode(email, code);

  Future<String?> resetPassword(String email, String token, String password) =>
      authRepository.resetPassword(email, token, password);

  Future<String?> verifyOtp(String email, String otp) async {
    ref.read(authLoadingProvider.notifier).setLoading(true);
    String? error = await authRepository.verifyOtp(email, otp);
    ref.read(authLoadingProvider.notifier).setLoading(false);
    return error;
  }
}

final authViewModelProvider = Provider((ref) => AuthViewModel(ref));
