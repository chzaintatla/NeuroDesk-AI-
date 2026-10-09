import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// What NeuroDesk knows about the PC right now: open apps, the active one, the last folder, file and site.
/// It learns this from the tasks that run; "Refresh from my PC" asks the PC for its running apps.
class DesktopStateSheet extends StatefulWidget {
  const DesktopStateSheet({super.key});

  @override
  State<DesktopStateSheet> createState() => _DesktopStateSheetState();
}

class _DesktopStateSheetState extends State<DesktopStateSheet> {
  Map<String, dynamic>? _state;
  String? _error;
  bool _busy = true;
  bool _refreshing = false;
  int? _deviceId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _deviceId ??= await pairedDeviceId();
      if (_deviceId == null) {
        setState(() {
          _error = 'No PC is paired yet.';
          _busy = false;
        });
        return;
      }
      final r = await apiClient.get('/devices/$_deviceId/state');
      if (mounted) {
        setState(() {
          _state = Map<String, dynamic>.from(r.data as Map);
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = errorMessageOf(e);
          _busy = false;
        });
      }
    }
  }

  Future<void> _refreshFromPc() async {
    setState(() => _refreshing = true);
    final outcome = await runActionAndWait(context, 'apps_running', {});
    if (!mounted) return;
    setState(() => _refreshing = false);
    if (!outcome.ok) {
      showStatusSnackBar(context, outcome.message, kind: StatusKind.failed);
      return;
    }
    await _load();
  }

  String _ago(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    if (d == null) return '';
    final diff = DateTime.now().difference(d);
    if (lang == 'ur') return ago(diff);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return '${diff.inDays} d ago';
  }

  @override
  Widget build(BuildContext context) {
    final s = _state ?? const {};
    final apps = (s['open_applications'] as List?)?.cast<String>() ?? const <String>[];
    final rows = <(IconData, String, String)>[
      if (s['active_application'] != null) (Icons.window_outlined, 'Active app', '${s['active_application']}'),
      if (s['workspace'] != null) (Icons.folder_special_outlined, 'Workspace', '${s['workspace']}'),
      if (s['open_file'] != null) (Icons.description_outlined, 'Open file', '${s['open_file']}'),
      if (s['last_folder'] != null) (Icons.folder_open, 'Last folder opened', '${s['last_folder']}'),
      if (s['last_file'] != null) (Icons.insert_drive_file_outlined, 'Last file sent', '${s['last_file']}'),
      if (s['last_url'] != null) (Icons.language, 'Last site opened', '${s['last_url']}'),
      if (s['last_search'] != null) (Icons.search, 'Last search', '${s['last_search']}'),
    ];
    final empty = rows.isEmpty && apps.isEmpty;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 16),
            Row(children: [
              const GradientIcon(icon: Icons.desktop_windows_rounded, colors: [Color(0xFF38BDF8), Color(0xFF2563EB)], size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('Your PC right now'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                  if (!empty && _ago(s['updated_at'] as String?).isNotEmpty) Text('Updated ${_ago(s['updated_at'] as String?)}', style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                ]),
              ),
            ]),
            const SizedBox(height: 14),
            if (_busy)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Text(tr(_error!), style: TextStyle(color: AppTheme.textLight))
            else if (empty)
              Text(tr('NeuroDesk has not learned anything about your PC yet. It learns as tasks run, so follow-ups like "open it" make sense. You can also refresh it from your PC.'), style: TextStyle(color: AppTheme.textLight, height: 1.45))
            else ...[
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(r.$1, size: 20, color: accentOf(context)),
                    const SizedBox(width: 12),
                    SizedBox(width: 120, child: Text(tr(r.$2), style: TextStyle(color: AppTheme.textLight))),
                    Expanded(child: Text(tr(r.$3), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
                  ]),
                ),
              if (apps.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(tr('Open apps'), style: TextStyle(color: AppTheme.textLight)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [for (final a in apps) Chip(label: Text(tr(a)), visualDensity: VisualDensity.compact)]),
              ],
            ],
            const SizedBox(height: 18),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: _refreshing || _busy || _deviceId == null ? null : _refreshFromPc,
              icon: _refreshing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
              label: Text(tr(_refreshing ? 'Asking your PC...' : 'Refresh from my PC')),
            ),
          ],
        ),
      ),
    );
  }
}
