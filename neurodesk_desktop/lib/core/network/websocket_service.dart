import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const String _backendWsBase = 'ws://127.0.0.1:8001';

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

  void _doConnect(int deviceId) {
    try {
      final uri = Uri.parse('$_backendWsBase/ws/$deviceId');
      _channel = WebSocketChannel.connect(uri);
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
