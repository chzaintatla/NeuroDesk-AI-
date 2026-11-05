import 'dart:convert';
import 'form_screen.dart';
import '../../core/widgets/approval_card.dart';
import 'package:neurodesk_desktop/core/network/task_origin.dart';
import 'dart:io' show SocketException;
import '../../core/config/agent_key.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/theme.dart';
import '../../core/i18n.dart';
import '../agent/services/python_agent_launcher.dart';

/// Talks to the NeuroDesk agent on this PC, which relays to the NeuroDesk extension in the chosen browser profile.
class BrowserAgent {
  BrowserAgent(this._launcher, {http.Client? client}) : _client = client ?? http.Client();
  static const _url = 'http://127.0.0.1:8002/browser/op';
  final PythonAgentLauncher? _launcher;
  final http.Client _client;

  Future<Map<String, dynamic>> op(String op, {String? installId, Map<String, dynamic> args = const {}}) async {
    Future<http.Response> send() => _client
        .post(Uri.parse(_url), headers: AgentKey.headers({'Content-Type': 'application/json'}),
            body: jsonEncode({'op': op, 'install_id': installId, 'args': args}))
        .timeout(const Duration(minutes: 3));
    http.Response res;
    try {
      res = await send();
    } on SocketException {
      if (_launcher == null || !await _launcher.ensureRunning()) {
        return {'ok': false, 'code': 'agent_unavailable', 'error': tr('The NeuroDesk agent on this PC is not running. Start it from Settings → Agent.')};
      }
      res = await send();
    } on http.ClientException {
      if (_launcher == null || !await _launcher.ensureRunning()) {
        return {'ok': false, 'code': 'agent_unavailable', 'error': tr('The NeuroDesk agent on this PC is not running. Start it from Settings → Agent.')};
      }
      res = await send();
    }
    if (res.statusCode != 200) return {'ok': false, 'error': 'Agent error ${res.statusCode}'};
    return (jsonDecode(res.body) as Map).cast<String, dynamic>();
  }
}

final browserAgentProvider = Provider<BrowserAgent>((ref) => BrowserAgent(ref.read(pythonAgentLauncherProvider)));

/// Browser Automation: choose a browser profile that has the NeuroDesk extension, then drive it with separate controls
/// for pages (back / forward / reload), tabs (new / list / close) and the window (minimize / maximize-restore / full
/// screen / close). Each control is its own action; closing a tab never closes the window. The same browser can be
/// driven from the chat on any device.
class BrowserScreen extends ConsumerStatefulWidget {
  const BrowserScreen({super.key, this.formApi});

  /// The server calls of the "Fill a form" tab (tests give it a fake one).
  final FormApi? formApi;

  @override
  ConsumerState<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends ConsumerState<BrowserScreen> with TaskOriginScreen<BrowserScreen> {
  @override
  String get originSurface => 'browser_automation';
  @override
  String get originRoute => '/browser';

  static const _prefKey = 'browser_install_id';
  List<Map<String, dynamic>> _browsers = [];
  String? _installId;
  String? _label;
  Map<String, dynamic>? _page; // url, title, tab_id, window_id
  Map<String, dynamic>? _window; // state, tab_count
  String? _preFullscreen;
  List<Map<String, dynamic>> _tabs = [];
  List<Map<String, dynamic>> _results = [];
  String? _shot; // base64 jpeg, shown here only
  bool _showTabs = false;
  String? _busy;
  String? _error;
  String? _note;
  final _box = TextEditingController();

  BrowserAgent get _agent => ref.read(browserAgentProvider);

  @override
  void initState() {
    super.initState();
    _discover(restore: true);
  }

  @override
  void dispose() {
    _box.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _run(String label, String op, [Map<String, dynamic> args = const {}]) async {
    setState(() {
      _busy = label;
      _error = null;
      _note = null;
    });
    final r = await _agent.op(op, installId: _installId, args: args);
    if (!mounted) return r;
    setState(() {
      _busy = null;
      if (r['ok'] != true && r['code'] != 'unsaved_input') {
        _error = '${r['error'] ?? tr('It did not work.')}';
        if (r['code'] == 'session_unavailable') _error = '$_error\n${tr('Open that browser profile (the extension reconnects by itself), or choose another one.')}';
      }
      final g = r['guard'];
      if (g is Map && g['captcha'] == true) _note = tr('This page shows a CAPTCHA. NeuroDesk does not solve those: complete it in the browser.');
      if (g is Map && g['login'] == true) _note = tr('This page wants you to sign in. Sign in yourself in the browser; NeuroDesk never types passwords.');
    });
    return r;
  }

  Future<void> _discover({bool restore = false}) async {
    final r = await _run(tr('Looking for browsers…'), 'discover');
    if (r['ok'] != true) return;
    final browsers = ((r['browsers'] as List?) ?? []).cast<Map>().map((b) => b.cast<String, dynamic>()).toList();
    setState(() => _browsers = browsers);
    if (restore) {
      final saved = (await SharedPreferences.getInstance()).getString(_prefKey);
      final p = _profiles().where((p) => p['install_id'] == saved && p['connected'] == true).firstOrNull;
      if (p != null) await _connect(p);
    }
  }

  List<Map<String, dynamic>> _profiles() => [
        for (final b in _browsers)
          for (final p in ((b['profiles'] as List?) ?? []).cast<Map>())
            {...p.cast<String, dynamic>(), 'browser_name': b['name'], 'browser_key': b['key']},
      ];

  Future<void> _connect(Map<String, dynamic> p) async {
    if (p['connected'] != true) {
      final r = await _run(tr('Opening the browser…'), 'launch', {'browser': p['browser_key'], 'profile_id': p['id']});
      if (r['ok'] == true) {
        setState(() => _note = tr('Opened. Install the NeuroDesk Browser Agent extension in this profile (Settings → Browser email) to automate it, then press Refresh.'));
      }
      return;
    }
    _installId = p['install_id'] as String;
    _label = '${(p['browser_name'] as String).split(' ').last} · ${p['name']}${p['email'] != null ? ' (${p['email']})' : ''}';
    (await SharedPreferences.getInstance()).setString(_prefKey, _installId!);
    await _state();
  }

  Future<void> _disconnect() async {
    (await SharedPreferences.getInstance()).remove(_prefKey);
    setState(() {
      _installId = null;
      _label = null;
      _page = null;
      _window = null;
      _tabs = [];
      _results = [];
      _shot = null;
    });
  }

  Future<void> _state() async {
    final r = await _run(tr('Reading the browser…'), 'state');
    if (r['ok'] == true) setState(() => _page = r);
    final w = await _agent.op('get_window_state', installId: _installId);
    if (mounted && w['ok'] == true) setState(() => _window = w);
    if (_showTabs) await _listTabs();
  }

  Future<void> _listTabs() async {
    final r = await _run(tr('Reading the tabs…'), 'list_tabs');
    if (r['ok'] == true) setState(() => _tabs = ((r['tabs'] as List?) ?? []).cast<Map>().map((t) => t.cast<String, dynamic>()).toList());
  }

  Future<void> _page_(String label, String op, [Map<String, dynamic> args = const {}]) async {
    final r = await _run(label, op, args);
    if (r['ok'] == true && r['url'] != null) setState(() => _page = r);
    await _state();
  }

  Future<void> _go() async {
    final text = _box.text.trim();
    if (text.isEmpty) return;
    final looksLikeUrl = RegExp(r'^(https?://)?([a-z0-9-]+\.)+[a-z]{2,}(/\S*)?$', caseSensitive: false).hasMatch(text);
    if (looksLikeUrl) {
      await _page_(tr('Opening…'), 'navigate', {'url': text.startsWith('http') ? text : 'https://$text'});
      setState(() => _results = []);
      return;
    }
    final r = await _run(tr('Searching the web…'), 'web_search', {'engine': 'google', 'query': text, 'max': 20});
    if (r['ok'] == true) {
      setState(() => _results = ((r['results'] as List?) ?? []).cast<Map>().map((x) => x.cast<String, dynamic>()).toList());
      if (r['source_engine'] == 'duckduckgo') setState(() => _note = tr('Google asked for a CAPTCHA, so these results are from DuckDuckGo.'));
    }
    await _state();
  }

  Future<void> _closeTab(int tabId, {bool force = false}) async {
    final r = await _run(tr('Closing the tab…'), 'close_tab', {'tab_id': tabId, if (force) 'force': true});
    if (r['code'] == 'unsaved_input' && mounted) {
      final ok = await _confirm(tr('Close this tab?'), tr('Text has been typed in this tab and would be lost.'), tr('Close anyway'));
      if (ok) return _closeTab(tabId, force: true);
      return;
    }
    if (r['ok'] == true && r['replacement_tab_id'] != null) setState(() => _note = tr('It was the last tab, so a new tab was opened first to keep the window open.'));
    await _state();
    if (_showTabs) await _listTabs();
  }

  Future<void> _windowAction(String action) async {
    final args = <String, dynamic>{'action': action, if (action == 'exit_fullscreen') 'previous_state': _preFullscreen};
    final r = await _run(tr('Changing the window…'), 'window', args);
    if (r['ok'] == true) {
      setState(() {
        if (action == 'fullscreen') _preFullscreen = r['previous_state'] as String?;
        _window = r;
      });
    }
  }

  Future<void> _closeWindow() async {
    final n = _window?['tab_count'] ?? '?';
    final ok = await _confirm(tr('Close the browser window?'), trf('This closes the whole window with its {n} tab(s). Other windows stay open.', {'n': n}), tr('Close window'));
    if (!ok) return;
    final r = await _run(tr('Closing the window…'), 'close_window', {'window_id': _window?['window_id']});
    if (r['ok'] == true) {
      setState(() {
        _page = null;
        _window = null;
      });
      await _state();
    }
  }

  Future<void> _screenshot() async {
    final r = await _run(tr('Taking a screenshot…'), 'screenshot', {'local_preview': true});
    if (r['ok'] == true && r['image_base64'] != null) setState(() => _shot = r['image_base64'] as String);
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(title), content: Text(body), actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: AppTheme.errorRed), onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ]),
      ) ??
      false;

  bool _forms = false; // the "Fill a form" tab instead of the browser controls

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const PendingApprovalsBanner(surface: 'browser_automation'),
          Text(tr('Browser Automation'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text(tr('Choose a browser profile with the NeuroDesk extension, then control it here or from the chat on any device.'),
              style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(height: 12),
          // Browser Automation also fills web forms: same browser profiles, same review-then-approve rule
          SegmentedButton<bool>(
            key: const Key('browser_mode'),
            segments: [
              ButtonSegment(value: false, icon: const Icon(Icons.language), label: Text(tr('Browser'))),
              ButtonSegment(value: true, icon: const Icon(Icons.assignment_outlined), label: Text(tr('Fill a form'))),
            ],
            selected: {_forms},
            onSelectionChanged: (v) => setState(() => _forms = v.first),
          ),
          const SizedBox(height: 12),
          if (_forms) Expanded(child: FormScreen(embedded: true, api: widget.formApi)) else if (_installId == null) Expanded(child: _chooser()) else ...[
            _status(),
            const SizedBox(height: 8),
            _toolbar(),
            const SizedBox(height: 8),
            _addressBar(),
            if (_busy != null) _line(Row(children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Text(_busy!, style: TextStyle(color: AppTheme.textLight)),
            ])),
            if (_error != null) _line(Text(_error!, style: const TextStyle(color: AppTheme.errorRed))),
            if (_note != null) _line(Text(_note!, style: const TextStyle(color: AppTheme.warningYellow))),
            const SizedBox(height: 8),
            Expanded(child: _content()),
          ],
        ]),
      ),
    );
  }

  Widget _line(Widget w) => Padding(padding: const EdgeInsets.only(top: 8), child: w);

  Widget _chooser() {
    final profiles = _profiles();
    return Container(
      decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
      child: ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          Expanded(child: Text(tr('Browsers and profiles on this PC'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
          IconButton(tooltip: tr('Refresh'), icon: const Icon(Icons.refresh), onPressed: _busy != null ? null : () => _discover()),
        ]),
        if (_busy != null) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_error!, style: const TextStyle(color: AppTheme.errorRed))),
        if (_note != null) Padding(padding: const EdgeInsets.all(8), child: Text(_note!, style: TextStyle(color: AppTheme.textLight))),
        for (final b in _browsers) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
            child: Text('${b['name']} — ${b['running'] == true ? tr('running') : tr('installed')}',
                style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
          ),
          if (b['limitation'] != null && b['can_automate'] != true)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('${b['limitation']}', style: TextStyle(color: AppTheme.textLight, fontSize: 12))),
          for (final p in profiles.where((p) => p['browser_key'] == b['key']))
            ListTile(
              leading: Icon(p['connected'] == true ? Icons.check_circle : Icons.extension_off, color: p['connected'] == true ? AppTheme.successGreen : AppTheme.textLight),
              title: Text('${p['name']}'),
              subtitle: Text(p['email'] != null ? '${p['email']} · ${tr('as the browser reports it')}' : tr('No account shown by the browser')),
              trailing: FilledButton.tonal(
                onPressed: _busy != null ? null : () => _connect(p),
                child: Text(p['connected'] == true ? tr('Use') : tr('Open')),
              ),
            ),
        ],
        if (_browsers.isEmpty && _busy == null && _error == null)
          Padding(padding: const EdgeInsets.all(16), child: Text(tr('No supported browser was found. Install Google Chrome or Microsoft Edge.'))),
      ]),
    );
  }

  Widget _status() {
    final state = _window?['state'];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        const Icon(Icons.public, size: 20, color: AppTheme.successGreen),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${tr('Connected')}: $_label', style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
            Text(_page == null ? tr('No page') : '${_page!['title'] ?? ''} — ${_page!['url'] ?? ''}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
          ]),
        ),
        if (state != null)
          Chip(label: Text('${tr('Window')}: ${tr(state as String)} · ${_window?['tab_count']} ${tr('tabs')}'), visualDensity: VisualDensity.compact),
        const SizedBox(width: 8),
        TextButton.icon(onPressed: _busy != null ? null : () => _disconnect().then((_) => _discover()), icon: const Icon(Icons.swap_horiz), label: Text(tr('Switch'))),
        TextButton.icon(onPressed: _disconnect, icon: const Icon(Icons.link_off), label: Text(tr('Disconnect'))),
      ]),
    );
  }

  Widget _btn(String tip, IconData icon, VoidCallback? onTap, {Key? key}) =>
      IconButton(key: key, tooltip: tip, icon: Icon(icon), onPressed: _busy != null ? null : onTap);

  Widget _group(List<Widget> children) => Container(
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(border: Border.all(color: AppTheme.borderGrey), borderRadius: BorderRadius.circular(10)),
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      );

  Widget _toolbar() {
    final state = _window?['state'];
    final tabId = _page?['tab_id'] as int?;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        _group([
          _btn(tr('Back'), Icons.arrow_back, () => _page_(tr('Going back…'), 'back')),
          _btn(tr('Forward'), Icons.arrow_forward, () => _page_(tr('Going forward…'), 'forward')),
          _btn(tr('Refresh'), Icons.refresh, () => _page_(tr('Reloading…'), 'refresh')),
        ]),
        _group([
          _btn(tr('New tab'), Icons.add, () => _page_(tr('Opening a new tab…'), 'new_tab')),
          _btn(tr('List tabs'), Icons.tab, () async {
            setState(() => _showTabs = !_showTabs);
            if (_showTabs) await _listTabs();
          }, key: const Key('list_tabs')),
          _btn(tr('Close tab (keeps the window open)'), Icons.tab_unselected, tabId == null ? null : () => _closeTab(tabId), key: const Key('close_tab')),
        ]),
        _group([
          _btn(tr('Minimize window'), Icons.minimize, () => _windowAction('minimize'), key: const Key('minimize')),
          state == 'maximized'
              ? _btn(tr('Restore window'), Icons.filter_none, () => _windowAction('restore'), key: const Key('restore'))
              : _btn(tr('Maximize window'), Icons.crop_square, () => _windowAction('maximize'), key: const Key('maximize')),
          state == 'fullscreen'
              ? _btn(tr('Exit full screen'), Icons.fullscreen_exit, () => _windowAction('exit_fullscreen'), key: const Key('exit_fullscreen'))
              : _btn(tr('Full screen'), Icons.fullscreen, () => _windowAction('fullscreen'), key: const Key('fullscreen')),
          _btn(tr('Close window'), Icons.close, _closeWindow, key: const Key('close_window')),
        ]),
        _group([_btn(tr('Screenshot'), Icons.photo_camera_outlined, _screenshot)]),
      ]),
    );
  }

  Widget _addressBar() => TextField(
        controller: _box,
        onSubmitted: (_) => _go(),
        decoration: InputDecoration(
          hintText: tr('Type a web address, or what to search the web for'),
          prefixIcon: const Icon(Icons.search),
          suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _busy != null ? null : _go),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          isDense: true,
        ),
      );

  Widget _content() {
    final panels = <Widget>[
      if (_showTabs) Expanded(child: _panel(tr('Open tabs'), _tabsList())),
      if (_results.isNotEmpty) Expanded(flex: 2, child: _panel(trf('{n} results — as the search page showed them', {'n': _results.length}), _resultsList())),
      if (_shot != null) Expanded(child: _panel(tr('Screenshot'), Image.memory(base64Decode(_shot!), fit: BoxFit.contain))),
    ];
    if (panels.isEmpty) {
      return Center(child: Text(tr('Search the web, open a site, or use the controls above.'), style: TextStyle(color: AppTheme.textLight)));
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: panels);
  }

  Widget _panel(String title, Widget child) => Container(
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.all(12), child: Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
          Divider(height: 1, color: AppTheme.borderGrey),
          Expanded(child: child),
        ]),
      );

  Widget _tabsList() => ListView(children: [
        for (final t in _tabs)
          ListTile(
            dense: true,
            selected: t['active'] == true,
            leading: Icon(t['pinned'] == true ? Icons.push_pin : Icons.tab, size: 18),
            title: Text('${t['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${t['url'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => _page_(tr('Switching tab…'), 'focus_tab', {'tab_id': t['tab_id']}),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              _btn(t['pinned'] == true ? tr('Unpin tab') : tr('Pin tab'), Icons.push_pin_outlined,
                  () => _run(tr('Pinning…'), t['pinned'] == true ? 'unpin_tab' : 'pin_tab', {'tab_id': t['tab_id']}).then((_) => _listTabs())),
              _btn(tr('Close this tab'), Icons.close, () => _closeTab(t['tab_id'] as int)),
            ]),
          ),
      ]);

  Widget _resultsList() => ListView.separated(
        itemCount: _results.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.borderGrey),
        itemBuilder: (_, i) {
          final r = _results[i];
          return ListTile(
            leading: CircleAvatar(radius: 13, child: Text('${i + 1}', style: const TextStyle(fontSize: 11))),
            title: Text('${r['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${r['domain']} — ${r['snippet'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
            onTap: () => _page_(tr('Opening…'), 'navigate', {'url': r['url']}),
            trailing: _btn(tr('Open in a new tab'), Icons.open_in_new, () => _page_(tr('Opening…'), 'new_tab', {'url': r['url']})),
          );
        },
      );
}
