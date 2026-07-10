import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class InstalledApp {
  final String name;
  final String version;
  final String publisher;

  InstalledApp({required this.name, required this.version, required this.publisher});
}

class RunningProcess {
  final String name;
  final int pid;
  final String memoryMb;
  final String windowTitle;

  RunningProcess({required this.name, required this.pid, required this.memoryMb, required this.windowTitle});
}

class AppsState {
  final List<InstalledApp> installed;
  final List<RunningProcess> running;

  AppsState({required this.installed, required this.running});
}

class AppsNotifier extends AsyncNotifier<AppsState> {
  @override
  Future<AppsState> build() async {
    return _fetch();
  }

  Future<AppsState> _fetch() async {
    final results = await Future.wait([_fetchInstalled(), _fetchRunning()]);
    return AppsState(installed: results[0] as List<InstalledApp>, running: results[1] as List<RunningProcess>);
  }

  Future<List<InstalledApp>> _fetchInstalled() async {
    try {
      const ps = r'''
Get-ItemProperty HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*,
                  HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*,
                  HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* |
  Where-Object { $_.DisplayName -ne $null } |
  Select-Object DisplayName, DisplayVersion, Publisher |
  Sort-Object DisplayName |
  ConvertTo-Json -Compress
''';
      final result = await Process.run('powershell', ['-Command', ps]);
      if (result.exitCode == 0 && result.stdout.toString().trim().isNotEmpty) {
        final raw = result.stdout.toString().trim();
        final list = jsonDecode(raw) as List;
        return list.map((e) {
          final m = e as Map<String, dynamic>;
          return InstalledApp(
            name: m['DisplayName'] as String? ?? '',
            version: m['DisplayVersion'] as String? ?? '',
            publisher: m['Publisher'] as String? ?? '',
          );
        }).where((a) => a.name.isNotEmpty).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<List<RunningProcess>> _fetchRunning() async {
    try {
      const ps = r'''
Get-Process |
  Select-Object Name, Id,
    @{N='MemMB';E={[math]::Round($_.WorkingSet64/1MB,1)}},
    @{N='Title';E={$_.MainWindowTitle}} |
  Where-Object { $_.Name -ne $null } |
  Sort-Object Name |
  ConvertTo-Json -Compress
''';
      final result = await Process.run('powershell', ['-Command', ps]);
      if (result.exitCode == 0 && result.stdout.toString().trim().isNotEmpty) {
        final raw = result.stdout.toString().trim();
        final list = jsonDecode(raw) as List;
        return list.map((e) {
          final m = e as Map<String, dynamic>;
          return RunningProcess(
            name: m['Name'] as String? ?? '',
            pid: (m['Id'] as num?)?.toInt() ?? 0,
            memoryMb: '${m['MemMB'] ?? 0} MB',
            windowTitle: m['Title'] as String? ?? '',
          );
        }).where((p) => p.name.isNotEmpty).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetch);
  }

  Future<void> openApp(String name) async {
    await Process.run('powershell', ['-Command', 'Start-Process "$name"']);
  }

  Future<void> closeApp(String name) async {
    await Process.run('powershell', ['-Command', 'Stop-Process -Name "$name" -Force -ErrorAction SilentlyContinue']);
    await refresh();
  }
}

final appsProvider = AsyncNotifierProvider<AppsNotifier, AppsState>(AppsNotifier.new);
