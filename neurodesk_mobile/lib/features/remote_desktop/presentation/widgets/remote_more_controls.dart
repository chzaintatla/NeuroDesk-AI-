import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/data/remote_repository.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_device.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';

/// Everything that does not fit in the toolbar: zoom, pointer modes, drag lock, monitors, the browser, windows and apps.
Future<void> showRemoteMoreControls(BuildContext context, int deviceId, {required void Function(double factor) onZoom}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _MoreControls(deviceId: deviceId, onZoom: onZoom),
    );

enum _Page { main, browser, windows, apps }

class _MoreControls extends ConsumerStatefulWidget {
  const _MoreControls({required this.deviceId, required this.onZoom});
  final int deviceId;
  final void Function(double) onZoom;

  @override
  ConsumerState<_MoreControls> createState() => _MoreControlsState();
}

class _MoreControlsState extends ConsumerState<_MoreControls> {
  final _address = TextEditingController();
  _Page _page = _Page.main;
  List<RemoteWindow>? _windows;
  List<RemoteApp>? _apps;
  String? _error;
  String _query = '';

  RemoteDesktopController get _c => ref.read(remoteDesktopProvider(widget.deviceId).notifier);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _open(_Page page) async {
    setState(() {
      _page = page;
      _error = null;
      if (page == _Page.windows) _windows = null;
    });
    try {
      if (page == _Page.windows) {
        final found = await _c.windows();
        if (mounted) setState(() => _windows = found);
      } else if (page == _Page.apps && _apps == null) {
        final found = await _c.apps();
        if (mounted) setState(() => _apps = found);
      }
    } on RemoteFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _windowAction(RemoteWindow w, String action) async {
    final (type, data) = switch (action) {
      'half' => (RemoteEvent.windowAction, {'window_id': w.id, 'action': 'resize', 'width': 0.5, 'height': 0.7}),
      'large' => (RemoteEvent.windowAction, {'window_id': w.id, 'action': 'resize', 'width': 0.85, 'height': 0.85}),
      'close' => (RemoteEvent.appClose, {'window_id': w.id}),
      _ when action.startsWith('monitor:') => (RemoteEvent.windowAction, {'window_id': w.id, 'action': 'move', 'monitor': int.parse(action.substring(8))}),
      _ => (RemoteEvent.windowAction, {'window_id': w.id, 'action': action}),
    };
    await _c.act(type, data);
    if (mounted) await _open(_Page.windows);
  }

  List<Widget> _main(RemoteSession s) => [
        Row(children: [
          Expanded(child: Text(tr('Zoom'))),
          IconButton(key: const ValueKey('rd_zoom_out'), tooltip: tr('Zoom out'), onPressed: () => widget.onZoom(1 / 1.4), icon: const Icon(Icons.zoom_out_rounded)),
          IconButton(key: const ValueKey('rd_zoom_in'), tooltip: tr('Zoom in'), onPressed: () => widget.onZoom(1.4), icon: const Icon(Icons.zoom_in_rounded)),
        ]),
        Wrap(spacing: 8, children: [
          for (final p in const [(PointerMode.mouse, 'Mouse'), (PointerMode.touchpad, 'Touchpad'), (PointerMode.scroll, 'Scroll'), (PointerMode.pan, 'Move the view')])
            ChoiceChip(key: ValueKey('rd_pointer_${p.$1.name}'), selected: s.pointer == p.$1, label: Text(tr(p.$2)), onSelected: (_) => _c.setPointer(p.$1)),
        ]),
        SwitchListTile(
          key: const ValueKey('rd_drag_lock'),
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Hold the left button (drag)')),
          value: s.dragLock,
          onChanged: _c.setDragLock,
        ),
        if (s.monitors.length > 1)
          Wrap(spacing: 8, children: [
            for (final m in s.monitors)
              ChoiceChip(
                key: ValueKey('rd_monitor_${m.index}'),
                selected: s.monitor == m.index,
                label: Text('${tr('Screen')} ${m.index + 1} (${m.width}×${m.height})'),
                onSelected: (_) => _c.selectMonitor(m.index),
              ),
          ]),
        for (final item in const [
          (_Page.apps, Icons.apps_rounded, 'Open an app'),
          (_Page.windows, Icons.layers_rounded, 'Windows'),
          (_Page.browser, Icons.language_rounded, 'Browser'),
        ])
          ListTile(
            key: ValueKey('rd_more_${item.$1.name}'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(item.$2),
            title: Text(tr(item.$3)),
            onTap: () => _open(item.$1),
          ),
        ListTile(
          key: const ValueKey('rd_switch_app'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.swap_horiz_rounded),
          title: Text(tr('Switch to the previous app')),
          onTap: () {
            _c.input(RemoteEvent.shortcut(['alt', 'tab']));
            Navigator.pop(context);
          },
        ),
        for (final l in s.limitations) Padding(padding: const EdgeInsets.only(top: 4), child: Text('• ${tr(l)}', style: const TextStyle(fontSize: 11, color: Colors.grey))),
      ];

  List<Widget> _browser() {
    Future<void> go(String action) async {
      if (await _c.act(RemoteEvent.browserAction, {'action': action, 'value': _address.text}) && mounted) Navigator.pop(context);
    }

    return [
      TextField(
        key: const ValueKey('rd_browser_address'),
        controller: _address,
        maxLength: 2000,
        decoration: InputDecoration(counterText: '', hintText: tr('Address or search words')),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        FilledButton(key: const ValueKey('rd_browser_navigate'), onPressed: () => go('navigate'), child: Text(tr('Go'))),
        OutlinedButton(key: const ValueKey('rd_browser_search'), onPressed: () => go('search'), child: Text(tr('Search Google'))),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final a in const [
          ('back', 'Back'), ('forward', 'Forward'), ('refresh', 'Reload'), ('new_tab', 'New tab'), ('close_tab', 'Close tab'), ('reopen_tab', 'Reopen tab'),
          ('previous_tab', 'Previous tab'), ('next_tab', 'Next tab'), ('new_window', 'New window'), ('address_bar', 'Address bar'), ('find', 'Find'),
          ('downloads', 'Downloads'),
        ])
          ActionChip(key: ValueKey('rd_browser_${a.$1}'), label: Text(tr(a.$2)), onPressed: () => _c.act(RemoteEvent.browserAction, {'action': a.$1})),
      ]),
    ];
  }

  List<Widget> _windowList(RemoteSession s) => [
        for (final w in _windows ?? const <RemoteWindow>[])
          ListTile(
            key: ValueKey('rd_window_${w.id}'),
            contentPadding: EdgeInsets.zero,
            selected: w.active,
            title: Text(w.title.isEmpty ? w.process : w.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(w.process, maxLines: 1),
            onTap: () async {
              if (await _c.act(RemoteEvent.windowSwitch, {'window_id': w.id}) && mounted) Navigator.pop(context);
            },
            trailing: PopupMenuButton<String>(
              key: ValueKey('rd_window_menu_${w.id}'),
              onSelected: (a) => _windowAction(w, a),
              itemBuilder: (_) => [
                for (final a in const [('minimize', 'Minimize'), ('maximize', 'Maximize'), ('restore', 'Restore'), ('half', 'Resize: half'), ('large', 'Resize: large'), ('close', 'Close')])
                  PopupMenuItem(value: a.$1, child: Text(tr(a.$2))),
                if (s.monitors.length > 1)
                  for (final m in s.monitors) PopupMenuItem(value: 'monitor:${m.index}', child: Text('${tr('Move to screen')} ${m.index + 1}')),
              ],
            ),
          ),
      ];

  List<Widget> _appList() => [
        TextField(
          key: const ValueKey('rd_app_search'),
          onChanged: (v) => setState(() => _query = v.toLowerCase()),
          decoration: InputDecoration(prefixIcon: const Icon(Icons.search_rounded), hintText: tr('Search')),
        ),
        for (final a in (_apps ?? const <RemoteApp>[]).where((a) => a.name.toLowerCase().contains(_query)).take(200))
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () {
              _c.act(RemoteEvent.appOpen, {'app_id': a.id}); // takes seconds: the screen shows it opening
              Navigator.pop(context);
            },
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(remoteDesktopProvider(widget.deviceId));
    final loading = _error == null && ((_page == _Page.windows && _windows == null) || (_page == _Page.apps && _apps == null));
    final title = switch (_page) { _Page.main => 'More controls', _Page.browser => 'Browser', _Page.windows => 'Windows', _Page.apps => 'Open an app' };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: ListView(key: ValueKey(_page), shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          Row(children: [
            if (_page != _Page.main)
              IconButton(key: const ValueKey('rd_more_back'), onPressed: () => setState(() => _page = _Page.main), icon: const Icon(Icons.arrow_back_rounded)),
            Expanded(child: Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
            IconButton(tooltip: tr('Close'), onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
          ]),
          if (_error != null) Text(tr(_error!), style: const TextStyle(color: Colors.redAccent)),
          if (loading) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          ...switch (_page) { _Page.main => _main(s), _Page.browser => _browser(), _Page.windows => _windowList(s), _Page.apps => _appList() },
        ]),
      ),
    );
  }
}
