import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../config/app_config.dart';

class DesktopWebSocketService {
  WebSocketChannel? _channel;
  final _messageController = StreamController<Map<String, dynamic>>.broadcast();
  Timer? _reconnectTimer;

  Stream<Map<String, dynamic>> get messages => _messageController.stream;
  bool _isConnected = false;
  bool get isConnected => _isConnected;
  int? _deviceId;

  void connect(int deviceId) {
    if (_isConnected && _deviceId == deviceId) return;
    _deviceId = deviceId;
    _channel?.sink.close();
    _isConnected = false;
    _doConnect(deviceId);
  }

  Future<void> _doConnect(int deviceId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      // The backend rejects the handshake without a token that owns this
      // device_id (see app/main.py _authenticate_ws).
      // client=desktop lets the server tell the phone's connection apart from ours, queue tasks
      // while we're offline, and re-send them when we reconnect.
      final uri = Uri.parse('${AppConfig.backendWsUrl}/ws/$deviceId?token=${Uri.encodeQueryComponent(token)}&client=desktop');
      // Ping every 20s: keeps proxies from dropping an idle socket, and closes (then reconnects)
      // if the server stops answering, instead of sitting on a dead connection forever.
      _channel = IOWebSocketChannel.connect(uri, pingInterval: const Duration(seconds: 20));
      _isConnected = true;
      debugPrint('[DesktopWS] Connected to device $deviceId');

      _channel!.stream.listen(
        (raw) {
          try {
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            debugPrint('[DesktopWS] Received: $msg');
            _messageController.add(msg);
          } catch (_) {
            debugPrint('[DesktopWS] Non-JSON message: $raw');
          }
        },
        onDone: () {
          debugPrint('[DesktopWS] Connection closed — scheduling reconnect');
          _isConnected = false;
          _scheduleReconnect();
        },
        onError: (e) {
          debugPrint('[DesktopWS] Error: $e');
          _isConnected = false;
          _scheduleReconnect();
        },
      );
    } catch (e) {
      debugPrint('[DesktopWS] Failed to connect: $e');
      _isConnected = false;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (_deviceId != null && !_isConnected) {
        debugPrint('[DesktopWS] Reconnecting...');
        _doConnect(_deviceId!);
      }
    });
  }

  void send(Map<String, dynamic> message) {
    if (_isConnected && _channel != null) {
      _channel!.sink.add(jsonEncode(message));
    }
  }

  void disconnect() {
    _reconnectTimer?.cancel();
    _channel?.sink.close();
    _isConnected = false;
    _deviceId = null;
  }

  void dispose() {
    disconnect();
    _messageController.close();
  }
}

final desktopWsServiceProvider = Provider<DesktopWebSocketService>((ref) {
  final svc = DesktopWebSocketService();
  ref.onDispose(svc.dispose);
  return svc;
});
