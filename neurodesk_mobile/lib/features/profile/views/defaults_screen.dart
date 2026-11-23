import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;
import 'package:neurodesk/core/i18n.dart';

const _browsers = {'chrome': 'Google Chrome', 'edge': 'Microsoft Edge', 'firefox': 'Firefox', 'brave': 'Brave'};

/// The choices NeuroDesk uses instead of asking: which browser, which profile in each browser, which PC, and
/// whether to send a screenshot after each task. Shared with the desktop app (they are stored on the server).
class DefaultsScreen extends StatefulWidget {
  const DefaultsScreen({super.key});

  @override
  State<DefaultsScreen> createState() => _DefaultsScreenState();
}

class _DefaultsScreenState extends State<DefaultsScreen> {
  Map<String, dynamic>? _prefs;
  List<Map<String, dynamic>> _devices = [];
  String? _error;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([apiClient.get('/preferences'), apiClient.get('/devices/')]);
      if (mounted) {
        setState(() {
          _prefs = Map<String, dynamic>.from(r[0].data as Map);
          _devices = (r[1].data as List).cast<Map<String, dynamic>>();
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    }
  }

  Future<void> _set(String key, String? value) async {
    setState(() => _busy = key);
    try {
      final r = await apiClient.put('/preferences', body: {'key': key, 'value': value});
      if (mounted) setState(() => _prefs = Map<String, dynamic>.from(r.data as Map));
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// One setting: the name and its control on one line (the control is always the same width and sits on the right edge, so every
  /// row lines up), and the explanation under them on its own line, cut with "…" when it is long.
  Widget _row(String title, String subtitle, Widget trailing) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: SoftCard(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5, color: AppTheme.textDark))),
              const SizedBox(width: 12),
              SizedBox(width: 150, height: 40, child: Align(alignment: AlignmentDirectional.centerEnd, child: trailing)),
            ]),
            const SizedBox(height: 2),
            Text(tr(subtitle), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
          ]),
        ),
      );

  Widget _busyOr(String key, Widget child) =>
      _busy == key ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : child;

  @override
  Widget build(BuildContext context) {
    final p = _prefs;
    return SubScreen(
      title: tr('Defaults'),
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Text(tr('Set these and NeuroDesk stops asking which browser, profile or PC to use. Choose "Ask me" to be asked again.'),
                style: TextStyle(color: AppTheme.textLight, height: 1.4)),
            const SizedBox(height: 14),
            if (_error != null)
              Column(children: [Text(tr(_error!), style: TextStyle(color: AppTheme.textLight)), TextButton(onPressed: _load, child: Text(tr('Try again')))]),
            if (p == null && _error == null) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            if (p != null) ...[
              _row('Browser', 'Used for websites, searches and email', _busyOr('preferred_browser', DropdownButton<String?>(
                value: p['preferred_browser'] as String?,
                underline: const SizedBox.shrink(),
                isExpanded: true,
                alignment: AlignmentDirectional.centerEnd,
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text(tr('Ask me'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  for (final b in _browsers.entries) DropdownMenuItem(value: b.key, child: Text(tr(b.value), maxLines: 1, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _set('preferred_browser', v),
              ))),
              for (final b in _browsers.keys)
                if (p['preferred_profile:$b'] != null)
                  _row('${_browsers[b]} profile', '${p['preferred_profile:$b']}', _busyOr('preferred_profile:$b', TextButton(
                    onPressed: () => _set('preferred_profile:$b', null),
                    child: Text(tr('Ask me again')),
                  ))),
              _row('PC', 'Used when you have more than one PC', _busyOr('preferred_device', DropdownButton<String?>(
                value: _devices.any((d) => '${d['id']}' == p['preferred_device']) ? p['preferred_device'] as String? : null,
                underline: const SizedBox.shrink(),
                isExpanded: true,
                alignment: AlignmentDirectional.centerEnd,
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text(tr('Ask me'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  for (final d in _devices) DropdownMenuItem(value: '${d['id']}', child: Text('${d['device_name'] ?? 'PC'}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _set('preferred_device', v),
              ))),
              _row('Screenshot after each task', 'A picture of the result is sent to the chat', _busyOr('auto_screenshot', Switch(
                value: p['auto_screenshot'] != 'off',
                onChanged: (v) => _set('auto_screenshot', v ? 'on' : 'off'),
              ))),
            ],
          ],
        ),
      ),
    );
  }
}
