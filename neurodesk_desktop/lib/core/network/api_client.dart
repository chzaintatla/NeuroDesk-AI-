import 'dart:convert';
import 'dart:io';
import 'package:neurodesk_desktop/core/network/task_origin.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';

class ApiClient {
  static const String baseUrl = AppConfig.backendUrl;

  Future<Map<String, String>> _getHeaders({bool isFormData = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    
    return {
      if (token != null) 'Authorization': 'Bearer $token',
      // where in the app a task is started, so its approval is shown on the same screen (routing context only)
      ...TaskOrigin.headers(deviceId: prefs.getInt('device_id')),
      if (!isFormData) 'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
  }

  Future<http.Response> get(String endpoint) async {
    final headers = await _getHeaders();
    return await http.get(Uri.parse('$baseUrl$endpoint'), headers: headers);
  }

  Future<http.Response> post(String endpoint, {Map<String, dynamic>? body}) async {
    final headers = await _getHeaders();
    return await http.post(
      Uri.parse('$baseUrl$endpoint'),
      headers: headers,
      body: body != null ? jsonEncode(body) : null,
    );
  }

  Future<http.Response> postFormData(String endpoint, Map<String, String> body) async {
    // Used for OAuth2PasswordRequestForm
    final headers = await _getHeaders(isFormData: true);
    return await http.post(
      Uri.parse('$baseUrl$endpoint'),
      headers: headers,
      body: body, // Form URL encoded by http package automatically
    );
  }

  Future<http.Response> put(String endpoint, {Map<String, dynamic>? body}) async {
    final headers = await _getHeaders();
    return await http.put(
      Uri.parse('$baseUrl$endpoint'),
      headers: headers,
      body: body != null ? jsonEncode(body) : null,
    );
  }

  Future<http.Response> patch(String endpoint, {Map<String, dynamic>? body}) async {
    final headers = await _getHeaders();
    return await http.patch(
      Uri.parse('$baseUrl$endpoint'),
      headers: headers,
      body: body != null ? jsonEncode(body) : null,
    );
  }

  /// Uploads one file (multipart) with the user's sign-in; used for email attachments.
  Future<http.Response> postFile(String endpoint, File file, {String field = 'file'}) async {
    final headers = await _getHeaders(isFormData: true);
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl$endpoint'))
      ..headers.addAll(headers)
      ..files.add(await http.MultipartFile.fromPath(field, file.path));
    return http.Response.fromStream(await req.send());
  }

  /// Raw bytes (a file a task produced), with the user's sign-in.
  Future<http.Response> getBytes(String endpoint) async {
    final headers = await _getHeaders();
    return await http.get(Uri.parse('$baseUrl$endpoint'), headers: headers);
  }

  Future<http.Response> delete(String endpoint) async {
    final headers = await _getHeaders();
    return await http.delete(Uri.parse('$baseUrl$endpoint'), headers: headers);
  }
}

final apiClient = ApiClient();
