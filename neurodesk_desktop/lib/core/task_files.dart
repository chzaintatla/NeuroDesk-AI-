import 'dart:io';
import 'dart:typed_data';
import 'network/api_client.dart';

/// Files a task produced (screenshots, files fetched from the PC), kept on the server for a while.
class TaskFiles {
  static final Map<String, Uint8List> _cache = {};

  /// The file's bytes, or null if the server no longer has it.
  static Future<Uint8List?> bytes(String fileId) async {
    if (_cache.containsKey(fileId)) return _cache[fileId];
    final res = await apiClient.getBytes('/files/$fileId').timeout(const Duration(seconds: 60));
    if (res.statusCode != 200) return null;
    if (_cache.length > 30) _cache.remove(_cache.keys.first);
    return _cache[fileId] = res.bodyBytes;
  }

  /// Saves it to Downloads\NeuroDesk and opens it in its usual app. Returns the path, or throws a message.
  static Future<String> saveAndOpen(String fileId, String fileName) async {
    final data = await bytes(fileId);
    if (data == null) throw 'The file is no longer on the server. Ask for it again.';
    final home = Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
    final dir = Directory('$home${Platform.pathSeparator}Downloads${Platform.pathSeparator}NeuroDesk');
    await dir.create(recursive: true);
    final safe = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    var file = File('${dir.path}${Platform.pathSeparator}$safe');
    var n = 1;
    while (await file.exists()) {
      final dot = safe.lastIndexOf('.');
      final name = dot > 0 ? '${safe.substring(0, dot)} ($n)${safe.substring(dot)}' : '$safe ($n)';
      file = File('${dir.path}${Platform.pathSeparator}$name');
      n++;
    }
    await file.writeAsBytes(data);
    await Process.start('explorer.exe', [file.path]);
    return file.path;
  }
}
