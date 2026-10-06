import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/api_client.dart';

class AuthRepository {
  final ApiClient _apiClient;

  AuthRepository(this._apiClient);

  Future<String?> register(String name, String email, String password) async {
    try {
      final response = await _apiClient.post(
        '/auth/register',
        body: {
          'name': name,
          'email': email,
          'password': password,
        },
      );
      
      if (response.statusCode == 200) {
        return null; // Success, no error message
      } else {
        final data = jsonDecode(response.body);
        return data['detail'] ?? 'Registration failed';
      }
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl} —make sure the backend is running (python run.py)';
    }
  }

  Future<String?> verifyOtp(String email, String otp) async {
    try {
      final response = await _apiClient.post(
        '/auth/verify-otp',
        body: {
          'email': email,
          'otp': otp,
        },
      );
      
      if (response.statusCode == 200) {
        return null; // Success
      } else {
        final data = jsonDecode(response.body);
        return data['detail'] ?? 'Verification failed';
      }
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl} —make sure the backend is running (python run.py)';
    }
  }

  /// Asks the server to email a fresh verification code. Returns an error
  /// message, or null on success.
  Future<String?> resendOtp(String email) async {
    try {
      final response = await _apiClient.post('/auth/resend-otp', body: {'email': email});
      if (response.statusCode == 200) return null;
      final data = jsonDecode(response.body);
      return data['detail']?.toString() ?? 'Could not resend the code';
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl}';
    }
  }

  String _detail(String body, String fallback) {
    try {
      final d = jsonDecode(body)['detail'];
      return d is String ? d : fallback;
    } catch (_) {
      return fallback;
    }
  }

  /// Emails a password-reset code. The server answers the same way whether or not the
  /// account exists, so a null result only means "request accepted".
  Future<String?> forgotPassword(String email) async {
    try {
      final response = await _apiClient.post('/auth/forgot-password', body: {'email': email});
      return response.statusCode == 200 ? null : _detail(response.body, 'Could not send the code');
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl}';
    }
  }

  /// Checks the emailed code. On success returns a short-lived token for [resetPassword].
  Future<({String? error, String? token})> verifyResetCode(String email, String code) async {
    try {
      final response = await _apiClient.post('/auth/verify-reset-code', body: {'email': email, 'code': code});
      if (response.statusCode == 200) {
        return (error: null, token: jsonDecode(response.body)['reset_token'] as String?);
      }
      return (error: _detail(response.body, 'Invalid code'), token: null);
    } catch (e) {
      return (error: 'Cannot reach server at ${ApiClient.baseUrl}', token: null);
    }
  }

  Future<String?> resetPassword(String email, String token, String newPassword) async {
    try {
      final response = await _apiClient.post('/auth/reset-password',
          body: {'email': email, 'reset_token': token, 'new_password': newPassword});
      return response.statusCode == 200 ? null : _detail(response.body, 'Could not reset the password');
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl}';
    }
  }

  Future<String?> login(String email, String password) async {
    try {
      final response = await _apiClient.postFormData(
        '/auth/login',
        {
          'username': email,
          'password': password,
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final token = data['access_token'];
        
        if (token != null) {
          final prefs = await SharedPreferences.getInstance();
          // Saved under both keys: 'auth_token' is what login-state checks
          // (splash, main.dart bootstrap) read; 'access_token' is what
          // api_client.dart, agent_provider.dart and agent_server_service.dart
          // read for authenticated requests. They drifted apart — keep both
          // in sync here instead of picking one and fixing every call site.
          await prefs.setString('auth_token', token);
          await prefs.setString('access_token', token);
          return null; // Success
        }
        return 'Invalid token received';
      } else {
        final data = jsonDecode(response.body);
        return data['detail'] ?? 'Login failed';
      }
    } catch (e) {
      return 'Cannot reach server at ${ApiClient.baseUrl} —make sure the backend is running (python run.py)';
    }
  }

  Future<void> logout() async {
    try {
      await _apiClient.post('/auth/logout');
    } catch (_) {}
    
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('access_token');
  }

  Future<bool> isLoggedIn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey('auth_token');
  }
}

final authRepository = AuthRepository(apiClient);
