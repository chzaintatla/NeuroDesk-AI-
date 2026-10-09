import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';
import '../../chat/viewmodels/chat_viewmodel.dart' show parseServerTime;

class CommandRecord {
  final int id;
  final String command;
  final String status;
  final DateTime createdAt;

  CommandRecord({required this.id, required this.command, required this.status, required this.createdAt});

  factory CommandRecord.fromJson(Map<String, dynamic> json) => CommandRecord(
        id: json['id'] as int,
        command: json['command'] as String,
        status: json['status'] as String,
        createdAt: parseServerTime(json['created_at'] as String?),
      );

  String get formattedTime {
    return '${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}';
  }

  String get relativeDay {
    final now = DateTime.now();
    final diff = now.difference(createdAt).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${createdAt.month}/${createdAt.day}';
  }
}

class TaskHistoryNotifier extends AsyncNotifier<List<CommandRecord>> {
  @override
  Future<List<CommandRecord>> build() async {
    return _fetch();
  }

  Future<List<CommandRecord>> _fetch() async {
    final response = await apiClient.get('/commands/history');
    if (response.statusCode == 200) {
      final list = jsonDecode(response.body) as List;
      return list.map((e) => CommandRecord.fromJson(e as Map<String, dynamic>)).toList();
    }
    throw Exception('Failed to load history: ${response.statusCode}');
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetch);
  }
}

final taskHistoryProvider = AsyncNotifierProvider<TaskHistoryNotifier, List<CommandRecord>>(
  TaskHistoryNotifier.new,
);
