import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/config/app_config.dart';

class AgentServerService {
  ServerSocket? _serverSocket;
  final String aesKeyString; // Base64 encoded 32-byte key
  late final enc.Key _key;
  late final enc.Encrypter _encrypter;

  final _logsController = StreamController<String>.broadcast();
  Stream<String> get logs => _logsController.stream;

  AgentServerService(this.aesKeyString) {
    _key = enc.Key.fromBase64(aesKeyString);
    _encrypter = enc.Encrypter(enc.AES(_key, mode: enc.AESMode.cbc));
  }

  Future<int> startServer() async {
    try {
      _serverSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = _serverSocket!.port;
      _log('Server started on port $port');

      _serverSocket!.listen((Socket client) {
        _log('Client connected: ${client.remoteAddress.address}');
        
        client.listen(
          (List<int> data) async {
            try {
              final encryptedMsg = utf8.decode(data).trim();
              if (encryptedMsg.isEmpty) return;

              // Extract IV and encrypted data. Format: iv:encrypted_data
              final parts = encryptedMsg.split(':');
              if (parts.length != 2) throw Exception('Invalid message format');

              final iv = enc.IV.fromBase64(parts[0]);
              final encrypted = enc.Encrypted.fromBase64(parts[1]);

              final decrypted = _encrypter.decrypt(encrypted, iv: iv);
              _log('Received command: $decrypted');

              final response = await executeCommand(decrypted);

              // Encrypt response
              final responseIv = enc.IV.fromSecureRandom(16);
              final encryptedResponse = _encrypter.encrypt(response, iv: responseIv);
              final responsePayload = '${responseIv.base64}:${encryptedResponse.base64}\n';

              client.write(responsePayload);
            } catch (e) {
              _log('Error processing message: $e');
              client.write('ERROR: Invalid data\n');
            }
          },
          onError: (e) {
            _log('Client error: $e');
            client.close();
          },
          onDone: () {
            _log('Client disconnected');
            client.close();
          },
        );
      });
      return port;
    } catch (e) {
      _log('Failed to start server: $e');
      return -1;
    }
  }

  Future<String> executeCommand(String commandJson) async {
    try {
      final Map<String, dynamic> data = jsonDecode(commandJson);
      final String type = data['type'] ?? 'system_command';
      
      _log('Executing automation type: $type');
      
      String output = '';
      int exitCode = 0;

      if (!Platform.isWindows) {
        // Fallback for non-Windows
        final String cmd = data['command'] ?? '';
        final result = await Process.run('bash', ['-c', cmd]);
        output = result.stdout.toString() + result.stderr.toString();
        exitCode = result.exitCode;
      } else {
        String psScript = '';
        
        switch (type) {
          case 'open_app':
            final target = data['target'] ?? '';
            psScript = 'Start-Process "$target"';
            break;
          case 'close_app':
            final target = data['target'] ?? '';
            psScript = 'Stop-Process -Name "$target" -Force -ErrorAction SilentlyContinue';
            break;
          case 'browser_open':
            final url = data['url'] ?? '';
            psScript = 'Start-Process "$url"';
            break;
          case 'keyboard_action':
            final text = data['text'] ?? '';
            // Escape single quotes for PowerShell string
            final escapedText = text.replaceAll("'", "''");
            psScript = '''
\$wshell = New-Object -ComObject wscript.shell;
\$wshell.SendKeys('$escapedText')
''';
            break;
          case 'mouse_action':
            final action = data['action'] ?? 'move'; // move, click
            final x = data['x'] ?? 0;
            final y = data['y'] ?? 0;
            if (action == 'move') {
              psScript = '''
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($x, $y)
''';
            } else if (action == 'click') {
              psScript = '''
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($x, $y)
Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(int flags, int dx, int dy, int buttons, int extraInfo);' -Name Mouse -Namespace Win32
[Win32.Mouse]::mouse_event(0x0002, 0, 0, 0, 0)
[Win32.Mouse]::mouse_event(0x0004, 0, 0, 0, 0)
''';
            }
            break;
          case 'media_action':
            final mediaAction = data['target'] ?? data['action'] ?? 'play_pause';
            psScript = _buildMediaScript(mediaAction as String);
            break;

          case 'file_fetch':
            final fetchTarget = data['target'] as String? ?? '';
            final drives = (data['drives'] as List?)?.cast<String>() ?? ['C:', 'D:', 'E:', 'F:'];
            final commandId = data['command_id'] as int? ?? 0;
            final fetchResult = await _fetchFileAndUpload(fetchTarget, drives, commandId);
            return fetchResult;

          case 'file_send':
            // The user picked this exact file from a list of matches: send it as it is, no searching.
            final sendPath = data['path'] as String? ?? '';
            final sendCommandId = data['command_id'] as int? ?? 0;
            return await _sendFileAtPath(sendPath, sendCommandId);

          case 'powershell':
            final String psRawCmd = data['command'] ?? '';
            if (psRawCmd.isNotEmpty) {
              psScript = psRawCmd;
            }
            break;
          case 'system_command':
          default:
            final String cmd = data['command'] ?? '';
            // Run via PowerShell so PS cmdlets work; fall back to cmd for pure cmd syntax
            final psResult = await Process.run('powershell', ['-NoProfile', '-Command', cmd]);
            output = psResult.stdout.toString() + psResult.stderr.toString();
            exitCode = psResult.exitCode;
            break;
        }

        if (psScript.isNotEmpty) {
          final result = await Process.run('powershell', ['-Command', psScript]);
          output = result.stdout.toString() + result.stderr.toString();
          exitCode = result.exitCode;
        }
      }
      
      _log('Execution finished with exit code $exitCode');
      
      return jsonEncode({
        'status': exitCode == 0 ? 'success' : 'error',
        'output': output,
        'exitCode': exitCode,
      });
    } catch (e) {
      _log('Execution error: $e');
      return jsonEncode({'status': 'error', 'message': e.toString()});
    }
  }

  /// Build a PowerShell snippet that sends a media virtual-key event.
  String _buildMediaScript(String action) {
    const int vkMediaPlayPause = 0xB3;
    const int vkMediaNextTrack = 0xB0;
    const int vkMediaPrevTrack = 0xB1;
    const int vkMediaStop = 0xB2;
    const int vkVolumeUp = 0xAF;
    const int vkVolumeDown = 0xAE;
    const int vkVolumeMute = 0xAD;

    final int vk;
    switch (action) {
      case 'play_pause': vk = vkMediaPlayPause; break;
      case 'next': vk = vkMediaNextTrack; break;
      case 'prev': vk = vkMediaPrevTrack; break;
      case 'stop': vk = vkMediaStop; break;
      case 'volume_up': vk = vkVolumeUp; break;
      case 'volume_down': vk = vkVolumeDown; break;
      case 'mute': vk = vkVolumeMute; break;
      default: vk = vkMediaPlayPause;
    }

    return '''
\$code = @"
using System;
using System.Runtime.InteropServices;
public class MediaKey {
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, int dwExtraInfo);
}
"@
Add-Type -TypeDefinition \$code -Language CSharp -ErrorAction SilentlyContinue
[MediaKey]::keybd_event($vk, 0, 0, 0)
Start-Sleep -Milliseconds 100
[MediaKey]::keybd_event($vk, 0, 2, 0)
Write-Host "Media key $action sent"
''';
  }

  /// Search for a file across drives and upload it to the backend.
  Future<String> _fetchFileAndUpload(String query, List<String> drives, int commandId) async {
    try {
      // Extract the file name/query from natural language
      final fileName = _extractFileName(query);
      _log('Searching for file: $fileName across drives: $drives');

      // Build PowerShell search command
      final driveList = drives.map((d) => '"$d\\"').join(', ');
      final psSearch = '''
\$drives = @($driveList)
\$found = \$null
foreach (\$d in \$drives) {
  if (Test-Path \$d) {
    \$results = Get-ChildItem -Path \$d -Recurse -Filter "*$fileName*" -ErrorAction SilentlyContinue -File | Select-Object -First 1
    if (\$results) { \$found = \$results.FullName; break }
  }
}
if (\$found) { Write-Output \$found } else { Write-Output "NOT_FOUND" }
''';

      final searchResult = await Process.run('powershell', ['-Command', psSearch]);
      final foundPath = searchResult.stdout.toString().trim();

      if (foundPath.isEmpty || foundPath == 'NOT_FOUND') {
        return jsonEncode({'status': 'error', 'output': 'File not found: $fileName', 'exitCode': 1});
      }

      _log('Found file at: $foundPath');

      // Upload to backend
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      const backendUrl = AppConfig.backendUrl;

      final uri = Uri.parse('$backendUrl/files/upload');
      final request = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['command_id'] = '$commandId'
        ..files.add(await http.MultipartFile.fromPath('file', foundPath));

      final uploadResp = await request.send();
      final respBody = await uploadResp.stream.bytesToString();

      if (uploadResp.statusCode == 200) {
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final fileId = data['file_id'] as String?;
        final name = data['name'] as String? ?? foundPath.split(r'\').last;
        return jsonEncode({
          'status': 'success',
          'output': 'File found and ready for download: $name',
          'file_id': fileId,
          'file_name': name,
          'exitCode': 0,
        });
      } else {
        return jsonEncode({'status': 'error', 'output': 'Upload failed: $respBody', 'exitCode': 1});
      }
    } catch (e) {
      _log('File fetch error: $e');
      return jsonEncode({'status': 'error', 'output': 'Error: $e', 'exitCode': 1});
    }
  }

  /// Uploads one specific file (chosen by the user) to the backend so the phone can download it.
  Future<String> _sendFileAtPath(String path, int commandId) async {
    String fail(String message) => jsonEncode({'status': 'error', 'output': message, 'exitCode': 1});
    try {
      final file = File(path);
      if (path.isEmpty || !await file.exists()) return fail('That file is no longer there: $path');
      final size = await file.length();
      if (size > 100 * 1024 * 1024) {
        return fail('That file is ${(size / 1048576).toStringAsFixed(0)} MB. Files over 100 MB cannot be sent to the phone.');
      }
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('access_token') ?? '';
      final request = http.MultipartRequest('POST', Uri.parse('${AppConfig.backendUrl}/files/upload'))
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['command_id'] = '$commandId'
        ..files.add(await http.MultipartFile.fromPath('file', path));
      final response = await request.send();
      final body = await response.stream.bytesToString();
      if (response.statusCode != 200) return fail('Upload failed: $body');
      final data = jsonDecode(body) as Map<String, dynamic>;
      final name = data['name'] as String? ?? path.split(r'\').last;
      return jsonEncode({
        'status': 'success',
        'output': 'File ready to download: $name',
        'file_id': data['file_id'],
        'file_name': name,
        'exitCode': 0,
      });
    } catch (e) {
      _log('File send error: $e');
      return fail('Could not send the file: $e');
    }
  }

  /// Extract a meaningful file name from a natural-language query.
  String _extractFileName(String query) {
    for (final stop in ['get me', 'give me', 'send me', 'find me', 'fetch', 'retrieve', 'from d drive', 'from c drive', 'from e drive', 'from f drive']) {
      query = query.replaceAll(RegExp(stop, caseSensitive: false), '');
    }
    return query.trim();
  }

  void stopServer() {
    _serverSocket?.close();
    _log('Server stopped');
  }

  void _log(String message) {
    debugPrint('[AgentServer] $message');
    _logsController.add(message);
  }
  
  void dispose() {
    _logsController.close();
    stopServer();
  }
}
