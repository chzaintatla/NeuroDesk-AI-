import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';

/// Whether the paired PC itself is reachable — not whether this phone is connected to the server.
///   online   connected and unlocked
///   locked   connected, on the Windows lock screen (tasks wait until the user unlocks it)
///   offline  switched off, asleep, no network, or the NeuroDesk app is not running
///   unknown  not checked yet
class PcStatus {
  final String status;
  final DateTime? lastSeen;
  const PcStatus(this.status, [this.lastSeen]);

  bool get online => status == 'online';
  bool get locked => status == 'locked';
  bool get reachable => online || locked;

  String get label => switch (status) {
        'online' => 'Connected',
        'locked' => 'Locked',
        'offline' => 'Offline',
        'revoked' => 'Removed',
        _ => 'Checking…',
      };

  Color get color => switch (status) {
        'online' => AppTheme.successGreen,
        'locked' => Colors.orange,
        'unknown' => Colors.grey,
        _ => Colors.red,
      };

  IconData get icon => switch (status) {
        'online' => Icons.check_circle,
        'locked' => Icons.lock_outline,
        'unknown' => Icons.more_horiz,
        _ => Icons.error,
      };

  /// "Last seen 5 min ago" for an offline PC, else empty.
  String get lastSeenText {
    if (reachable || lastSeen == null) return '';
    final d = DateTime.now().toUtc().difference(lastSeen!.toUtc());
    if (lang == 'ur') return trf('Last seen {t}', {'t': ago(d)});
    if (d.inMinutes < 1) return 'Last seen just now';
    if (d.inHours < 1) return 'Last seen ${d.inMinutes} min ago';
    if (d.inDays < 1) return 'Last seen ${d.inHours} h ago';
    return 'Last seen ${d.inDays} d ago';
  }

  static PcStatus fromJson(Map json) =>
      PcStatus(json['status']?.toString() ?? 'unknown', DateTime.tryParse(json['last_seen']?.toString() ?? ''));
}

class PcStatusController extends Notifier<PcStatus> {
  StreamSubscription<String>? _sub;
  Timer? _poll;

  @override
  PcStatus build() {
    final ws = ref.watch(webSocketServiceProvider);
    _sub = ws.messages.listen(_onMessage);
    // live events cover changes; the poll catches anything missed while the phone was in the background
    _poll = Timer.periodic(const Duration(seconds: 60), (_) => refresh());
    ref.onDispose(() {
      _sub?.cancel();
      _poll?.cancel();
    });
    Future.microtask(refresh);
    return const PcStatus('unknown');
  }

  void _onMessage(String raw) {
    try {
      final msg = jsonDecode(raw);
      if (msg is! Map || msg['type'] != 'device.status') return;
      final payload = (msg['payload'] as Map?) ?? const {};
      final id = ref.read(webSocketServiceProvider).deviceId;
      if (id != null && payload['device_id'] != id) return;
      state = PcStatus.fromJson(payload);
    } catch (_) {}
  }

  Future<void> refresh() async {
    final id = ref.read(webSocketServiceProvider).deviceId;
    if (id == null) return;
    try {
      final r = await apiClient.get('/devices/$id');
      if (r.data is Map) state = PcStatus.fromJson(r.data as Map);
    } catch (_) {
      // offline phone: keep the last known status
    }
  }
}

final pcStatusProvider = NotifierProvider<PcStatusController, PcStatus>(PcStatusController.new);
