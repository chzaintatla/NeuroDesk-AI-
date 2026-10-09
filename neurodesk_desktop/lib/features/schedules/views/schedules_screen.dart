import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/network/api_client.dart';
import '../../chat/viewmodels/chat_viewmodel.dart' show parseServerTime;

/// One saved schedule (GET /schedules/).
class Schedule {
  final int id;
  final String name;
  final String command;
  final String kind; // once | daily | weekly
  final String time; // HH:MM, the user's local time
  final String? date;
  final List<int> days; // Monday = 0
  final bool enabled;
  final DateTime? nextRun;
  final DateTime? lastRun;
  final String? lastStatus;
  Schedule.fromJson(Map<String, dynamic> j)
      : id = j['id'] as int,
        name = (j['name'] as String?) ?? '',
        command = (j['command'] as String?) ?? '',
        kind = (j['kind'] as String?) ?? 'once',
        time = (j['time'] as String?) ?? '',
        date = j['date'] as String?,
        days = ((j['days'] as List?) ?? const []).map((e) => e as int).toList(),
        enabled = j['enabled'] == true,
        nextRun = j['next_run_at'] == null ? null : parseServerTime(j['next_run_at'] as String),
        lastRun = j['last_run_at'] == null ? null : parseServerTime(j['last_run_at'] as String),
        lastStatus = j['last_status'] as String?;
}

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class SchedulesNotifier extends AsyncNotifier<List<Schedule>> {
  @override
  Future<List<Schedule>> build() => _fetch();

  Future<List<Schedule>> _fetch() async {
    final res = await apiClient.get('/schedules/').timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw _err(res.body) ?? 'HTTP ${res.statusCode}';
    return [for (final s in jsonDecode(res.body) as List) Schedule.fromJson(s as Map<String, dynamic>)];
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(_fetch);
  }

  /// Returns an error message, or null.
  Future<String?> create(Map<String, dynamic> body) async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('device_id');
    if (deviceId == null) return tr('This PC is not registered yet. Pair it from the Connection screen first.');
    final res = await apiClient.post('/schedules/', body: {...body, 'device_id': deviceId, 'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes});
    if (res.statusCode != 200) return _err(res.body) ?? tr('Could not save the schedule.');
    await refresh();
    return null;
  }

  Future<String?> setEnabled(int id, bool on) async {
    final res = await apiClient.patch('/schedules/$id', body: {'enabled': on});
    if (res.statusCode != 200) return _err(res.body) ?? tr('Could not change it.');
    state = await AsyncValue.guard(_fetch);
    return null;
  }

  Future<String?> runNow(int id) async {
    final res = await apiClient.post('/schedules/$id/run');
    if (res.statusCode != 200) return _err(res.body) ?? tr('Could not run it.');
    state = await AsyncValue.guard(_fetch);
    return null;
  }

  Future<void> delete(int id) async {
    await apiClient.delete('/schedules/$id');
    state = await AsyncValue.guard(_fetch);
  }

  static String? _err(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map && d['detail'] != null) return d['detail'] is String ? d['detail'] as String : d['detail'].toString();
    } catch (_) {}
    return null;
  }
}

final schedulesProvider = AsyncNotifierProvider<SchedulesNotifier, List<Schedule>>(SchedulesNotifier.new);

class SchedulesScreen extends ConsumerWidget {
  const SchedulesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final async = ref.watch(schedulesProvider);
    final notifier = ref.read(schedulesProvider.notifier);

    void report(String? err) {
      if (err != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final body = await showDialog<Map<String, dynamic>>(context: context, builder: (_) => const _NewScheduleDialog());
          if (body != null) report(await notifier.create(body));
        },
        icon: const Icon(Icons.add),
        label: Text(tr('Add Schedule')),
      ),
      body: RefreshIndicator(
        onRefresh: notifier.refresh,
        child: ListView(
          padding: EdgeInsets.all(responsive.paddingMargin30),
          children: [
            Text(tr('Schedules'), style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            const SizedBox(height: 4),
            Text(tr('Tasks that run by themselves at a set time. They run from the NeuroDesk server, so this app does not need to be open; tasks that need approval wait for it.'),
                style: TextStyle(color: AppTheme.textLight)),
            const SizedBox(height: 20),
            async.when(
              loading: () => const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
              error: (e, _) => Column(children: [
                Text(trf('Could not load schedules: {e}', {'e': e}), style: const TextStyle(color: AppTheme.errorRed)),
                const SizedBox(height: 8),
                OutlinedButton(onPressed: notifier.refresh, child: Text(tr('Retry'))),
              ]),
              data: (list) => list.isEmpty
                  ? Container(
                      padding: const EdgeInsets.all(40),
                      decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
                      child: Column(children: [
                        Icon(Icons.event_available_outlined, size: 48, color: AppTheme.textLight),
                        const SizedBox(height: 12),
                        Text(tr('No schedules yet'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: AppTheme.textDark)),
                        const SizedBox(height: 4),
                        Text(tr('For example "Lock my PC" every day at 23:00.'), style: TextStyle(color: AppTheme.textLight)),
                      ]),
                    )
                  : Column(children: [for (final s in list) _row(context, s, notifier, report)]),
            ),
            const SizedBox(height: 80),
          ],
        ),
      ),
    );
  }

  String _when(Schedule s) {
    switch (s.kind) {
      case 'daily':
        return trf('Every day at {t}', {'t': s.time});
      case 'weekly':
        return trf('Every {d} at {t}', {'d': s.days.map((d) => tr(_dayNames[d])).join(', '), 't': s.time});
      default:
        return trf('Once on {d} at {t}', {'d': s.date ?? '', 't': s.time});
    }
  }

  String _fmt(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Widget _row(BuildContext context, Schedule s, SchedulesNotifier n, void Function(String?) report) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
            child: Icon(s.kind == 'once' ? Icons.event : Icons.repeat, color: AppTheme.accent, size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: AppTheme.textDark)),
              if (s.command.isNotEmpty && s.command != s.name) Text('“${s.command}”', style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
              const SizedBox(height: 2),
              Text(_when(s), style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
              Text(
                [
                  if (s.enabled && s.nextRun != null) trf('Next: {d}', {'d': _fmt(s.nextRun!)}),
                  if (!s.enabled) tr('Off'),
                  if (s.lastRun != null) trf('Last: {d} ({s})', {'d': _fmt(s.lastRun!), 's': s.lastStatus ?? ''}),
                ].join('  ·  '),
                style: TextStyle(color: AppTheme.textLight, fontSize: 11),
              ),
            ]),
          ),
          IconButton(tooltip: tr('Run now'), icon: const Icon(Icons.play_arrow_rounded), onPressed: () async => report(await n.runNow(s.id))),
          IconButton(
            tooltip: tr('Delete'),
            icon: const Icon(Icons.delete_outline, color: AppTheme.errorRed),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(tr('Delete this schedule?')),
                  content: Text(s.name),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
                    TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'), style: const TextStyle(color: Colors.red))),
                  ],
                ),
              );
              if (ok == true) await n.delete(s.id);
            },
          ),
          Switch(value: s.enabled, onChanged: (v) async => report(await n.setEnabled(s.id, v))),
        ]),
      );
}

class _NewScheduleDialog extends StatefulWidget {
  const _NewScheduleDialog();

  @override
  State<_NewScheduleDialog> createState() => _NewScheduleDialogState();
}

class _NewScheduleDialogState extends State<_NewScheduleDialog> {
  final _name = TextEditingController();
  final _command = TextEditingController();
  String _kind = 'daily';
  TimeOfDay _time = TimeOfDay.fromDateTime(DateTime.now().add(const Duration(hours: 1)));
  DateTime _date = DateTime.now();
  final Set<int> _days = {0, 1, 2, 3, 4};
  String? _error;

  String _two(int n) => n.toString().padLeft(2, '0');

  void _save() {
    if (_command.text.trim().length < 3) {
      setState(() => _error = tr('Say what to run, for example "Open Chrome".'));
      return;
    }
    if (_kind == 'weekly' && _days.isEmpty) {
      setState(() => _error = tr('Pick at least one day.'));
      return;
    }
    Navigator.pop(context, {
      'name': _name.text.trim(),
      'command': _command.text.trim(),
      'kind': _kind,
      'time': '${_two(_time.hour)}:${_two(_time.minute)}',
      if (_kind == 'once') 'date': '${_date.year}-${_two(_date.month)}-${_two(_date.day)}',
      if (_kind == 'weekly') 'days': (_days.toList()..sort()),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('New schedule')),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: _command, autofocus: true, decoration: InputDecoration(labelText: tr('What should run?'), hintText: tr('e.g. Lock my PC, Open my email'))),
              const SizedBox(height: 12),
              TextField(controller: _name, decoration: InputDecoration(labelText: tr('Name (optional)'))),
              const SizedBox(height: 16),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'once', label: Text(tr('Once'))),
                  ButtonSegment(value: 'daily', label: Text(tr('Every day'))),
                  ButtonSegment(value: 'weekly', label: Text(tr('Some days'))),
                ],
                selected: {_kind},
                onSelectionChanged: (v) => setState(() => _kind = v.first),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 12, runSpacing: 8, children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.schedule, size: 18),
                  label: Text('${_two(_time.hour)}:${_two(_time.minute)}'),
                  onPressed: () async {
                    final t = await showTimePicker(context: context, initialTime: _time);
                    if (t != null) setState(() => _time = t);
                  },
                ),
                if (_kind == 'once')
                  OutlinedButton.icon(
                    icon: const Icon(Icons.event, size: 18),
                    label: Text('${_date.year}-${_two(_date.month)}-${_two(_date.day)}'),
                    onPressed: () async {
                      final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 365)));
                      if (d != null) setState(() => _date = d);
                    },
                  ),
              ]),
              if (_kind == 'weekly') ...[
                const SizedBox(height: 12),
                Wrap(spacing: 6, children: [
                  for (var i = 0; i < 7; i++)
                    FilterChip(
                      label: Text(tr(_dayNames[i])),
                      selected: _days.contains(i),
                      onSelected: (on) => setState(() => on ? _days.add(i) : _days.remove(i)),
                    ),
                ]),
              ],
              if (_error != null) ...[const SizedBox(height: 12), Text(_error!, style: const TextStyle(color: AppTheme.errorRed))],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: _save, child: Text(tr('Save'))),
        ],
      );
}
