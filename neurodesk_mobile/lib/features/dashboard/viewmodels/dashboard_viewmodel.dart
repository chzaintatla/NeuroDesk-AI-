import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';

/// Fetches the top habit from /habits/summary for the AI Suggestion card.
final habitSuggestionProvider = FutureProvider<String?>((ref) async {
  try {
    final response = await apiClient.get('/habits/summary');
    if (response.statusCode == 200) {
      final habits = (response.data['top_habits'] as List?)?.cast<Map<String, dynamic>>();
      if (habits != null && habits.isNotEmpty) {
        return habits.first['habit'] as String?;
      }
    }
  } catch (_) {}
  return null;
});

