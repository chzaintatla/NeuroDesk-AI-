import 'package:neurodesk/core/network/api_client.dart';

/// The HTTP calls of Remote Desktop, as the server defines them.
class RemoteApi {
  RemoteApi([ApiClient? client]) : _client = client ?? ApiClient();

  final ApiClient _client;

  Future<Map<String, dynamic>> connect(int deviceId) async =>
      ((await _client.post('/api/remote/connect', body: {'device_id': deviceId})).data as Map).cast<String, dynamic>();

  Future<void> disconnect(String sessionId) async {
    await _client.post('/api/remote/disconnect', body: {'session_id': sessionId});
  }

  Future<Map<String, dynamic>> status(int deviceId) async =>
      ((await _client.get('/api/remote/status?device_id=$deviceId')).data as Map).cast<String, dynamic>();

  Future<int> createConversation() async =>
      (((await _client.post('/conversations', body: {'title': 'Remote Desktop'})).data as Map)['id'] as num).toInt();

  /// A task for the AI, through the same pipeline (and permission checks) as the chat.
  Future<void> sendTask(int conversationId, int deviceId, String text) async {
    await _client.post('/conversations/$conversationId/messages', body: {
      'content': text,
      'device_id': deviceId,
      'source': 'mobile',
      'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
    });
  }

  Future<List<Map<String, dynamic>>> messages(int conversationId) async {
    final data = (await _client.get('/conversations/$conversationId/messages?limit=8')).data as Map;
    return [for (final m in (data['messages'] as List? ?? const [])) (m as Map).cast<String, dynamic>()];
  }
}
