import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/animations.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';

/// One section of the sidebar (System, Browser, Email or Files). The actions come from the server
/// catalog, so the desktop and the phone always offer exactly the same tools.
class ActionsScreen extends StatefulWidget {
  final String groupId;
  const ActionsScreen({super.key, required this.groupId});

  @override
  State<ActionsScreen> createState() => _ActionsScreenState();
}

const Map<String, IconData> _icons = {
  'lock': Icons.lock_outline,
  'bedtime': Icons.bedtime_outlined,
  'restart_alt': Icons.restart_alt,
  'power_settings_new': Icons.power_settings_new,
  'cancel': Icons.cancel_outlined,
  'info': Icons.info_outline,
  'screenshot': Icons.screenshot_monitor,
  'volume_up': Icons.volume_up_outlined,
  'volume_down': Icons.volume_down_outlined,
  'volume_off': Icons.volume_off_outlined,
  'language': Icons.language,
  'search': Icons.search,
  'smart_display': Icons.smart_display_outlined,
  'mail': Icons.mail_outline,
  'code': Icons.code,
  'map': Icons.map_outlined,
  'edit': Icons.edit_outlined,
  'markunread_mailbox': Icons.markunread_mailbox_outlined,
  'folder_open': Icons.folder_open,
  'list': Icons.list_alt,
  'find_in_page': Icons.find_in_page_outlined,
  'settings_power': Icons.settings_power,
  'folder': Icons.folder_outlined,
};

class _ActionsScreenState extends State<ActionsScreen> {
  Map<String, dynamic>? _group;
  String? _error;
  bool _loading = true;
  String? _runningId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ActionsScreen old) {
    super.didUpdateWidget(old);
    if (old.groupId != widget.groupId) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await apiClient.get('/actions/catalog').timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) throw Exception('server returned ${res.statusCode}');
      final groups = (jsonDecode(res.body)['groups'] as List).cast<Map<String, dynamic>>();
      final group = groups.firstWhere((g) => g['id'] == widget.groupId, orElse: () => <String, dynamic>{});
      setState(() {
        _group = group.isEmpty ? null : group;
        _error = group.isEmpty ? 'This section is not available.' : null;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load the tools. Check your internet connection.';
        _loading = false;
      });
    }
  }

  Future<void> _run(Map<String, dynamic> action) async {
    final params = (action['params'] as List).cast<Map<String, dynamic>>();
    Map<String, String> values = {};
    if (params.isNotEmpty) {
      final collected = await _askForValues(action, params);
      if (collected == null) return; // cancelled
      values = collected;
    }

    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('device_id');
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, 'This PC is not registered yet. Open the Connection screen first.', kind: StatusKind.failed);
      return;
    }

    setState(() => _runningId = action['id'] as String);
    try {
      final res = await apiClient.post('/actions/run', body: {'device_id': deviceId, 'action': action['id'], 'params': values});
      if (!mounted) return;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        final status = body['status'] as String? ?? 'pending';
        showStatusSnackBar(
          context,
          status == 'awaiting_permission'
              ? '"${body['label']}" is waiting for your approval.'
              : status == 'denied'
                  ? '"${body['label']}" was blocked by your permission settings.'
                  : 'Sent: ${body['label']}. Track it in Task History.',
          kind: status == 'denied' ? StatusKind.failed : StatusKind.success,
        );
      } else {
        final detail = body['detail'];
        showStatusSnackBar(context, detail is String ? detail : 'Could not run that action', kind: StatusKind.failed);
      }
    } catch (_) {
      if (mounted) showStatusSnackBar(context, 'Could not reach the server. Try again.', kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _runningId = null);
    }
  }

  Future<Map<String, String>?> _askForValues(Map<String, dynamic> action, List<Map<String, dynamic>> params) {
    final controllers = {for (final p in params) p['name'] as String: TextEditingController()};
    final choices = <String, String>{for (final p in params) if (p['type'] == 'choice') p['name'] as String: (p['options'] as List).first as String};
    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(action['label'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final p in params) ...[
                if (p['type'] == 'choice')
                  DropdownButtonFormField<String>(
                    initialValue: choices[p['name']],
                    decoration: InputDecoration(labelText: p['label'] as String, border: const OutlineInputBorder()),
                    items: [for (final o in (p['options'] as List)) DropdownMenuItem(value: o as String, child: Text(o[0].toUpperCase() + o.substring(1)))],
                    onChanged: (v) => setLocal(() => choices[p['name'] as String] = v!),
                  )
                else
                  TextField(
                    controller: controllers[p['name']],
                    autofocus: p == params.first,
                    minLines: p['multiline'] == true ? 3 : 1,
                    maxLines: p['multiline'] == true ? 6 : 1,
                    decoration: InputDecoration(labelText: p['label'] as String, hintText: p['placeholder'] as String?, border: const OutlineInputBorder()),
                  ),
                const SizedBox(height: 14),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, {
                for (final p in params) p['name'] as String: p['type'] == 'choice' ? choices[p['name']]! : controllers[p['name']]!.text.trim(),
              }),
              child: Text(tr('Run')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const AnimatedStatusIcon(kind: StatusKind.failed, size: 48),
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: AppTheme.textLight)),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: Text(tr('Try again'))),
                  ]),
                )
              : _content(),
    );
  }

  Widget _content() {
    final g = _group!;
    final actions = (g['actions'] as List).cast<Map<String, dynamic>>();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FadeSlideIn(
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(14)),
              child: Icon(_icons[g['icon']] ?? Icons.bolt, color: AppTheme.primaryBlue, size: 28),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(g['label'] as String, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                const SizedBox(height: 4),
                Text(g['description'] as String, style: TextStyle(color: AppTheme.textLight, fontSize: 14)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 28),
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: [
            for (var i = 0; i < actions.length; i++)
              FadeSlideIn.stagger(index: i, child: _tile(actions[i])),
          ],
        ),
      ]),
    );
  }

  Widget _tile(Map<String, dynamic> a) {
    final busy = _runningId == a['id'];
    final needsInput = (a['params'] as List).isNotEmpty;
    return HoverLift(
      child: PressScale(
        child: SizedBox(
          width: 210,
          height: 128,
          child: Material(
            color: AppTheme.backgroundWhite,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: AppTheme.borderGrey)),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _runningId != null ? null : () => _run(a),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Row(children: [
                    busy
                        ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : Icon(_icons[a['icon']] ?? Icons.bolt, color: AppTheme.primaryBlue, size: 28),
                    const Spacer(),
                    if (needsInput) Icon(Icons.keyboard_outlined, size: 18, color: AppTheme.textLight),
                  ]),
                  Text(a['label'] as String, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textDark)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
