import 'dart:convert';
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
  final int? commandId; // the task it is about, when there is one

  NotificationModel({
    required this.id,
    required this.title,
    required this.message,
    required this.kind,
    required this.isRead,
    required this.createdAt,
    this.commandId,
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
      commandId: (json['command_id'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'message': message,
        'kind': kind,
        'is_read': isRead,
        'created_at': createdAt?.toUtc().toIso8601String(),
        'command_id': commandId,
      };

  NotificationModel withRead(bool read) => NotificationModel(id: id, title: title, message: message, kind: kind, isRead: read, createdAt: createdAt, commandId: commandId);
  NotificationModel asRead() => withRead(true);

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

  static const _cacheKey = 'notifications_cache';

  List<NotificationModel> _parse(List rows) {
    final out = <NotificationModel>[];
    for (final row in rows) {
      try {
        out.add(NotificationModel.fromJson(Map<String, dynamic>.from(row as Map)));
      } catch (_) {/* skip one bad row, keep the rest */}
    }
    return out;
  }

  Future<List<NotificationModel>> _load() async {
    final response = await apiClient.get('/notifications/');
    final out = _parse(response.data as List);
    _save(out);
    return out;
  }

  /// The last list from the server, shown when it cannot be reached.
  Future<void> _save(List<NotificationModel> items) async {
    try {
      await (await SharedPreferences.getInstance()).setString(_cacheKey, jsonEncode([for (final n in items.take(200)) n.toJson()]));
    } catch (_) {}
  }

  Future<List<NotificationModel>?> _cached() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_cacheKey);
      return raw == null ? null : _parse(jsonDecode(raw) as List);
    } catch (_) {
      return null;
    }
  }

  Future<void> _fetch() async {
    try {
      final items = await _load();
      ref.read(notificationsOfflineProvider.notifier).set(false);
      state = AsyncValue.data(items);
    } catch (e, stack) {
      final saved = state.value ?? await _cached();
      if (saved != null) {
        ref.read(notificationsOfflineProvider.notifier).set(true);
        state = AsyncValue.data(saved);
      } else {
        state = AsyncValue.error('Could not load notifications. Pull down to try again.', stack);
      }
    }
  }

  Future<void> refresh() => _fetch();

  /// A notification arrived while the app is open: add it to the screen and, when the app is in the
  /// background, show it in the phone's notification shade.
  Future<void> onLive(Map<String, dynamic> payload) async {
    final item = NotificationModel.fromJson({...payload, 'is_read': false, 'created_at': DateTime.now().toUtc().toIso8601String()});
    final current = state.value ?? const <NotificationModel>[];
    if (!current.any((n) => n.id == item.id)) state = AsyncValue.data([item, ...current]);
    if (await NotificationPrefs.allows(item.kind, item.title)) await NotificationService.instance.show(item.title, item.message);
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
        if (await NotificationPrefs.allows(n.kind, n.title)) await NotificationService.instance.show(n.title, n.message, onlyInBackground: false);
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

  Future<void> markAsUnread(int id) async {
    final current = state.value;
    if (current != null) state = AsyncValue.data([for (final n in current) n.id == id ? n.withRead(false) : n]);
    try {
      await apiClient.put('/notifications/unread?notification_id=$id');
    } catch (_) {}
  }

  /// Removes it from the screen now; [commitDelete] tells the server once the Undo window has passed.
  void hide(Iterable<int> ids) {
    final current = state.value;
    if (current != null) state = AsyncValue.data(current.where((n) => !ids.contains(n.id)).toList());
  }

  /// Puts hidden rows back (Undo), keeping newest first.
  void restore(Iterable<NotificationModel> items) {
    final current = state.value ?? const <NotificationModel>[];
    final merged = [...current, ...items.where((n) => !current.any((c) => c.id == n.id))]..sort((a, b) => b.id.compareTo(a.id));
    state = AsyncValue.data(merged);
  }

  Future<void> commitDelete(Iterable<int> ids) async {
    for (final id in ids) {
      try {
        await apiClient.delete('/notifications/$id');
      } catch (_) {}
    }
    _save(state.value ?? const []);
  }

  Future<void> clearAll() async {
    state = const AsyncValue.data([]);
    _save(const []);
    try {
      await apiClient.delete('/notifications/');
    } catch (_) {}
  }

  Future<void> markManyRead(Iterable<int> ids) async {
    final current = state.value;
    if (current != null) state = AsyncValue.data([for (final n in current) ids.contains(n.id) ? n.asRead() : n]);
    for (final id in ids) {
      try {
        await apiClient.put('/notifications/read?notification_id=$id');
      } catch (_) {}
    }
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

/// True when the list on screen is the saved copy because the server could not be reached.
class _Offline extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool v) => state = v;
}

final notificationsOfflineProvider = NotifierProvider<_Offline, bool>(_Offline.new);

/// Badge text: "50+" instead of large numbers.
String badgeCount(int n) => n > 50 ? '50+' : '$n';

final unreadNotificationsProvider = Provider<int>((ref) {
  final list = ref.watch(notificationsViewModelProvider).value;
  return list == null ? 0 : list.where((n) => !n.isRead).length;
});
