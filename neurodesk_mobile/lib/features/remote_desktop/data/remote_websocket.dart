import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// The signalling socket's address. Plain ws:// only to this device or in a debug build: the token and input travel on it.
Uri remoteSocketUri(String server, String path, {bool debug = kDebugMode}) {
  final uri = Uri.parse('${wsFromHttp(server)}$path');
  final local = uri.host == 'localhost' || uri.host == '127.0.0.1';
  if (uri.scheme != 'wss' && !local && !debug) throw StateError('Remote Desktop needs a secure (HTTPS) server.');
  return uri;
}

abstract class RemoteSocket {
  Stream<RemoteEvent> get events;

  /// True after the server accepted the session; false when the socket dropped (it keeps trying by itself).
  Stream<bool> get online;
  bool get isOnline;

  /// Why it gave up for good.
  Stream<String> get closed;

  Future<void> open(String path, String token);
  bool send(RemoteEvent event);
  Future<void> reconnect();
  Future<void> close();
}

class RemoteWebSocket implements RemoteSocket {
  RemoteWebSocket({WebSocketChannel Function(Uri)? connector, Future<String> Function()? server})
      : _connect = connector ?? ((uri) => IOWebSocketChannel.connect(uri, pingInterval: const Duration(seconds: 10))),
        _server = server ?? getServerUrl;

  final WebSocketChannel Function(Uri) _connect;
  final Future<String> Function() _server;
  final _events = StreamController<RemoteEvent>.broadcast();
  final _online = StreamController<bool>.broadcast();
  final _closed = StreamController<String>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _retry;
  String _path = '', _token = '';
  bool _wanted = false, _ready = false;
  int _failures = 0;

  @override
  Stream<RemoteEvent> get events => _events.stream;
  @override
  Stream<bool> get online => _online.stream;
  @override
  Stream<String> get closed => _closed.stream;
  @override
  bool get isOnline => _ready;

  static const _final = {
    4401: 'The session expired. Connect again.',
    4403: "This PC's pairing was revoked.",
    4404: 'The session has ended.',
    4410: 'Remote access ended.',
  };

  @override
  Future<void> open(String path, String token) async {
    _path = path;
    _token = token;
    _wanted = true;
    await _start();
  }

  Future<void> _start() async {
    _retry?.cancel();
    await _drop();
    if (!_wanted) return;
    final Uri uri;
    try {
      uri = remoteSocketUri(await _server(), _path);
    } on StateError catch (e) {
      _wanted = false;
      if (!_closed.isClosed) _closed.add(e.message);
      return;
    }
    if (!_wanted) return;
    try {
      final channel = _connect(uri);
      _channel = channel;
      _sub = channel.stream.listen(
        (raw) => _receive(channel, raw),
        onError: (Object e) => debugPrint('[RemoteDesktop] socket error: $e'),
        onDone: () => _lost(channel),
      );
      await channel.ready;
      if (_channel == channel) channel.sink.add(jsonEncode({'type': 'auth', 'token': _token})); // never in the address: that ends up in logs
    } catch (e) {
      debugPrint('[RemoteDesktop] cannot connect: $e');
      _again();
    }
  }

  void _receive(WebSocketChannel channel, Object? raw) {
    if (_channel != channel || raw is! String) return;
    RemoteEvent? event;
    try {
      event = RemoteEvent.fromJson(jsonDecode(raw));
    } on FormatException {
      return;
    }
    if (event == null) return;
    if (event.type == 'ready') {
      _ready = true;
      _failures = 0;
      _online.add(true);
    }
    if (!_events.isClosed) _events.add(event);
  }

  void _lost(WebSocketChannel channel) {
    if (_channel != channel || !_wanted) return;
    _setOffline();
    final why = _final[channel.closeCode];
    if (why != null) {
      _wanted = false;
      _closed.add(why);
    } else {
      _again();
    }
  }

  void _setOffline() {
    if (!_ready) return;
    _ready = false;
    if (!_online.isClosed) _online.add(false);
  }

  void _again() {
    if (!_wanted || (_retry?.isActive ?? false)) return;
    _setOffline();
    final seconds = const [1, 1, 2, 4, 5][_failures.clamp(0, 4)];
    _failures++;
    _retry = Timer(Duration(seconds: seconds), _start);
  }

  Future<void> _drop() async {
    final sub = _sub;
    final channel = _channel;
    _sub = null;
    _channel = null;
    _setOffline();
    unawaited(sub?.cancel());
    // a dead network would keep this waiting for its closing handshake
    if (channel != null) unawaited(channel.sink.close().catchError((Object _) {}));
  }

  @override
  bool send(RemoteEvent event) {
    final channel = _channel;
    if (!_ready || channel == null) return false;
    try {
      channel.sink.add(jsonEncode(event.toJson()));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> reconnect() async {
    if (_wanted) await _start();
  }

  @override
  Future<void> close() async {
    _wanted = false;
    _retry?.cancel();
    await _drop();
    _token = '';
    await _events.close();
    await _online.close();
    await _closed.close();
  }
}

final remoteSocketFactoryProvider = Provider<RemoteSocket Function()>((ref) => RemoteWebSocket.new);
