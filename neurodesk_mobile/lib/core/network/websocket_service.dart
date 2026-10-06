import 'dart:async';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk_mobile/core/network/network_config.dart';

class WebSocketService {
  WebSocketChannel? _channel;
  final _messageController = StreamController<String>.broadcast();
  
  Stream<String> get messages => _messageController.stream;

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  Future<void> connect(int deviceId) async {
    if (_isConnected) return;

    try {
      final httpUrl = await getServerUrl();
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      // The backend rejects the handshake without a token that owns this
      // device_id (see app/main.py _authenticate_ws).
      final wsUrl = Uri.parse('${wsFromHttp(httpUrl)}/ws/$deviceId?token=$token');
      _channel = WebSocketChannel.connect(wsUrl);
      
      _isConnected = true;
      debugPrint('WebSocket connected to device $deviceId');

      _channel!.stream.listen(
        (message) {
          debugPrint('WS Received: $message');
          _messageController.add(message.toString());
          // In a real app we'd parse JSON and trigger specific providers, 
          // here we just broadcast and can refresh anything listening.
        },
        onDone: () {
          debugPrint('WebSocket connection closed');
          _isConnected = false;
        },
        onError: (error) {
          debugPrint('WebSocket error: \$error');
          _isConnected = false;
        },
      );
    } catch (e) {
      debugPrint('Failed to connect WebSocket: \$e');
      _isConnected = false;
    }
  }

  void sendMessage(String message) {
    if (_isConnected && _channel != null) {
      _channel!.sink.add(message);
    } else {
      debugPrint('WebSocket is not connected');
    }
  }

  void disconnect() {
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
