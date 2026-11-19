import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../i18n.dart';
import '../permissions/pending_approvals.dart';
import '../theme.dart';

Color riskColor(String risk) {
  switch (risk.toLowerCase()) {
    case 'critical':
    case 'high':
      return AppTheme.errorRed;
    case 'sensitive':
    case 'medium':
      return AppTheme.warningYellow;
    default:
      return AppTheme.successGreen;
  }
}

/// "NeuroDesk wants to do this. Approve it?" -- one approval question, shown on the screen the task was started
/// from. What the buttons do is decided by the server; this card only shows the question and sends the answer.
class ApprovalCard extends ConsumerStatefulWidget {
  final PermissionItem item;

  /// In the pending list the card says where the task started and offers to open it.
  final bool showOpen;
  final VoidCallback? onOpen;
  const ApprovalCard({super.key, required this.item, this.showOpen = false, this.onOpen});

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
    if (r.code == 'BUSY' || !mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(r.message), backgroundColor: r.ok ? null : AppTheme.errorRed));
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
        color: Color.alphaBlend(colour.withValues(alpha: AppTheme.dark ? 0.10 : 0.06), AppTheme.backgroundWhite),
        borderRadius: BorderRadius.circular(AppTheme.rMd),
        border: Border.all(color: colour.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(Icons.shield_outlined, color: colour, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(tr('Approval needed'), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: colour))),
            _Chip(text: tr('${item.risk[0].toUpperCase()}${item.risk.substring(1)} risk'), colour: colour),
          ]),
          const SizedBox(height: 10),
          Text(item.summary.isEmpty ? tr('A task on this PC') : item.summary,
              style: TextStyle(fontSize: 15, height: 1.35, color: AppTheme.textDark, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          // why it is asking
          Text(
            tr(item.requirement == 'explicit_confirmation'
                ? 'This can change or remove things on your PC, so NeuroDesk will not do it without your OK.'
                : 'NeuroDesk asks before it does this kind of task on your PC.'),
            style: TextStyle(fontSize: 12.5, height: 1.35, color: AppTheme.textLight),
          ),
          if (elevated) ...[
            const SizedBox(height: 8),
            _Note(text: tr('Windows will also ask at this PC (UAC). Approving here does not give administrator rights; the UAC prompt must be accepted separately.')),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            _Chip(text: tr('From ${item.whereLabel}'), colour: AppTheme.primaryBlue, icon: Icons.near_me_outlined),
            if (item.platform != null) _Chip(text: tr(item.platform == 'mobile' ? 'Started on your phone' : 'Started on this PC'), colour: AppTheme.textLight, icon: Icons.devices_outlined),
            if (left != null) _Chip(text: tr('Expires in $left'), colour: AppTheme.textLight, icon: Icons.timer_outlined),
            if (item.routeNote != null) _Chip(text: item.routeNote!, colour: AppTheme.primaryBlue, icon: Icons.alt_route),
          ]),
          if (item.details.isNotEmpty) ...[
            InkWell(
              onTap: () => setState(() => _details = !_details),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Text(tr(_details ? 'Hide details' : 'Show details'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.accent)),
                  Icon(_details ? Icons.expand_less : Icons.expand_more, size: 18, color: AppTheme.accent),
                ]),
              ),
            ),
            if (_details)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(AppTheme.rSm)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final e in item.details.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: SelectableText('${e.key}: ${e.value}', style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppTheme.textDark)),
                    ),
                ]),
              ),
          ],
          const SizedBox(height: 12),
          if (error != null)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(error, style: TextStyle(color: AppTheme.errorRed, fontSize: 13, fontWeight: FontWeight.w600))),
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Shimmer(active: busy, child: ElevatedButton.icon(
              icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_circle_outline, size: 18),
              label: Text(tr('Allow once')),
              onPressed: busy ? null : () => _send(ApprovalChoice.once),
            )),
            // a critical action is asked about every time: no "session" or "always" shortcut
            if (!item.critical)
              OutlinedButton(
                onPressed: busy ? null : () => _send(ApprovalChoice.session),
                child: Tooltip(message: tr('Allow this kind of task for the next 8 hours'), child: Text(tr('Allow for this session'))),
              ),
            if (!item.critical) OutlinedButton(onPressed: busy ? null : () => _send(ApprovalChoice.always), child: Text(tr('Always allow'))),
            TextButton(
              onPressed: busy ? null : () => _send(ApprovalChoice.reject),
              child: Text(tr('Deny'), style: TextStyle(color: busy ? null : AppTheme.errorRed)),
            ),
            if (widget.showOpen) TextButton.icon(icon: const Icon(Icons.open_in_new, size: 16), label: Text(tr('Open the task')), onPressed: busy ? null : widget.onOpen),
          ]),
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
        decoration: BoxDecoration(color: colour.withValues(alpha: AppTheme.dark ? 0.16 : 0.12), borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: colour), const SizedBox(width: 4)],
          Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: colour)),
        ]),
      );
}

class _Note extends StatelessWidget {
  final String text;
  const _Note({required this.text});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: AppTheme.warningYellow.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.admin_panel_settings_outlined, size: 18, color: AppTheme.warningYellow),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.35, color: AppTheme.textDark))),
        ]),
      );
}

/// On a tool screen: the approval questions for tasks started from THIS screen, and only those. Other tasks'
/// questions are not shown here; they stay reachable from the pending approvals list.
/// For the chat, pass the open conversation's id so other conversations' questions stay out.
class PendingApprovalsBanner extends ConsumerWidget {
  final String surface;
  final int? conversationId;
  const PendingApprovalsBanner({super.key, required this.surface, this.conversationId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(pendingApprovalsProvider).items.where((i) => i.surface == surface && (surface != 'chat' || i.conversationId == null || i.conversationId == conversationId)).toList();
    if (mine.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      // a few waiting requests must not push the screen's own content off it: the banner scrolls inside this height
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.5),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 4),
        child: Column(children: [for (final i in mine) ApprovalCard(key: ValueKey('approval-${i.id}'), item: i)]),
      ),
    );
  }
}

/// Go to where the task was started, so the question can be answered in its own context.
Future<void> openApprovalContext(BuildContext context, WidgetRef ref, PermissionItem item) async {
  final path = item.screenPath;
  if (path != null) {
    context.go(path);
    return;
  }
  context.go('/dashboard'); // tasks are started on the phone; the PC app has no chat to open
}

/// Every approval question that is waiting, in one place: the way back to a request after leaving the screen or
/// chat it came from.
Future<void> showPendingApprovalsDialog(BuildContext context, {WidgetRef? ref}) {
  ref?.read(pendingApprovalsProvider.notifier).refresh(); // fresh from the database when the list is opened
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: AppTheme.canvas,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: Consumer(builder: (c, ref, _) {
          final items = ref.watch(pendingApprovalsProvider).items;
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text(tr('Pending approvals'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppTheme.textDark))),
                IconButton(tooltip: tr('Refresh'), icon: const Icon(Icons.refresh_rounded), onPressed: () => ref.read(pendingApprovalsProvider.notifier).refresh()),
                IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.of(ctx).pop()),
              ]),
              const SizedBox(height: 8),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: Text(tr('Nothing is waiting for your approval'), style: TextStyle(color: AppTheme.textLight, fontSize: 15))),
                )
              else
                Flexible(
                  child: ListView(shrinkWrap: true, children: [
                    for (final i in items)
                      ApprovalCard(
                        key: ValueKey('pending-${i.id}'),
                        item: i,
                        showOpen: true,
                        onOpen: () {
                          Navigator.of(ctx).pop();
                          openApprovalContext(context, ref, i);
                        },
                      ),
                  ]),
                ),
            ]),
          );
        }),
      ),
    ),
  );
}
