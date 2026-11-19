import 'redact.dart';
import 'package:neurodesk/core/network/task_origin.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/network_config.dart';

void _logReport(String message) {
  debugPrint('[MOBILE REPORT] $message');
}

class ApiClient {
  Dio _dio;

  ApiClient._internal() : _dio = _buildDio('') {
    _dio.interceptors.add(_buildInterceptor());
  }

  static Dio _buildDio(String baseUrl) {
    return Dio(BaseOptions(
      baseUrl: baseUrl,
      // Render's free plan sleeps when idle and takes 30-50 s to wake: 10 s made the first request of the
      // day look like "cannot reach the server".
      connectTimeout: const Duration(seconds: 45),
      receiveTimeout: const Duration(seconds: 60),
    ));
  }

  InterceptorsWrapper _buildInterceptor() {
    return InterceptorsWrapper(
      onRequest: (options, handler) async {
        // Resolve the current server URL on every request so changes take effect immediately.
        final serverUrl = await getServerUrl();
        if (serverUrl.isNotEmpty && options.baseUrl != serverUrl) {
          _dio.options.baseUrl = serverUrl;
          options.baseUrl = serverUrl;
        }
        final prefs = await SharedPreferences.getInstance();
        final token = prefs.getString('access_token');
        _logReport('REQUEST ${options.method} ${options.baseUrl}${options.path} body=${redact(options.data)}');
        if (token != null) {
          options.headers['Authorization'] = 'Bearer $token';
        }
        // where in the app this was started, so an approval is shown on the same screen (routing context only)
        options.headers.addAll(TaskOrigin.headers(deviceId: prefs.getInt('paired_device_id')));
        return handler.next(options);
      },
      onResponse: (response, handler) {
        _logReport('RESPONSE ${response.statusCode} ${response.requestOptions.method} ${response.requestOptions.baseUrl}${response.requestOptions.path}');
        return handler.next(response);
      },
      onError: (error, handler) async {
        _logReport('ERROR ${error.requestOptions.method} ${error.requestOptions.baseUrl}${error.requestOptions.path} ${error.message} response=${error.response?.statusCode} ${redact(error.response?.data)}');
        if (error.response?.statusCode == 401) {
          // Clear invalid/expired token so next app start redirects to login
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove('access_token');
          _logReport('401 detected — access_token cleared');
        }
        return handler.next(error);
      },
    );
  }

  /// Lets tests answer requests with a fake server.
  @visibleForTesting
  void useAdapterForTesting(HttpClientAdapter adapter) => _dio.httpClientAdapter = adapter;

  /// Call after saving a new server URL to pick it up immediately.
  void refreshBaseUrl() {
    getServerUrl().then((url) {
      if (url.isNotEmpty) _dio.options.baseUrl = url;
    });
  }

  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;

  Future<Response> get(String endpoint) async {
    return await _dio.get(endpoint);
  }

  Future<Response> post(String endpoint, {Map<String, dynamic>? body}) async {
    return await _dio.post(endpoint, data: body);
  }

  /// A binary answer (a picture). Statuses below 500 are returned, not thrown, so 204 "nothing new" and 404 "ended" can be told apart.
  Future<Response<List<int>>> getBytes(String endpoint) async {
    return await _dio.get<List<int>>(endpoint, options: Options(responseType: ResponseType.bytes, validateStatus: (s) => s != null && s < 500));
  }

  Future<Response> postFormData(String endpoint, Map<String, String> body) async {
    return await _dio.post(
      endpoint,
      data: body,
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );
  }

  /// Multipart upload of one file as the form field [field].
  Future<Response> postFile(String endpoint, String path, {String field = 'file'}) async {
    final form = FormData.fromMap({field: await MultipartFile.fromFile(path, filename: path.split(RegExp(r'[\\/]')).last)});
    return await _dio.post(endpoint, data: form);
  }

  /// A form post with text fields and, optionally, one file.
  Future<Response> postForm(String endpoint, Map<String, dynamic> fields, {String? filePath, String fileField = 'file'}) async {
    final form = FormData.fromMap({
      ...fields,
      if (filePath != null) fileField: await MultipartFile.fromFile(filePath, filename: filePath.split(RegExp(r'[\\/]')).last),
    });
    return await _dio.post(endpoint, data: form);
  }

  Future<Response> put(String endpoint, {Map<String, dynamic>? body}) async {
    return await _dio.put(endpoint, data: body);
  }

  Future<Response> patch(String endpoint, {Map<String, dynamic>? body}) async {
    return await _dio.patch(endpoint, data: body);
  }

  Future<Response> delete(String endpoint) async {
    return await _dio.delete(endpoint);
  }
}

final apiClient = ApiClient();
