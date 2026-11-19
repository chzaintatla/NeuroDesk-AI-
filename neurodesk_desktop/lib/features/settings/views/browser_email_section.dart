import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/config/agent_key.dart';

/// Settings → Browser email: connect the Chrome / Edge profiles whose Gmail NeuroDesk may read and reply to.
/// Everything shown comes from the agent on this PC, which only knows what the extension in each profile reports
/// (the open Gmail tabs, and the address only when Gmail shows it). Nothing here is assumed or made up.
class BrowserEmailSection extends StatefulWidget {
  const BrowserEmailSection({super.key});

  @override
  State<BrowserEmailSection> createState() => _BrowserEmailSectionState();
}

class _BrowserEmailSectionState extends State<BrowserEmailSection> {
  static const _agent = 'http://127.0.0.1:8002';
  String? _code;
  List<Map<String, dynamic>>? _profiles;
  String? _error;
  bool _loading = false;

  String get _extensionFolder {
    final exe = File(Platform.resolvedExecutable).parent.path;
    return '$exe${Platform.pathSeparator}browser_extension';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool renew = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final code = await http.get(Uri.parse('$_agent/mail/pair-code?renew=$renew'), headers: AgentKey.headers()).timeout(const Duration(seconds: 5));
      final sessions = await http.get(Uri.parse('$_agent/mail/sessions'), headers: AgentKey.headers()).timeout(const Duration(seconds: 30));
      if (!mounted) return;
      setState(() {
        _code = (jsonDecode(code.body) as Map)['code'] as String?;
        _profiles = ((jsonDecode(sessions.body) as Map)['profiles'] as List).cast<Map<String, dynamic>>();
      });
    } catch (e) {
      if (mounted) setState(() => _error = tr('The NeuroDesk agent on this PC is not running, so browsers cannot be connected. Start it from Settings → Agent.'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _step(String n, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(radius: 11, backgroundColor: AppTheme.primaryBlue, child: Text(n, style: const TextStyle(color: Colors.white, fontSize: 12))),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: AppTheme.textDark))),
        ]),
      );

  Widget _profile(Map<String, dynamic> p) {
    final connected = p['connected'] == true;
    final accounts = ((p['accounts'] as List?) ?? const []).cast<Map<String, dynamic>>();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.circle, size: 10, color: connected ? AppTheme.successGreen : AppTheme.errorRed),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${p['browser']} · ${(p['profile_label'] as String?)?.isNotEmpty == true ? p['profile_label'] : tr('unnamed profile')}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
            ),
            Text(tr(connected ? 'Connected' : 'Not answering'), style: TextStyle(fontSize: 12, color: connected ? AppTheme.successGreen : AppTheme.errorRed)),
          ]),
          const SizedBox(height: 8),
          if (!connected) Text('${p['error'] ?? ''}', style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
          if (connected && accounts.isEmpty)
            Text(tr('No Gmail tab is open in this profile. Open mail.google.com there.'), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
          for (final a in accounts)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                Icon(a['verified'] == true ? Icons.verified_outlined : Icons.help_outline, size: 16,
                    color: a['verified'] == true ? AppTheme.successGreen : AppTheme.warningYellow),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    a['verified'] == true
                        ? '${a['email']}  (${trf('account {n}', {'n': '${a['account_index']}'})})'
                        : trf('Gmail account {n}: address not shown on the page (unverified) — "{title}"', {'n': '${a['account_index']}', 'title': '${a['tab_title']}'}),
                    style: TextStyle(fontSize: 13, color: AppTheme.textDark),
                  ),
                ),
              ]),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr('Browser email'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
      const SizedBox(height: 4),
      Text(tr('Let NeuroDesk read and reply to the Gmail accounts already open in your Chrome or Edge profiles, when you ask it to in a chat. '
          'No Google Cloud setup. NeuroDesk never reads your cookies or passwords: the extension only uses what Gmail shows on the page.'),
          style: TextStyle(color: AppTheme.textLight, fontSize: 13)),
      const SizedBox(height: 20),
      Text(tr('Connect a browser profile'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
      const SizedBox(height: 10),
      _step('1', tr('In that profile, open chrome://extensions (Edge: edge://extensions) and turn on Developer mode.')),
      _step('2', trf('Click "Load unpacked" and choose this folder: {path}', {'path': _extensionFolder})),
      _step('3', tr('Click the NeuroDesk icon in the toolbar, enter the pairing code below, and give the profile a name (e.g. Work).')),
      _step('4', tr('Open Gmail in that profile. Repeat for each profile you want to use.')),
      const SizedBox(height: 10),
      Row(children: [
        Text(tr('Pairing code:'), style: TextStyle(color: AppTheme.textDark)),
        const SizedBox(width: 10),
        SelectableText(_code ?? '—', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: 3, color: AppTheme.textDark)),
        IconButton(
          tooltip: tr('Copy'),
          icon: const Icon(Icons.copy, size: 18),
          onPressed: _code == null ? null : () => Clipboard.setData(ClipboardData(text: _code!)),
        ),
        TextButton(onPressed: _loading ? null : () => _load(renew: true), child: Text(tr('New code'))),
      ]),
      Text(tr('A new code is needed only if someone else may have seen this one; connected profiles then need it once.'),
          style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
      const SizedBox(height: 24),
      Row(children: [
        Expanded(child: Text(tr('Connected profiles'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
        TextButton.icon(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh, size: 18), label: Text(tr('Check again'))),
      ]),
      const SizedBox(height: 8),
      if (_loading) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
      if (_error != null) Text(_error!, style: const TextStyle(color: AppTheme.errorRed)),
      if (!_loading && _error == null && (_profiles ?? const []).isEmpty)
        Text(tr('No browser profile is connected yet.'), style: TextStyle(color: AppTheme.textLight)),
      for (final p in _profiles ?? const <Map<String, dynamic>>[]) _profile(p),
      const SizedBox(height: 12),
      Text(tr('In a chat, ask for example "summarise yesterday\'s emails". If more than one account is open, NeuroDesk asks which one to use, '
          'and remembers it for that chat. Replies are shown to you first and sent only when you say so.'),
          style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
    ]);
  }
}
