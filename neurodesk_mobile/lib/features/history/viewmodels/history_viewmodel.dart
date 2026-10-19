import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:intl/intl.dart';

class CommandModel {
  final int id;
  final int? deviceId;
  final String command;
  final String status;
  final String createdAt;
  final String? result;

  CommandModel({
    required this.id,
    required this.deviceId,
    required this.command,
    required this.status,
    required this.createdAt,
    this.result,
  });

  factory CommandModel.fromJson(Map<String, dynamic> json) {
    return CommandModel(
      id: json['id'],
      deviceId: json['device_id'],
      command: json['command'],
      status: json['status'],
      createdAt: json['created_at'],
      result: json['result'],
    );
  }

  String get formattedTime {
    try {
      final date = DateTime.parse(createdAt).toLocal();
      return DateFormat('hh:mm a').format(date);
    } catch (e) {
      return '';
    }
  }

  String get relativeDay {
    try {
      final date = DateTime.parse(createdAt).toLocal();
      final now = DateTime.now();
      final difference = now.difference(date).inDays;
      if (difference == 0 && now.day == date.day) {
        return 'Today';
      } else if (difference == 1 || (difference == 0 && now.day != date.day)) {
        return 'Yesterday';
      } else if (difference <= 7) {
        return 'Last 7 Days';
      } else {
        return 'Older';
      }
    } catch (e) {
      return 'Unknown';
    }
  }
}

class HistoryViewModel extends Notifier<AsyncValue<List<CommandModel>>> {
  @override
  AsyncValue<List<CommandModel>> build() {
    _fetchHistory();
    return const AsyncValue.loading();
  }

  Future<void> _fetchHistory() async {
    try {
      final response = await apiClient.get('/commands/history');
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data;
        final commands = data.map((json) => CommandModel.fromJson(json)).toList();
        state = AsyncValue.data(commands);
      } else {
        state = AsyncValue.error('Failed to load history', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchHistory();
  }

  /// Reloads without showing the loading state (pull to refresh, polling running tasks).
  Future<void> silentRefresh() => _fetchHistory();

  /// Deletes every task in the history. Returns how many could not be removed.
  Future<int> clearAll() async {
    var failed = 0;
    for (final c in [...?state.value]) {
      try {
        await apiClient.delete('/commands/${c.id}');
      } catch (_) {
        failed++;
      }
    }
    await _fetchHistory();
    return failed;
  }

  /// Removes one task from the user's history. Returns false if the server refused.
  Future<bool> delete(int id) async {
    try {
      await apiClient.delete('/commands/$id');
      final current = state.value;
      if (current != null) state = AsyncValue.data(current.where((c) => c.id != id).toList());
      return true;
    } catch (_) {
      return false;
    }
  }
  
  Future<bool> sendCommand(int deviceId, String commandStr) async {
    try {
      final response = await apiClient.post('/commands/send', body: {
        'command': commandStr,
        'device_id': deviceId,
      });
      if (response.statusCode == 200) {
        _fetchHistory();
        return true;
      }
    } catch (e) {
      // Handle error
    }
    return false;
  }
}

final historyViewModelProvider = NotifierProvider<HistoryViewModel, AsyncValue<List<CommandModel>>>(() {
  return HistoryViewModel();
});
