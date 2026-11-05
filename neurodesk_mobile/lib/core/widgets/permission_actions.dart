import 'package:flutter/material.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';

/// The answers to "may NeuroDesk do this?", as full-width buttons with room for the text.
class PermissionActions extends StatelessWidget {
  final VoidCallback onAllowOnce;
  /// Always allow this kind of task; hidden when null (a critical action is asked about every time).
  final VoidCallback? onAlways;
  final VoidCallback onDeny;
  /// Allow this kind of task until the session ends (8 hours); hidden when null.
  final VoidCallback? onSession;
  /// An answer is on its way: every button is off, so a second tap cannot send a second answer.
  final bool busy;
  const PermissionActions({super.key, required this.onAllowOnce, this.onAlways, required this.onDeny, this.onSession, this.busy = false});

  @override
  Widget build(BuildContext context) {
    const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14)));
    const label = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ElevatedButton.icon(
          icon: const Icon(Icons.check_circle_outline, size: 20),
          label: Text(tr('Allow once'), style: label),
          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: shape),
          onPressed: busy ? null : onAllowOnce,
        ),
        if (onSession != null) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            icon: const Icon(Icons.timelapse, size: 20),
            label: Text(tr('Allow for this session'), style: label),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: shape),
            onPressed: busy ? null : onSession,
          ),
        ],
        if (onAlways != null) ...[
        const SizedBox(height: 10),
        OutlinedButton.icon(
          icon: const Icon(Icons.verified_user_outlined, size: 20),
          label: Text(tr('Always allow this kind of task'), style: label),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: shape, foregroundColor: AppTheme.primaryBlue, side: const BorderSide(color: AppTheme.primaryBlue)),
          onPressed: busy ? null : onAlways,
        ),
        ],
        const SizedBox(height: 10),
        TextButton.icon(
          icon: const Icon(Icons.block, size: 20),
          label: Text(tr('Deny'), style: label),
          style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: shape, foregroundColor: Colors.red),
          onPressed: busy ? null : onDeny,
        ),
      ],
    );
  }
}

Color riskColor(String risk) {
  switch (risk.toLowerCase()) {
    case 'critical':
    case 'high':
      return Colors.red;
    case 'sensitive':
    case 'medium':
      return Colors.orange;
    default:
      return AppTheme.successGreen;
  }
}

/// Asks for approval in a bottom sheet. Returns 'allow_once' | 'allow_session' | 'always_allow' | 'deny' (dismissing counts as deny).
Future<String> showApprovalSheet(BuildContext context, {required String task, required String category, required String risk}) async {
  final decision = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    useSafeArea: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(24, 12, 24, 20 + MediaQuery.of(ctx).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 20),
            Row(children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: riskColor(risk).withValues(alpha: 0.12), shape: BoxShape.circle),
                child: Icon(Icons.shield_outlined, color: riskColor(risk), size: 26),
              ),
              const SizedBox(width: 14),
              Expanded(child: Text(tr('Allow this task?'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
            ]),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: AppTheme.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppTheme.border)),
              child: Text(tr(task), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppTheme.textDark, height: 1.4)),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _Chip(Icons.category_outlined, category, AppTheme.textLight),
              _Chip(Icons.warning_amber_rounded, '$risk risk', riskColor(risk)),
            ]),
            const SizedBox(height: 22),
            PermissionActions(
              onAllowOnce: () => Navigator.pop(ctx, 'allow_once'),
              onAlways: () => Navigator.pop(ctx, 'always_allow'),
              onSession: () => Navigator.pop(ctx, 'allow_session'),
              onDeny: () => Navigator.pop(ctx, 'deny'),
            ),
          ],
        ),
      ),
    ),
  );
  return decision ?? 'deny';
}

class _Chip extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  const _Chip(this.icon, this.text, this.color);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(tr(text), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
        ]),
      );
}
