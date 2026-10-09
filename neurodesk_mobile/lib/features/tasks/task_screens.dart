import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/success_burst.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart' show GradientButton;
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// "1 min 24 sec", "5 sec".
String formatDuration(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  if (s < 60) return '$s sec';
  final m = s ~/ 60;
  if (m < 60) return '$m min ${s % 60} sec';
  return '${m ~/ 60} hr ${m % 60} min';
}

String _cleanOutput(String s) {
  final cut = s.indexOf('At line:');
  return (cut > 0 ? s.substring(0, cut) : s).trim();
}

DateTime? _parseUtc(Object? v) {
  if (v is! String || v.isEmpty) return null;
  return DateTime.tryParse(v.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(v) ? v : '${v}Z')?.toLocal();
}

/// Sends [command] to the PC again and opens the progress screen for the new task.
Future<void> runTaskAgain(BuildContext context, String command, {bool replace = false}) async {
  final deviceId = await pairedDeviceId();
  if (!context.mounted) return;
  if (deviceId == null) {
    showStatusSnackBar(context, tr('Pair your PC first.'), kind: StatusKind.failed);
    return;
  }
  try {
    final res = await apiClient.post('/commands/send', body: {'command': command, 'device_id': deviceId, 'source': 'mobile'});
    final id = res.data['id'] as int?;
    if (!context.mounted || id == null) return;
    final route = MaterialPageRoute(builder: (_) => ExecutionScreen(commandId: id, command: command));
    replace ? Navigator.of(context).pushReplacement(route) : Navigator.of(context).push(route);
  } catch (e) {
    if (context.mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
  }
}

// ======================================================================= Executing

/// Live progress of one task: follows the server's status and moves on to the result screen by itself.
class ExecutionScreen extends StatefulWidget {
  final int commandId;
  final String? command;
  const ExecutionScreen({super.key, required this.commandId, this.command});

  @override
  State<ExecutionScreen> createState() => _ExecutionScreenState();
}

class _ExecutionScreenState extends State<ExecutionScreen> {
  static const _steps = ['Initializing...', 'Connecting to your PC...', 'Running your task...', 'Collecting the result...', 'Finalizing...'];

  Timer? _poll;
  final _clock = Stopwatch()..start();
  String _status = 'pending';
  List<Map<String, dynamic>> _events = [];
  bool _cancelling = false;
  bool _left = false;
  String? _cmd;

  @override
  void initState() {
    super.initState();
    _cmd = widget.command;
    if (_cmd == null) _fetchCommand();
    _tick();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _tick());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _fetchCommand() async {
    try {
      final r = await apiClient.get('/commands/${widget.commandId}');
      if (mounted) setState(() => _cmd = r.data['command'] as String?);
    } catch (_) {}
  }

  Future<void> _tick() async {
    try {
      final r = await apiClient.get('/commands/${widget.commandId}/result');
      List<Map<String, dynamic>> events = _events;
      try {
        events = [for (final e in (await apiClient.get('/commands/${widget.commandId}/events')).data as List) Map<String, dynamic>.from(e as Map)];
      } catch (_) {/* older server: keep the generic steps */}
      if (!mounted) return;
      setState(() {
        _status = (r.data['status'] as String?) ?? _status;
        _events = events;
      });
      if (const {'completed', 'failed', 'cancelled', 'denied'}.contains(_status) && !_left) {
        _left = true;
        _poll?.cancel();
        await Future.delayed(const Duration(milliseconds: 900)); // let the last step tick over
        if (!mounted) return;
        Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => TaskResultScreen(commandId: widget.commandId, command: _cmd)));
      }
    } catch (_) {/* a network blip: the next tick tries again */}
  }

  /// How many steps are finished (the next one shows a spinner).
  int get _done {
    switch (_status) {
      case 'completed':
      case 'failed':
      case 'cancelled':
      case 'denied':
        return _steps.length;
      case 'running':
        return _clock.elapsed.inSeconds > 6 ? 3 : 2;
      case 'awaiting_permission':
      case 'confirm_required':
        return 1;
      default:
        return _clock.elapsed.inSeconds > 2 ? 1 : 0;
    }
  }

  Future<void> _cancel() async {
    setState(() => _cancelling = true);
    try {
      await apiClient.post('/commands/${widget.commandId}/cancel', body: {});
      if (mounted) {
        showStatusSnackBar(context, tr('Task cancelled.'));
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _cancelling = false);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final done = _done;
    final waiting = _status == 'awaiting_permission';
    final subtitle = waiting ? 'Waiting for your approval in the Chat tab...' : _cmd == null ? 'Working on it...' : '$_cmd...';
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(26, 12, 26, 24),
            child: Column(
              children: [
                Align(alignment: Alignment.centerLeft, child: IconButton(icon: const Icon(Icons.arrow_back), tooltip: tr('Back (the task keeps running)'), onPressed: () => Navigator.of(context).pop())),
                const SizedBox(height: 4),
                RobotRing(size: MediaQuery.of(context).size.height < 700 ? 150 : 200, spinning: !waiting),
                const SizedBox(height: 20),
                Text(tr('Executing Task'), style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                const SizedBox(height: 8),
                Text(tr(subtitle), textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, height: 1.4, color: AppTheme.textLight)),
                const SizedBox(height: 24),
                Expanded(
                  child: ListView(
                    children: [
                      if (_events.isEmpty)
                        for (var i = 0; i < _steps.length; i++)
                          FadeSlideIn.stagger(
                            index: i,
                            offset: const Offset(0, 12),
                            child: _StepRow(label: i == 1 && waiting ? 'Waiting for approval...' : _steps[i], state: i < done ? _StepState.done : i == done ? _StepState.active : _StepState.todo),
                          )
                      else
                        // what really happened, from the server; the newest step spins until the task ends
                        for (var i = 0; i < _events.length; i++)
                          FadeSlideIn(
                            key: ValueKey('ev${_events[i]['id']}'),
                            offset: const Offset(0, 12),
                            child: _StepRow(
                              label: '${_events[i]['message']}',
                              state: (i == _events.length - 1 && !const {'completed', 'failed', 'cancelled', 'denied'}.contains(_status)) ? _StepState.active : _StepState.done,
                            ),
                          ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: _cancelling || _left ? null : _cancel,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isDark(context) ? const Color(0xFF4A1230) : const Color(0xFFFEE2E8),
                      foregroundColor: isDark(context) ? const Color(0xFFFF7A9A) : const Color(0xFFE11D48),
                      disabledBackgroundColor: isDark(context) ? const Color(0xFF2A1020) : const Color(0xFFFDEEF1),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    child: _cancelling
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : Text(tr('Cancel Task'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _StepState { done, active, todo }

class _StepRow extends StatelessWidget {
  final String label;
  final _StepState state;
  const _StepRow({required this.label, required this.state});

  @override
  Widget build(BuildContext context) {
    final done = state == _StepState.done;
    final active = state == _StepState.active;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: AnimatedSwitcher(
              duration: kAnimFast,
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
              child: done
                  ? Container(key: const ValueKey('d'), decoration: BoxDecoration(color: AppTheme.successGreen, borderRadius: BorderRadius.circular(8)), child: const Icon(Icons.check, color: Colors.white, size: 19))
                  : active
                      ? Padding(key: const ValueKey('a'), padding: const EdgeInsets.all(3), child: CircularProgressIndicator(strokeWidth: 3, color: accentOf(context)))
                      : Container(key: const ValueKey('t'), decoration: BoxDecoration(border: Border.all(color: AppTheme.border, width: 2), borderRadius: BorderRadius.circular(8))),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: AnimatedDefaultTextStyle(
              duration: kAnimFast,
              style: DefaultTextStyle.of(context).style.copyWith(fontSize: 17, fontWeight: active ? FontWeight.w700 : FontWeight.w500, color: state == _StepState.todo ? AppTheme.textLight : AppTheme.textDark),
              child: Text(tr(label)),
            ),
          ),
        ],
      ),
    );
  }
}

// ======================================================================= Result

/// How a task ended: task, duration, status, time, and the PC's answer. Also used from History.
class TaskResultScreen extends StatefulWidget {
  final int commandId;
  final String? command;
  const TaskResultScreen({super.key, required this.commandId, this.command});

  @override
  State<TaskResultScreen> createState() => _TaskResultScreenState();
}

class _TaskResultScreenState extends State<TaskResultScreen> {
  late Future<Map<String, dynamic>> _future = _load();
  String? _cmd;

  Future<Map<String, dynamic>> _load() async {
    final data = Map<String, dynamic>.from((await apiClient.get('/commands/${widget.commandId}/result')).data as Map);
    try {
      data['events'] = (await apiClient.get('/commands/${widget.commandId}/events')).data;
    } catch (_) {}
    _cmd = widget.command;
    if (_cmd == null) {
      try {
        _cmd = (await apiClient.get('/commands/${widget.commandId}')).data['command'] as String?;
      } catch (_) {}
    }
    return data;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: FutureBuilder<Map<String, dynamic>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
              if (snap.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.cloud_off, size: 52, color: AppTheme.textLight),
                      const SizedBox(height: 12),
                      Text(tr('Could not load this task.'), style: TextStyle(color: AppTheme.textLight)),
                      const SizedBox(height: 12),
                      OutlinedButton(onPressed: () => setState(() => _future = _load()), child: Text(tr('Try again'))),
                      TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close'))),
                    ]),
                  ),
                );
              }
              final d = snap.data!;
              final status = (d['status'] as String?) ?? 'completed';
              final ok = status == 'completed';
              final start = _parseUtc(d['started_at']);
              final end = _parseUtc(d['ended_at']);
              final output = _cleanOutput((d['output'] as String?) ?? '');
              final events = [for (final e in ((d['events'] as List?) ?? const [])) Map<String, dynamic>.from(e as Map)];
              final label = {'completed': 'Completed', 'failed': 'Failed', 'cancelled': 'Cancelled', 'denied': 'Denied'}[status] ?? status;
              final color = ok ? AppTheme.successGreen : Colors.red;

              Widget row(String k, Widget v) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 82, child: Text('$k:', style: TextStyle(color: AppTheme.textLight, fontSize: 15))),
                      Expanded(child: v),
                    ]),
                  );
              TextStyle value() => TextStyle(color: AppTheme.textDark, fontSize: 15, fontWeight: FontWeight.w600);

              return Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            const SizedBox(height: 24),
                            SuccessBurst(failed: !ok),
                            const SizedBox(height: 6),
                            FadeSlideIn(delay: const Duration(milliseconds: 200), child: Text(tr(ok ? 'Task Completed!' : 'Task ${label}'), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                            const SizedBox(height: 8),
                            Text(ok ? 'Your task has been executed successfully.' : (output.isEmpty ? 'Your task did not finish.' : output.split('\n').first), textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.4, color: AppTheme.textLight)),
                            const SizedBox(height: 22),
                            FadeSlideIn(
                              delay: const Duration(milliseconds: 320),
                              child: SoftCard(
                                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                child: Column(children: [
                                  row('Task', Text(_cmd ?? 'Task #${widget.commandId}', maxLines: 3, overflow: TextOverflow.ellipsis, style: value())),
                                  if (start != null && end != null) row('Duration', Text(formatDuration(end.difference(start)), style: value())),
                                  row('Status', Text(tr(label), style: value().copyWith(color: color))),
                                  if ((end ?? start) != null) row('Time', Text(DateFormat('MMM d, yyyy, h:mm a').format((end ?? start)!), style: value())),
                                ]),
                              ),
                            ),
                            if (events.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              FadeSlideIn(
                                delay: const Duration(milliseconds: 420),
                                child: SoftCard(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(tr('Steps'), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: AppTheme.textDark)),
                                    const SizedBox(height: 8),
                                    for (final e in events)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 5),
                                        child: Row(children: [
                                          Icon(const {'failed', 'cancelled', 'permission_denied'}.contains(e['event_type']) ? Icons.cancel : Icons.check_circle, size: 18, color: const {'failed', 'cancelled', 'permission_denied'}.contains(e['event_type']) ? Colors.red : AppTheme.successGreen),
                                          const SizedBox(width: 10),
                                          Expanded(child: Text('${e['message']}', style: TextStyle(color: AppTheme.textDark, fontSize: 14.5))),
                                          if (_parseUtc(e['created_at']) != null) Text(DateFormat('h:mm:ss a').format(_parseUtc(e['created_at'])!), style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
                                        ]),
                                      ),
                                  ]),
                                ),
                              ),
                            ],
                            if (output.isNotEmpty && ok) ...[
                              const SizedBox(height: 14),
                              SoftCard(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Row(children: [
                                    Text(tr('Result'), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: AppTheme.textDark)),
                                    const Spacer(),
                                    InkWell(
                                      onTap: () async {
                                        await Clipboard.setData(ClipboardData(text: output));
                                        if (context.mounted) showStatusSnackBar(context, tr('Copied'));
                                      },
                                      child: Icon(Icons.copy, size: 18, color: AppTheme.textLight),
                                    ),
                                  ]),
                                  const SizedBox(height: 8),
                                  SelectableText(output, style: TextStyle(fontSize: 14, height: 1.45, color: AppTheme.textDark)),
                                ]),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    GradientButton(label: tr('Done'), arrow: false, onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst || r.settings.name == '/')),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: OutlinedButton(
                        onPressed: _cmd == null ? null : () => runTaskAgain(context, _cmd!, replace: true),
                        style: OutlinedButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                        child: Text(tr('Run Again'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
