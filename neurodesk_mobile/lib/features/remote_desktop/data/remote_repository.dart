import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:neurodesk/features/remote_desktop/data/remote_api.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:path_provider/path_provider.dart';

class RemoteFailure implements Exception {
  const RemoteFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// What the screens need from the server and the phone, in the app's own types and with errors in plain words.
class RemoteRepository {
  RemoteRepository([RemoteApi? api]) : _api = api ?? RemoteApi();

  final RemoteApi _api;

  Future<T> _call<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      final data = e.response?.data;
      final detail = data is Map ? data['detail'] : null;
      if (detail is Map && detail['message'] is String) throw RemoteFailure(detail['message'] as String);
      if (e.response?.statusCode == 404) throw const RemoteFailure('The server does not have Remote Desktop yet. It needs to be updated.');
      if (detail is String) throw RemoteFailure(detail);
      throw const RemoteFailure('Cannot reach the server. Check your connection and try again.');
    }
  }

  Future<RemoteTicket> connect(int deviceId) => _call(() async => RemoteTicket.fromJson(await _api.connect(deviceId)));

  /// Best effort: the server and the PC both end a session whose phone has gone.
  Future<void> disconnect(String sessionId) async {
    try {
      await _api.disconnect(sessionId);
    } catch (_) {}
  }

  Future<List<AgentTask>> tasks(int deviceId) => _call(() async {
        final data = await _api.status(deviceId);
        return [for (final t in (data['tasks'] as List? ?? const [])) AgentTask.fromJson((t as Map).cast<String, dynamic>())];
      });

  Future<int> newConversation() => _call(_api.createConversation);
  Future<void> sendTask(int conversationId, int deviceId, String text) => _call(() => _api.sendTask(conversationId, deviceId, text));

  Future<List<String>> replies(int conversationId) => _call(() async {
        final found = [
          for (final m in await _api.messages(conversationId))
            if (m['role'] == 'assistant' && '${m['content'] ?? ''}'.trim().isNotEmpty) '${m['content']}'.trim(),
        ];
        return found.length > 3 ? found.sublist(found.length - 3) : found;
      });

  Future<void> saveScreenshot(Uint8List jpeg) async {
    if (!await Gal.hasAccess(toAlbum: true) && !await Gal.requestAccess(toAlbum: true)) {
      throw const RemoteFailure('Allow NeuroDesk to add photos to your gallery, then try again.');
    }
    final file = File('${(await getTemporaryDirectory()).path}/pc-screen-${DateTime.now().millisecondsSinceEpoch}.jpg');
    await file.writeAsBytes(jpeg, flush: true);
    try {
      await Gal.putImage(file.path, album: 'NeuroDesk');
    } on GalException catch (e) {
      throw RemoteFailure(e.type.message);
    } finally {
      await file.delete();
    }
  }
}

final remoteRepositoryProvider = Provider<RemoteRepository>((ref) => RemoteRepository());
