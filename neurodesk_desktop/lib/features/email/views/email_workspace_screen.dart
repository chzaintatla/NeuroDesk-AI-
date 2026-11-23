import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/i18n.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/chat_markdown.dart';

/// Email Workspace (desktop): connected Google accounts, inbox with search and folders, reading pane, composer,
/// reply / forward, and AI Email Summary. Every call goes to /email/* and /gmail/* on the server. The account picked
/// here both reads and sends; the composer's From is that account's own address and cannot be typed.

bool accountCanSend(Map<String, dynamic> a) =>
    a['kind'] == 'gmail_oauth' && a['status'] == 'connected' && ((a['scopes'] as List?) ?? []).contains('gmail.send');

/// A readable message from a failed response: the server's {code, message} (never a stack trace or a token).
String errorText(http.Response r) {
  try {
    final d = (jsonDecode(r.body) as Map)['detail'];
    if (d is Map && d['message'] is String) return d['message'] as String;
    if (d is String) return d;
  } catch (_) {}
  return 'The server answered ${r.statusCode}. Please try again.';
}

String _when(String? iso) {
  if (iso == null) return '';
  final d = DateTime.parse(iso).toLocal();
  final n = DateTime.now();
  return d.year == n.year && d.month == n.month && d.day == n.day ? DateFormat('HH:mm').format(d) : DateFormat('d MMM').format(d);
}

String _senderName(String from) => from.contains('<') ? from.split('<').first.replaceAll('"', '').trim() : from;

const _periods = <String, String>{
  'today': 'Today',
  'yesterday': 'Yesterday',
  'last_7_days': 'Last 7 days',
  'current_week': 'This week',
  'previous_week': 'Last week',
  'current_month': 'This month',
};

class EmailWorkspaceScreen extends StatefulWidget {
  const EmailWorkspaceScreen({super.key});

  @override
  State<EmailWorkspaceScreen> createState() => _EmailWorkspaceScreenState();
}

class _EmailWorkspaceScreenState extends State<EmailWorkspaceScreen> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _labels = [];
  final List<Map<String, dynamic>> _messages = [];
  Map<String, dynamic>? _open; // the message being read
  Map<String, dynamic>? _draft; // the draft being composed (a server draft, or {} for a blank one)
  int? _accountId;
  String _label = 'INBOX';
  String? _next;
  final _search = TextEditingController();
  bool _loading = true;
  bool _listLoading = false;
  bool _connecting = false;
  String? _error;
  int _gen = 0;

  Map<String, dynamic>? get _account => _accounts.where((a) => a['id'] == _accountId).firstOrNull;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAccounts();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _connecting) {
      _connecting = false;
      _loadAccounts(); // back from Google's sign-in page
    }
  }

  Future<void> _loadAccounts() async {
    try {
      final r = await apiClient.get('/email/accounts');
      if (r.statusCode != 200) throw Exception(errorText(r));
      final all = (jsonDecode(r.body) as List).cast<Map<String, dynamic>>().where((a) => a['kind'] == 'gmail_oauth').toList();
      if (!mounted) return;
      setState(() {
        _accounts = all;
        _loading = false;
        _error = null;
        if (_account == null) _accountId = all.isEmpty ? null : all.first['id'] as int;
      });
      if (_account != null && _account!['status'] == 'connected') {
        _loadLabels();
        _fetch();
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = tr('Could not load your email accounts. Check your internet connection.'); });
    }
  }

  Future<void> _loadLabels() async {
    try {
      final r = await apiClient.get('/email/accounts/$_accountId/labels');
      if (r.statusCode == 200 && mounted) setState(() => _labels = ((jsonDecode(r.body) as Map)['labels'] as List).cast<Map<String, dynamic>>());
    } catch (_) {}
  }

  Future<void> _fetch({bool more = false}) async {
    if (_accountId == null) return;
    final gen = more ? _gen : ++_gen;
    setState(() {
      _listLoading = true;
      if (!more) {
        _messages.clear();
        _next = null;
        _error = null;
      }
    });
    try {
      final q = _search.text.trim();
      final r = await apiClient.get('/email/accounts/$_accountId/messages?limit=25&q=${Uri.encodeQueryComponent(q)}&label=${q.isEmpty ? _label : ''}'
          '${more && _next != null ? '&page_token=${Uri.encodeQueryComponent(_next!)}' : ''}');
      if (!mounted || gen != _gen) return;
      if (r.statusCode != 200) {
        setState(() => _error = errorText(r));
        return;
      }
      final d = jsonDecode(r.body) as Map;
      setState(() {
        _messages.addAll((d['messages'] as List).cast<Map<String, dynamic>>());
        _next = d['next_page_token'] as String?;
      });
    } catch (_) {
      if (mounted && gen == _gen) setState(() => _error = tr('Could not reach the server.'));
    } finally {
      if (mounted && gen == _gen) setState(() => _listLoading = false);
    }
  }

  Future<void> _read(String id) async {
    setState(() { _draft = null; _open = {'subject': tr('Loading…'), 'from': '', 'to': '', 'body': '', 'attachments': [], 'id': id, '_loading': true}; });
    try {
      final r = await apiClient.get('/email/accounts/$_accountId/messages/$id');
      if (!mounted) return;
      setState(() => _open = r.statusCode == 200 ? jsonDecode(r.body) as Map<String, dynamic> : {'subject': tr('Could not open this email'), 'from': '', 'to': '', 'body': errorText(r), 'attachments': [], 'id': id, '_failed': true});
    } catch (_) {
      if (mounted) setState(() => _open = {'subject': tr('Could not open this email'), 'from': '', 'to': '', 'body': tr('Could not reach the server.'), 'attachments': [], 'id': id, '_failed': true});
    }
  }

  Future<void> _connect() async {
    try {
      final r = await apiClient.get('/gmail/connect');
      if (r.statusCode != 200) {
        _snack(errorText(r));
        return;
      }
      _connecting = true;
      if (!await launchUrl(Uri.parse((jsonDecode(r.body) as Map)['auth_url'] as String), mode: LaunchMode.externalApplication)) {
        _connecting = false;
        _snack(tr('Could not open the browser for Google sign-in.'));
      }
    } catch (_) {
      _snack(tr('Could not reach the server.'));
    }
  }

  Future<void> _disconnect() async {
    final a = _account;
    if (a == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Disconnect this account?')),
        content: Text(trf('NeuroDesk will stop reading and sending as {e} and ask Google to revoke its access.', {'e': '${a['email']}'})),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))), TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Disconnect')))],
      ),
    );
    if (ok != true) return;
    final r = await apiClient.delete('/gmail/accounts/${a['id']}');
    if (r.statusCode != 200) _snack(errorText(r));
    setState(() { _accountId = null; _messages.clear(); _open = null; _draft = null; _labels = []; });
    _loadAccounts();
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _startReply({bool all = false, bool forward = false}) async {
    final m = _open;
    if (m == null || m['_loading'] == true || m['_failed'] == true) return;
    String? to;
    if (forward) {
      final c = TextEditingController();
      to = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(tr('Forward to')),
          content: TextField(controller: c, autofocus: true, decoration: InputDecoration(hintText: tr('name@example.com'))),
          actions: [TextButton(onPressed: () => Navigator.pop(d), child: Text(tr('Cancel'))), TextButton(onPressed: () => Navigator.pop(d, c.text), child: Text(tr('Continue')))],
        ),
      );
      if (to == null || to.trim().isEmpty) return;
    }
    final r = forward
        ? await apiClient.post('/email/messages/${m['id']}/forward', body: {'email_account_id': _accountId, 'to': to})
        : await apiClient.post('/email/messages/${m['id']}/reply', body: {'email_account_id': _accountId, 'reply_all': all});
    if (r.statusCode != 200) {
      _snack(errorText(r));
      return;
    }
    setState(() { _draft = jsonDecode(r.body) as Map<String, dynamic>; _open = null; });
  }

  Future<void> _summarise() async {
    final a = _account;
    if (a == null) return;
    await showDialog<void>(context: context, builder: (_) => _SummaryDialog(accountId: a['id'] as int, labels: _labels));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final a = _account;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(12)), child: Icon(Icons.alternate_email_rounded, color: AppTheme.accent)),
          const SizedBox(width: 14),
          Text(tr('Email Workspace'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
          const SizedBox(width: 24),
          if (_accounts.isNotEmpty)
            DropdownButton<int>(
              value: _accountId,
              underline: const SizedBox.shrink(),
              items: [for (final x in _accounts) DropdownMenuItem(value: x['id'] as int, child: Text('${x['email']}'))],
              onChanged: (v) {
                setState(() { _accountId = v; _open = null; _draft = null; _labels = []; _label = 'INBOX'; _search.clear(); });
                _loadLabels();
                _fetch();
              },
            ),
          const SizedBox(width: 16),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.end, children: [
                if (a != null && accountCanSend(a)) FilledButton.icon(icon: const Icon(Icons.edit_rounded, size: 18), label: Text(tr('Compose')), onPressed: () => setState(() { _draft = {}; _open = null; })),
                if (a != null) OutlinedButton.icon(icon: const Icon(Icons.auto_awesome_rounded, size: 18), label: Text(tr('AI Email Summary')), onPressed: a['status'] == 'connected' ? _summarise : null),
                OutlinedButton.icon(icon: const Icon(Icons.add_rounded, size: 18), label: Text(tr('Connect Gmail')), onPressed: _connect),
                if (a != null) IconButton(tooltip: tr('Disconnect this account'), icon: const Icon(Icons.link_off_rounded), onPressed: _disconnect),
              ]),
            ),
          ),
        ]),
        if (a != null && (a['status'] != 'connected' || !accountCanSend(a)))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              Icon(Icons.warning_amber_rounded, size: 18, color: AppTheme.warningYellow),
              const SizedBox(width: 8),
              Expanded(child: Text(a['status'] != 'connected' ? tr('This account needs to be connected again.') : tr('This account was connected without permission to send. Connect it again to compose, reply and forward.'), style: TextStyle(color: AppTheme.textLight))),
              TextButton(onPressed: _connect, child: Text(tr('Reconnect'))),
            ]),
          ),
        const SizedBox(height: 16),
        if (_accounts.isEmpty)
          Expanded(
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(tr('No Gmail account is connected.'), style: TextStyle(fontSize: 16, color: AppTheme.textDark)),
                const SizedBox(height: 6),
                SizedBox(width: 420, child: Text(tr('Connect one with Google sign-in. NeuroDesk never sees your password, and the same account reads, summarises and sends.'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight))),
                if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: AppTheme.errorRed))),
                const SizedBox(height: 16),
                FilledButton.icon(icon: const Icon(Icons.add_rounded), label: Text(tr('Connect Gmail')), onPressed: _connect),
              ]),
            ),
          )
        else
          Expanded(
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 380, child: _list()),
              const SizedBox(width: 16),
              Expanded(child: _draft != null ? _Composer(key: ValueKey(_draft!['id'] ?? 'new${_draft.hashCode}'), accounts: _accounts, accountId: _accountId, draft: _draft!, onClose: () => setState(() => _draft = null)) : _reader()),
            ]),
          ),
      ]),
    );
  }

  Widget _list() => Container(
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey)),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: TextField(
              controller: _search,
              onSubmitted: (_) => _fetch(),
              decoration: InputDecoration(isDense: true, hintText: tr('Search mail (from:ali is:unread)'), prefixIcon: const Icon(Icons.search_rounded, size: 20)),
            ),
          ),
          if (_labels.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
                for (final l in _labels)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(label: Text(l['name'] as String), selected: _label == l['id'] && _search.text.trim().isEmpty, onSelected: (_) { _search.clear(); setState(() => _label = l['id'] as String); _fetch(); }),
                  ),
              ]),
            ),
          const Divider(height: 1),
          Expanded(
            child: Material(type: MaterialType.transparency, child: _error != null && _messages.isEmpty
                ? Center(child: Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: TextStyle(color: AppTheme.errorRed), textAlign: TextAlign.center)))
                : _messages.isEmpty && !_listLoading
                    ? Center(child: Text(tr('No emails here.'), style: TextStyle(color: AppTheme.textLight)))
                    : ListView.builder(
                        itemCount: _messages.length + 1,
                        itemBuilder: (_, i) {
                          if (i == _messages.length) {
                            if (_listLoading) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
                            return _next == null ? const SizedBox.shrink() : TextButton(onPressed: () => _fetch(more: true), child: Text(tr('Load more')));
                          }
                          final m = _messages[i];
                          final unread = m['unread'] == true;
                          return ListTile(
                            selected: _open?['id'] == m['id'],
                            dense: true,
                            title: Text(_senderName('${m['from']}'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: unread ? FontWeight.w800 : FontWeight.w500)),
                            subtitle: Text('${m['subject']}\n${m['snippet']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                            isThreeLine: true,
                            trailing: Text(_when(m['received_at'] as String?), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
                            onTap: () => _read(m['id'] as String),
                          );
                        },
                      )),
          ),
        ]),
      );

  Widget _reader() {
    final m = _open;
    final can = _account != null && accountCanSend(_account!);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey)),
      child: m == null
          ? Center(child: Text(tr('Select an email to read it, or choose Compose.'), style: TextStyle(color: AppTheme.textLight)))
          : SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${m['subject']}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
                const SizedBox(height: 8),
                Text('${tr('From')}: ${m['from']}', style: TextStyle(color: AppTheme.textDark)),
                Text('${tr('To')}: ${m['to']}', style: TextStyle(color: AppTheme.textLight)),
                if ((m['cc'] as String?)?.isNotEmpty == true) Text('Cc: ${m['cc']}', style: TextStyle(color: AppTheme.textLight)),
                Text(_when(m['received_at'] as String?), style: TextStyle(color: AppTheme.textLight)),
                const Divider(height: 28),
                SelectableText('${m['body']}', style: TextStyle(height: 1.45, color: AppTheme.textDark)),
                if ((m['attachments'] as List).isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Wrap(spacing: 8, children: [for (final x in (m['attachments'] as List)) Chip(avatar: const Icon(Icons.attach_file_rounded, size: 16), label: Text('${(x as Map)['name']}'))]),
                ],
                const SizedBox(height: 20),
                if (m['_loading'] != true && m['_failed'] != true)
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.icon(icon: const Icon(Icons.reply_rounded, size: 18), label: Text(tr('Reply')), onPressed: can ? () => _startReply() : null),
                    OutlinedButton.icon(icon: const Icon(Icons.reply_all_rounded, size: 18), label: Text(tr('Reply all')), onPressed: can ? () => _startReply(all: true) : null),
                    OutlinedButton.icon(icon: const Icon(Icons.forward_rounded, size: 18), label: Text(tr('Forward')), onPressed: can ? () => _startReply(forward: true) : null),
                  ]),
              ]),
            ),
    );
  }
}

// ------------------------------------------------------------------ composer pane

class _Composer extends StatefulWidget {
  const _Composer({super.key, required this.accounts, required this.accountId, required this.draft, required this.onClose});
  final List<Map<String, dynamic>> accounts;
  final int? accountId;
  final Map<String, dynamic> draft; // {} for a blank email, or a server draft (reply / forward)
  final VoidCallback onClose;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _to = TextEditingController();
  final _cc = TextEditingController();
  final _bcc = TextEditingController();
  final _subject = TextEditingController();
  final _body = TextEditingController();
  final List<Map<String, dynamic>> _files = [];
  int? _accountId;
  int? _draftId;
  int _version = 0;
  bool _showCc = false;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  Map<String, dynamic>? get _account => widget.accounts.where((a) => a['id'] == _accountId).firstOrNull;

  @override
  void initState() {
    super.initState();
    final d = widget.draft;
    _accountId = d['email_account_id'] as int? ?? widget.accountId;
    if (d['id'] != null) {
      _draftId = d['id'] as int;
      _version = d['version'] as int? ?? 1;
      _to.text = ((d['to'] as List?) ?? []).join(', ');
      _cc.text = ((d['cc'] as List?) ?? []).join(', ');
      _bcc.text = ((d['bcc'] as List?) ?? []).join(', ');
      _showCc = _cc.text.isNotEmpty || _bcc.text.isNotEmpty;
      _subject.text = d['subject'] as String? ?? '';
      _body.text = d['body'] as String? ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in [_to, _cc, _bcc, _subject, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _split(String s) => s.split(RegExp(r'[;,]')).map((x) => x.trim()).where((x) => x.isNotEmpty).toList();

  Map<String, dynamic> _payload() => {
        'email_account_id': _accountId,
        'to': _split(_to.text),
        'cc': _split(_cc.text),
        'bcc': _split(_bcc.text),
        'subject': _subject.text.trim(),
        'body': _body.text,
        'attachment_ids': [for (final f in _files) f['id']],
      };

  Future<bool> _save() async {
    try {
      final r = _draftId == null ? await apiClient.post('/email/drafts', body: _payload()) : await apiClient.patch('/email/drafts/$_draftId', body: _payload());
      if (r.statusCode != 200) {
        setState(() => _error = errorText(r));
        return false;
      }
      final d = jsonDecode(r.body) as Map<String, dynamic>;
      setState(() { _draftId = d['id'] as int; _version = d['version'] as int; _error = null; });
      return true;
    } catch (_) {
      setState(() => _error = tr('Could not reach the server.'));
      return false;
    }
  }

  Future<void> _attach() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    setState(() => _busy = true);
    try {
      for (final f in picked) {
        if (f.path == null) continue;
        if (_files.length >= 5) { _error = tr('At most 5 attachments.'); break; }
        final r = await apiClient.postFile('/files/upload', File(f.path!));
        if (r.statusCode != 200) { _error = errorText(r); break; }
        final d = jsonDecode(r.body) as Map;
        _files.add({'id': d['file_id'], 'name': d['name']});
      }
    } catch (_) {
      _error = tr('Could not upload the file.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review() async {
    if (_accountId == null) { setState(() => _error = tr('Choose which account to write from.')); return; }
    setState(() => _busy = true);
    final ok = await _save();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Send this email?')),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('${tr('From')}: ${_account?['email'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('${tr('To')}: ${_split(_to.text).join(', ')}'),
              if (_split(_cc.text).isNotEmpty) Text('Cc: ${_split(_cc.text).join(', ')}'),
              if (_split(_bcc.text).isNotEmpty) Text('Bcc: ${_split(_bcc.text).join(', ')}'),
              Text('${tr('Subject')}: ${_subject.text.trim().isEmpty ? tr('(no subject)') : _subject.text.trim()}'),
              if (_files.isNotEmpty) Text('${tr('Attachments')}: ${_files.map((f) => f['name']).join(', ')}'),
              const Divider(),
              Text(_body.text.length > 800 ? '${_body.text.substring(0, 800)}…' : _body.text),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Edit'))), FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Send')))],
      ),
    );
    if (go == true) await _send();
  }

  Future<void> _send() async {
    setState(() { _busy = true; _error = null; });
    try {
      final r = await apiClient.post('/email/drafts/$_draftId/send', body: {'version': _version, 'approve': true});
      if (!mounted) return;
      if (r.statusCode == 200) {
        setState(() => _result = jsonDecode(r.body) as Map<String, dynamic>);
      } else {
        setState(() => _error = errorText(r)); // an unknown result says to check Sent; nothing is retried
      }
    } catch (_) {
      if (mounted) setState(() => _error = tr('The connection dropped, so I cannot tell if the email went. Check the Sent folder before sending again.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _discard() async {
    if (_draftId != null) {
      try { await apiClient.post('/email/drafts/$_draftId/cancel'); } catch (_) {}
    }
    widget.onClose();
  }

  Future<void> _saveTapped() async {
    final ok = await _save();
    if (ok && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Draft saved.'))));
  }

  @override
  Widget build(BuildContext context) {
    final deco = BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(AppTheme.rLg), border: Border.all(color: AppTheme.borderGrey));
    if (_result != null) {
      final rec = _result!['record'] as Map<String, dynamic>;
      return Container(
        decoration: deco,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(rec['verified'] == true ? Icons.check_circle_rounded : Icons.help_outline_rounded, size: 56, color: rec['verified'] == true ? AppTheme.successGreen : AppTheme.warningYellow),
            const SizedBox(height: 12),
            Text(tr(_result!['message'] as String)),
            const SizedBox(height: 16),
            FilledButton(onPressed: widget.onClose, child: Text(tr('Done'))),
          ]),
        ),
      );
    }
    final senders = widget.accounts.where(accountCanSend).toList();
    final choose = senders.length > 1 && widget.draft['id'] == null;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: deco,
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(tr('New email'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
            const Spacer(),
            IconButton(tooltip: tr('Discard'), icon: const Icon(Icons.delete_outline_rounded), onPressed: _busy ? null : _discard),
          ]),
          const SizedBox(height: 8),
          if (senders.isEmpty)
            Text(tr('No connected account can send mail. Connect Gmail (with permission to send).'), style: TextStyle(color: AppTheme.warningYellow))
          else if (choose)
            DropdownButtonFormField<int>(
              initialValue: _accountId,
              decoration: InputDecoration(labelText: tr('From')),
              items: [for (final a in senders) DropdownMenuItem(value: a['id'] as int, child: Text('${a['email']}'))],
              onChanged: _busy ? null : (v) => setState(() => _accountId = v),
            )
          else
            InputDecorator(decoration: InputDecoration(labelText: tr('From')), child: Text('${_account?['email'] ?? ''}')), // fixed: the connected account's own address
          const SizedBox(height: 12),
          TextField(controller: _to, decoration: InputDecoration(labelText: tr('To'), hintText: tr('name@example.com, another@example.com'), suffixIcon: TextButton(onPressed: () => setState(() => _showCc = !_showCc), child: const Text('Cc/Bcc')))),
          if (_showCc) ...[
            const SizedBox(height: 12),
            TextField(controller: _cc, decoration: const InputDecoration(labelText: 'Cc')),
            const SizedBox(height: 12),
            TextField(controller: _bcc, decoration: const InputDecoration(labelText: 'Bcc')),
          ],
          const SizedBox(height: 12),
          TextField(controller: _subject, decoration: InputDecoration(labelText: tr('Subject'))),
          const SizedBox(height: 12),
          TextField(controller: _body, minLines: 10, maxLines: 22, decoration: InputDecoration(labelText: tr('Message'), alignLabelWithHint: true)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final f in _files) InputChip(avatar: const Icon(Icons.attach_file_rounded, size: 16), label: Text('${f['name']}'), onDeleted: _busy ? null : () => setState(() => _files.remove(f))),
            ActionChip(avatar: const Icon(Icons.add_rounded, size: 18), label: Text(tr('Attach file')), onPressed: _busy ? null : _attach),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: AppTheme.errorRed))),
          const SizedBox(height: 16),
          Row(children: [
            FilledButton.icon(icon: const Icon(Icons.send_rounded, size: 18), label: Text(tr('Review and send')), onPressed: _busy || senders.isEmpty ? null : _review),
            const SizedBox(width: 12),
            TextButton(onPressed: _busy ? null : _saveTapped, child: Text(tr('Save draft'))),
            if (_busy) const Padding(padding: EdgeInsets.only(left: 12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
          ]),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ AI Email Summary

class _SummaryDialog extends StatefulWidget {
  const _SummaryDialog({required this.accountId, required this.labels});
  final int accountId;
  final List<Map<String, dynamic>> labels;

  @override
  State<_SummaryDialog> createState() => _SummaryDialogState();
}

class _SummaryDialogState extends State<_SummaryDialog> {
  String _strategy = 'today';
  String _label = '';
  bool _unread = false;
  bool _important = false;
  final _sender = TextEditingController();
  final _keyword = TextEditingController();
  bool _running = false;
  String? _stage;
  String? _error;
  String? _markdown;

  @override
  void dispose() {
    _sender.dispose();
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() { _running = true; _error = null; _markdown = null; _stage = 'starting'; });
    try {
      final started = await apiClient.post('/email/summarize', body: {
        'account_ids': [widget.accountId],
        'strategy': _strategy,
        'filters': {'unread': _unread, 'important': _important, 'sender': _sender.text.trim(), 'keyword': _keyword.text.trim(), 'label': _label},
        'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      });
      if (started.statusCode != 200) throw errorText(started);
      final id = (jsonDecode(started.body) as Map)['id'] as int;
      for (var i = 0; i < 90 && mounted; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        final r = await apiClient.get('/email/digest-executions/$id');
        final e = jsonDecode(r.body) as Map<String, dynamic>;
        if (mounted) setState(() => _stage = e['stage'] as String?);
        if (e['status'] == 'queued' || e['status'] == 'running') continue;
        if (e['status'] == 'failed') {
          if (mounted) setState(() => _error = e['error_message'] as String? ?? e['error_code'] as String?);
        } else if (e['conversation_id'] != null && e['summary_message_id'] != null) {
          final msgs = await apiClient.get('/conversations/${e['conversation_id']}/messages?limit=10');
          final list = ((jsonDecode(msgs.body) as Map)['messages'] as List).cast<Map<String, dynamic>>();
          final mine = list.where((m) => m['id'] == e['summary_message_id']);
          if (mounted && mine.isNotEmpty) setState(() => _markdown = mine.first['content'] as String?);
        }
        break;
      }
    } catch (e) {
      if (mounted) setState(() => _error = e is String ? e : tr('Could not reach the server.'));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('AI Email Summary')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _strategy,
                  decoration: InputDecoration(labelText: tr('Period')),
                  items: [for (final s in _periods.entries) DropdownMenuItem(value: s.key, child: Text(tr(s.value)))],
                  onChanged: _running ? null : (v) => setState(() => _strategy = v ?? _strategy),
                ),
              ),
              const SizedBox(width: 12),
              if (widget.labels.isNotEmpty)
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _label,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: tr('Folder / label')),
                    items: [DropdownMenuItem(value: '', child: Text(tr('Any folder'))), for (final l in widget.labels) DropdownMenuItem(value: l['name'] as String, child: Text(l['name'] as String))],
                    onChanged: _running ? null : (v) => setState(() => _label = v ?? ''),
                  ),
                ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              FilterChip(label: Text(tr('Unread only')), selected: _unread, onSelected: _running ? null : (v) => setState(() => _unread = v)),
              FilterChip(label: Text(tr('Important only')), selected: _important, onSelected: _running ? null : (v) => setState(() => _important = v)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: TextField(controller: _sender, decoration: InputDecoration(labelText: tr('From (optional)')))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _keyword, decoration: InputDecoration(labelText: tr('Keyword (optional)')))),
            ]),
            const SizedBox(height: 14),
            FilledButton.icon(icon: const Icon(Icons.auto_awesome_rounded, size: 18), label: Text(_running ? tr('Summarising…') : tr('Generate summary')), onPressed: _running ? null : _run),
            if (_running) Padding(padding: const EdgeInsets.only(top: 10), child: Text(trf('Working: {s}', {'s': _stage ?? ''}), style: TextStyle(color: AppTheme.textLight))),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: AppTheme.errorRed))),
            if (_markdown != null) ...[
              const SizedBox(height: 14),
              ChatMarkdown(_markdown!, color: AppTheme.textDark, copyLabel: tr('Copy'), copiedLabel: tr('Copied')),
              const SizedBox(height: 6),
              Text(tr('This summary is also saved in your "Email Summaries" chat.'), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
            ],
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
    );
  }
}
