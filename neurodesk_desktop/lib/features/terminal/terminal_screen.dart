import 'dart:async';
import '../../core/widgets/approval_card.dart';
import 'package:neurodesk_desktop/core/network/task_origin.dart';
import 'dart:convert';
import 'dart:io' show SocketException;
import '../../core/config/agent_key.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../core/theme.dart';
import '../../core/i18n.dart';
import '../../core/network/api_client.dart';
import '../agent/services/python_agent_launcher.dart';

/// The NeuroDesk agent's terminal sessions on this PC (POST 127.0.0.1:8002/terminal/op).
class TerminalAgent {
  TerminalAgent(this._launcher, {http.Client? client, this.risk, this.audit}) : _client = client ?? http.Client();
  static const _url = 'http://127.0.0.1:8002/terminal/op';
  final PythonAgentLauncher? _launcher;
  final http.Client _client;

  /// The server's risk rules for a command (the same as for chat commands); null if the server can't be reached.
  final Future<Map<String, dynamic>?> Function(String command)? risk;

  /// Records a command typed on this screen in the server's audit log.
  final Future<void> Function(String command)? audit;

  Future<Map<String, dynamic>> op(String op, [Map<String, dynamic> args = const {}]) async {
    Future<http.Response> send() => _client
        .post(Uri.parse(_url), headers: AgentKey.headers({'Content-Type': 'application/json'}), body: jsonEncode({'op': op, 'args': args}))
        .timeout(const Duration(minutes: 35));
    http.Response res;
    try {
      res = await send();
    } on SocketException {
      if (_launcher == null || !await _launcher.ensureRunning()) return _down;
      res = await send();
    } on http.ClientException {
      if (_launcher == null || !await _launcher.ensureRunning()) return _down;
      res = await send();
    }
    if (res.statusCode != 200) return {'ok': false, 'error': 'Agent error ${res.statusCode}'};
    return (jsonDecode(res.body) as Map).cast<String, dynamic>();
  }

  static final _down = {'ok': false, 'code': 'agent_unavailable', 'error': 'The NeuroDesk agent on this PC is not running. Start it from Settings → Agent.'};
}

Future<Map<String, dynamic>?> _serverRisk(String command) async {
  try {
    final r = await apiClient.post('/terminal/risk', body: {'command': command});
    if (r.statusCode != 200) return null;
    return (jsonDecode(r.body) as Map).cast<String, dynamic>();
  } catch (_) {
    return null;
  }
}

Future<void> _serverAudit(String command) async {
  try {
    await apiClient.post('/terminal/audit', body: {'command': command});
  } catch (_) {}
}

final terminalAgentProvider =
    Provider<TerminalAgent>((ref) => TerminalAgent(ref.read(pythonAgentLauncherProvider), risk: _serverRisk, audit: _serverAudit));

/// One command's record in a session panel.
class _Run {
  final String command;
  String stdout = '', stderr = '', state = 'running';
  int? exitCode;
  double? duration;
  String? cwd;
  _Run(this.command);
}

class _Tab {
  final Map<String, dynamic> info;
  final List<_Run> runs = [];
  bool busy = false;
  _Tab(this.info);
  String get id => info['session_id'] as String;
  String get type => info['type'] as String;
  String get cwd => (info['cwd'] as String?) ?? '';
}

/// Terminal sessions: each its own shell (own folder and variables), opened, used and closed here or from the chat.
/// Commands typed here are judged by the same risk rules as chat commands: high-risk ones are confirmed, ones that
/// would weaken the PC's security are refused, and every command is written to the audit log.
class TerminalScreen extends ConsumerStatefulWidget {
  const TerminalScreen({super.key});

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> with TaskOriginScreen<TerminalScreen> {
  @override
  String get originSurface => 'terminal';
  @override
  String get originRoute => '/terminal';

  final _tabs = <_Tab>[];
  List<Map<String, dynamic>> _shells = [];
  int _sel = -1;
  String? _error;
  String _find = '';
  final _input = TextEditingController();
  final _scroll = ScrollController();

  TerminalAgent get _agent => ref.read(terminalAgentProvider);
  _Tab? get _tab => _sel >= 0 && _sel < _tabs.length ? _tabs[_sel] : null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final d = await _agent.op('discover');
    final l = await _agent.op('list');
    if (!mounted) return;
    setState(() {
      if (d['ok'] != true) _error = '${d['error']}';
      _shells = ((d['terminals'] as List?) ?? []).cast<Map>().map((x) => x.cast<String, dynamic>()).toList();
      for (final s in ((l['sessions'] as List?) ?? []).cast<Map>()) {
        final info = s.cast<String, dynamic>();
        if (!_tabs.any((t) => t.id == info['session_id'])) _tabs.add(_Tab(info));
      }
      if (_sel < 0 && _tabs.isNotEmpty) _sel = 0;
    });
  }

  Future<void> _create(String type) async {
    final r = await _agent.op('create', {'type': type});
    if (!mounted) return;
    setState(() {
      if (r['ok'] == true) {
        _tabs.add(_Tab(r));
        _sel = _tabs.length - 1;
        _error = null;
      } else {
        _error = '${r['error']}';
      }
    });
  }

  Future<void> _close(int i) async {
    final t = _tabs[i];
    final r = await _agent.op('close', {'session_id': t.id});
    if (!mounted) return;
    setState(() {
      if (r['ok'] == true || r['code'] == 'no_session') {
        _tabs.removeAt(i);
        _sel = _tabs.isEmpty ? -1 : (_sel >= _tabs.length ? _tabs.length - 1 : _sel);
      } else {
        _error = '${r['error']}';
      }
    });
  }

  Future<void> _run() async {
    final t = _tab;
    final cmd = _input.text.trim();
    if (t == null || cmd.isEmpty || t.busy) return;
    final risk = await (_agent.risk?.call(cmd) ?? Future.value(null));
    if (!mounted) return;
    if (risk == null) {
      setState(() => _error = tr('The server could not check this command, so it was not run.'));
      return;
    }
    if (risk['level'] == 'blocked') {
      setState(() => _error = trf('NeuroDesk will not run that: it {r}.', {'r': (risk['reasons'] as List).join(', ')}));
      return;
    }
    if (risk['confirm'] == true) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(trf('{l} risk command', {'l': '${risk['level']}'.toUpperCase()})),
          content: Text('$cmd\n\n${trf('It {r}.', {'r': (risk['reasons'] as List).join(', ')})}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
            FilledButton(style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed), onPressed: () => Navigator.pop(c, true), child: Text(tr('Run it'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    unawaited(_agent.audit?.call(cmd) ?? Future<void>.value());
    final run = _Run(cmd);
    setState(() {
      t.runs.add(run);
      t.busy = true;
      _error = null;
      _input.clear();
    });
    final r = await _agent.op('execute', {'session_id': t.id, 'command': cmd, 'timeout': 1800});
    if (!mounted) return;
    setState(() {
      t.busy = false;
      if (r['ok'] != true) {
        run.state = 'failed';
        run.stderr = '${r['error']}';
        return;
      }
      run.stdout = '${r['stdout'] ?? ''}';
      run.stderr = '${r['stderr'] ?? ''}';
      run.state = '${r['state']}';
      run.exitCode = r['exit_code'] as int?;
      run.duration = (r['duration_s'] as num?)?.toDouble();
      t.info['cwd'] = r['cwd'];
      if (run.state == 'running' || run.state == 'waiting_for_input') t.busy = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _refreshOutput() async {
    final t = _tab;
    if (t == null || t.runs.isEmpty) return;
    final r = await _agent.op('output', {'session_id': t.id});
    if (!mounted || r['ok'] != true) return;
    setState(() {
      final run = t.runs.last;
      run.stdout = '${r['stdout'] ?? ''}';
      run.stderr = '${r['stderr'] ?? ''}';
      run.state = '${r['state']}';
      run.exitCode = r['exit_code'] as int?;
      t.busy = run.state == 'running' || run.state == 'waiting_for_input';
    });
  }

  Future<void> _stop() async {
    final t = _tab;
    if (t == null) return;
    final r = await _agent.op('cancel', {'session_id': t.id});
    if (!mounted) return;
    setState(() => _error = r['ok'] == true
        ? (r['confirmed'] == true ? null : tr('Asked it to stop, but it could not be confirmed that it ended.'))
        : '${r['error']}');
    await _refreshOutput();
  }

  Future<void> _answer() async {
    final t = _tab;
    final text = _input.text;
    if (t == null) return;
    await _agent.op('input', {'session_id': t.id, 'text': text});
    _input.clear();
    await Future.delayed(const Duration(milliseconds: 800));
    await _refreshOutput();
  }

  String _label(String type) => {'powershell': 'PowerShell', 'pwsh': 'PowerShell 7', 'cmd': 'CMD'}[type] ?? type;

  @override
  Widget build(BuildContext context) {
    final t = _tab;
    final waiting = t != null && t.runs.isNotEmpty && t.runs.last.state == 'waiting_for_input';
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const PendingApprovalsBanner(surface: 'terminal'),
          Text(tr('Terminal'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text(tr('Your own PowerShell and Command Prompt sessions, each with its own folder. The same sessions can be used from the chat.'),
              style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            for (var i = 0; i < _tabs.length; i++)
              InputChip(
                key: Key('tab_${_tabs[i].id}'),
                selected: i == _sel,
                avatar: Icon(_tabs[i].busy ? Icons.hourglass_top : Icons.terminal, size: 16),
                label: Text('${i + 1}. ${_label(_tabs[i].type)} — ${_tabs[i].cwd.split('\\').last}'),
                tooltip: '${_tabs[i].cwd} · ${tr('standard user')}',
                onPressed: () => setState(() => _sel = i),
                onDeleted: () => _close(i),
                deleteButtonTooltipMessage: tr('Close this session'),
              ),
            PopupMenuButton<String>(
              key: const Key('new_session'),
              tooltip: tr('New session'),
              onSelected: _create,
              itemBuilder: (_) => [
                for (final s in _shells.where((s) => s['installed'] == true))
                  PopupMenuItem(value: s['type'] as String, child: Text('${s['name']} ${s['version'] ?? ''}')),
              ],
              child: Chip(avatar: const Icon(Icons.add, size: 16), label: Text(tr('New session'))),
            ),
            if (_shells.any((s) => s['type'] == 'pwsh' && s['installed'] == false))
              Text(tr('PowerShell 7 is not installed.'), style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: AppTheme.errorRed))),
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(color: const Color(0xFF0F1419), borderRadius: BorderRadius.circular(12)),
              child: t == null
                  ? Center(child: Text(tr('Open a session with "New session".'), style: const TextStyle(color: Colors.white54)))
                  : Column(children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                        child: Row(children: [
                          Expanded(child: Text(t.cwd, style: const TextStyle(color: Colors.white70, fontFamily: 'Consolas', fontSize: 12))),
                          SizedBox(
                            width: 180,
                            child: TextField(
                              style: const TextStyle(color: Colors.white, fontSize: 12),
                              decoration: InputDecoration(isDense: true, hintText: tr('Find in output'), hintStyle: const TextStyle(color: Colors.white38),
                                  prefixIcon: const Icon(Icons.search, size: 16, color: Colors.white38)),
                              onChanged: (v) => setState(() => _find = v),
                            ),
                          ),
                          IconButton(tooltip: tr('Copy output'), icon: const Icon(Icons.copy, size: 18, color: Colors.white70),
                              onPressed: () => Clipboard.setData(ClipboardData(text: t.runs.map((r) => '> ${r.command}\n${r.stdout}\n${r.stderr}').join('\n')))),
                          IconButton(tooltip: tr('Clear the screen (the history is kept)'), icon: const Icon(Icons.clear_all, size: 18, color: Colors.white70),
                              onPressed: () => setState(t.runs.clear)),
                          IconButton(tooltip: tr('Refresh output'), icon: const Icon(Icons.refresh, size: 18, color: Colors.white70), onPressed: _refreshOutput),
                        ]),
                      ),
                      Expanded(
                        child: ListView(controller: _scroll, padding: const EdgeInsets.all(12), children: [
                          for (final r in t.runs) _runView(r),
                        ]),
                      ),
                    ]),
            ),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                key: const Key('command_input'),
                controller: _input,
                enabled: t != null,
                style: const TextStyle(fontFamily: 'Consolas'),
                onSubmitted: (_) => waiting ? _answer() : _run(),
                decoration: InputDecoration(
                  hintText: waiting ? tr('Type the answer it is waiting for') : tr('Type a command'),
                  prefixText: '> ',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (t != null && t.busy)
              FilledButton.icon(key: const Key('stop'), style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed), onPressed: _stop,
                  icon: const Icon(Icons.stop), label: Text(tr('Stop'))),
            if (waiting) ...[const SizedBox(width: 8), OutlinedButton(onPressed: _answer, child: Text(tr('Send answer')))],
            if (t != null && !t.busy) FilledButton.icon(key: const Key('run'), onPressed: _run, icon: const Icon(Icons.play_arrow), label: Text(tr('Run'))),
          ]),
        ]),
      ),
    );
  }

  Widget _runView(_Run r) {
    bool hit(String s) => _find.isEmpty || s.toLowerCase().contains(_find.toLowerCase());
    if (!hit(r.command) && !hit(r.stdout) && !hit(r.stderr)) return const SizedBox.shrink();
    final color = {'completed': Colors.greenAccent, 'failed': Colors.redAccent, 'timed_out': Colors.orangeAccent, 'cancelled': Colors.orangeAccent}[r.state] ??
        Colors.lightBlueAccent;
    const mono = TextStyle(fontFamily: 'Consolas', fontSize: 13, color: Colors.white);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SelectableText('> ${r.command}', style: mono.copyWith(color: Colors.white70)),
        if (r.stdout.isNotEmpty) SelectableText(r.stdout, style: mono),
        if (r.stderr.isNotEmpty) SelectableText(r.stderr, style: mono.copyWith(color: Colors.redAccent)),
        Text(
          r.state == 'running'
              ? tr('running…')
              : '${tr(r.state)} · ${tr('exit code')} ${r.exitCode ?? '—'}${r.duration != null ? ' · ${r.duration} s' : ''}',
          style: TextStyle(fontSize: 11, color: color),
        ),
      ]),
    );
  }
}
