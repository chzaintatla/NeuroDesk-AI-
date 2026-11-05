import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/approval_card.dart';

/// Every approval question that is waiting, in one place: the way back to a request after leaving the screen
/// or chat it came from. Each card says where its task started and can open it.
class PendingApprovalsScreen extends ConsumerStatefulWidget {
  const PendingApprovalsScreen({super.key});

  @override
  ConsumerState<PendingApprovalsScreen> createState() => _PendingApprovalsScreenState();
}

class _PendingApprovalsScreenState extends ConsumerState<PendingApprovalsScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(pendingApprovalsProvider.notifier).refresh()); // fresh from the database on opening
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(pendingApprovalsProvider).items;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Pending approvals'))),
      body: RefreshIndicator(
        onRefresh: () => ref.read(pendingApprovalsProvider.notifier).refresh(),
        child: items.isEmpty
            ? ListView(children: [
                const SizedBox(height: 120),
                Icon(Icons.verified_user_outlined, size: 56, color: AppTheme.textLight),
                const SizedBox(height: 14),
                Center(child: Text(tr('Nothing is waiting for your approval'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppTheme.textDark))),
                const SizedBox(height: 6),
                Center(child: Text(tr('Requests show up here when NeuroDesk needs your OK.'), style: TextStyle(color: AppTheme.textLight))),
              ])
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [for (final i in items) ApprovalCard(key: ValueKey('pending-${i.id}'), item: i, showOpen: true)],
              ),
      ),
    );
  }
}
