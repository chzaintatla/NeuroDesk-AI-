import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/core/network/ws_resilience.dart';

class WebSocketService {
  WebSocketChannel? _channel;
  final _messageController = StreamController<String>.broadcast();
  
  Stream<String> get messages => _messageController.stream;

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  int? _deviceId;
  int? get deviceId => _deviceId;
  Timer? _reconnectTimer;
  bool _wantConnected = false;
  bool _hasConnectedBefore = false;
  final _seen = SeenEvents();
  final _backoff = Backoff();

  Future<void> connect(int deviceId) async {
    _wantConnected = true;
    _deviceId = deviceId;
    if (_isConnected) return;

    try {
      final httpUrl = await getServerUrl();
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      // The backend rejects the handshake without a token that owns this
      // device_id (see app/main.py _authenticate_ws).
      // client=mobile lets the server tell the desktop that the phone connected, and queue tasks
      // for a PC that is offline.
      final wsUrl = Uri.parse('${wsFromHttp(httpUrl)}/ws/$deviceId?token=${Uri.encodeQueryComponent(token)}&client=mobile');
      // Ping every 20s: stops proxies dropping an idle socket, and closes it (-> reconnect) if the
      // server stops answering, instead of sitting on a dead connection.
      _channel = IOWebSocketChannel.connect(wsUrl, pingInterval: const Duration(seconds: 20));
      
      _isConnected = true;
      debugPrint('WebSocket connected to device $deviceId');
      if (_hasConnectedBefore) {
        // Results may have been missed while we were offline: tell listeners to resync.
        _messageController.add('{"type":"ws.reconnected"}');
      }
      _hasConnectedBefore = true;

      _channel!.stream.listen(
        (message) {
          _backoff.reset(); // the server answered: the next drop starts again from a short wait
          final text = message.toString();
          String? id;
          try {
            id = (jsonDecode(text) as Map)['message_id'] as String?;
          } catch (_) {}
          if (!_seen.firstTime(id)) return; // already handled (delivered twice)
          debugPrint('WS Received: $text');
          _messageController.add(text);
        },
        onDone: () {
          debugPrint('WebSocket connection closed');
          _isConnected = false;
          _scheduleReconnect();
        },
        onError: (error) {
          debugPrint('WebSocket error: $error');
          _isConnected = false;
          _scheduleReconnect();
        },
      );
    } catch (e) {
      debugPrint('Failed to connect WebSocket: $e');
      _isConnected = false;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (!_wantConnected || _deviceId == null) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_backoff.next(), () {
      if (_wantConnected && !_isConnected && _deviceId != null) connect(_deviceId!);
    });
  }

  void sendMessage(String message) {
    if (_isConnected && _channel != null) {
      _channel!.sink.add(message);
    } else {
      debugPrint('WebSocket is not connected');
    }
  }

  void disconnect() {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _channel?.sink.close();
    _isConnected = false;
  }
}

final webSocketServiceProvider = Provider<WebSocketService>((ref) {
  final service = WebSocketService();
  ref.onDispose(() {
    service.disconnect();
  });
  return service;
});
