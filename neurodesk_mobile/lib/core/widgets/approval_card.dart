import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/permission_actions.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';
import 'package:neurodesk/features/permissions/pending_approvals_screen.dart';
import 'package:neurodesk/features/tools/views/apps_screen.dart';

/// "NeuroDesk wants to do this. Approve it?" -- one approval question, shown wherever the task was started.
/// What the buttons do is decided by the server; this card only shows the question and sends the answer.
class ApprovalCard extends ConsumerStatefulWidget {
  final PermissionItem item;

  /// In the pending list, the card says where the task started and offers to open it.
  final bool showOpen;
  const ApprovalCard({super.key, required this.item, this.showOpen = false});

  @override
  ConsumerState<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends ConsumerState<ApprovalCard> {
  bool _details = false;

  @override
  void initState() {
    super.initState();
    // the server learns the question is on screen (delivery only; this is not an approval)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(pendingApprovalsProvider.notifier).displayed(widget.item.id);
    });
  }

  Future<void> _send(ApprovalChoice c) async {
    final r = await ref.read(pendingApprovalsProvider.notifier).answer(widget.item.id, c);
    if (!mounted && !r.ok) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (r.code != 'BUSY') messenger?.showSnackBar(SnackBar(content: Text(r.message), backgroundColor: r.ok ? null : Colors.red.shade700));
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final state = ref.watch(pendingApprovalsProvider);
    final busy = state.inFlight.contains(item.id);
    final error = state.errors[item.id];
    final colour = riskColor(item.risk);
    final left = item.timeLeft;
    final elevated = item.requirement == 'os_elevation';

    return Semantics(
      container: true,
      label: '${tr('Approval needed')}: ${item.summary}. ${item.risk} ${tr('risk')}. ${tr('From')} ${item.whereLabel}.',
      child: Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colour.withValues(alpha: 0.55), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(Icons.shield_outlined, color: colour, size: 22),
            const SizedBox(width: 8),
            Expanded(child: Text(tr('Approval needed'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
            _Chip(text: tr('${item.risk[0].toUpperCase()}${item.risk.substring(1)} risk'), colour: colour),
          ]),
          const SizedBox(height: 10),
          Text(item.summary.isEmpty ? tr('A task on your PC') : item.summary,
              style: TextStyle(fontSize: 15, height: 1.35, color: AppTheme.textDark, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          // why it is asking
          Text(tr(item.requirement == 'explicit_confirmation'
              ? 'This can change or remove things on your PC, so NeuroDesk will not do it without your OK.'
              : 'NeuroDesk asks before it does this kind of task on your PC.'),
              style: TextStyle(fontSize: 12.5, height: 1.35, color: AppTheme.textLight)),
          if (elevated) ...[
            const SizedBox(height: 8),
            _Note(icon: Icons.admin_panel_settings_outlined, text: tr('Windows will also ask at the PC (UAC). Approving here does not give administrator rights; someone at the PC must accept that prompt.')),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            _Chip(text: tr('From ${item.whereLabel}'), colour: AppTheme.primaryBlue, icon: Icons.near_me_outlined),
            if (left != null) _Chip(text: tr('Expires in $left'), colour: Colors.grey, icon: Icons.timer_outlined),
            if (item.routeNote != null) _Chip(text: item.routeNote!, colour: Colors.deepPurple, icon: Icons.alt_route),
          ]),
          if (item.details.isNotEmpty) ...[
            InkWell(
              onTap: () => setState(() => _details = !_details),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Text(tr(_details ? 'Hide details' : 'Show details'), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.primaryBlue)),
                  Icon(_details ? Icons.expand_less : Icons.expand_more, size: 18, color: AppTheme.primaryBlue),
                ]),
              ),
            ),
            if (_details)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(10)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final e in item.details.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text('${e.key}: ${e.value}', style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppTheme.textDark)),
                    ),
                ]),
              ),
          ],
          const SizedBox(height: 12),
          if (error != null)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(error, style: const TextStyle(color: Colors.red, fontSize: 13, fontWeight: FontWeight.w600))),
          PermissionActions(
            busy: busy,
            onAllowOnce: () => _send(ApprovalChoice.once),
            // a critical action is asked about every time: no "always" or "session" shortcut
            onSession: item.critical ? null : () => _send(ApprovalChoice.session),
            onAlways: item.critical ? null : () => _send(ApprovalChoice.always),
            onDeny: () => _send(ApprovalChoice.reject),
          ),
          if (widget.showOpen) ...[
            const SizedBox(height: 6),
            TextButton.icon(
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(tr('Open the task'), style: const TextStyle(fontWeight: FontWeight.w700)),
              onPressed: busy ? null : () => openApprovalContext(context, ref, item),
            ),
          ],
        ],
      ),
    ));
  }
}

class _Chip extends StatelessWidget {
  final String text;
  final Color colour;
  final IconData? icon;
  const _Chip({required this.text, required this.colour, this.icon});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: colour.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: colour), const SizedBox(width: 4)],
          Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: colour)),
        ]),
      );
}

class _Note extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Note({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: Colors.orange.shade800),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.35, color: AppTheme.textDark))),
        ]),
      );
}

/// On a tool screen: the approval questions for tasks started from THIS screen, and only those. Other tasks'
/// questions are not shown here; they stay reachable from the pending approvals list.
class PendingApprovalsBanner extends ConsumerWidget {
  final String surface;
  const PendingApprovalsBanner({super.key, required this.surface});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(pendingApprovalsProvider).items.where((i) => i.surface == surface).toList();
    if (mine.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      // a few waiting requests must not push the screen's own content off it: the banner scrolls inside this height
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Column(children: [for (final i in mine) ApprovalCard(key: ValueKey('approval-${i.id}'), item: i)]),
      ),
    );
  }
}

/// Shown only while something is waiting: a badge with the number, opening the pending approvals list.
class PendingApprovalsButton extends ConsumerWidget {
  const PendingApprovalsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(pendingApprovalsProvider).items.length;
    if (n == 0) return const SizedBox.shrink();
    return Tooltip(
      message: tr('Approvals waiting for you'),
      child: IconButton(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PendingApprovalsScreen())),
        icon: Badge.count(count: n, backgroundColor: Colors.red, child: const Icon(Icons.gpp_maybe_outlined, size: 26)),
      ),
    );
  }
}

/// Go to where the task was started, so the question can be answered in its own context.
Future<void> openApprovalContext(BuildContext context, WidgetRef ref, PermissionItem item) async {
  final nav = Navigator.of(context);
  switch (item.surface) {
    case 'file_manager':
      nav.push(MaterialPageRoute(builder: (_) => const PcFilesScreen()));
    case 'applications':
      nav.push(MaterialPageRoute(builder: (_) => const AppsScreen()));
    default:
      nav.popUntil((r) => r.isFirst); // back to the main screens, then the chat the task belongs to
      ref.read(mainTabProvider.notifier).go(MainTab.chat);
      if (item.conversationId != null) await ref.read(conversationControllerProvider.notifier).open(item.conversationId!);
  }
}
