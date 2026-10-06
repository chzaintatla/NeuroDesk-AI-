import 'network/redact.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/network_config.dart';

void _logReport(String message) {
  debugPrint('[MOBILE REPORT] $message');
}

class ApiService {
  static const String baseUrl = defaultServerUrl;
  final Dio _dio;

  ApiService()
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        )) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final prefs = await SharedPreferences.getInstance();
          final token = prefs.getString('access_token');
          _logReport('REQUEST ${options.method} ${options.baseUrl}${options.path} body=${redact(options.data)}');
          if (token != null) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          _logReport('RESPONSE ${response.statusCode} ${response.requestOptions.method} ${response.requestOptions.baseUrl}${response.requestOptions.path}');
          return handler.next(response);
        },
        onError: (error, handler) {
          _logReport('ERROR ${error.requestOptions.method} ${error.requestOptions.baseUrl}${error.requestOptions.path} ${error.message} response=${error.response?.statusCode} ${redact(error.response?.data)}');
          return handler.next(error);
        },
      ),
    );
  }

  Future<Response> login(String email, String password) async {
    return await _dio.post('/auth/login', data: {
      'username': email,
      'password': password,
    }, options: Options(contentType: Headers.formUrlEncodedContentType));
  }

  Future<Response> register(String name, String email, String password) async {
    return await _dio.post('/auth/register', data: {
      'name': name,
      'email': email,
      'password': password,
    });
  }

  Future<Response> getProfile() async {
    return await _dio.get('/auth/profile');
  }
}
