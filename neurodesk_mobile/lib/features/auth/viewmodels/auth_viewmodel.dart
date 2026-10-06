import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _logReport(String message) {
  debugPrint('[MOBILE REPORT] $message');
}

final authViewModelProvider = NotifierProvider<AuthViewModel, AuthState>(() {
  return AuthViewModel();
});

class AuthState {
  final bool isLoading;
  final String? error;
  final bool isAuthenticated;

  AuthState({this.isLoading = false, this.error, this.isAuthenticated = false});

  AuthState copyWith({bool? isLoading, String? error, bool? isAuthenticated}) {
    return AuthState(
      isLoading: isLoading ?? this.isLoading,
      error: error,
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
    );
  }
}

class AuthViewModel extends Notifier<AuthState> {
  @override
  AuthState build() {
    _checkAuthStatus();
    return AuthState();
  }

  Future<void> _checkAuthStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    if (token != null) {
      state = state.copyWith(isAuthenticated: true);
    }
  }

  Future<bool> login(String email, String password) async {
    _logReport('LOGIN requested email=$email');
    state = state.copyWith(isLoading: true, error: null);
    try {
      final response = await apiClient.postFormData('/auth/login', {
        'username': email,
        'password': password,
      });
      if (response.statusCode == 200) {
        final token = response.data['access_token'];
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('access_token', token);
        state = state.copyWith(isLoading: false, isAuthenticated: true);
        _logReport('LOGIN succeeded for email=$email');
        return true;
      } else {
        state = state.copyWith(isLoading: false, error: 'Login failed');
        _logReport('LOGIN failed for email=$email status=${response.statusCode}');
        return false;
      }
    } on DioException catch (e) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      final errorMessage = detail?.toString() ?? e.message;
      _logReport('LOGIN error for email=$email error=$errorMessage');
      state = state.copyWith(isLoading: false, error: errorMessage);
      return false;
    } catch (e) {
      _logReport('LOGIN error for email=$email error=$e');
      state = state.copyWith(isLoading: false, error: e.toString());
      return false;
    }
  }

  Future<bool> register(String name, String email, String password) async {
    _logReport('REGISTER requested email=$email name=$name');
    state = state.copyWith(isLoading: true, error: null);
    try {
      final response = await apiClient.post('/auth/register', body: {
        'name': name,
        'email': email,
        'password': password,
      });
      if (response.statusCode == 200) {
        state = state.copyWith(isLoading: false);
        _logReport('REGISTER succeeded for email=$email');
        return true;
      } else {
        state = state.copyWith(isLoading: false, error: 'Registration failed');
        _logReport('REGISTER failed for email=$email status=${response.statusCode}');
        return false;
      }
    } on DioException catch (e) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      final errorMessage = detail?.toString() ?? e.message;
      _logReport('REGISTER error for email=$email error=$errorMessage');
      state = state.copyWith(isLoading: false, error: errorMessage);
      return false;
    } catch (e) {
      _logReport('REGISTER error for email=$email error=$e');
      state = state.copyWith(isLoading: false, error: e.toString());
      return false;
    }
  }

  /// Asks the server to email a fresh code. Returns null on success, or an error message.
  Future<String?> resendOtp(String email) async {
    try {
      final response = await apiClient.post('/auth/resend-otp', body: {'email': email});
      return response.statusCode == 200 ? null : 'Could not resend the code';
    } on DioException catch (e) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      return detail?.toString() ?? e.message ?? 'Could not resend the code';
    } catch (e) {
      return e.toString();
    }
  }

  Future<bool> verifyOtp(String email, String otp) async {
    _logReport('VERIFY OTP requested email=$email otp=$otp');
    state = state.copyWith(isLoading: true, error: null);
    try {
      final response = await apiClient.post('/auth/verify-otp', body: {
        'email': email,
        'otp': otp,
      });
      if (response.statusCode == 200) {
        state = state.copyWith(isLoading: false);
        _logReport('VERIFY OTP succeeded for email=$email');
        return true;
      } else {
        state = state.copyWith(isLoading: false, error: 'Invalid OTP');
        _logReport('VERIFY OTP failed for email=$email status=${response.statusCode}');
        return false;
      }
    } on DioException catch (e) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      final errorMessage = detail?.toString() ?? e.message;
      _logReport('VERIFY OTP error for email=$email error=$errorMessage');
      state = state.copyWith(isLoading: false, error: errorMessage);
      return false;
    } catch (e) {
      _logReport('VERIFY OTP error for email=$email error=$e');
      state = state.copyWith(isLoading: false, error: e.toString());
      return false;
    }
  }

  Future<void> logout() async {
    _logReport('LOGOUT requested');
    state = state.copyWith(isLoading: true);
    try {
      await apiClient.post('/auth/logout');
      _logReport('LOGOUT succeeded');
    } catch (e) {
      _logReport('LOGOUT error $e');
      // Ignore network errors on logout, just clear token locally
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('access_token');
    state = state.copyWith(isLoading: false, isAuthenticated: false);
  }
}
