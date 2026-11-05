import 'dart:async';
import 'package:go_router/go_router.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../core/i18n.dart';
import '../../core/network/api_client.dart';
import '../../core/network/task_origin.dart';
import '../../core/widgets/approval_card.dart';

/// Talks to the server's form automation endpoints. Replaceable in tests.
class FormApi {
  FormApi({Future<Map<String, dynamic>> Function(String method, String path, [Map<String, dynamic>? body])? call}) : _call = call ?? _real;
  final Future<Map<String, dynamic>> Function(String method, String path, [Map<String, dynamic>? body]) _call;

  static Future<Map<String, dynamic>> _real(String method, String path, [Map<String, dynamic>? body]) async {
    final r = switch (method) {
      'GET' => await apiClient.get(path),
      'PATCH' => await apiClient.patch(path, body: body),
      'PUT' => await apiClient.put(path, body: body),
      'DELETE' => await apiClient.delete(path),
      _ => await apiClient.post(path, body: body),
    };
    final data = r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body);
    if (r.statusCode >= 400) {
      final d = data is Map ? data['detail'] : null;
      return {'_error': d is Map ? '${d['message']}' : '${d ?? 'Error ${r.statusCode}'}', '_code': d is Map ? d['code'] : null};
    }
    return data is Map ? data.cast<String, dynamic>() : {'_list': data};
  }

  Future<Map<String, dynamic>> get(String path) => _call('GET', path);
  Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) => _call('POST', path, body);
  Future<Map<String, dynamic>> patch(String path, Map<String, dynamic> body) => _call('PATCH', path, body);
  Future<Map<String, dynamic>> put(String path, Map<String, dynamic> body) => _call('PUT', path, body);
  Future<Map<String, dynamic>> delete(String path) => _call('DELETE', path);
}

/// Fill a Form: the forms NeuroDesk is working on (started from the chat or here), each with an editable review of every
/// value and file. Approving ties the approval to the exact draft shown; any edit afterwards cancels it. The server
/// checks the approval again before anything is submitted.
class FormScreen extends StatefulWidget {
  const FormScreen({super.key, this.api, this.embedded = false});
  final FormApi? api;

  /// Shown inside Browser Automation (its "Fill a form" tab): no title of its own and no extra padding.
  final bool embedded;

  @override
  State<FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<FormScreen> with TaskOriginScreen<FormScreen> {
  @override
  String get originSurface => 'form_automation';
  @override
  String get originRoute => '/forms';

  late final FormApi _api = widget.api ?? FormApi();
  List<Map<String, dynamic>> _sessions = [];
  Map<String, dynamic>? _review;
  Map<String, dynamic>? _session;
  Map<String, dynamic>? _chat; // the newest chat: a form is started in it, with the browser that chat uses
  String? _error;
  bool _busy = false;
  Timer? _poll;
  final _url = TextEditingController();
  final _instructions = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _url.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await _api.get('/form-automation/sessions');
    if (!mounted) return;
    setState(() {
      _sessions = ((r['_list'] as List?) ?? []).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
      _error = r['_error'] as String?;
      if (_session == null && _sessions.isNotEmpty) _session = _sessions.first;
    });
    final c = await _api.get('/conversations');
    if (mounted) {
      final chats = (c['_list'] as List?) ?? [];
      setState(() => _chat = chats.isEmpty ? null : (chats.first as Map).cast<String, dynamic>());
    }
    if (_session != null) await _loadReview();
  }

  Future<void> _refresh() async {
    if (_busy || _session == null) return;
    final r = await _api.get('/form-automation/sessions/${_session!['id']}');
    if (!mounted || r['_error'] != null) return;
    final changed = r['workflow_status'] != _session!['workflow_status'] || r['draft_version'] != _session!['draft_version'];
    setState(() => _session = r);
    if (changed) await _loadReview();
  }

  Future<void> _loadReview() async {
    if (_session == null) return;
    final r = await _api.get('/form-automation/sessions/${_session!['id']}/review');
    if (!mounted) return;
    setState(() => _review = r['_error'] == null ? r : null);
  }

  Future<void> _act(Future<Map<String, dynamic>> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await f();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = r['_error'] as String?;
    });
    await _load();
  }

  Future<void> _start() async {
    final convs = await _api.get('/conversations');
    final list = (convs['_list'] as List?) ?? [];
    if (list.isEmpty) {
      setState(() => _error = tr('Open a chat and choose a browser first ("browser automation").'));
      return;
    }
    final chat = list.first as Map;
    if (chat.containsKey('browser_label') && chat['browser_label'] == null) {
      setState(() => _error = tr('Your latest chat has no browser chosen yet. Open the chat, say "browser automation" and pick a profile, then start the form.'));
      return;
    }
    final id = chat['id'];
    await _act(() => _api.post('/form-automation/sessions', {'conversation_id': id, 'url': _url.text.trim(), 'instructions': _instructions.text.trim()}));
    _url.clear();
    _instructions.clear();
  }

  /// The details saved for future forms: shown with where each came from, changeable and deletable. Sensitive ones
  /// (ID numbers, bank details) are hidden here and never filled without asking.
  Future<void> _savedDetails() async {
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setD) {
        return AlertDialog(
          key: const Key('saved_dialog'),
          title: Text(tr('Saved details for forms')),
          content: SizedBox(
            width: 460,
            child: FutureBuilder<Map<String, dynamic>>(
              future: _api.get('/form-automation/profile'),
              builder: (c, snap) {
                final items = ((snap.data?['_list'] as List?) ?? []).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
                if (!snap.hasData) return const SizedBox(height: 60, child: Center(child: CircularProgressIndicator()));
                return Column(mainAxisSize: MainAxisSize.min, children: [
                  if (items.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(tr('Nothing saved yet.'))),
                  for (final i in items)
                    ListTile(
                      dense: true,
                      title: Text('${i['label']}'),
                      subtitle: Text('${i['value']} · ${i['source']}${i['sensitive'] == true ? ' · ${tr('asked each time')}' : ''}'),
                      trailing: IconButton(
                          key: Key('delete_saved_${i['id']}'), tooltip: tr('Delete'), icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            await _api.delete('/form-automation/profile/${i['id']}');
                            setD(() {});
                          }),
                    ),
                ]);
              },
            ),
          ),
          actions: [
            TextButton(
                key: const Key('add_saved'),
                onPressed: () async {
                  final label = TextEditingController(), value = TextEditingController();
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c2) => AlertDialog(
                      title: Text(tr('Save a detail')),
                      content: Column(mainAxisSize: MainAxisSize.min, children: [
                        TextField(key: const Key('saved_label'), controller: label, decoration: InputDecoration(labelText: tr('What it is (e.g. Phone number)'))),
                        TextField(key: const Key('saved_value'), controller: value, decoration: InputDecoration(labelText: tr('Value'))),
                      ]),
                      actions: [TextButton(onPressed: () => Navigator.pop(c2, false), child: Text(tr('Cancel'))), FilledButton(onPressed: () => Navigator.pop(c2, true), child: Text(tr('Save')))],
                    ),
                  );
                  if (ok == true) {
                    final r = await _api.put('/form-automation/profile', {'label': label.text.trim(), 'value': value.text.trim()});
                    if (r['_error'] != null && mounted) setState(() => _error = r['_error'] as String?);
                    setD(() {});
                  }
                },
                child: Text(tr('Add'))),
            TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Close'))),
          ],
        );
      }),
    );
  }

  Future<void> _edit(Map<String, dynamic> f) async {
    final ctl = TextEditingController(text: f['value'] is List ? (f['value'] as List).join(', ') : '${f['value'] ?? ''}');
    final opts = ((f['options'] as List?) ?? []).cast<String>();
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${f['label']}'),
        content: opts.isNotEmpty && f['type'] != 'checkbox_group'
            ? DropdownButtonFormField<String>(
                initialValue: opts.contains(ctl.text) ? ctl.text : null, items: [for (final o in opts) DropdownMenuItem(value: o, child: Text(o))], onChanged: (x) => ctl.text = x ?? '')
            : TextField(controller: ctl, autofocus: true, maxLines: f['type'] == 'textarea' ? 4 : 1,
                decoration: InputDecoration(helperText: opts.isNotEmpty ? '${tr('Choices')}: ${opts.join(', ')}' : null)),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))), FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(tr('Save')))],
      ),
    );
    if (v == null) return;
    await _act(() => _api.patch('/form-automation/sessions/${_session!['id']}/fields/${f['key']}', {'value': v}));
  }

  Future<void> _attach(Map<String, dynamic> f) async {
    final ctl = TextEditingController();
    final path = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${f['label']}'),
        content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(labelText: tr('Full path of the file on this PC'), hintText: r'C:\Users\you\Documents\CV.pdf')),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))), FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(tr('Check and attach')))],
      ),
    );
    if (path == null || path.isEmpty) return;
    await _act(() => _api.post('/form-automation/sessions/${_session!['id']}/attachments', {'field_key': f['key'], 'source': 'pc', 'path': path}));
  }

  Future<void> _approveAndSubmit() async {
    final r = _review!;
    final needsFinal = r['needs_final_confirmation'] == true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Approve and submit this form?')),
        content: Text('${r['title'] ?? ''} (${r['domain']})\n\n${trf('Approving draft {v} will SUBMIT the form. Any change after this cancels the approval.', {'v': r['draft_version']})}'
            '${needsFinal ? '\n\n${tr('This form contains a declaration or agreement. By continuing you confirm it.')}' : ''}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
          FilledButton(key: const Key('confirm_submit'), style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed), onPressed: () => Navigator.pop(c, true), child: Text(tr('Approve and submit'))),
        ],
      ),
    );
    if (ok != true) return;
    final id = _session!['id'];
    await _act(() async {
      final a = await _api.post('/form-automation/sessions/$id/approve', {'draft_version': r['draft_version'], 'final_confirm': needsFinal});
      if (a['_error'] != null) return a;
      return _api.post('/form-automation/sessions/$id/submit');
    });
  }

  /// Which chat (and browser) a new form will use, or what to do first.
  Widget _chatLine() {
    final chat = _chat;
    if (chat == null) {
      return Text(tr('Open a chat first; a form is started in it.'), key: const Key('form_chat_line'), style: TextStyle(color: AppTheme.warningYellow));
    }
    final browser = chat['browser_label'];
    if (browser == null) {
      return Row(key: const Key('form_chat_line'), children: [
        const Icon(Icons.info_outline, size: 18, color: AppTheme.warningYellow),
        const SizedBox(width: 8),
        Expanded(child: Text(tr('Your latest chat has no browser chosen. Say "browser automation" in the chat and pick a profile.'), style: TextStyle(color: AppTheme.textDark))),
        TextButton(key: const Key('open_chat'), onPressed: () => GoRouter.of(context).go('/chat'), child: Text(tr('Open the chat'))),
      ]);
    }
    return Row(key: const Key('form_chat_line'), children: [
      const Icon(Icons.check_circle, size: 18, color: AppTheme.successGreen),
      const SizedBox(width: 8),
      Expanded(child: Text(trf('Chat "{t}" · Browser: {b}', {'t': '${chat['title'] ?? ''}', 'b': '$browser'}), style: TextStyle(color: AppTheme.textDark), overflow: TextOverflow.ellipsis)),
    ]);
  }

  Color _color(String? v) => switch (v) { 'valid' => AppTheme.successGreen, 'invalid' => AppTheme.errorRed, 'manual' => AppTheme.warningYellow, _ => AppTheme.textLight };

  @override
  Widget build(BuildContext context) {
    final r = _review;
    final status = '${_session?['workflow_status'] ?? ''}';
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: widget.embedded ? EdgeInsets.zero : const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const PendingApprovalsBanner(surface: 'form_automation'), // permission questions for tasks started from this screen
          if (!widget.embedded) ...[
            Text(tr('Fill a Form'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
            const SizedBox(height: 4),
          ],
          Text(tr('NeuroDesk fills the form without submitting, shows you everything, and submits only after you approve that exact draft.'), style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(height: 8),
          _chatLine(),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(flex: 3, child: TextField(key: const Key('form_url'), controller: _url, decoration: InputDecoration(isDense: true, hintText: tr('Form address (https://…)'), prefixIcon: const Icon(Icons.link)))),
            const SizedBox(width: 8),
            Expanded(flex: 3, child: TextField(controller: _instructions, decoration: InputDecoration(isDense: true, hintText: tr('What you know, e.g. Full name: …'), prefixIcon: const Icon(Icons.edit_note)))),
            const SizedBox(width: 8),
            IconButton(key: const Key('open_saved'), tooltip: tr('Saved details for forms'), icon: const Icon(Icons.badge_outlined), onPressed: _savedDetails),
            FilledButton.icon(key: const Key('start_form'), onPressed: _busy ? null : _start, icon: const Icon(Icons.play_arrow), label: Text(tr('Fill a Form'))),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const Key('form_error'), style: const TextStyle(color: AppTheme.errorRed))),
          const SizedBox(height: 12),
          if (_sessions.length > 1)
            SizedBox(
              height: 40,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final s in _sessions)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(label: Text('${s['form_title'] ?? s['domain'] ?? s['id']}'), selected: s['id'] == _session?['id'], onSelected: (_) {
                      setState(() => _session = s);
                      _loadReview();
                    }),
                  ),
              ]),
            ),
          Expanded(
            child: _session == null
                ? Center(child: Text(tr('No forms yet. Paste a form address above, or ask in the chat.'), style: TextStyle(color: AppTheme.textLight)))
                : Container(
                    decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(children: [
                          Expanded(child: Text('${_session!['form_title'] ?? tr('Form')} — ${_session!['domain'] ?? ''}', style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
                          Chip(key: const Key('form_status'), label: Text(status.replaceAll('_', ' ').toLowerCase()), visualDensity: VisualDensity.compact),
                        ]),
                      ),
                      if (_session!['status_reason'] != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('${_session!['status_reason']}', style: TextStyle(color: AppTheme.textLight, fontSize: 12))),
                      Divider(height: 1, color: AppTheme.borderGrey),
                      Expanded(child: r == null ? Center(child: Text(tr('Waiting for the form…'), style: TextStyle(color: AppTheme.textLight))) : _fields(r)),
                      Divider(height: 1, color: AppTheme.borderGrey),
                      _actions(r, status),
                    ]),
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _fields(Map<String, dynamic> r) {
    final fields = ((r['fields'] as List?) ?? []).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
    final atts = ((r['attachments'] as List?) ?? []).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
    return ListView(children: [
      if (((r['risk'] as List?) ?? []).isNotEmpty)
        Padding(padding: const EdgeInsets.all(12), child: Text('⚠️ ${(r['risk'] as List).join(' ')}', style: const TextStyle(color: AppTheme.warningYellow))),
      for (final f in fields)
        ListTile(
          key: Key('field_${f['key']}'),
          dense: true,
          leading: Icon(f['validation'] == 'valid' ? Icons.check_circle : f['validation'] == 'invalid' ? Icons.error : f['validation'] == 'manual' ? Icons.front_hand : Icons.circle_outlined,
              color: _color(f['validation'] as String?), size: 20),
          title: Text('${f['label']}${f['required'] == true ? ' *' : ''}'),
          subtitle: Text('${f['type'] == 'file' ? _fileName(atts, f['key'] as String) : f['display']}${f['why'] != null ? '\n${f['why']}' : ''}${f['mismatch'] == true ? '\n⚠️ ${tr('The form shows a different value.')}' : ''}'),
          isThreeLine: f['why'] != null || f['mismatch'] == true,
          trailing: f['sensitive'] == true || f['unsupported'] != null
              ? Tooltip(message: tr('Enter this yourself in the browser'), child: const Icon(Icons.front_hand_outlined, size: 18))
              : IconButton(
                  key: Key('edit_${f['key']}'),
                  tooltip: f['type'] == 'file' ? tr('Choose or replace the file') : tr('Edit'),
                  icon: Icon(f['type'] == 'file' ? Icons.attach_file : Icons.edit_outlined, size: 18),
                  onPressed: _busy ? null : () => f['type'] == 'file' ? _attach(f) : _edit(f)),
        ),
    ]);
  }

  String _fileName(List<Map<String, dynamic>> atts, String key) {
    final a = atts.where((x) => x['field'] == key).toList();
    return a.isEmpty ? '—' : '📎 ${a.map((x) => '${x['name']} (${((x['size'] as int?) ?? 0) ~/ 1024} KB, ${x['status']})').join(', ')}';
  }

  Widget _actions(Map<String, dynamic>? r, String status) {
    final ready = r != null && r['can_approve'] == true;
    final active = !{'COMPLETED', 'CANCELLED', 'SUBMISSION_FAILED', 'BLOCKED', 'SUBMITTING', 'VERIFYING_SUBMISSION', 'RESULT_UNKNOWN'}.contains(status);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(key: const Key('revalidate'), onPressed: _busy || !active ? null : () => _act(() => _api.post('/form-automation/sessions/${_session!['id']}/validate')),
            icon: const Icon(Icons.refresh), label: Text(tr('Revalidate'))),
        OutlinedButton.icon(onPressed: _busy || status == 'COMPLETED' || status == 'CANCELLED' ? null : () => _act(() => _api.post('/form-automation/sessions/${_session!['id']}/cancel')),
            icon: const Icon(Icons.cancel_outlined), label: Text(tr('Cancel'))),
        if (status == 'RESULT_UNKNOWN') Text(tr('The result is unknown. Check the website or your email before trying again; NeuroDesk will not send it twice.'), style: const TextStyle(color: AppTheme.warningYellow)),
        if (status == 'COMPLETED') Text('✅ ${tr('Submitted')} — ${_session!['confirmation_reference'] ?? tr('no reference shown')}', style: const TextStyle(color: AppTheme.successGreen)),
        FilledButton.icon(
          key: const Key('approve_submit'),
          style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed),
          onPressed: _busy || !ready || !active ? null : _approveAndSubmit,
          icon: const Icon(Icons.send),
          label: Text(tr('Approve and submit')),
        ),
      ]),
    );
  }
}
