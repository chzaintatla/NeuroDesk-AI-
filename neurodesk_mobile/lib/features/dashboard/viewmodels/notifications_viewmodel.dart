import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/core/notifications/notification_prefs.dart';
import 'package:neurodesk/core/i18n.dart';

class NotificationModel {
  final int id;
  final String title;
  final String message;
  final String kind; // task | schedule | permission | system
  final bool isRead;
  final DateTime? createdAt;

  NotificationModel({
    required this.id,
    required this.title,
    required this.message,
    required this.kind,
    required this.isRead,
    required this.createdAt,
  });

  /// Tolerant of missing fields: older rows have no title/time, and a bad row must never break the list.
  factory NotificationModel.fromJson(Map<String, dynamic> json) {
    DateTime? when;
    final raw = json['created_at'];
    if (raw is String && raw.isNotEmpty) {
      // The server stores UTC without a zone marker; without one Dart would read it as local time.
      final hasZone = raw.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(raw);
      when = DateTime.tryParse(hasZone ? raw : '${raw}Z')?.toLocal();
    }
    final read = json['is_read'];
    return NotificationModel(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: (json['title'] as String?)?.trim().isNotEmpty == true ? json['title'] as String : 'NeuroDesk',
      message: (json['message'] as String?) ?? '',
      kind: (json['kind'] as String?) ?? 'system',
      isRead: read == true || read == 1,
      createdAt: when,
    );
  }

  NotificationModel asRead() => NotificationModel(id: id, title: title, message: message, kind: kind, isRead: true, createdAt: createdAt);

  String get timeAgo {
    final date = createdAt;
    if (date == null) return '';
    final diff = DateTime.now().difference(date);
    if (lang == 'ur') return ago(diff);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${date.day}/${date.month}/${date.year}';
  }
}

class NotificationsViewModel extends Notifier<AsyncValue<List<NotificationModel>>> {
  @override
  AsyncValue<List<NotificationModel>> build() {
    _fetch();
    return const AsyncValue.loading();
  }

  Future<List<NotificationModel>> _load() async {
    final response = await apiClient.get('/notifications/');
    final out = <NotificationModel>[];
    for (final row in (response.data as List)) {
      try {
        out.add(NotificationModel.fromJson(Map<String, dynamic>.from(row as Map)));
      } catch (_) {/* skip one bad row, keep the rest */}
    }
    return out;
  }

  Future<void> _fetch() async {
    try {
      state = AsyncValue.data(await _load());
    } catch (e, stack) {
      state = AsyncValue.error('Could not load notifications. Pull down to try again.', stack);
    }
  }

  Future<void> refresh() => _fetch();

  /// A notification arrived while the app is open: add it to the screen and, when the app is in the
  /// background, show it in the phone's notification shade.
  Future<void> onLive(Map<String, dynamic> payload) async {
    final item = NotificationModel.fromJson({...payload, 'is_read': false, 'created_at': DateTime.now().toUtc().toIso8601String()});
    final current = state.value ?? const <NotificationModel>[];
    if (!current.any((n) => n.id == item.id)) state = AsyncValue.data([item, ...current]);
    if (await NotificationPrefs.allows(item.kind)) await NotificationService.instance.show(item.title, item.message);
    await _remember(item.id);
  }

  Future<void> _remember(int id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id > (prefs.getInt('last_notif_seen') ?? 0)) await prefs.setInt('last_notif_seen', id);
  }

  /// On opening the app: anything that happened while it was closed is shown as a phone notification once.
  Future<void> catchUp() async {
    try {
      final all = await _load();
      state = AsyncValue.data(all);
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getInt('last_notif_seen');
      if (seen == null) {
        // first run: do not flood the shade with history
        if (all.isNotEmpty) await prefs.setInt('last_notif_seen', all.first.id);
        return;
      }
      final fresh = all.where((n) => n.id > seen && !n.isRead).toList().reversed.take(5);
      for (final n in fresh) {
        if (await NotificationPrefs.allows(n.kind)) await NotificationService.instance.show(n.title, n.message, onlyInBackground: false);
      }
      if (all.isNotEmpty && all.first.id > seen) await prefs.setInt('last_notif_seen', all.first.id);
    } catch (_) {}
  }

  Future<void> markAsRead(int id) async {
    final current = state.value;
    if (current != null) state = AsyncValue.data([for (final n in current) n.id == id ? n.asRead() : n]);
    try {
      await apiClient.put('/notifications/read?notification_id=$id');
    } catch (_) {/* the next refresh corrects the screen */}
  }

  Future<void> markAllAsRead() async {
    final current = state.value;
    if (current != null) state = AsyncValue.data([for (final n in current) n.asRead()]);
    try {
      await apiClient.put('/notifications/read-all');
    } catch (_) {}
  }
}

final notificationsViewModelProvider = NotifierProvider<NotificationsViewModel, AsyncValue<List<NotificationModel>>>(() {
  return NotificationsViewModel();
});

final unreadNotificationsProvider = Provider<int>((ref) {
  final list = ref.watch(notificationsViewModelProvider).value;
  return list == null ? 0 : list.where((n) => !n.isRead).length;
});
