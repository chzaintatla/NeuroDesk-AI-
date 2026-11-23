import 'package:flutter/material.dart';
import 'package:neurodesk/features/tools/services/schedule_permissions.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tools/views/email_digest_ui.dart';

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Every day at 09:00", "Mon, Wed at 10:00", "Once on Fri 9 Oct at 15:00".
String scheduleSummary(Map<String, dynamic> s) {
  final time = s['time'] as String? ?? '';
  switch (s['kind']) {
    case 'daily':
      return 'Every day at $time';
    case 'weekly':
      final days = ((s['days'] as List?) ?? []).map((d) => d as int).toList()..sort();
      if (days.length == 7) return 'Every day at $time';
      if (days.length == 5 && days.every((d) => d < 5)) return 'Weekdays at $time';
      return '${days.map((d) => _dayNames[d]).join(', ')} at $time';
    default:
      final date = DateTime.tryParse(s['date'] as String? ?? '');
      return 'Once on ${date == null ? s['date'] : DateFormat('EEE d MMM').format(date)} at $time';
  }
}

/// "Today 18:30", "Tomorrow 09:00", "Fri 9 Oct, 15:00" (in the phone's own time zone).
String formatNextRun(String? isoUtc, {DateTime? now}) {
  if (isoUtc == null) return 'Not scheduled';
  final local = DateTime.parse(isoUtc).toLocal();
  final today = now ?? DateTime.now();
  final d0 = DateTime(today.year, today.month, today.day);
  final days = DateTime(local.year, local.month, local.day).difference(d0).inDays;
  final hm = DateFormat('HH:mm').format(local);
  if (days == 0) return 'Today $hm';
  if (days == 1) return 'Tomorrow $hm';
  return DateFormat('EEE d MMM, HH:mm').format(local);
}

class SchedulesScreen extends StatefulWidget {
  const SchedulesScreen({super.key});

  @override
  State<SchedulesScreen> createState() => _SchedulesScreenState();
}

class _SchedulesScreenState extends State<SchedulesScreen> {
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _emailItems = []; // Email Summary schedules (/email/digest-schedules)
  bool _loading = true;
  String? _error;
  int? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final res = await apiClient.get('/schedules/');
      var email = <Map<String, dynamic>>[];
      try {
        email = ((await apiClient.get('/email/digest-schedules')).data as List).cast<Map<String, dynamic>>();
      } catch (_) {/* an older server without email summaries: the PC schedules still show */}
      if (!mounted) return;
      setState(() {
        _emailItems = email;
        _items = (res.data as List).cast<Map<String, dynamic>>();
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorMessageOf(e);
        _loading = false;
      });
    }
  }

  Future<void> _toggle(Map<String, dynamic> s, bool on) async {
    setState(() => _busyId = s['id'] as int);
    try {
      await apiClient.patch('/schedules/${s['id']}', body: {'enabled': on});
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _runNow(Map<String, dynamic> s) async {
    setState(() => _busyId = s['id'] as int);
    try {
      final res = await apiClient.post('/schedules/${s['id']}/run');
      final status = (res.data['last_status'] as String?) ?? 'Sent';
      if (mounted) showStatusSnackBar(context, status, kind: status.startsWith('Sent') || status.startsWith('Waiting') ? StatusKind.success : StatusKind.failed);
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _delete(Map<String, dynamic> s) async {
    final sure = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
        title: Text(tr('Delete this schedule?')),
        content: Text('"${s['name']}" will no longer run.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'), style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await apiClient.delete('/schedules/${s['id']}');
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    }
  }

  Future<void> _emailToggle(Map<String, dynamic> s, bool on) async {
    setState(() => _busyId = s['id'] as int);
    try {
      await apiClient.post('/email/digest-schedules/${s['id']}/${on ? 'resume' : 'pause'}');
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _emailAction(Map<String, dynamic> s, String action) async {
    if (action == 'history') return showDigestHistory(context, s);
    if (action == 'edit') {
      if (await showEmailDigestSheet(context, existing: s) == true) _load(quiet: true);
      return;
    }
    if (action == 'delete') {
      final sure = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
          title: Text(tr('Delete this schedule?')),
          content: Text('"${s['name']}" will no longer run. Past summaries stay in your chat.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'), style: const TextStyle(color: Colors.red))),
          ],
        ),
      );
      if (sure != true) return;
    }
    setState(() => _busyId = s['id'] as int);
    try {
      if (action == 'delete') {
        await apiClient.delete('/email/digest-schedules/${s['id']}');
      } else {
        final res = await apiClient.post('/email/digest-schedules/${s['id']}/run-now');
        final ex = res.data['execution'] as Map<String, dynamic>;
        final bad = ex['status'] == 'failed';
        if (mounted) showStatusSnackBar(context, bad ? '${ex['error_message']}' : tr('Summary sent to your chat'), kind: bad ? StatusKind.failed : StatusKind.success);
      }
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _createEmail() async {
    if (await showEmailDigestSheet(context) == true) {
      if (mounted) showStatusSnackBar(context, tr('Schedule created'));
      _load(quiet: true);
    }
  }

  Future<void> _create() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => const _NewScheduleSheet(),
    );
    if (created == true) {
      if (mounted) showStatusSnackBar(context, tr('Schedule created'));
      _load(quiet: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeuroScaffold(
      title: tr('Schedules'),
      floatingActionButton: _items.isEmpty && _emailItems.isEmpty && !_loading
          ? null
          : Padding(padding: const EdgeInsets.only(bottom: 16), child: GradientPillButton(label: 'New schedule', icon: Icons.add_rounded, onTap: _create)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const AnimatedStatusIcon(kind: StatusKind.failed, size: 48),
                      const SizedBox(height: 12),
                      Text(tr(_error!), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: Text(tr('Try again'))),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(quiet: true),
                  child: _items.isEmpty && _emailItems.isEmpty
                      ? _empty()
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
                          itemCount: _items.length + _emailItems.length + 1,
                          separatorBuilder: (_, _) => const SizedBox(height: 12),
                          itemBuilder: (context, idx) => idx == 0 ? _emailButton() : _entry(idx - 1),
                        ),
                ),
    );
  }

  Widget _emailButton() => Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(onPressed: _createEmail, icon: const Icon(Icons.mark_email_read_rounded, size: 18), label: Text(tr('New email summary'))),
      );

  Widget _entry(int i) => FadeSlideIn.stagger(
                            index: i,
                            step: const Duration(milliseconds: 40),
                            offset: const Offset(0, 12),
                            child: i < _emailItems.length
                                ? EmailDigestCard(
                                    schedule: _emailItems[i],
                                    busy: _busyId == _emailItems[i]['id'],
                                    onToggle: (on) => _emailToggle(_emailItems[i], on),
                                    onAction: (a) => _emailAction(_emailItems[i], a),
                                  )
                                : _card(_items[i - _emailItems.length]),
                          );

  // one-tap starters: (title, action_id or null, command, kind, time, days)
  static const _suggestions = <(String, String?, String, String, String, List<int>)>[
    ('Lock PC every night at 11 PM', 'sys_lock', '', 'daily', '23:00', []),
    ('Open work apps at 9 AM on weekdays', null, 'Open VS Code and Chrome', 'weekly', '09:00', [0, 1, 2, 3, 4]),
    ('Show system info every morning at 8 AM', 'sys_info', '', 'daily', '08:00', []),
  ];

  Future<void> _createSuggested((String, String?, String, String, String, List<int>) s) async {
    final deviceId = await pairedDeviceId();
    if (!mounted) return;
    if (deviceId == null) {
      showActionResult(context, tr('No PC is paired yet. Pair your desktop first.'), ok: false);
      return;
    }
    final grants = await approveScheduleNeeds(context, deviceId: deviceId, command: s.$3, actionId: s.$2);
    if (grants == null || !mounted) return; // cancelled: nothing is saved
    setState(() => _busyId = -1);
    try {
      await apiClient.post('/schedules/', body: {
        'grants': grants,
        'device_id': deviceId,
        'name': s.$1,
        'command': s.$3,
        'action_id': s.$2,
        'params': <String, String>{},
        'kind': s.$4,
        'time': s.$5,
        if (s.$4 == 'weekly') 'days': s.$6,
        'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      });
      if (mounted) showActionResult(context, tr('Schedule created'));
      await _load(quiet: true);
    } catch (e) {
      if (mounted) showActionResult(context, errorMessageOf(e), ok: false);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Widget _empty() => ListView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 32), children: [
        Center(
          child: Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: NeuroColors.schedules, begin: Alignment.topLeft, end: Alignment.bottomRight),
              boxShadow: [BoxShadow(color: NeuroColors.schedules.last.withValues(alpha: 0.45), blurRadius: 32, spreadRadius: 4)],
            ),
            child: const Icon(Icons.alarm_rounded, size: 46, color: Colors.white),
          ),
        ),
        const SizedBox(height: 20),
        Text(tr('No schedules yet'), textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20, color: NeuroColors.title(context))),
        const SizedBox(height: 6),
        Text(tr('Make your PC do things by itself: lock it every night, open your work apps every morning.'),
            textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context), height: 1.4)),
        const SizedBox(height: 24),
        SectionTitle('Start with one tap'),
        for (final (i, s) in _suggestions.indexed) ...[
          FadeSlideIn.stagger(
            index: i,
            step: const Duration(milliseconds: 40),
            offset: const Offset(0, 12),
            child: GlassCard(
              onTap: _busyId != null ? null : () => _createSuggested(s),
              padding: const EdgeInsets.all(14),
              child: Row(children: [
                IconTile(icon: s.$2 == 'sys_lock' ? Icons.lock_rounded : (s.$2 == 'sys_info' ? Icons.memory_rounded : Icons.work_rounded), colors: s.$2 == 'sys_lock' ? NeuroColors.system : NeuroColors.schedules, size: 40),
                const SizedBox(width: 12),
                Expanded(child: Text(tr(s.$1), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5, color: NeuroColors.title(context)))),
                Icon(Icons.add_circle_rounded, color: NeuroColors.accent(context)),
              ]),
            ),
          ),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 14),
        Center(child: GradientPillButton(label: 'New schedule', icon: Icons.add_rounded, onTap: _create)),
        const SizedBox(height: 12),
        Center(child: _emailButton()),
      ]);

  Widget _card(Map<String, dynamic> s) {
    final enabled = s['enabled'] == true;
    final status = s['last_status'] as String?;
    final warn = status != null && (status.startsWith('Missed') || status.startsWith('Waiting') || status.startsWith('Blocked') || status.startsWith('Not sent') || status.startsWith('Could not') || status.startsWith('Error'));
    final busy = _busyId == s['id'];
    final days = s['kind'] == 'weekly' ? ((s['days'] as List?) ?? []).map((d) => d as int).toSet() : (s['kind'] == 'daily' ? {0, 1, 2, 3, 4, 5, 6} : <int>{});
    final dark = isDark(context);
    return AnimatedOpacity(
      duration: kAnimMedium,
      opacity: enabled ? 1 : 0.6,
      child: GlassCard(
        blur: false,
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s['time'] as String? ?? '', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: NeuroColors.title(context))),
              const SizedBox(height: 2),
              Text(sentenceCase(s['name'] as String), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5, color: NeuroColors.body(context))),
              const SizedBox(height: 8),
              if (s['kind'] == 'once')
                Text(scheduleSummary(s), style: TextStyle(color: NeuroColors.muted(context), fontSize: 12.5))
              else
                Row(children: [
                  for (var d = 0; d < 7; d++)
                    Container(
                      width: 24,
                      height: 24,
                      margin: const EdgeInsets.only(right: 4),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: days.contains(d) ? kBrandGradient : null,
                        color: days.contains(d) ? null : (dark ? const Color(0xFF211F4A) : const Color(0xFFEEF2FF)),
                      ),
                      child: Text(tr(_dayNames[d]).substring(0, 1), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: days.contains(d) ? Colors.white : NeuroColors.muted(context))),
                    ),
                ]),
              if (s['kind'] != 'once') ...[
                const SizedBox(height: 6),
                Text(scheduleSummary(s), style: TextStyle(color: NeuroColors.muted(context), fontSize: 12.5)),
              ],
              const SizedBox(height: 8),
              Text(enabled ? trf('Next run: {t}', {'t': formatNextRun(s['next_run_at'] as String?)}) : tr('Off'),
                  style: TextStyle(color: enabled ? NeuroColors.accent(context) : NeuroColors.muted(context), fontWeight: FontWeight.w600, fontSize: 12.5)),
              if (status != null) ...[
                const SizedBox(height: 4),
                Row(children: [
                  Icon(warn ? Icons.warning_amber_rounded : Icons.check_circle_outline, size: 14, color: warn ? Colors.orange : AppTheme.successGreen),
                  const SizedBox(width: 4),
                  Expanded(child: Text('Last run: $status', style: TextStyle(fontSize: 12, color: warn ? Colors.orange.shade800 : NeuroColors.muted(context)))),
                ]),
              ],
            ]),
          ),
          Column(children: [
            busy
                ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)))
                : Switch(value: enabled, onChanged: (v) => _toggle(s, v)),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz, color: NeuroColors.muted(context)),
              onSelected: (v) => v == 'run' ? _runNow(s) : _delete(s),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'run', child: Text(tr('Run now'))),
                PopupMenuItem(value: 'delete', child: Text(tr('Delete'), style: const TextStyle(color: Colors.red))),
              ],
            ),
          ]),
        ]),
      ),
    );
  }
}

class _NewScheduleSheet extends StatefulWidget {
  const _NewScheduleSheet();

  @override
  State<_NewScheduleSheet> createState() => _NewScheduleSheetState();
}

class _NewScheduleSheetState extends State<_NewScheduleSheet> {
  final _command = TextEditingController();
  final _name = TextEditingController();
  List<Map<String, dynamic>> _quick = []; // catalog actions that need no input
  String? _actionId;
  String _kind = 'daily';
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  DateTime _date = DateTime.now().add(const Duration(days: 1));
  final Set<int> _days = {0, 1, 2, 3, 4};
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadQuick();
  }

  @override
  void dispose() {
    _command.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadQuick() async {
    try {
      final res = await apiClient.get('/actions/catalog');
      final all = [
        for (final g in (res.data['groups'] as List)) ...(g['actions'] as List).cast<Map<String, dynamic>>(),
      ];
      if (mounted) setState(() => _quick = all.where((a) => (a['params'] as List).isEmpty).toList());
    } catch (_) {/* the typed command still works without the shortcuts */}
  }

  String _hhmm() => '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    final text = _command.text.trim();
    if (_actionId == null && text.length < 3) {
      showStatusSnackBar(context, tr('Pick something to run, or type a command.'), kind: StatusKind.failed);
      return;
    }
    if (_kind == 'weekly' && _days.isEmpty) {
      showStatusSnackBar(context, tr('Pick at least one day.'), kind: StatusKind.failed);
      return;
    }
    final deviceId = await pairedDeviceId();
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, tr('No PC is paired yet. Pair your desktop first.'), kind: StatusKind.failed);
      return;
    }
    final grants = await approveScheduleNeeds(context, deviceId: deviceId, command: _actionId == null ? text : '', actionId: _actionId);
    if (grants == null || !mounted) return; // cancelled: nothing is saved
    setState(() => _saving = true);
    try {
      await apiClient.post('/schedules/', body: {
        'grants': grants,
        'device_id': deviceId,
        'name': _name.text.trim(),
        'command': _actionId == null ? text : '',
        'action_id': _actionId,
        'params': <String, String>{},
        'kind': _kind,
        'time': _hhmm(),
        if (_kind == 'once') 'date': DateFormat('yyyy-MM-dd').format(_date),
        if (_kind == 'weekly') 'days': _days.toList()..sort(),
        // "09:00" means 9 AM where the user is: send how far this phone's clock is from UTC.
        'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('New schedule'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: NeuroColors.title(context))),
          const SizedBox(height: 18),
          Text(tr('What should run?'), style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (_quick.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final a in _quick)
                ChoiceChip(
                  label: Text(a['label'] as String),
                  selected: _actionId == a['id'],
                  onSelected: (v) => setState(() {
                    _actionId = v ? a['id'] as String : null;
                    if (v) _command.clear();
                  }),
                ),
            ]),
          const SizedBox(height: 10),
          TextField(
            controller: _command,
            onChanged: (v) {
              if (v.isNotEmpty && _actionId != null) setState(() => _actionId = null);
            },
            decoration: InputDecoration(hintText: tr('or type a command, e.g. "Open Chrome and search for news"')),
          ),
          const SizedBox(height: 14),
          TextField(controller: _name, decoration: InputDecoration(hintText: tr('Name (optional)'))),
          const SizedBox(height: 20),
          Text(tr('When?'), style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'once', label: Text(tr('Once'))),
                ButtonSegment(value: 'daily', label: Text(tr('Daily'))),
                ButtonSegment(value: 'weekly', label: Text(tr('Weekly'))),
              ],
              selected: {_kind},
              onSelectionChanged: (v) => setState(() => _kind = v.first),
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.access_time),
                label: Text(_time.format(context)),
                onPressed: () async {
                  final t = await showTimePicker(context: context, initialTime: _time);
                  if (t != null) setState(() => _time = t);
                },
              ),
            ),
            if (_kind == 'once') ...[
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.event),
                  label: Text(DateFormat('EEE d MMM').format(_date)),
                  onPressed: () async {
                    final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
                    if (d != null) setState(() => _date = d);
                  },
                ),
              ),
            ],
          ]),
          if (_kind == 'weekly') ...[
            const SizedBox(height: 12),
            Wrap(spacing: 6, children: [
              for (var d = 0; d < 7; d++)
                FilterChip(
                  label: Text(tr(_dayNames[d])),
                  selected: _days.contains(d),
                  onSelected: (v) => setState(() => v ? _days.add(d) : _days.remove(d)),
                ),
            ]),
          ],
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(12)),
            child: Text(tr('Schedules run from the NeuroDesk server, so your phone does not need to be on. Tasks that need approval wait for it, so set that kind of task to "Always allow" first if it must run by itself.'),
              style: TextStyle(fontSize: 12.5, color: AppTheme.textLight, height: 1.4),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _saving ? null : _save,
              child: _saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5)) : Text(tr('Create schedule'), style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ]),
      ),
    );
  }
}
