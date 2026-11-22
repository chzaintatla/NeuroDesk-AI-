import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/permissions/pending_approvals_screen.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_session.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';

/// What the AI is doing, next to the live screen: activity, app, action, progress, errors, Pause / Resume / Stop, the control mode,
/// and a box to give it a task or answer its question.
class AgentActivityPanel extends ConsumerStatefulWidget {
  const AgentActivityPanel({super.key, required this.deviceId, required this.onClose});
  final int deviceId;
  final VoidCallback onClose;

  @override
  ConsumerState<AgentActivityPanel> createState() => _AgentActivityPanelState();
}

class _AgentActivityPanelState extends ConsumerState<AgentActivityPanel> {
  final _task = TextEditingController();
  Timer? _timer;
  List<String> _replies = const [];
  bool _sending = false;

  RemoteDesktopController get _controller => ref.read(remoteDesktopProvider(widget.deviceId).notifier);

  @override
  void initState() {
    super.initState();
    Future.microtask(_refresh);
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _task.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    final c = _controller;
    await c.refreshTasks();
    final replies = await c.replies();
    if (mounted) setState(() => _replies = replies);
  }

  Future<void> _run() async {
    if (_sending || _task.text.trim().isEmpty) return;
    setState(() => _sending = true);
    final ok = await _controller.runTask(_task.text);
    if (!mounted) return;
    setState(() => _sending = false);
    if (ok) {
      _task.clear();
      await _refresh();
    }
  }

  static const _small = TextStyle(color: Colors.white70, fontSize: 12);

  Widget _taskTile(AgentTask t) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600))),
            const SizedBox(width: 6),
            Text(tr(t.status.replaceAll('_', ' ')), style: _small),
          ]),
          if (t.action.isNotEmpty) Text('${tr('Current action')}: ${t.action}', maxLines: 2, overflow: TextOverflow.ellipsis, style: _small),
          if (t.progress != null) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: t.progress, minHeight: 4, backgroundColor: Colors.white12),
            Text(trf('Step {n} of {total}', {'n': t.step, 'total': t.total}), style: _small),
          ],
          if (t.error != null) Text(t.error!, key: ValueKey('rd_task_error_${t.id}'), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(remoteDesktopProvider(widget.deviceId));
    final c = _controller;
    final status = s.paused
        ? switch (s.pauseReason) {
            'takeover' => 'Paused: you took over',
            'manual' => 'Paused: you have manual control',
            _ => 'Paused',
          }
        : s.working
            ? 'Working'
            : 'Idle';
    final waiting = s.tasks.any((t) => t.status == 'awaiting_permission');
    return Material(
      key: const ValueKey('rd_agent_panel'),
      color: const Color(0xFF0F172A),
      child: ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 8), children: [
        Row(children: [
          Icon(Icons.smart_toy_rounded, size: 18, color: s.paused ? Colors.amber : s.working ? Colors.greenAccent : Colors.white54),
          const SizedBox(width: 8),
          Expanded(child: Text(tr(status), key: const ValueKey('rd_agent_status'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
          IconButton(
            key: ValueKey(s.paused ? 'rd_ai_resume' : 'rd_ai_pause'),
            tooltip: tr(s.paused ? 'Resume' : 'Pause'),
            onPressed: s.paused ? c.resumeAi : c.pauseAi,
            icon: Icon(s.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: Colors.white),
          ),
          IconButton(key: const ValueKey('rd_ai_stop'), tooltip: tr('Stop'), onPressed: c.stopAi, icon: const Icon(Icons.stop_rounded, color: Color(0xFFF87171))),
          IconButton(key: const ValueKey('rd_agent_close'), tooltip: tr('Close'), onPressed: widget.onClose, icon: const Icon(Icons.expand_more_rounded, color: Colors.white)),
        ]),
        Wrap(spacing: 6, children: [
          for (final m in const [(ControlMode.manual, 'Manual'), (ControlMode.ai, 'AI'), (ControlMode.collaborative, 'Collaborative')])
            ChoiceChip(
              key: ValueKey('rd_mode_${m.$1.name}'),
              visualDensity: VisualDensity.compact,
              showCheckmark: false,
              selected: s.mode == m.$1,
              selectedColor: const Color(0xFF2563EB),
              backgroundColor: const Color(0xFF1F2937),
              label: Text(tr(m.$2), style: const TextStyle(color: Colors.white, fontSize: 12)),
              onSelected: (_) => c.setMode(m.$1),
            ),
        ]),
        if (s.activeApp.isNotEmpty || s.activeWindow.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('${tr('Active app')}: ${s.activeApp}${s.activeWindow.isEmpty ? '' : ' · ${s.activeWindow}'}',
                key: const ValueKey('rd_active_app'), maxLines: 1, overflow: TextOverflow.ellipsis, style: _small),
          ),
        if (s.agentError != null) Text(s.agentError!, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12)),
        if (s.tasks.isEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(tr('The AI has no task right now.'), style: _small)),
        for (final t in s.tasks) _taskTile(t),
        if (waiting)
          TextButton.icon(
            key: const ValueKey('rd_approvals'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PendingApprovalsScreen())),
            icon: const Icon(Icons.gpp_maybe_outlined),
            label: Text(tr('A task needs your approval')),
          ),
        for (final r in _replies)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(r, maxLines: 5, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 12))),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('rd_task_input'),
          controller: _task,
          maxLength: 2000,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => _run(),
          style: const TextStyle(color: Colors.white, fontSize: 14),
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            filled: true,
            fillColor: const Color(0xFF1F2937),
            hintText: tr('Give the AI a task, or answer it'),
            hintStyle: const TextStyle(color: Colors.white38),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
            suffixIcon: IconButton(
              key: const ValueKey('rd_task_send'),
              tooltip: tr('Send'),
              onPressed: _sending ? null : _run,
              icon: const Icon(Icons.send_rounded, color: Color(0xFF60A5FA)),
            ),
          ),
        ),
      ]),
    );
  }
}
