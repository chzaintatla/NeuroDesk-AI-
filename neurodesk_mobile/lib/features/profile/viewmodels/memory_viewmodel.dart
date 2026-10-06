import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';

class MemoryModel {
  final int id;
  final String content;
  final List<String> tags;

  MemoryModel({
    required this.id,
    required this.content,
    required this.tags,
  });

  factory MemoryModel.fromJson(Map<String, dynamic> json) {
    return MemoryModel(
      id: json['id'],
      content: json['content'],
      tags: List<String>.from(json['tags'] ?? []),
    );
  }
}

class MemoryViewModel extends Notifier<AsyncValue<List<MemoryModel>>> {
  @override
  AsyncValue<List<MemoryModel>> build() {
    _fetchMemories('');
    return const AsyncValue.loading();
  }

  Future<void> _fetchMemories(String query) async {
    try {
      final response = await apiClient.get('/memory/search?query=${Uri.encodeQueryComponent(query)}');
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data['results'];
        final memories = data.map((json) => MemoryModel.fromJson(json)).toList();
        state = AsyncValue.data(memories);
      } else {
        state = AsyncValue.error('Failed to load memory', StackTrace.current);
      }
    } catch (e, stack) {
      state = AsyncValue.error(e.toString(), stack);
    }
  }

  Future<void> search(String query) async {
    state = const AsyncValue.loading();
    await _fetchMemories(query);
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _fetchMemories('');
  }
}

final memoryViewModelProvider = NotifierProvider<MemoryViewModel, AsyncValue<List<MemoryModel>>>(() {
  return MemoryViewModel();
});
