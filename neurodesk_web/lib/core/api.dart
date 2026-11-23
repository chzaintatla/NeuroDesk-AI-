import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The NeuroDesk backend. Build with --dart-define=API_BASE_URL=... to point elsewhere (the server must list this site in CORS_ORIGINS).
const String apiBase = String.fromEnvironment('API_BASE_URL', defaultValue: 'https://neurodeskai-backend.onrender.com');

class ApiError implements Exception {
  final int? status;
  final String message;
  ApiError(this.message, [this.status]);
  @override
  String toString() => message;
}

String _detail(Object? d) {
  if (d is String) return d;
  if (d is List && d.isNotEmpty) {
    final first = d.first;
    if (first is Map && first['msg'] != null) return '${first['msg']}';
  }
  return 'Something went wrong. Please try again.';
}

/// Talks to the existing FastAPI backend. The token is a bearer token (the backend's existing sign-in), kept in the
/// browser's storage; a 401 clears it and sends the user back to sign in.
class Api {
  Api(this._onUnauthorized) : _dio = Dio(BaseOptions(baseUrl: apiBase, connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 60))) {
    _dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
      if (token != null) o.headers['Authorization'] = 'Bearer $token';
      h.next(o);
    }, onError: (e, h) {
      if (e.response?.statusCode == 401 && token != null) _onUnauthorized();
      h.next(e);
    }));
  }

  final Dio _dio;
  final void Function() _onUnauthorized;
  String? token;

  Future<T> _run<T>(Future<Response> Function() call) async {
    try {
      final r = await call();
      return r.data as T;
    } on DioException catch (e) {
      final data = e.response?.data;
      if (e.response == null) throw ApiError('Cannot reach the server. Check your connection and try again.');
      throw ApiError(data is Map ? _detail(data['detail']) : 'Request failed (${e.response?.statusCode}).', e.response?.statusCode);
    }
  }

  Future<dynamic> get(String path, {Map<String, dynamic>? q}) => _run(() => _dio.get(path, queryParameters: _clean(q)));
  Future<dynamic> post(String path, {Object? json}) => _run(() => _dio.post(path, data: json));
  Future<dynamic> put(String path, {Object? json}) => _run(() => _dio.put(path, data: json));
  Future<dynamic> patch(String path, {Object? json}) => _run(() => _dio.patch(path, data: json));
  Future<dynamic> delete(String path) => _run(() => _dio.delete(path));

  /// multipart/form-data (the portal's payment, ticket and password endpoints).
  Future<dynamic> form(String path, Map<String, dynamic> fields, {String? fileField, Uint8List? bytes, String? fileName}) {
    final map = <String, dynamic>{...fields};
    if (fileField != null && bytes != null) map[fileField] = MultipartFile.fromBytes(bytes, filename: fileName ?? 'picture.png');
    return _run(() => _dio.post(path, data: FormData.fromMap(map)));
  }

  Future<dynamic> login(String email, String password) =>
      _run(() => _dio.post('/auth/login', data: {'username': email, 'password': password}, options: Options(contentType: Headers.formUrlEncodedContentType)));

  Map<String, dynamic>? _clean(Map<String, dynamic>? q) => q == null ? null : {for (final e in q.entries) if (e.value != null && '${e.value}'.isNotEmpty) e.key: e.value};

  /// Pictures need the bearer token, so they are fetched with it and shown from memory.
  Future<Uint8List> bytes(String path) async {
    try {
      final r = await _dio.get<List<int>>(path, options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(r.data ?? const []);
    } on DioException {
      throw ApiError('Could not load the picture.');
    }
  }
}

class Session {
  final bool loading;
  final Map<String, dynamic>? me;
  const Session({this.loading = true, this.me});
  bool get signedIn => me != null;
  String get role => (me?['role'] ?? 'user') as String;
  bool get isStaff => role == 'support' || role == 'admin' || role == 'superadmin';
  bool get isAdmin => role == 'admin' || role == 'superadmin';
  bool get isSuper => role == 'superadmin';
  String get name => (me?['name'] ?? '') as String;
  String get email => (me?['email'] ?? '') as String;
}

class SessionNotifier extends Notifier<Session> {
  late final Api api = Api(() => signOut());
  static const _key = 'access_token';

  @override
  Session build() {
    _restore();
    return const Session();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    api.token = prefs.getString(_key);
    await refresh();
  }

  Future<void> refresh() async {
    if (api.token == null) {
      state = const Session(loading: false);
      return;
    }
    try {
      var me = Map<String, dynamic>.from(await api.get('/portal/me'));
      if (me['admin_unclaimed'] == true) {
        // No administrator exists yet: the first account to sign in to the portal becomes the super administrator.
        try {
          await api.post('/portal/claim-admin');
          me = Map<String, dynamic>.from(await api.get('/portal/me'));
        } on ApiError catch (_) {}
      }
      state = Session(loading: false, me: me);
    } on ApiError catch (e) {
      if (e.status == 401 || e.status == 403) {
        await signOut();
      } else {
        state = const Session(loading: false);
      }
    }
  }

  Future<void> signIn(String email, String password) async {
    final r = await api.login(email.trim(), password);
    api.token = r['access_token'] as String;
    (await SharedPreferences.getInstance()).setString(_key, api.token!);
    await refresh();
  }

  Future<void> signOut() async {
    api.token = null;
    (await SharedPreferences.getInstance()).remove(_key);
    state = const Session(loading: false);
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, Session>(SessionNotifier.new);
final apiProvider = Provider<Api>((ref) {
  ref.watch(sessionProvider);
  return ref.read(sessionProvider.notifier).api;
});
