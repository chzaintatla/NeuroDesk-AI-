import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart' show StatusKind, showStatusSnackBar;
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;
import 'package:neurodesk/features/tools/views/email_digest_ui.dart' show EmailSummaryScreen;
import 'package:url_launcher/url_launcher.dart';

/// Email Workspace: the connected Google accounts, an inbox with search and folders, the composer, reply and forward.
/// Everything talks to /email/* and /gmail/* on the server. The account chosen here is the one that reads AND sends:
/// the composer's From is that account's own address and cannot be typed.

bool accountCanSend(Map<String, dynamic> a) =>
    a['kind'] == 'gmail_oauth' && a['status'] == 'connected' && ((a['scopes'] as List?) ?? []).contains('gmail.send');

String _when(String? iso) {
  if (iso == null) return '';
  final d = DateTime.parse(iso).toLocal();
  final now = DateTime.now();
  return d.year == now.year && d.month == now.month && d.day == now.day ? DateFormat('HH:mm').format(d) : DateFormat('d MMM').format(d);
}

String _senderName(String from) => from.contains('<') ? from.split('<').first.replaceAll('"', '').trim() : from;

// ------------------------------------------------------------------ workspace

class EmailWorkspaceScreen extends StatefulWidget {
  const EmailWorkspaceScreen({super.key});

  @override
  State<EmailWorkspaceScreen> createState() => _EmailWorkspaceScreenState();
}

class _EmailWorkspaceScreenState extends State<EmailWorkspaceScreen> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _sent = [];
  bool _loading = true;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _connecting) {
      _connecting = false;
      _load(); // back from Google's sign-in page: show the new account
    }
  }

  Future<void> _load() async {
    try {
      final r = await apiClient.get('/email/accounts');
      final s = await apiClient.get('/email/send-records?limit=8');
      if (!mounted) return;
      setState(() {
        _accounts = (r.data as List).cast<Map<String, dynamic>>().where((a) => a['kind'] == 'gmail_oauth').toList();
        _sent = (s.data as List).cast<Map<String, dynamic>>();
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = errorMessageOf(e);
        });
      }
    }
  }

  Future<void> _connect() async {
    try {
      final r = await apiClient.get('/gmail/connect');
      final url = Uri.parse((r.data as Map)['auth_url'] as String);
      _connecting = true;
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        _connecting = false;
        if (mounted) showStatusSnackBar(context, tr('Could not open the browser for Google sign-in.'), kind: StatusKind.failed);
      }
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    }
  }

  Future<void> _disconnect(Map<String, dynamic> a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Disconnect this account?')),
        content: Text(trf('NeuroDesk will stop reading and sending as {e} and ask Google to revoke its access.', {'e': '${a['email']}'})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Disconnect'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await apiClient.delete('/gmail/accounts/${a['id']}');
      await _load();
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    }
  }

  void _open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen)).then((_) => _load());

  Widget _accountCard(Map<String, dynamic> a) {
    final can = accountCanSend(a);
    final status = a['status'] as String? ?? '';
    final label = status == 'connected' ? (can ? tr('Connected') : tr('Read only: reconnect to send')) : tr('Reconnect needed');
    final bad = status != 'connected' || !can;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.mail_rounded, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('${a['email']}', style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
            Text(label, style: TextStyle(fontSize: 12, color: bad ? Colors.orange.shade800 : Colors.green.shade700)),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 4, children: [
            OutlinedButton.icon(icon: const Icon(Icons.inbox_rounded, size: 18), label: Text(tr('Inbox')), onPressed: status == 'connected' ? () => _open(EmailInboxScreen(account: a)) : null),
            OutlinedButton.icon(icon: const Icon(Icons.edit_rounded, size: 18), label: Text(tr('Compose')), onPressed: can ? () => _open(EmailComposerScreen(accounts: _accounts, accountId: a['id'] as int)) : null),
            if (bad) OutlinedButton.icon(icon: const Icon(Icons.refresh_rounded, size: 18), label: Text(tr('Reconnect')), onPressed: _connect),
            TextButton(onPressed: () => _disconnect(a), child: Text(tr('Disconnect'))),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canSend = _accounts.where(accountCanSend).toList();
    return NeuroScaffold(
      title: tr('Email Workspace'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 40), children: [
                if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
                SectionTitle('Connected accounts'),
                if (_accounts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(tr('No Gmail account is connected. Connect one with Google sign-in: NeuroDesk never sees your password, and the same account reads, summarises and sends.'),
                        style: TextStyle(color: NeuroColors.muted(context), height: 1.35)),
                  ),
                for (final a in _accounts) _accountCard(a),
                OutlinedButton.icon(icon: const Icon(Icons.add_rounded), label: Text(tr('Connect Gmail')), onPressed: _connect),
                const SizedBox(height: 20),
                Row(children: [
                  Expanded(child: GradientPillButton(label: tr('Compose'), icon: Icons.edit_rounded, expand: true, onTap: canSend.isEmpty ? null : () => _open(EmailComposerScreen(accounts: _accounts))))
                ]),
                const SizedBox(height: 10),
                OutlinedButton.icon(icon: const Icon(Icons.auto_awesome_rounded), label: Text(tr('AI Email Summary')), onPressed: () => _open(const EmailSummaryScreen())),
                const SizedBox(height: 24),
                SectionTitle('Recently sent'),
                if (_sent.isEmpty) Text(tr('Nothing sent from NeuroDesk yet.'), style: TextStyle(color: NeuroColors.muted(context))),
                for (final s in _sent)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(s['status'] == 'sent' ? Icons.check_circle_rounded : Icons.help_outline_rounded, color: s['status'] == 'sent' ? Colors.green : Colors.orange),
                    title: Text((s['subject'] as String?)?.isNotEmpty == true ? s['subject'] as String : tr('(no subject)'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${s['recipient_count']} ${tr('recipient(s)')} · ${_statusText(s)}'),
                  ),
              ]),
            ),
    );
  }
}

String _statusText(Map<String, dynamic> s) => switch (s['status']) {
      'sent' => tr('confirmed in Sent'),
      'unconfirmed' => tr('accepted, not yet confirmed'),
      'unknown' => tr('result unknown: check Sent'),
      'failed' => tr('failed'),
      _ => tr('sending'),
    };

// ------------------------------------------------------------------ inbox

class EmailInboxScreen extends StatefulWidget {
  const EmailInboxScreen({super.key, required this.account});
  final Map<String, dynamic> account;

  @override
  State<EmailInboxScreen> createState() => _EmailInboxScreenState();
}

class _EmailInboxScreenState extends State<EmailInboxScreen> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _labels = [];
  final List<Map<String, dynamic>> _messages = [];
  String _label = 'INBOX';
  String? _next;
  bool _loading = true;
  bool _more = false;
  String? _error;
  int _gen = 0; // a slow answer to an older search never overwrites a newer one

  int get _id => widget.account['id'] as int;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_next != null && !_more && _scroll.position.pixels > _scroll.position.maxScrollExtent - 200) _fetch(more: true);
    });
    apiClient.get('/email/accounts/$_id/labels').then((r) {
      if (mounted) setState(() => _labels = ((r.data as Map)['labels'] as List).cast<Map<String, dynamic>>());
    }).catchError((Object _) {});
    _fetch();
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _fetch({bool more = false}) async {
    final gen = more ? _gen : ++_gen;
    setState(() {
      if (more) {
        _more = true;
      } else {
        _loading = true;
        _error = null;
        _messages.clear();
        _next = null;
      }
    });
    try {
      final q = Uri.encodeQueryComponent(_search.text.trim());
      final r = await apiClient.get('/email/accounts/$_id/messages?limit=20&q=$q&label=${_search.text.trim().isEmpty ? _label : ''}${more && _next != null ? '&page_token=${Uri.encodeQueryComponent(_next!)}' : ''}');
      if (!mounted || gen != _gen) return;
      final d = r.data as Map;
      setState(() {
        _messages.addAll((d['messages'] as List).cast<Map<String, dynamic>>());
        _next = d['next_page_token'] as String?;
      });
    } catch (e) {
      if (mounted && gen == _gen) setState(() => _error = errorMessageOf(e));
    } finally {
      if (mounted && gen == _gen) {
        setState(() {
          _loading = false;
          _more = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeuroScaffold(
      title: '${widget.account['email']}',
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _fetch(),
            decoration: InputDecoration(hintText: tr('Search mail (like Gmail: from:ali is:unread)'), prefixIcon: const Icon(Icons.search_rounded), suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () { _search.clear(); _fetch(); })),
          ),
        ),
        if (_labels.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final l in _labels)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(l['name'] as String), selected: _label == l['id'] && _search.text.trim().isEmpty, onSelected: (_) { _search.clear(); setState(() => _label = l['id'] as String); _fetch(); }),
                ),
            ]),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: Colors.red), textAlign: TextAlign.center)))
                  : _messages.isEmpty
                      ? Center(child: Text(tr('No emails here.'), style: TextStyle(color: NeuroColors.muted(context))))
                      : RefreshIndicator(
                          onRefresh: _fetch,
                          child: ListView.builder(
                            controller: _scroll,
                            itemCount: _messages.length + (_more ? 1 : 0),
                            itemBuilder: (_, i) {
                              if (i >= _messages.length) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                              final m = _messages[i];
                              final unread = m['unread'] == true;
                              return ListTile(
                                title: Text(_senderName('${m['from']}'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: unread ? FontWeight.w800 : FontWeight.w500)),
                                subtitle: Text('${m['subject']}\n${m['snippet']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                                isThreeLine: true,
                                trailing: Text(_when(m['received_at'] as String?), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
                                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EmailReadScreen(account: widget.account, messageId: m['id'] as String))),
                              );
                            },
                          ),
                        ),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ read, reply, forward

class EmailReadScreen extends StatefulWidget {
  const EmailReadScreen({super.key, required this.account, required this.messageId});
  final Map<String, dynamic> account;
  final String messageId;

  @override
  State<EmailReadScreen> createState() => _EmailReadScreenState();
}

class _EmailReadScreenState extends State<EmailReadScreen> {
  Map<String, dynamic>? _m;
  String? _error;
  bool _busy = false;

  int get _id => widget.account['id'] as int;

  @override
  void initState() {
    super.initState();
    apiClient.get('/email/accounts/$_id/messages/${widget.messageId}').then((r) {
      if (mounted) setState(() => _m = r.data as Map<String, dynamic>);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    });
  }

  Future<void> _start(String kind, {bool all = false}) async {
    String? to;
    if (kind == 'forward') {
      to = await _askRecipient();
      if (to == null || to.trim().isEmpty) return;
    }
    setState(() => _busy = true);
    try {
      final r = kind == 'reply'
          ? await apiClient.post('/email/messages/${widget.messageId}/reply', body: {'email_account_id': _id, 'reply_all': all})
          : await apiClient.post('/email/messages/${widget.messageId}/forward', body: {'email_account_id': _id, 'to': to});
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EmailComposerScreen(accounts: [widget.account], accountId: _id, draft: r.data as Map<String, dynamic>)));
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askRecipient() {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('Forward to')),
        content: TextField(controller: c, keyboardType: TextInputType.emailAddress, autofocus: true, decoration: InputDecoration(hintText: tr('name@example.com'))),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: Text(tr('Cancel'))), TextButton(onPressed: () => Navigator.pop(d, c.text), child: Text(tr('Continue')))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _m;
    return NeuroScaffold(
      title: tr('Email'),
      body: _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
          : m == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: const EdgeInsets.all(20), children: [
                  Text('${m['subject']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text('${tr('From')}: ${m['from']}'),
                  Text('${tr('To')}: ${m['to']}', style: TextStyle(color: NeuroColors.muted(context))),
                  if ((m['cc'] as String?)?.isNotEmpty == true) Text('Cc: ${m['cc']}', style: TextStyle(color: NeuroColors.muted(context))),
                  Text(_when(m['received_at'] as String?), style: TextStyle(color: NeuroColors.muted(context))),
                  const Divider(height: 28),
                  SelectableText((m['body'] as String?)?.isNotEmpty == true ? m['body'] as String : '${m['snippet']}', style: const TextStyle(height: 1.4)),
                  if ((m['attachments'] as List).isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Wrap(spacing: 8, children: [for (final a in (m['attachments'] as List)) Chip(avatar: const Icon(Icons.attach_file_rounded, size: 16), label: Text('${(a as Map)['name']}'))]),
                  ],
                  const SizedBox(height: 24),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.icon(icon: const Icon(Icons.reply_rounded), label: Text(tr('Reply')), onPressed: _busy || !accountCanSend(widget.account) ? null : () => _start('reply')),
                    OutlinedButton.icon(icon: const Icon(Icons.reply_all_rounded), label: Text(tr('Reply all')), onPressed: _busy || !accountCanSend(widget.account) ? null : () => _start('reply', all: true)),
                    OutlinedButton.icon(icon: const Icon(Icons.forward_rounded), label: Text(tr('Forward')), onPressed: _busy || !accountCanSend(widget.account) ? null : () => _start('forward')),
                  ]),
                  if (!accountCanSend(widget.account)) Padding(padding: const EdgeInsets.only(top: 8), child: Text(tr('This account was connected without permission to send. Reconnect it to reply.'), style: TextStyle(color: Colors.orange.shade800))),
                ]),
    );
  }
}

// ------------------------------------------------------------------ composer

class EmailComposerScreen extends StatefulWidget {
  const EmailComposerScreen({super.key, required this.accounts, this.accountId, this.draft});
  final List<Map<String, dynamic>> accounts;
  final int? accountId;
  final Map<String, dynamic>? draft; // a reply / forward draft created by the server, or one being edited

  @override
  State<EmailComposerScreen> createState() => _EmailComposerScreenState();
}

class _EmailComposerScreenState extends State<EmailComposerScreen> {
  final _to = TextEditingController();
  final _cc = TextEditingController();
  final _bcc = TextEditingController();
  final _subject = TextEditingController();
  final _body = TextEditingController();
  final List<Map<String, dynamic>> _files = []; // {id, name}
  int? _accountId;
  int? _draftId;
  int _version = 0;
  bool _showCc = false;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  List<Map<String, dynamic>> get _senders => widget.accounts.where(accountCanSend).toList();
  Map<String, dynamic>? get _account => _senders.where((a) => a['id'] == _accountId).firstOrNull;

  @override
  void initState() {
    super.initState();
    final d = widget.draft;
    _accountId = d != null ? d['email_account_id'] as int? : (widget.accountId ?? (_senders.length == 1 ? _senders.first['id'] as int : null));
    if (d != null) {
      _draftId = d['id'] as int?;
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

  /// Stores the draft on the server (From is set there) and remembers its version: a send names that version.
  Future<bool> _save() async {
    if (_accountId == null) {
      setState(() => _error = tr('Choose which account to write from.'));
      return false;
    }
    try {
      final r = _draftId == null ? await apiClient.post('/email/drafts', body: _payload()) : await apiClient.patch('/email/drafts/$_draftId', body: _payload());
      final d = r.data as Map<String, dynamic>;
      setState(() {
        _draftId = d['id'] as int;
        _version = d['version'] as int;
        _error = null;
      });
      return true;
    } catch (e) {
      setState(() => _error = errorMessageOf(e));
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
        if (_files.length >= 5) {
          setState(() => _error = tr('At most 5 attachments.'));
          break;
        }
        final r = await apiClient.postFile('/files/upload', f.path!);
        _files.add({'id': (r.data as Map)['file_id'], 'name': (r.data as Map)['name']});
      }
    } catch (e) {
      _error = errorMessageOf(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review() async {
    setState(() => _busy = true);
    final ok = await _save();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Send this email?')),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('${tr('From')}: ${_account?['email'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('${tr('To')}: ${_split(_to.text).join(', ')}'),
            if (_split(_cc.text).isNotEmpty) Text('Cc: ${_split(_cc.text).join(', ')}'),
            if (_split(_bcc.text).isNotEmpty) Text('Bcc: ${_split(_bcc.text).join(', ')}'),
            Text('${tr('Subject')}: ${_subject.text.trim().isEmpty ? tr('(no subject)') : _subject.text.trim()}'),
            if (_files.isNotEmpty) Text('${tr('Attachments')}: ${_files.map((f) => f['name']).join(', ')}'),
            const Divider(),
            Text(_body.text.length > 600 ? '${_body.text.substring(0, 600)}…' : _body.text),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Edit'))), FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Send')))],
      ),
    );
    if (go == true) await _send();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await apiClient.post('/email/drafts/$_draftId/send', body: {'version': _version, 'approve': true});
      if (mounted) setState(() => _result = r.data as Map<String, dynamic>);
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e)); // e.g. result unknown: the message says to check Sent and nothing is retried
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveTapped() async {
    final ok = await _save();
    if (ok && mounted) showStatusSnackBar(context, tr('Draft saved.'), kind: StatusKind.success);
  }

  Future<void> _discard() async {
    if (_draftId != null) {
      try {
        await apiClient.post('/email/drafts/$_draftId/cancel');
      } catch (_) {}
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    if (_result != null) {
      final rec = _result!['record'] as Map<String, dynamic>;
      return NeuroScaffold(
        title: tr('Email'),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(rec['verified'] == true ? Icons.check_circle_rounded : Icons.help_outline_rounded, size: 56, color: rec['verified'] == true ? Colors.green : Colors.orange),
              const SizedBox(height: 12),
              Text(tr(_result!['message'] as String), textAlign: TextAlign.center),
              const SizedBox(height: 20),
              FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Done'))),
            ]),
          ),
        ),
      );
    }
    final multiple = _senders.length > 1 && widget.draft == null;
    return NeuroScaffold(
      title: tr('New email'),
      actions: [IconButton(tooltip: tr('Discard'), icon: const Icon(Icons.delete_outline_rounded), onPressed: _busy ? null : _discard)],
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 40), children: [
        if (_senders.isEmpty)
          Text(tr('No connected account can send mail. Connect Gmail (with permission to send) in Email Workspace.'), style: TextStyle(color: Colors.orange.shade800))
        else if (multiple)
          DropdownButtonFormField<int>(
            initialValue: _accountId,
            isExpanded: true,
            decoration: InputDecoration(labelText: tr('From')),
            items: [for (final a in _senders) DropdownMenuItem(value: a['id'] as int, child: Text('${a['email']}'))],
            onChanged: _busy ? null : (v) => setState(() => _accountId = v),
          )
        else
          InputDecorator(decoration: InputDecoration(labelText: tr('From')), child: Text('${_account?['email'] ?? ''}')), // fixed: the connected account's own address
        const SizedBox(height: 10),
        TextField(controller: _to, keyboardType: TextInputType.emailAddress, decoration: InputDecoration(labelText: tr('To'), hintText: tr('name@example.com, another@example.com'), suffixIcon: TextButton(onPressed: () => setState(() => _showCc = !_showCc), child: const Text('Cc/Bcc')))),
        if (_showCc) ...[
          const SizedBox(height: 10),
          TextField(controller: _cc, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Cc')),
          const SizedBox(height: 10),
          TextField(controller: _bcc, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Bcc')),
        ],
        const SizedBox(height: 10),
        TextField(controller: _subject, decoration: InputDecoration(labelText: tr('Subject'))),
        const SizedBox(height: 10),
        TextField(controller: _body, minLines: 8, maxLines: 20, decoration: InputDecoration(labelText: tr('Message'), alignLabelWithHint: true)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final f in _files) InputChip(avatar: const Icon(Icons.attach_file_rounded, size: 16), label: Text('${f['name']}'), onDeleted: _busy ? null : () => setState(() => _files.remove(f))),
          ActionChip(avatar: const Icon(Icons.add_rounded, size: 18), label: Text(tr('Attach file')), onPressed: _busy ? null : _attach),
        ]),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 20),
        GradientPillButton(label: tr('Review and send'), icon: Icons.send_rounded, expand: true, loading: _busy, onTap: _busy || _senders.isEmpty ? null : _review),
        const SizedBox(height: 8),
        Center(child: TextButton(onPressed: _busy ? null : _saveTapped, child: Text(tr('Save draft')))),
      ]),
    );
  }
}
