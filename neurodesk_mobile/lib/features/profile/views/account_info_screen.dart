import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/auth/views/forgot_password_screen.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/email_accounts_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen, SubscriptionScreen;
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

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

DateTime? _when(String raw) => DateTime.tryParse(raw.endsWith('Z') ? raw : '${raw}Z')?.toLocal();

class AccountInfoScreen extends ConsumerWidget {
  const AccountInfoScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(profileViewModelProvider).value;
    final history = ref.watch(historyViewModelProvider).value ?? const <CommandModel>[];

    final id = user == null ? '—' : 'ND-${user.id.toString().padLeft(5, '0')}';
    final created = user?.createdAt == null ? tr('Not recorded') : DateFormat('d MMM yyyy').format(user!.createdAt!);
    final now = DateTime.now();
    final month = history.where((c) {
      final d = _when(c.createdAt);
      return d != null && d.year == now.year && d.month == now.month;
    }).toList();
    final done = month.where((c) => c.status == 'completed').length;

    Widget info(IconData icon, String label, Widget value) => ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 12, 10),
            child: Row(children: [
              Icon(icon, size: 22, color: NeuroColors.accent(context)),
              const SizedBox(width: 14),
              ConstrainedBox(constraints: const BoxConstraints(maxWidth: 130), child: Text(tr(label), style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: NeuroColors.title(context)))),
              const SizedBox(width: 12),
              Expanded(child: Align(alignment: AlignmentDirectional.centerEnd, child: value)),
            ]),
          ),
        );
    Text muted(String s) => Text(s, textAlign: TextAlign.end, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: NeuroColors.muted(context)));

    final sections = <Widget>[
      SettingsGroup(header: 'Account', dividerIndent: 52, children: [
        info(Icons.person_outline_rounded, 'Name', muted(user?.name ?? '—')),
        info(Icons.mail_outline_rounded, 'Email', SelectableText(user?.email ?? '—', textAlign: TextAlign.end, style: TextStyle(fontSize: 14, color: NeuroColors.muted(context)))),
        info(
          Icons.badge_outlined,
          'User ID',
          Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: muted(id)),
            IconButton(
              tooltip: tr('Copy'),
              visualDensity: VisualDensity.compact,
              onPressed: user == null
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: id));
                      if (context.mounted) showStatusSnackBar(context, tr('User ID copied.'));
                    },
              icon: const Icon(Icons.copy_rounded, size: 18, color: kChevronGrey),
            ),
          ]),
        ),
        info(
          Icons.login_rounded,
          'Sign-in method',
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.alternate_email_rounded, size: 16, color: kChevronGrey),
            const SizedBox(width: 6),
            Flexible(child: muted(tr('Email & password'))),
          ]),
        ),
        info(Icons.calendar_month_outlined, 'Account created', muted(created)),
      ]),
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(gradient: kBrandGradient, borderRadius: BorderRadius.circular(22), boxShadow: [BoxShadow(color: const Color(0xFF4F46E5).withValues(alpha: 0.3), blurRadius: 20, offset: const Offset(0, 8))]),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.workspace_premium_rounded, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(child: Text(tr('Free plan'), style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF4F46E5), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionScreen())),
              child: Text(tr('Upgrade'), style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 4),
          Text(tr('Everything is included during early access.'), style: const TextStyle(color: Colors.white70, fontSize: 13)),
          const SizedBox(height: 18),
          Row(children: [
            Expanded(child: Text(trf('{n} tasks run this month', {'n': month.length}), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
            Text(trf('{n} completed', {'n': done}), style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
          ]),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: month.isEmpty ? 0 : done / month.length),
              duration: kAnimSlow,
              curve: kAnimCurve,
              builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 8, backgroundColor: Colors.white24, valueColor: const AlwaysStoppedAnimation(Colors.white)),
            ),
          ),
        ]),
      ),
      SettingsGroup(header: 'Security', children: [
        SettingsRow(icon: Icons.password_rounded, colors: NeuroColors.system, title: 'Change password', subtitle: 'We email you a code to set a new one', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ForgotPasswordScreen()))),
        SettingsRow(icon: Icons.link_rounded, colors: NeuroColors.email, title: 'Linked accounts', subtitle: 'Email accounts open in your PC browsers', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EmailAccountsScreen()))),
      ]),
    ];

    return SubScreen(
      title: 'Account Information',
      child: RefreshIndicator(
        onRefresh: () async {
          await ref.read(profileViewModelProvider.notifier).refresh();
          ref.read(historyViewModelProvider.notifier).refresh();
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [for (var i = 0; i < sections.length; i++) Padding(padding: const EdgeInsets.only(bottom: 20), child: FadeSlideIn.stagger(index: i, child: sections[i]))],
        ),
      ),
    );
  }
}
