import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'device_credential.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../config/app_config.dart';
import 'ws_resilience.dart';

class DesktopWebSocketService {
  WebSocketChannel? _channel;
  final _messageController = StreamController<Map<String, dynamic>>.broadcast();
  Timer? _reconnectTimer;
  Timer? _presenceTimer;
  String? _lastSession; // "locked" | "unlocked", as last reported
  int _ticks = 0;

  Stream<Map<String, dynamic>> get messages => _messageController.stream;
  bool _isConnected = false;
  bool get isConnected => _isConnected;

  /// 'offline' | 'connecting' | 'online' (the server has answered on this connection), for the UI.
  final status = ValueNotifier<String>('offline');
  int? _deviceId;
  final _seen = SeenEvents();
  final _backoff = Backoff();
  bool _hasConnectedBefore = false;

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
      // A paired PC uses its own credential (from QR pairing); before pairing, the signed-in user's token.
      final deviceToken = await DeviceCredential.read(deviceId);
      final auth = (deviceToken != null && deviceToken.isNotEmpty)
          ? 'device_token=${Uri.encodeQueryComponent(deviceToken)}'
          : 'token=${Uri.encodeQueryComponent(token)}';
      final uri = Uri.parse('${AppConfig.backendWsUrl}/ws/$deviceId?$auth&client=desktop');
      // Ping every 20s: keeps proxies from dropping an idle socket, and closes (then reconnects)
      // if the server stops answering, instead of sitting on a dead connection forever.
      status.value = 'connecting';
      _channel = IOWebSocketChannel.connect(uri, pingInterval: const Duration(seconds: 20));
      _isConnected = true;
      _startPresence();
      if (_hasConnectedBefore) {
        // events may have been missed while offline: listeners refetch the saved state from the server
        _messageController.add({'type': 'ws.reconnected'});
      }
      _hasConnectedBefore = true;
      debugPrint('[DesktopWS] Connected to device $deviceId');

      _channel!.stream.listen(
        (raw) {
          try {
            status.value = 'online';
            _backoff.reset(); // the server answered: the next drop starts again from a short wait
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            if (!_seen.firstTime(msg['message_id'] as String?)) return; // already handled (delivered twice)
            debugPrint('[DesktopWS] Received: $msg');
            _messageController.add(msg);
          } catch (_) {
            debugPrint('[DesktopWS] Non-JSON message: $raw');
          }
        },
        onDone: () {
          debugPrint('[DesktopWS] Connection closed — scheduling reconnect');
          if (_channel?.closeCode == 1008 && deviceToken != null && deviceToken.isNotEmpty) {
            // refused: this PC's credential was revoked or replaced. Drop it; pair again to get a new one.
            DeviceCredential.clear(deviceId);
          }
          _isConnected = false;
          status.value = 'offline';
          _scheduleReconnect();
        },
        onError: (e) {
          debugPrint('[DesktopWS] Error: $e');
          _isConnected = false;
          status.value = 'offline';
          _scheduleReconnect();
        },
      );
    } catch (e) {
      debugPrint('[DesktopWS] Failed to connect: $e');
      _isConnected = false;
      status.value = 'offline';
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_backoff.next(), () {
      if (_deviceId != null && !_isConnected) {
        debugPrint('[DesktopWS] Reconnecting...');
        _doConnect(_deviceId!);
      }
    });
  }

  /// Keeps the server's view of this PC right: a heartbeat every 30 s (so a dead connection shows as
  /// offline) and whether Windows is on the lock screen (checked every 10 s, reported on change and on
  /// every connect). NeuroDesk only reports the lock; unlocking is always done by the user at the PC.
  void _startPresence() {
    _presenceTimer?.cancel();
    _lastSession = null; // a new connection gets the current state
    _ticks = 0;
    _presenceTick();
    _presenceTimer = Timer.periodic(const Duration(seconds: 10), (_) => _presenceTick());
  }

  Future<void> _presenceTick() async {
    if (!_isConnected) return;
    if (_ticks++ % 3 == 0) send(_envelope('heartbeat', {}));
    final session = await isSessionLocked() ? 'locked' : 'unlocked';
    if (session != _lastSession && _isConnected) {
      _lastSession = session;
      send(_envelope('device.state', {'state': {'session': session}}));
    }
  }

  Map<String, dynamic> _envelope(String type, Map<String, dynamic> payload) => {
        'message_id': 'msg_${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}',
        'type': type,
        'task_id': null,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'payload': payload,
      };

  void send(Map<String, dynamic> message) {
    if (_isConnected && _channel != null) {
      _channel!.sink.add(jsonEncode(message));
    }
  }

  /// Reconnects (e.g. right after pairing, to switch to the PC's own credential).
  void reconnect(int deviceId) {
    _deviceId = deviceId;
    _isConnected = false;
    _channel?.sink.close(); // onDone schedules the new connection
    _scheduleReconnect();
  }

    void disconnect() {
    _reconnectTimer?.cancel();
    _presenceTimer?.cancel();
    _channel?.sink.close();
    _isConnected = false;
    status.value = 'offline';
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

/// True while Windows shows the lock screen (LogonUI.exe runs only then, in the user's session).
Future<bool> isSessionLocked() async {
  if (!Platform.isWindows) return false;
  try {
    final r = await Process.run('tasklist', ['/FI', 'IMAGENAME eq LogonUI.exe', '/NH'], runInShell: false)
        .timeout(const Duration(seconds: 5));
    return r.stdout.toString().toLowerCase().contains('logonui.exe');
  } catch (_) {
    return false;
  }
}
