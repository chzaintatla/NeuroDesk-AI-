import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk_mobile/core/network/api_client.dart';
import 'package:intl/intl.dart';

class NotificationModel {
  final int id;
  final String message;
  final bool isRead;
  final String createdAt;

  NotificationModel({
    required this.id,
    required this.message,
    required this.isRead,
    required this.createdAt,
  });

  factory NotificationModel.fromJson(Map<String, dynamic> json) {
    return NotificationModel(
      id: json['id'],
      message: json['message'],
      isRead: json['is_read'] == 1,
      createdAt: json['created_at'],
    );
  }

  String get timeAgo {
    try {
      final date = DateTime.parse(createdAt).toLocal();
      final now = DateTime.now();
      final diff = now.difference(date);
      if (diff.inMinutes < 60) {
        return '\${diff.inMinutes}m ago';
      } else if (diff.inHours < 24) {
        return '\${diff.inHours}h ago';
      } else {
        return '\${diff.inDays}d ago';
      }
    } catch (e) {
      return '';
    }
  }
}

class NotificationsViewModel extends Notifier<AsyncValue<List<NotificationModel>>> {
  @override
  AsyncValue<List<NotificationModel>> build() {
    _fetchNotifications();
    return const AsyncValue.loading();
  }

  Future<void> _fetchNotifications() async {
    try {
      final response = await apiClient.get('/notifications/');
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data;
        final notifs = data.map((json) => NotificationModel.fromJson(json)).toList();
        state = AsyncValue.data(notifs);
      } else {
        state = AsyncValue.error('Failed to load notifications', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchNotifications();
  }

  Future<void> markAsRead(int id) async {
    try {
      await apiClient.put('/notifications/read?notification_id=\$id');
      await _fetchNotifications();
    } catch (e) {
      // Ignore
    }
  }
}

final notificationsViewModelProvider = NotifierProvider<NotificationsViewModel, AsyncValue<List<NotificationModel>>>(() {
  return NotificationsViewModel();
});
