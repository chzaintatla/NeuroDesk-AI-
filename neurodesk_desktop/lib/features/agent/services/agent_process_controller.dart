import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

/// Start / stop / auto-start control for the NeuroDesk agent process (port 8002).
///
/// The installer puts NeuroDeskAgent.exe in `<app>\agent\` and starts it when Windows starts.
/// This lets the user see whether it's running and turn it on or off from the app.
class AgentProcessState {
  final bool running;
  final bool busy;
  final bool autostart;
  final String? message;
  const AgentProcessState({this.running = false, this.busy = false, this.autostart = true, this.message});

  AgentProcessState copyWith({bool? running, bool? busy, bool? autostart, String? message, bool clearMessage = false}) =>
      AgentProcessState(
        running: running ?? this.running,
        busy: busy ?? this.busy,
        autostart: autostart ?? this.autostart,
        message: clearMessage ? null : (message ?? this.message),
      );
}

class AgentProcessController extends Notifier<AgentProcessState> {
  static const _baseUrl = 'http://127.0.0.1:8002';
  Timer? _poll;

  @override
  AgentProcessState build() {
    ref.onDispose(() => _poll?.cancel());
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    Future.microtask(refresh);
    return const AgentProcessState();
  }

  static Directory get _dataDir {
    final base = Platform.environment['LOCALAPPDATA'] ?? Platform.environment['USERPROFILE'] ?? '.';
    return Directory('$base${Platform.pathSeparator}NeuroDesk');
  }

  // The agent skips its start-with-Windows launch when this file exists.
  static File get _autostartOff => File('${_dataDir.path}${Platform.pathSeparator}autostart.off');

  Future<bool> _healthy() async {
    try {
      final res = await http.get(Uri.parse('$_baseUrl/')).timeout(const Duration(seconds: 2));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<void> refresh() async {
    if (state.busy) return;
    final running = await _healthy();
    final autostart = !(await _autostartOff.exists());
    state = state.copyWith(running: running, autostart: autostart);
  }

  String? _installedExe() {
    final dir = File(Platform.resolvedExecutable).parent.path;
    final exe = File('$dir${Platform.pathSeparator}agent${Platform.pathSeparator}NeuroDeskAgent.exe');
    return exe.existsSync() ? exe.path : null;
  }

  Future<void> start() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearMessage: true);
    try {
      if (await _healthy()) {
        state = state.copyWith(busy: false, running: true);
        return;
      }
      final exe = _installedExe();
      if (exe != null) {
        await Process.start(exe, const [], mode: ProcessStartMode.detached);
      } else {
        // Development layout: neurodesk_agent is a sibling of neurodesk_desktop.
        final dir = [
          Platform.environment['NEURODESK_AGENT_DIR'],
          '${Directory.current.parent.path}${Platform.pathSeparator}neurodesk_agent',
          '${Directory.current.path}${Platform.pathSeparator}neurodesk_agent',
        ].whereType<String>().firstWhere((d) => File('$d${Platform.pathSeparator}run_agent.py').existsSync(), orElse: () => '');
        if (dir.isEmpty) {
          state = state.copyWith(busy: false, message: 'Agent not found. Reinstall NeuroDesk AI.');
          return;
        }
        await Process.start('python', ['run_agent.py'], workingDirectory: dir, mode: ProcessStartMode.detached);
      }
      for (var i = 0; i < 20; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        if (await _healthy()) {
          state = state.copyWith(busy: false, running: true);
          return;
        }
      }
      state = state.copyWith(busy: false, running: false, message: 'The agent did not start. Try again or reinstall.');
    } catch (e) {
      debugPrint('[AgentControl] start failed: $e');
      state = state.copyWith(busy: false, message: 'Could not start the agent: $e');
    }
  }

  Future<void> stop() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearMessage: true);
    try {
      // Kill whatever is listening on the agent port (works for the installed exe and a dev run).
      await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        r"Get-NetTCPConnection -LocalPort 8002,8003 -State Listen -ErrorAction SilentlyContinue | "
            r"ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }"
      ]);
      for (var i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 400));
        if (!await _healthy()) break;
      }
      final stillUp = await _healthy();
      state = state.copyWith(busy: false, running: stillUp, message: stillUp ? 'Could not stop the agent.' : null);
    } catch (e) {
      state = state.copyWith(busy: false, message: 'Could not stop the agent: $e');
    }
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  Future<void> setAutostart(bool enabled) async {
    try {
      if (enabled) {
        if (await _autostartOff.exists()) await _autostartOff.delete();
      } else {
        await _dataDir.create(recursive: true);
        await _autostartOff.writeAsString('The NeuroDesk agent will not start automatically when Windows starts.');
      }
      state = state.copyWith(autostart: enabled);
    } catch (e) {
      state = state.copyWith(message: 'Could not change the setting: $e');
    }
  }
}

final agentProcessProvider = NotifierProvider<AgentProcessController, AgentProcessState>(AgentProcessController.new);
