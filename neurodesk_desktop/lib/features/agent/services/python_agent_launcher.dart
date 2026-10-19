import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

/// Spawns and supervises the local `neurodesk_agent` Python process (the
/// multi-step plan executor on http://127.0.0.1:8002) so the user never has
/// to run `python run_agent.py` by hand. Best-effort: if Python or the agent
/// folder can't be found, multi-step plans simply fall back to the desktop
/// app's own single-step executor (see AgentNotifier._executeMultiStepPlan).
class PythonAgentLauncher {
  static const String _baseUrl = 'http://127.0.0.1:8002';
  static const List<String> _pythonCandidates = ['python', 'python3', 'py'];

  Process? _process;
  bool get isManaged => _process != null;
  Future<bool>? _starting; // one start at a time: callers share it instead of launching twice
  Timer? _watchdog;

  /// Keeps the agent up while the app is open: checks every 30s and starts it
  /// again if it stopped (crashed, killed, or never started at logon).
  void startWatchdog() {
    _watchdog ??= Timer.periodic(const Duration(seconds: 30), (_) => ensureRunning());
  }

  Future<bool> _isAlreadyRunning() async {
    try {
      final res = await http.get(Uri.parse('$_baseUrl/')).timeout(const Duration(seconds: 2));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

  /// Looks for `<dir>/run_agent.py` in a few plausible locations: an explicit
  /// override, next to the built executable (packaged layout), and next to
  /// the working directory (the `flutter run` dev layout, where
  /// neurodesk_agent is a sibling of neurodesk_desktop).
  Future<String?> _resolveAgentDir() async {
    final candidates = <String>[];

    final envDir = Platform.environment['NEURODESK_AGENT_DIR'];
    if (envDir != null && envDir.isNotEmpty) candidates.add(envDir);

    // Walk up from the executable and the working directory. A debug build lives at
    // neurodesk_desktop\build\windows\x64\runner\Debug, five levels below the repo root,
    // and the working directory is only the project folder when started via `flutter run`.
    for (final start in [File(Platform.resolvedExecutable).parent, Directory.current]) {
      var dir = start.absolute;
      for (var i = 0; i < 8; i++) {
        candidates.add(_join(dir.path, 'neurodesk_agent'));
        if (dir.parent.path == dir.path) break; // reached the drive root
        dir = dir.parent;
      }
    }

    for (final dir in candidates) {
      if (await File(_join(dir, 'run_agent.py')).exists()) return dir;
    }
    return null;
  }

  Future<Process?> _tryStart(String pythonExe, String dir) async {
    try {
      return await Process.start(pythonExe, ['run_agent.py'], workingDirectory: dir);
    } on ProcessException {
      return null;
    }
  }

  /// Starts the agent if it isn't already running (someone may have started
  /// it by hand, or a previous instance of this app may still own it).
  /// Returns true once the agent responds to a health check.
  Future<bool> ensureRunning() => _starting ??= _ensureRunning().whenComplete(() => _starting = null);

  Future<bool> _ensureRunning() async {
    if (await _isAlreadyRunning()) {
      debugPrint('[PyAgent] Already running on $_baseUrl');
      return true;
    }

    // Installed build: the installer puts NeuroDeskAgent.exe in <app>\agent\
    // and also starts it at logon. Launch it detached so it keeps running
    // (and keeps serving the phone) after this window is closed.
    final installedExe = _join(_join(File(Platform.resolvedExecutable).parent.path, 'agent'), 'NeuroDeskAgent.exe');
    if (await File(installedExe).exists()) {
      try {
        await Process.start(installedExe, const [], mode: ProcessStartMode.detached);
        debugPrint('[PyAgent] Launched installed agent $installedExe');
        return _waitUntilHealthy();
      } on ProcessException catch (e) {
        debugPrint('[PyAgent] Could not launch installed agent: $e');
      }
    }

    final dir = await _resolveAgentDir();
    if (dir == null) {
      debugPrint('[PyAgent] Could not locate neurodesk_agent/run_agent.py — '
          'multi-step plans will fall back to single-step local execution.');
      return false;
    }

    Process? process;
    // Prefer the agent's own virtualenv (it has the agent's packages); a bare "python" may be the Store alias.
    final venvPython = _join(_join(_join(dir, '.venv'), 'Scripts'), 'python.exe');
    final candidates = [if (await File(venvPython).exists()) venvPython, ..._pythonCandidates];
    for (final exe in candidates) {
      process = await _tryStart(exe, dir);
      if (process != null) {
        debugPrint('[PyAgent] Launched via "$exe" in $dir');
        break;
      }
    }
    if (process == null) {
      debugPrint('[PyAgent] No Python interpreter found (tried $candidates)');
      return false;
    }

    _process = process;
    process.stdout.transform(utf8.decoder).listen((line) => debugPrint('[PyAgent] $line'));
    process.stderr.transform(utf8.decoder).listen((line) => debugPrint('[PyAgent:err] $line'));
    unawaited(process.exitCode.then((code) {
      debugPrint('[PyAgent] Process exited with code $code');
      if (identical(_process, process)) _process = null;
    }));

    return _waitUntilHealthy();
  }

  Future<bool> _waitUntilHealthy() async {
    for (var i = 0; i < 15; i++) {
      await Future.delayed(const Duration(seconds: 1));
      if (await _isAlreadyRunning()) {
        debugPrint('[PyAgent] Healthy after ${i + 1}s');
        return true;
      }
    }
    debugPrint('[PyAgent] Did not become healthy within 15s');
    return false;
  }

  /// Stops the process this launcher started. Does nothing if the agent was
  /// already running independently (nothing to own, so nothing to kill).
  void stop() {
    _watchdog?.cancel();
    _watchdog = null;
    _process?.kill();
    _process = null;
  }
}

final pythonAgentLauncherProvider = Provider<PythonAgentLauncher>((ref) {
  final launcher = PythonAgentLauncher();
  ref.onDispose(launcher.stop);
  return launcher;
});
