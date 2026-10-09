import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';
import '../../chat/viewmodels/chat_viewmodel.dart' show parseServerTime;

class HabitRecord {
  final int id;
  final String habit;
  final int frequency;
  final DateTime lastUsed;

  HabitRecord({required this.id, required this.habit, required this.frequency, required this.lastUsed});

  factory HabitRecord.fromJson(Map<String, dynamic> json) => HabitRecord(
        id: json['id'] as int? ?? 0,
        habit: json['habit'] as String,
        frequency: json['frequency'] as int? ?? 0,
        lastUsed: parseServerTime(json['last_used'] as String?),
      );
}

class MemoryNotifier extends AsyncNotifier<List<HabitRecord>> {
  @override
  Future<List<HabitRecord>> build() async {
    return _fetch();
  }

  Future<List<HabitRecord>> _fetch() async {
    final response = await apiClient.get('/habits/');
    if (response.statusCode == 200) {
      final list = jsonDecode(response.body) as List;
      return list.map((e) => HabitRecord.fromJson(e as Map<String, dynamic>)).toList();
    }
    throw Exception('Failed to load habits: ${response.statusCode}');
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetch);
  }
}

final memoryProvider = AsyncNotifierProvider<MemoryNotifier, List<HabitRecord>>(
  MemoryNotifier.new,
);
