import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen, SubscriptionScreen;
import 'package:neurodesk/core/i18n.dart';

/// "Today, 09:41 AM" / "Yesterday, 4:05 PM" / "12 Mar 2026".
String friendlyWhen(DateTime d) {
  final now = DateTime.now();
  final day = DateTime(d.year, d.month, d.day);
  final today = DateTime(now.year, now.month, now.day);
  final time = DateFormat('h:mm a').format(d);
  if (day == today) return 'Today, $time';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday, $time';
  return DateFormat('d MMM yyyy').format(d);
}

class AccountInfoScreen extends ConsumerWidget {
  const AccountInfoScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(profileViewModelProvider).value;
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final history = ref.watch(historyViewModelProvider).value ?? const <CommandModel>[];
    final connected = ref.watch(webSocketServiceProvider).isConnected;
    final dark = isDark(context);

    final id = user == null ? '—' : 'ND-${user.id.toString().padLeft(5, '0')}';
    final since = user?.createdAt == null ? tr('Not recorded') : DateFormat('MMM d, yyyy').format(user!.createdAt!);
    DateTime? lastActive;
    for (final c in history) {
      final d = DateTime.tryParse(c.createdAt.endsWith('Z') ? c.createdAt : '${c.createdAt}Z')?.toLocal();
      if (d != null && (lastActive == null || d.isAfter(lastActive))) lastActive = d;
    }

    final rows = <({IconData icon, Color color, String label, Widget value})>[
      (
        icon: Icons.badge_outlined,
        color: const Color(0xFF8B5CF6),
        label: tr('Account ID'),
        value: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(tr(id), style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(width: 10),
          InkWell(
            onTap: user == null
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: id));
                    if (context.mounted) showStatusSnackBar(context, tr('Account ID copied.'));
                  },
            child: Icon(Icons.copy_rounded, size: 18, color: AppTheme.textLight),
          ),
        ]),
      ),
      (icon: Icons.calendar_month_outlined, color: const Color(0xFF8B5CF6), label: tr('Member Since'), value: Text(tr(since), style: TextStyle(color: AppTheme.textLight))),
      (
        icon: Icons.workspace_premium_outlined,
        color: const Color(0xFFF59E0B),
        label: tr('Plan'),
        value: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Free Plan'), style: TextStyle(color: AppTheme.textLight)),
          const SizedBox(width: 14),
          GestureDetector(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionScreen())),
            child: Text(tr('Upgrade'), style: TextStyle(color: accentOf(context), fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
      (icon: Icons.devices_other_outlined, color: const Color(0xFF8B5CF6), label: tr('Devices'), value: Text(tr(devices.isEmpty ? 'None paired' : '${devices.length} paired${connected ? ' • 1 online' : ''}'), style: TextStyle(color: AppTheme.textLight))),
      (icon: Icons.play_circle_outline, color: const Color(0xFF8B5CF6), label: tr('Total Automations'), value: Text('${history.length}', style: TextStyle(color: AppTheme.textLight))),
      (icon: Icons.task_alt_outlined, color: AppTheme.successGreen, label: tr('Completed'), value: Text('${history.where((c) => c.status == 'completed').length}', style: TextStyle(color: AppTheme.textLight))),
      (icon: Icons.access_time, color: const Color(0xFF8B5CF6), label: tr('Last Active'), value: Text(lastActive == null ? '—' : friendlyWhen(lastActive), style: TextStyle(color: AppTheme.textLight))),
    ];

    return SubScreen(
      title: tr('Account Information'),
      child: RefreshIndicator(
        onRefresh: () async {
          await ref.read(profileViewModelProvider.notifier).refresh();
          ref.read(historyViewModelProvider.notifier).refresh();
          ref.read(deviceViewModelProvider.notifier).refresh();
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
          children: [
            FadeSlideIn(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  gradient: LinearGradient(colors: dark ? const [Color(0xFF1B1945), Color(0xFF14123A)] : const [Color(0xFFE9E5FF), Color(0xFFF3F0FF)]),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Row(children: [
                  AvatarView(size: 76, name: user?.name ?? '', ring: true),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(user?.name ?? 'Your account', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      Text(user?.email ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textLight)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                        decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(20)),
                        child: Text(tr('Free Plan'), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5)),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            FadeSlideIn.stagger(
              index: 1,
              child: SoftCard(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      child: Row(children: [
                        Icon(rows[i].icon, color: rows[i].color, size: 24),
                        const SizedBox(width: 16),
                        Expanded(child: Text(tr(rows[i].label), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppTheme.textDark))),
                        rows[i].value,
                      ]),
                    ),
                    if (i != rows.length - 1) Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.6)),
                  ],
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
