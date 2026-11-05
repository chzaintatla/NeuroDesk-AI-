import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/i18n.dart';
import '../../../core/permissions/pending_approvals.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/approval_card.dart';
import '../../chat/viewmodels/chat_viewmodel.dart';

/// The screen a path belongs to, as the server names the places a task can start from.
String? surfaceOfPath(String path) {
  if (path.startsWith('/files')) return 'file_manager';
  if (path.startsWith('/apps')) return 'applications';
  if (path.startsWith('/browser')) return 'browser_automation';
  if (path.startsWith('/forms')) return 'form_automation';
  if (path.startsWith('/terminal')) return 'terminal';
  if (path.startsWith('/chat')) return 'chat';
  return null;
}

/// Approval questions no longer pop up over whatever screen is open. Each one appears on the screen its task was
/// started from (a card at the top of that screen). Here, anything that is NOT visible on the current screen
/// is kept reachable: a small badge that opens the list of everything waiting, with a button to open each task.
class ApprovalHost extends ConsumerWidget {
  final Widget child;
  const ApprovalHost({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(pendingApprovalsProvider).items;
    final path = GoRouterState.of(context).uri.path;
    final here = surfaceOfPath(path);
    final openChat = ref.watch(chatViewModelProvider.select((s) => s.activeId));
    // on the chat screen only the open conversation's questions are on screen
    bool onScreen(PermissionItem i) => i.surface == here && (here != 'chat' || i.conversationId == null || i.conversationId == openChat);
    final elsewhere = items.where((i) => !onScreen(i)).length;

    return Stack(children: [
      child,
      if (elsewhere > 0)
        Positioned(
          right: 20,
          bottom: 20,
          child: Material(
            elevation: 6,
            color: AppTheme.errorRed,
            borderRadius: BorderRadius.circular(28),
            child: InkWell(
              borderRadius: BorderRadius.circular(28),
              onTap: () => showPendingApprovalsDialog(context, ref: ref),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.gpp_maybe_outlined, color: Colors.white, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    elsewhere == 1 ? tr('1 approval waiting') : trf('{n} approvals waiting', {'n': '$elsewhere'}),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                  ),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }
}
