import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/chat_markdown.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart' show runCommandInChat;
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;

/// Email Summary: AI digests of the user's mail, delivered into a chat. Everything here talks to /email/* on the
/// server (the same pipeline as typing "summarize yesterday's emails" in the chat); nothing is computed on the phone.

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _strategies = <String, String>{
  'today': 'Today',
  'yesterday': 'Yesterday',
  'previous_24h': 'Previous 24 hours',
  'last_7_days': 'Last 7 days',
  'current_week': 'This week',
  'previous_week': 'Last week',
  'last_30_days': 'Last 30 days',
  'current_month': 'This month',
  'previous_month': 'Last month',
  'custom': 'Custom range',
};
const _frequencies = <String, String>{
  'daily': 'Every day',
  'weekdays': 'Weekdays',
  'weekly': 'Weekly',
  'monthly': 'Monthly',
  'once': 'Once',
  'custom': 'Chosen days',
};
const _types = <String, String>{'all': 'All emails', 'unread': 'Unread only', 'important': 'Important only', 'needs_response': 'Needs my reply'};

String describeEmailSchedule(Map<String, dynamic> s) {
  final time = s['run_time'] as String? ?? '';
  final days = ((s['weekdays'] as List?) ?? []).map((d) => d as int).toList()..sort();
  final when = switch (s['frequency']) {
    'daily' => 'Every day at $time',
    'weekdays' => 'Weekdays at $time',
    'weekly' || 'custom' => '${days.map((d) => _dayNames[d]).join(', ')} at $time',
    'monthly' => 'Day ${s['day_of_month']} of each month at $time',
    _ => 'Once on ${s['run_date']} at $time',
  };
  return '$when · ${_strategies[s['date_strategy']] ?? s['date_strategy']}';
}

String _local(String? iso) => iso == null ? '—' : DateFormat('EEE d MMM, HH:mm').format(DateTime.parse(iso).toLocal());

// ------------------------------------------------------------------ schedule card

class EmailDigestCard extends StatelessWidget {
  const EmailDigestCard({super.key, required this.schedule, required this.busy, required this.onToggle, required this.onAction});
  final Map<String, dynamic> schedule;
  final bool busy;
  final void Function(bool on) onToggle;
  final void Function(String action) onAction; // edit | run | history | delete

  @override
  Widget build(BuildContext context) {
    final s = schedule;
    final enabled = s['is_enabled'] == true;
    final last = s['last_execution'] as Map<String, dynamic>?;
    final failed = last != null && (last['status'] == 'failed' || last['status'] == 'missed');
    return AnimatedOpacity(
      duration: kAnimMedium,
      opacity: enabled ? 1 : 0.6,
      child: GlassCard(
        blur: false,
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.mark_email_read_rounded, size: 16, color: NeuroColors.accent(context)),
                const SizedBox(width: 6),
                Text(tr('Email Summary'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: NeuroColors.accent(context))),
              ]),
              const SizedBox(height: 4),
              Text(s['name'] as String? ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: NeuroColors.title(context))),
              const SizedBox(height: 4),
              Text(((s['accounts'] as List?) ?? []).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: NeuroColors.muted(context), fontSize: 12.5)),
              Text(describeEmailSchedule(s), style: TextStyle(color: NeuroColors.muted(context), fontSize: 12.5)),
              Text(s['timezone'] as String? ?? '', style: TextStyle(color: NeuroColors.muted(context), fontSize: 11.5)),
              const SizedBox(height: 8),
              Text(enabled ? trf('Next run: {t}', {'t': _local(s['next_run_at'] as String?)}) : tr('Paused'),
                  style: TextStyle(color: enabled ? NeuroColors.accent(context) : NeuroColors.muted(context), fontWeight: FontWeight.w600, fontSize: 12.5)),
              if (last != null) ...[
                const SizedBox(height: 4),
                Row(children: [
                  Icon(failed ? Icons.warning_amber_rounded : Icons.check_circle_outline, size: 14, color: failed ? Colors.orange : AppTheme.successGreen),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      failed ? '${_local(last['started_at'] as String?)}: ${last['error_message'] ?? last['status']}' : '${_local(last['completed_at'] as String? ?? last['started_at'] as String?)}: ${last['status']} · ${last['total_emails']} emails',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: failed ? Colors.orange.shade800 : NeuroColors.muted(context)),
                    ),
                  ),
                ]),
              ],
            ]),
          ),
          Column(children: [
            busy
                ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)))
                : Switch(value: enabled, onChanged: onToggle),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz, color: NeuroColors.muted(context)),
              onSelected: onAction,
              itemBuilder: (_) => [
                PopupMenuItem(value: 'run', child: Text(tr('Run now'))),
                PopupMenuItem(value: 'edit', child: Text(tr('Edit'))),
                PopupMenuItem(value: 'history', child: Text(tr('History'))),
                PopupMenuItem(value: 'delete', child: Text(tr('Delete'), style: const TextStyle(color: Colors.red))),
              ],
            ),
          ]),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ create / edit

Future<bool?> showEmailDigestSheet(BuildContext context, {Map<String, dynamic>? existing, Map<String, dynamic>? prefill}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => EmailDigestSheet(existing: existing, prefill: prefill),
  );
}

class EmailDigestSheet extends StatefulWidget {
  const EmailDigestSheet({super.key, this.existing, this.prefill});
  final Map<String, dynamic>? existing;
  final Map<String, dynamic>? prefill; // from the Mail screen: strategy, summary_type, account_ids

  @override
  State<EmailDigestSheet> createState() => _EmailDigestSheetState();
}

class _EmailDigestSheetState extends State<EmailDigestSheet> {
  final _name = TextEditingController();
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _chats = [];
  final Set<int> _accountIds = {};
  String _type = 'all';
  String _strategy = 'yesterday';
  String _frequency = 'daily';
  TimeOfDay _time = const TimeOfDay(hour: 8, minute: 0);
  DateTime _date = DateTime.now().add(const Duration(days: 1));
  int _dayOfMonth = 1;
  final Set<int> _days = {0, 1, 2, 3, 4};
  String _destMode = 'default';
  int? _destChat;
  bool _notify = true;
  bool _enabled = true;
  bool _saving = false;
  bool _loading = true;
  Map<String, dynamic> _filters = {}; // sender / subject / keyword / label of an existing schedule are kept; the label can come from the summary screen

  @override
  void initState() {
    super.initState();
    final e = widget.existing ?? widget.prefill;
    if (e != null) {
      _name.text = widget.existing != null ? (e['name'] as String? ?? '') : '';
      _accountIds.addAll(((e['account_ids'] as List?) ?? []).map((x) => x as int));
      _type = e['summary_type'] as String? ?? 'all';
      _filters = {...((e['filters'] as Map?)?.cast<String, dynamic>() ?? {})};
      _strategy = e['date_strategy'] as String? ?? e['strategy'] as String? ?? 'yesterday';
      if (_strategy == 'date') _strategy = 'custom';
    }
    final ex = widget.existing;
    if (ex != null) {
      _frequency = ex['frequency'] as String? ?? 'daily';
      final p = (ex['run_time'] as String? ?? '08:00').split(':');
      _time = TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
      _dayOfMonth = ex['day_of_month'] as int? ?? 1;
      _days
        ..clear()
        ..addAll(((ex['weekdays'] as List?) ?? []).map((x) => x as int));
      _destMode = ex['destination_mode'] as String? ?? 'default';
      _destChat = ex['destination_conversation_id'] as int?;
      _notify = ex['notify'] == true;
      _enabled = ex['is_enabled'] == true;
      if (ex['run_date'] != null) _date = DateTime.tryParse(ex['run_date'] as String) ?? _date;
    }
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final a = await apiClient.get('/email/accounts');
      final c = await apiClient.get('/conversations');
      final accounts = (a.data as List).cast<Map<String, dynamic>>().where((x) => x['supports_schedule'] == true).toList();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _chats = (c.data as List).cast<Map<String, dynamic>>();
        if (_accountIds.isEmpty && accounts.length == 1) _accountIds.add(accounts.first['id'] as int);
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    }
  }

  String _hhmm() => '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      showStatusSnackBar(context, tr('Give the schedule a name.'), kind: StatusKind.failed);
      return;
    }
    if (_accountIds.isEmpty) {
      showStatusSnackBar(context, tr('Choose an email account.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _saving = true);
    final body = {
      'name': _name.text.trim(),
      'account_ids': _accountIds.toList(),
      'summary_type': _type,
      'date_strategy': _strategy == 'custom' ? 'last_7_days' : _strategy, // a fixed custom range is a one-off: use Mail > AI Summary
      'frequency': _frequency,
      'run_time': _hhmm(),
      if (_frequency == 'once') 'run_date': DateFormat('yyyy-MM-dd').format(_date),
      if (_frequency == 'weekly' || _frequency == 'custom') 'weekdays': _days.toList()..sort(),
      if (_frequency == 'monthly') 'day_of_month': _dayOfMonth,
      'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      'destination_mode': _destMode,
      if (_destMode == 'existing') 'destination_conversation_id': _destChat,
      'notify': _notify,
      'is_enabled': _enabled,
      if (_filters.isNotEmpty) 'filters': _filters,
    };
    try {
      if (widget.existing == null) {
        await apiClient.post('/email/digest-schedules', body: body);
      } else {
        await apiClient.patch('/email/digest-schedules/${widget.existing!['id']}', body: body);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    }
  }

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(top: 16, bottom: 8), child: Text(tr(t), style: const TextStyle(fontWeight: FontWeight.w700)));

  @override
  Widget build(BuildContext context) {
    final offset = DateTime.now().timeZoneOffset;
    final tzText = 'UTC${offset.isNegative ? '-' : '+'}${offset.inHours.abs().toString().padLeft(2, '0')}:${(offset.inMinutes.abs() % 60).toString().padLeft(2, '0')}';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: _loading
            ? const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.existing == null ? tr('New email summary') : tr('Edit email summary'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: NeuroColors.title(context))),
                const SizedBox(height: 12),
                TextField(controller: _name, decoration: InputDecoration(hintText: tr('Name, e.g. Morning inbox digest'))),
                _label('Email account'),
                if (_accounts.isEmpty)
                  Text(tr('No Gmail account is connected through Google sign-in. Connect one in Settings first: only those can be read by a schedule.'), style: TextStyle(color: Colors.orange.shade800, fontSize: 12.5))
                else
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final a in _accounts)
                      FilterChip(
                        label: Text('${a['email']}${a['status'] == 'connected' ? '' : ' (${a['status']})'}'),
                        selected: _accountIds.contains(a['id']),
                        onSelected: (v) => setState(() => v ? _accountIds.add(a['id'] as int) : _accountIds.remove(a['id'] as int)),
                      ),
                  ]),
                _label('What to summarise'),
                Wrap(spacing: 8, children: [
                  for (final t in _types.entries) ChoiceChip(label: Text(tr(t.value)), selected: _type == t.key, onSelected: (_) => setState(() => _type = t.key)),
                ]),
                _label('Which emails (worked out each time it runs)'),
                DropdownButtonFormField<String>(
                  initialValue: _strategy == 'custom' ? 'last_7_days' : _strategy,
                  items: [for (final s in _strategies.entries.where((e) => e.key != 'custom')) DropdownMenuItem(value: s.key, child: Text(tr(s.value)))],
                  onChanged: (v) => setState(() => _strategy = v ?? _strategy),
                ),
                _label('How often'),
                Wrap(spacing: 8, children: [
                  for (final f in _frequencies.entries.where((e) => e.key != 'custom')) ChoiceChip(label: Text(tr(f.value)), selected: _frequency == f.key, onSelected: (_) => setState(() => _frequency = f.key)),
                ]),
                const SizedBox(height: 10),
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
                  if (_frequency == 'once') ...[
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
                if (_frequency == 'weekly') ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 6, children: [
                    for (var d = 0; d < 7; d++) FilterChip(label: Text(tr(_dayNames[d])), selected: _days.contains(d), onSelected: (v) => setState(() => v ? _days.add(d) : _days.remove(d))),
                  ]),
                ],
                if (_frequency == 'monthly') ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    initialValue: _dayOfMonth,
                    decoration: InputDecoration(labelText: tr('Day of the month')),
                    items: [for (var d = 1; d <= 31; d++) DropdownMenuItem(value: d, child: Text('$d'))],
                    onChanged: (v) => setState(() => _dayOfMonth = v ?? 1),
                  ),
                ],
                const SizedBox(height: 6),
                Text(trf('Timezone: {tz}', {'tz': tzText}), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
                _label('Send the summary to'),
                DropdownButtonFormField<String>(
                  initialValue: _destMode,
                  items: [
                    DropdownMenuItem(value: 'default', child: Text(tr('The "Email Summaries" chat'))),
                    DropdownMenuItem(value: 'dedicated', child: Text(tr('A new chat just for this digest'))),
                    DropdownMenuItem(value: 'existing', child: Text(tr('One of my chats'))),
                  ],
                  onChanged: (v) => setState(() => _destMode = v ?? 'default'),
                ),
                if (_destMode == 'existing') ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    initialValue: _chats.any((c) => c['id'] == _destChat) ? _destChat : null,
                    hint: Text(tr('Choose a chat')),
                    items: [for (final c in _chats) DropdownMenuItem(value: c['id'] as int, child: Text((c['title'] as String?) ?? 'Chat', overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setState(() => _destChat = v),
                  ),
                ],
                SwitchListTile(contentPadding: EdgeInsets.zero, title: Text(tr('Notify me when it is ready')), value: _notify, onChanged: (v) => setState(() => _notify = v)),
                SwitchListTile(contentPadding: EdgeInsets.zero, title: Text(tr('Turned on')), value: _enabled, onChanged: (v) => setState(() => _enabled = v)),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _saving ? null : _save,
                    child: _saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5)) : Text(widget.existing == null ? tr('Create schedule') : tr('Save changes'), style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ history

Future<void> showDigestHistory(BuildContext context, Map<String, dynamic> schedule) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => _HistorySheet(schedule: schedule),
  );
}

class _HistorySheet extends StatefulWidget {
  const _HistorySheet({required this.schedule});
  final Map<String, dynamic> schedule;
  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet> {
  List<Map<String, dynamic>>? _rows;
  String? _error;

  @override
  void initState() {
    super.initState();
    apiClient.get('/email/digest-schedules/${widget.schedule['id']}/executions').then((r) {
      if (mounted) setState(() => _rows = (r.data as List).cast<Map<String, dynamic>>());
    }).catchError((Object e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.7,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(trf('History: {n}', {'n': widget.schedule['name'] as String? ?? ''}), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: NeuroColors.title(context))),
          const SizedBox(height: 12),
          Expanded(
            child: _error != null
                ? Text(_error!)
                : _rows == null
                    ? const Center(child: CircularProgressIndicator())
                    : _rows!.isEmpty
                        ? Text(tr('It has not run yet.'), style: TextStyle(color: NeuroColors.muted(context)))
                        : ListView.separated(
                            itemCount: _rows!.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final e = _rows![i];
                              final bad = e['status'] == 'failed' || e['status'] == 'missed';
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(bad ? Icons.error_outline : (e['status'] == 'partial' ? Icons.warning_amber_rounded : Icons.check_circle_outline), color: bad ? Colors.red : (e['status'] == 'partial' ? Colors.orange : AppTheme.successGreen)),
                                title: Text('${_local(e['started_at'] as String?)} · ${e['status']}'),
                                subtitle: Text(bad
                                    ? '${e['error_code'] ?? ''}: ${e['error_message'] ?? ''}'
                                    : '${e['total_emails']} emails, ${e['total_threads']} conversations · ${e['trigger']}'),
                              );
                            },
                          ),
          ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ Mail: AI Summary

class EmailSummaryScreen extends StatefulWidget {
  const EmailSummaryScreen({super.key});
  @override
  State<EmailSummaryScreen> createState() => _EmailSummaryScreenState();
}

class _EmailSummaryScreenState extends State<EmailSummaryScreen> {
  List<Map<String, dynamic>> _accounts = [];
  final Set<int> _ids = {};
  String _strategy = 'today';
  DateTimeRange? _range;
  bool _unread = false;
  bool _important = false;
  final _sender = TextEditingController();
  final _keyword = TextEditingController();
  List<Map<String, dynamic>> _labels = [];
  String _label = '';
  bool _loading = true;
  bool _running = false;
  String? _stage;
  String? _error;
  String? _markdown;
  int? _chatId;

  @override
  void initState() {
    super.initState();
    apiClient.get('/email/accounts').then((r) {
      if (!mounted) return;
      final all = (r.data as List).cast<Map<String, dynamic>>();
      setState(() {
        _accounts = all;
        final usable = all.where((a) => a['supports_summary'] == true).toList();
        if (usable.length == 1) _ids.add(usable.first['id'] as int);
        _loading = false;
      });
      _loadLabels();
    }).catchError((Object e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        final m = errorMessageOf(e);
        // "Not Found" = the server the app talks to has no /email/accounts yet (it is running an older version of the backend)
        _error = m.trim().toLowerCase() == 'not found' ? 'This server does not have the email summary feature yet. Update the backend, then open this screen again. (You can still summarise in the chat: "summarise today\'s emails".)' : m;
      });
    });
  }

  @override
  void dispose() {
    _sender.dispose();
    _keyword.dispose();
    super.dispose();
  }

  Map<String, dynamic> _body() => {
        'account_ids': _ids.toList(),
        'strategy': _strategy,
        if (_strategy == 'custom' && _range != null) 'start': DateFormat('yyyy-MM-dd').format(_range!.start),
        if (_strategy == 'custom' && _range != null) 'end': DateFormat('yyyy-MM-dd').format(_range!.end),
        'filters': {'unread': _unread, 'important': _important, 'sender': _sender.text.trim(), 'keyword': _keyword.text.trim(), 'label': _label},
        'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      };

  /// A Gmail open in the PC's browser (connected with the NeuroDesk extension) is read in the chat, not by this screen's server job.
  Future<void> _inChat() async {
    if (_strategy != 'today' && _strategy != 'yesterday') {
      showStatusSnackBar(context, tr('In the chat, a browser Gmail can be summarised for today or yesterday. Choose one of those.'), kind: StatusKind.failed);
      return;
    }
    final filters = [if (_unread) 'unread', if (_important) 'important'].join(' ');
    final from = _sender.text.trim().isEmpty ? '' : ' from ${_sender.text.trim()}';
    await runCommandInChat(context, "summarise ${_strategy == 'today' ? "today's" : "yesterday's"}${filters.isEmpty ? '' : ' $filters'} emails$from");
  }

  Future<void> _generate() async {
    final usable = _accounts.any((a) => a['supports_summary'] == true);
    if (!usable) {
      await _inChat();
      return;
    }
    if (_ids.isEmpty) {
      showStatusSnackBar(context, tr('Choose an email account.'), kind: StatusKind.failed);
      return;
    }
    if (_strategy == 'custom' && _range == null) {
      showStatusSnackBar(context, tr('Pick the dates.'), kind: StatusKind.failed);
      return;
    }
    setState(() {
      _running = true;
      _error = null;
      _markdown = null;
      _stage = 'starting';
    });
    try {
      final started = await apiClient.post('/email/summarize', body: _body());
      final id = started.data['id'] as int;
      // The server stores the real state; poll it (a lost connection never loses the result).
      for (var i = 0; i < 90; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        final r = await apiClient.get('/email/digest-executions/$id');
        final e = r.data as Map<String, dynamic>;
        if (mounted) setState(() => _stage = e['stage'] as String?);
        if (e['status'] == 'queued' || e['status'] == 'running') continue;
        _chatId = e['conversation_id'] as int?;
        if (e['status'] == 'failed') {
          if (mounted) setState(() => _error = e['error_message'] as String? ?? e['error_code'] as String?);
        } else if (_chatId != null && e['summary_message_id'] != null) {
          final msgs = await apiClient.get('/conversations/$_chatId/messages?limit=10');
          final list = ((msgs.data as Map)['messages'] as List).cast<Map<String, dynamic>>();
          final mine = list.where((m) => m['id'] == e['summary_message_id']);
          if (mounted && mine.isNotEmpty) setState(() => _markdown = mine.first['content'] as String?);
        }
        break;
      }
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  /// The folders / labels of the one chosen account (several accounts: no folder filter, since labels differ per account).
  Future<void> _loadLabels() async {
    if (_ids.length != 1) {
      if (mounted) setState(() { _labels = []; _label = ''; });
      return;
    }
    try {
      final r = await apiClient.get('/email/accounts/${_ids.first}/labels');
      if (mounted) setState(() { _labels = ((r.data as Map)['labels'] as List).cast<Map<String, dynamic>>(); _label = ''; });
    } catch (_) {
      if (mounted) setState(() { _labels = []; _label = ''; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeuroScaffold(
      title: tr('AI Email Summary'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 40), children: [
              SectionTitle('Email account'),
              if (!_accounts.any((a) => a['supports_summary'] == true))
                Text(
                    tr(_accounts.isEmpty
                        ? 'No Google-sign-in account is connected. If your Gmail is open in a browser connected to NeuroDesk, "Generate summary" reads it in the chat (today or yesterday).'
                        : 'Your Gmail is connected through the browser. "Generate summary" reads it in the chat (today or yesterday). Scheduled summaries need Google sign-in.'),
                    style: TextStyle(color: Colors.orange.shade800, height: 1.35))
              else
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final a in _accounts)
                    FilterChip(
                      label: Text('${a['email'] ?? a['display_name'] ?? 'Gmail'}${a['supports_summary'] == true ? '' : ' (chat only)'}'),
                      selected: _ids.contains(a['id']),
                      onSelected: a['supports_summary'] == true ? (v) { setState(() => v ? _ids.add(a['id'] as int) : _ids.remove(a['id'] as int)); _loadLabels(); } : null,
                    ),
                ]),
              const SizedBox(height: 16),
              SectionTitle('Period'),
              DropdownButtonFormField<String>(
                initialValue: _strategy,
                items: [for (final s in _strategies.entries) DropdownMenuItem(value: s.key, child: Text(tr(s.value)))],
                onChanged: (v) => setState(() => _strategy = v ?? _strategy),
              ),
              if (_strategy == 'custom')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.date_range),
                    label: Text(_range == null ? tr('Pick dates') : '${DateFormat('d MMM').format(_range!.start)} – ${DateFormat('d MMM yyyy').format(_range!.end)}'),
                    onPressed: () async {
                      final r = await showDateRangePicker(context: context, firstDate: DateTime.now().subtract(const Duration(days: 365)), lastDate: DateTime.now());
                      if (r != null) setState(() => _range = r);
                    },
                  ),
                ),
              const SizedBox(height: 16),
              SectionTitle('Filters'),
              Wrap(spacing: 8, children: [
                FilterChip(label: Text(tr('Unread only')), selected: _unread, onSelected: (v) => setState(() => _unread = v)),
                FilterChip(label: Text(tr('Important only')), selected: _important, onSelected: (v) => setState(() => _important = v)),
              ]),
              const SizedBox(height: 8),
              if (_labels.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  initialValue: _label,
                  isExpanded: true,
                  decoration: InputDecoration(hintText: tr('Folder / label (optional)')),
                  items: [
                    DropdownMenuItem(value: '', child: Text(tr('Any folder'))),
                    for (final l in _labels) DropdownMenuItem(value: l['name'] as String, child: Text(l['name'] as String)),
                  ],
                  onChanged: (v) => setState(() => _label = v ?? ''),
                ),
                const SizedBox(height: 8),
              ],
              TextField(controller: _sender, decoration: InputDecoration(hintText: tr('From (name or address, optional)'))),
              const SizedBox(height: 8),
              TextField(controller: _keyword, decoration: InputDecoration(hintText: tr('Keyword (optional)'))),
              const SizedBox(height: 16),
              GradientPillButton(label: _running ? tr('Summarising…') : tr('Generate summary'), icon: Icons.auto_awesome_rounded, onTap: _running ? null : _generate),
              if (_running) Padding(padding: const EdgeInsets.only(top: 12), child: Text(trf('Working: {s}', {'s': _stage ?? ''}), style: TextStyle(color: NeuroColors.muted(context)))),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
              if (_markdown != null) ...[
                const SizedBox(height: 16),
                ChatMarkdown(_markdown!, color: NeuroColors.body(context), copyLabel: tr('Copy'), copiedLabel: tr('Copied')),
                const SizedBox(height: 8),
                Text(tr('This summary is also saved in your "Email Summaries" chat.'), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.alarm_add_rounded),
                  label: Text(tr('Schedule this summary')),
                  onPressed: () => showEmailDigestSheet(context, prefill: {
                    'account_ids': _ids.toList(),
                    'summary_type': _important ? 'important' : (_unread ? 'unread' : 'all'),
                    'date_strategy': _strategy,
                    if (_label.isNotEmpty) 'filters': {'label': _label},
                  }),
                ),
              ],
            ]),
    );
  }
}
