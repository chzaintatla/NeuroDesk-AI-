import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/network/api_client.dart';
import '../../chat/viewmodels/chat_viewmodel.dart';
import '../viewmodels/task_history_viewmodel.dart';

const _filters = {
  'all': 'All',
  'completed': 'Completed',
  'failed': 'Failed',
  'active': 'In progress',
  'stopped': 'Stopped or denied',
};
const _activeStatuses = {'pending', 'running', 'queued', 'awaiting_permission', 'waiting_for_device', 'clarification_needed'};

class TaskHistoryScreen extends ConsumerStatefulWidget {
  const TaskHistoryScreen({super.key});

  @override
  ConsumerState<TaskHistoryScreen> createState() => _TaskHistoryScreenState();
}

class _TaskHistoryScreenState extends ConsumerState<TaskHistoryScreen> {
  String _query = '';
  String _filter = 'all';

  bool _matches(CommandRecord c) {
    if (_query.isNotEmpty && !c.command.toLowerCase().contains(_query)) return false;
    return switch (_filter) {
      'completed' => c.status == 'completed',
      'failed' => c.status == 'failed',
      'active' => _activeStatuses.contains(c.status),
      'stopped' => c.status == 'cancelled' || c.status == 'denied',
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    final historyState = ref.watch(taskHistoryProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: () => ref.read(taskHistoryProvider.notifier).refresh(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(responsive.paddingMargin30),
          children: [
            Row(children: [
              Expanded(
                child: TextField(
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: tr('Search tasks...'),
                    prefixIcon: Icon(Icons.search, color: AppTheme.textLight),
                    filled: true,
                    fillColor: AppTheme.backgroundWhite,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: AppTheme.borderGrey)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: AppTheme.borderGrey)),
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              IconButton(
                icon: Icon(Icons.refresh, color: AppTheme.accent),
                tooltip: tr('Refresh'),
                onPressed: () => ref.read(taskHistoryProvider.notifier).refresh(),
              ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final f in _filters.entries)
                ChoiceChip(label: Text(tr(f.value)), selected: _filter == f.key, onSelected: (_) => setState(() => _filter = f.key)),
            ]),
            const SizedBox(height: 24),
            historyState.when(
              loading: () => const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
              error: (e, _) => Center(
                child: Column(children: [
                  const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 48),
                  const SizedBox(height: 12),
                  Text(trf('Failed to load history: {e}', {'e': e}), style: const TextStyle(color: AppTheme.errorRed)),
                  const SizedBox(height: 16),
                  ElevatedButton(onPressed: () => ref.read(taskHistoryProvider.notifier).refresh(), child: Text(tr('Retry'))),
                ]),
              ),
              data: (all) {
                final commands = all.where(_matches).toList();
                if (commands.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Text(tr(all.isEmpty ? 'No command history yet.' : 'No tasks match.'), style: TextStyle(color: AppTheme.textLight)),
                    ),
                  );
                }
                final Map<String, List<CommandRecord>> grouped = {};
                for (final cmd in commands) {
                  grouped.putIfAbsent(cmd.relativeDay, () => []).add(cmd);
                }
                return Column(
                  children: [
                    for (final entry in grouped.entries)
                      Container(
                        margin: const EdgeInsets.only(bottom: 24),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(tr(entry.key), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: AppTheme.textDark)),
                          ),
                          for (final c in entry.value) _taskRow(c),
                        ]),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskRow(CommandRecord cmd) {
    final statusColor = switch (cmd.status) {
      'failed' || 'denied' || 'cancelled' => AppTheme.errorRed,
      'completed' => AppTheme.successGreen,
      _ => AppTheme.accent,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => showDialog(context: context, builder: (_) => _TaskDetail(cmd)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Row(children: [
          AnimatedStatusIcon(kind: statusKindOf(cmd.status), size: 22),
          const SizedBox(width: 16),
          Expanded(child: Text(cmd.command, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textDark), overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          Text(cmd.formattedTime, style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
          const SizedBox(width: 16),
          Container(
            constraints: const BoxConstraints(minWidth: 90),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
            child: Text(tr(taskStatusLabel(cmd.status)), style: TextStyle(color: statusColor, fontSize: 12, fontWeight: FontWeight.bold)),
          ),
        ]),
      ),
    );
  }
}

/// One task: every step it went through (created, approved, sent, running, finished) and its result.
class _TaskDetail extends ConsumerStatefulWidget {
  final CommandRecord cmd;
  const _TaskDetail(this.cmd);

  @override
  ConsumerState<_TaskDetail> createState() => _TaskDetailState();
}

class _TaskDetailState extends ConsumerState<_TaskDetail> {
  List<Map<String, dynamic>>? _events;
  String? _output;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([apiClient.get('/commands/${widget.cmd.id}/events'), apiClient.get('/commands/${widget.cmd.id}/result')]);
      if (r[0].statusCode != 200) throw 'HTTP ${r[0].statusCode}';
      final events = (jsonDecode(r[0].body) as List).cast<Map<String, dynamic>>();
      final output = r[1].statusCode == 200 ? (jsonDecode(r[1].body) as Map)['output'] as String? : null;
      if (mounted) setState(() { _events = events; _output = output; });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.cmd.command, maxLines: 3, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${tr(taskStatusLabel(widget.cmd.status))} · #${widget.cmd.id} · ${widget.cmd.relativeDay} ${widget.cmd.formattedTime}',
                  style: TextStyle(color: AppTheme.textLight)),
              const SizedBox(height: 16),
              if (_error != null) Text(trf('Could not load the details: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
              if (_events == null && _error == null) const SkeletonList(),
              if (_events != null) ...[
                Text(tr('Steps'), style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textDark)),
                const SizedBox(height: 8),
                if (_events!.isEmpty) Text(tr('No steps were recorded for this task.'), style: TextStyle(color: AppTheme.textLight)),
                for (final e in _events!)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 70, child: Text(_clock(parseServerTime(e['created_at'] as String?)), style: TextStyle(color: AppTheme.textLight, fontSize: 12))),
                      Icon(Icons.circle, size: 8, color: AppTheme.accent),
                      const SizedBox(width: 8),
                      Expanded(child: Text(tr('${e['message'] ?? e['event_type']}'), style: TextStyle(color: AppTheme.textDark, fontSize: 13))),
                    ]),
                  ),
                if ((_output ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(tr('Result'), style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textDark)),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: AppTheme.canvas, borderRadius: BorderRadius.circular(8)),
                    child: SelectableText(_output!.trim(), style: TextStyle(fontSize: 12.5, color: AppTheme.textDark, fontFamily: 'Consolas')),
                  ),
                ],
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              ref.read(chatViewModelProvider.notifier).sendCommand(widget.cmd.command);
              context.go('/chat');
            },
            child: Text(tr('Run again')),
          ),
          ElevatedButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close'))),
        ],
      );
}
