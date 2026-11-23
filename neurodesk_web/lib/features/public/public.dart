import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/shell.dart';
import '../../core/widgets.dart';

class PublicLayout extends ConsumerWidget {
  final Widget child;
  const PublicLayout({super.key, required this.child});

  static const links = [('Features', '/features'), ('Pricing', '/pricing'), ('Documentation', '/documentation'), ('FAQ', '/faq'), ('Contact', '/contact')];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    final mobile = isNarrow(context); // below ~1040px the links move into a menu so the header never overflows
    return Scaffold(
      drawer: mobile
          ? Drawer(backgroundColor: C.surface, child: SafeArea(child: ListView(padding: const EdgeInsets.all(12), children: [
              const Padding(padding: EdgeInsets.all(12), child: Logo()),
              for (final l in links) ListTile(title: Text(l.$1), onTap: () { Navigator.pop(context); context.go(l.$2); }),
              const Divider(),
              if (s.signedIn) ListTile(title: const Text('My account'), onTap: () { Navigator.pop(context); context.go('/app'); }) else ...[
                ListTile(title: const Text('Sign in'), onTap: () { Navigator.pop(context); context.go('/login'); }),
                ListTile(title: const Text('Get started'), onTap: () { Navigator.pop(context); context.go('/register'); }),
              ],
            ])))
          : null,
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(children: [
            Container(
              height: 68, padding: EdgeInsets.symmetric(horizontal: mobile ? 8 : 32),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.border))),
              child: Row(children: [
                if (mobile) Builder(builder: (c) => IconButton(tooltip: 'Menu', icon: const Icon(Icons.menu), onPressed: () => Scaffold.of(c).openDrawer())),
                InkWell(onTap: () => context.go('/'), child: const Logo()),
                const Spacer(),
                if (!mobile) for (final l in links) TextButton(onPressed: () => context.go(l.$2), child: Text(l.$1, style: const TextStyle(color: C.text))),
                const SizedBox(width: 8),
                if (s.signedIn)
                  FilledButton(onPressed: () => context.go('/app'), child: const Text('My account'))
                else ...[
                  if (!mobile) TextButton(onPressed: () => context.go('/login'), child: const Text('Sign in')),
                  FilledButton(onPressed: () => context.go('/register'), child: Text(mobile ? 'Sign up' : 'Get started')),
                ],
              ]),
            ),
            ConstrainedBox(constraints: BoxConstraints(minHeight: MediaQuery.sizeOf(context).height - 300), child: child),
            const _Footer(),
          ]),
        ),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer();
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity, padding: const EdgeInsets.fromLTRB(24, 28, 24, 20), color: C.surface,
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1100), child: LayoutBuilder(builder: (c, box) {
          final brand = const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Logo(), SizedBox(height: 8), Text('Control your Windows PC from your phone with natural language commands.', style: TextStyle(color: C.subtle, fontSize: 13, height: 1.4))]);
          final cols = [
            _col(context, 'Product', [('Features', '/features'), ('Pricing', '/pricing'), ('Documentation', '/documentation')]),
            _col(context, 'Help', [('FAQ', '/faq'), ('Contact', '/contact'), ('Sign in', '/login')]),
            _col(context, 'Legal', [('Privacy', '/privacy'), ('Terms', '/terms')]),
          ];
          if (box.maxWidth < 700) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [brand, const SizedBox(height: 18), Wrap(spacing: 40, runSpacing: 14, children: cols)]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(flex: 4, child: brand), const SizedBox(width: 40), for (final col in cols) Expanded(flex: 2, child: col)]);
        }))),
      );

  Widget _col(BuildContext c, String title, List<(String, String)> links) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        for (final l in links) InkWell(onTap: () => c.go(l.$2), child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(l.$1, style: const TextStyle(color: C.subtle, fontSize: 13)))),
      ]);
}

/// Lays children out in rows of [cols] whose cards all have the height of the tallest card in their row.
class EqualGrid extends StatelessWidget {
  final List<Widget> children;
  final int Function(double width) columns;
  final double gap;
  const EqualGrid({super.key, required this.children, required this.columns, this.gap = 16});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (c, box) {
        final cols = columns(box.maxWidth).clamp(1, 6);
        final rows = <Widget>[];
        for (var i = 0; i < children.length; i += cols) {
          final slice = children.sublist(i, (i + cols).clamp(0, children.length));
          rows.add(IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var j = 0; j < cols; j++) ...[
              if (j > 0) SizedBox(width: gap),
              Expanded(child: j < slice.length ? slice[j] : const SizedBox.shrink()),
            ],
          ])));
          if (i + cols < children.length) rows.add(SizedBox(height: gap));
        }
        return Column(children: rows);
      });
}

int _threeCols(double w) => w > 640 ? 3 : 1; // never a lone card on a second row

// ---------------------------------------------------------------------------------------------- landing
const _how = <(IconData, String, String)>[
  (Icons.phone_iphone, '1. Ask from your phone', 'Type or speak a request in the NeuroDesk mobile app: English, Urdu or Roman Urdu.'),
  (Icons.psychology_outlined, '2. NeuroDesk plans it', 'The server understands the request, builds a step-by-step plan and checks the risk of every step.'),
  (Icons.desktop_windows_outlined, '3. Your PC does it', 'The Windows agent carries the steps out, asks you before sensitive ones, and reports back.'),
];

const _can = <(IconData, String, String)>[
  (Icons.apps, 'Apps and windows', 'Open, close, snap and list apps and windows.'),
  (Icons.folder_open, 'Files', 'List, search, copy, move, zip and send files. Deleting goes to the Recycle Bin.'),
  (Icons.public, 'Browser', 'Search, open and switch tabs and navigate through the NeuroDesk browser extension.'),
  (Icons.terminal, 'Terminal', 'Run PowerShell commands you asked for, always with your approval.'),
  (Icons.mail_outline, 'E-mail', 'Summarise your inbox and send mail from a connected account.'),
  (Icons.edit_note, 'Forms', 'Fill web forms from details you saved, and ask before submitting.'),
  (Icons.cast_connected, 'Remote desktop', 'See your PC\'s real screen on your phone and control its mouse and keyboard.'),
  (Icons.visibility_outlined, 'Watch the AI work', 'Follow what the AI is doing on your PC in real time. Pause, stop or take over any moment.'),
  (Icons.history, 'History and alerts', 'Every task with its result, and notifications for results and permission questions.'),
];

const _secure = <(IconData, String, String)>[
  (Icons.verified_user_outlined, 'You approve risky actions', 'Sensitive and dangerous steps wait for your permission on the phone.'),
  (Icons.qr_code_2, 'Paired devices', 'Each PC is paired with a QR code and has its own credential you can revoke.'),
  (Icons.history_toggle_off, 'Activity history', 'Every task and permission decision is recorded in your history.'),
];

class LandingPage extends ConsumerWidget {
  const LandingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mobile = isMobile(context);
    return Column(children: [
      Container(
        width: double.infinity, padding: EdgeInsets.symmetric(vertical: mobile ? 40 : 72, horizontal: 24),
        decoration: BoxDecoration(gradient: RadialGradient(center: const Alignment(0, -1), radius: 1.3, colors: [C.primary.withValues(alpha: 0.35), C.bg])),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: Column(children: [
          const StatusBadge('trialing', label: 'AI desktop automation'),
          const SizedBox(height: 18),
          Text('Control your Windows PC\nfrom your phone, in natural language.', textAlign: TextAlign.center, style: TextStyle(fontSize: mobile ? 28 : 44, fontWeight: FontWeight.w800, height: 1.15)),
          const SizedBox(height: 16),
          const Text('NeuroDesk Ai understands what you ask, plans the steps, and your PC carries them out: opening apps, managing files, driving the browser, and showing you its screen live. It always asks before anything risky.',
              textAlign: TextAlign.center, style: TextStyle(color: C.subtle, fontSize: 16, height: 1.5)),
          const SizedBox(height: 26),
          Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
            FilledButton(onPressed: () => context.go('/register'), child: const Text('Create your account')),
            OutlinedButton(onPressed: () => context.go('/documentation'), child: const Text('Read the guide')),
          ]),
        ]))),
      ),
      _Section(title: 'How it works', child: _Cards(_how)),
      _Section(title: 'What it can do', child: _Cards(_can)),
      const _PricingPreview(),
      const _Reviews(),
      _Section(title: 'Security and privacy', child: _Cards(_secure)),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 36),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1100), child: SizedBox(width: double.infinity, child: DashCard(padding: const EdgeInsets.all(24), child: LayoutBuilder(builder: (c, box) {
          final text = const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Ready to try it?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            SizedBox(height: 4),
            Text('Create an account, pair your PC and send your first command.', style: TextStyle(color: C.subtle)),
          ]);
          final buttons = Wrap(spacing: 12, runSpacing: 12, children: [
            FilledButton(onPressed: () => context.go('/register'), child: const Text('Get started')),
            OutlinedButton(onPressed: () => context.go('/faq'), child: const Text('Read the FAQ')),
          ]);
          return box.maxWidth > 640
              ? Row(children: [Expanded(child: text), const SizedBox(width: 24), buttons])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [text, const SizedBox(height: 16), buttons]);
        }))))),
      ),
    ]);
  }
}

class _Section extends StatelessWidget {
  final String title;
  final Widget child;
  const _Section({required this.title, required this.child});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 24),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1100), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
          const SizedBox(height: 18),
          child,
        ]))),
      );
}

class _Cards extends StatelessWidget {
  final List<(IconData, String, String)> items;
  const _Cards(this.items);
  @override
  Widget build(BuildContext context) => EqualGrid(
        columns: _threeCols,
        children: [
          for (final i in items)
            DashCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(i.$1, color: C.light, size: 28), const SizedBox(height: 12),
              Text(i.$2, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)), const SizedBox(height: 6),
              Text(i.$3, style: const TextStyle(color: C.subtle, height: 1.4)),
            ])),
        ],
      );
}

class _PricingPreview extends ConsumerWidget {
  const _PricingPreview();
  @override
  Widget build(BuildContext context, WidgetRef ref) => _Section(
        title: 'Simple monthly pricing',
        child: AsyncView<List>(
          load: () async => await ref.read(apiProvider).get('/portal/plans') as List,
          skeletonRows: 2,
          builder: (c, plans, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            PlanGrid(plans: plans.cast<Map<String, dynamic>>(), onChoose: (p) => context.go('/register')),
            const SizedBox(height: 8),
            TextButton(onPressed: () => context.go('/pricing'), child: const Text('Compare all plans')),
          ]),
        ),
      );
}

// ---------------------------------------------------------------------------------------------- plans
class PlanGrid extends StatelessWidget {
  final List<Map<String, dynamic>> plans;
  final void Function(Map<String, dynamic> plan) onChoose;
  final String actionLabel;
  final int? currentPlanId;
  const PlanGrid({super.key, required this.plans, required this.onChoose, this.actionLabel = 'Get started', this.currentPlanId});

  @override
  Widget build(BuildContext context) {
    if (plans.isEmpty) return const EmptyState(icon: Icons.sell_outlined, title: 'No plans are available right now');
    return EqualGrid(
      columns: (w) => w > 640 ? plans.length.clamp(1, 3) : 1,
      children: [for (final p in plans) PlanCard(plan: p, onChoose: () => onChoose(p), actionLabel: actionLabel, current: currentPlanId == p['id'])],
    );
  }
}

class PlanCard extends StatelessWidget {
  final Map<String, dynamic> plan;
  final VoidCallback onChoose;
  final String actionLabel;
  final bool current;
  const PlanCard({super.key, required this.plan, required this.onChoose, required this.actionLabel, this.current = false});

  String _limit(String label, dynamic v) => v == null ? '$label: unlimited' : '$label: $v';

  @override
  Widget build(BuildContext context) {
    final featured = plan['is_featured'] == true;
    return Container(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: featured ? C.primary : C.border, width: featured ? 2 : 1), color: C.surface,
          boxShadow: featured ? [BoxShadow(color: C.primary.withValues(alpha: 0.25), blurRadius: 24)] : null),
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Expanded(child: Text('${plan['name']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800))), if (featured) const StatusBadge('trialing', label: 'Popular'), if (current) const StatusBadge('active', label: 'Current')]),
        if ('${plan['description'] ?? ''}'.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${plan['description']}', style: const TextStyle(color: C.subtle))),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(money(plan['price_monthly_cents'], '${plan['currency']}'), style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w800)),
          const Padding(padding: EdgeInsets.only(bottom: 8, left: 4), child: Text('/ month', style: TextStyle(color: C.subtle))),
        ]),
        if ((plan['trial_days'] ?? 0) > 0) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${plan['trial_days']}-day free trial', style: const TextStyle(color: C.success, fontSize: 12))),
        const SizedBox(height: 16),
        for (final f in (plan['features'] as List? ?? [])) _line('$f'),
        const Divider(height: 24),
        _line(_limit('Devices', plan['max_devices']), subtle: true),
        _line(_limit('AI requests / month', plan['ai_requests_per_month']), subtle: true),
        _line(_limit('Automation tasks / month', plan['automation_tasks_per_month']), subtle: true),
        _line(plan['storage_mb'] == null ? 'Storage: unlimited' : 'Storage: ${plan['storage_mb']} MB', subtle: true),
        _line('Support: ${titleCase('${plan['support_level']}')}', subtle: true),
        const Spacer(),
        const SizedBox(height: 16),
        SizedBox(width: double.infinity, child: featured ? FilledButton(onPressed: current ? null : onChoose, child: Text(current ? 'Your plan' : actionLabel)) : OutlinedButton(onPressed: current ? null : onChoose, child: Text(current ? 'Your plan' : actionLabel))),
      ]),
    );
  }

  Widget _line(String t, {bool subtle = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(subtle ? Icons.circle : Icons.check_circle, size: subtle ? 6 : 16, color: subtle ? C.subtle : C.success),
          SizedBox(width: subtle ? 12 : 8),
          Expanded(child: Text(t, style: TextStyle(color: subtle ? C.subtle : C.text, fontSize: 13))),
        ]),
      );
}

class PricingPage extends ConsumerWidget {
  const PricingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => PageContainer(
        scroll: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Center(child: Text('Choose your plan', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800))),
          const SizedBox(height: 8),
          const Center(child: Text('All plans are billed monthly. Pay by bank transfer and upload your receipt; your plan is activated within 24 to 48 hours after verification.', textAlign: TextAlign.center, style: TextStyle(color: C.subtle))),
          const SizedBox(height: 28),
          AsyncView<List>(
            load: () async => await ref.read(apiProvider).get('/portal/plans') as List,
            skeletonRows: 3,
            builder: (c, plans, _) => PlanGrid(plans: plans.cast<Map<String, dynamic>>(), onChoose: (p) => context.go(ref.read(sessionProvider).signedIn ? '/app/subscription?plan=${p['id']}' : '/register')),
          ),
        ]),
      );
}

// ---------------------------------------------------------------------------------------------- features
const _featureGroups = <(IconData, String, String, String, String)>[
  (Icons.cast_connected, 'Remote desktop', 'See your PC\'s real screen live on your phone and use its mouse and keyboard, for any program. You choose who is in control: you, the AI, or both.', 'A paired Windows PC that is on and online. You approve each session on the PC.', 'A banner stays on top of the PC while a session runs. Risky input asks you first. Sessions end after 4 hours.'),
  (Icons.visibility_outlined, 'Remote view: watch the AI work', 'Watch what the AI is doing on your PC in real time, then pause, resume, stop or take over with one tap.', 'Remote desktop session (or browser view for browser tasks).', 'Pausing waits where the task is; Stop cancels it.'),
  (Icons.psychology_outlined, 'AI command understanding', 'Turns a plain request in English, Urdu or Roman Urdu into a checked plan of steps.', 'An internet connection to the NeuroDesk server.', 'Very unclear requests make it ask a clarifying question instead of guessing.'),
  (Icons.desktop_windows_outlined, 'Desktop automation', 'Open and close apps, arrange windows and read what is on screen.', 'A paired Windows PC that is switched on and online.', 'Some apps with unusual interfaces cannot be controlled reliably.'),
  (Icons.folder_open, 'File management', 'List, search, copy, move, rename, zip, extract and send files and folders.', 'File permission granted on the phone.', 'Deleting needs approval and goes to the Recycle Bin. Searches match names, not contents.'),
  (Icons.public, 'Browser automation', 'Search, open and switch tabs and navigate through a browser extension.', 'The NeuroDesk browser extension installed in the browser.', 'Works with the browsers the extension supports.'),
  (Icons.apps, 'Application management', 'Open, close and list apps, install or update software with winget, open projects in IDEs.', 'Windows Package Manager for software installs.', 'Installing, uninstalling and force-closing always ask first.'),
  (Icons.terminal, 'Terminal automation', 'Run PowerShell commands and project commands such as build, install and test.', 'Terminal permission granted on the phone.', 'Commands always need your approval.'),
  (Icons.mail_outline, 'E-mail automation', 'Summarise the inbox (Outlook or Gmail) and send e-mail from a connected account.', 'A connected mail account; Outlook must be open for Outlook summaries.', 'Sending follows your e-mail send policy.'),
  (Icons.edit_note, 'Form automation', 'Fill web forms from details you saved and ask before submitting.', 'Saved form details and the browser extension.', 'Sensitive fields are never filled without your approval.'),
  (Icons.devices_other, 'Device connectivity', 'Pair PCs by QR code, see which are online, and revoke any of them.', 'A phone and a PC with internet access.', 'A device shows online only while it reports in.'),
  (Icons.history, 'Task history and monitoring', 'Every task with its result, plus notifications for results and permission questions.', 'None.', 'History is kept for your account only.'),
  (Icons.star_outline, 'Feedback and support', 'Rate the app and send feedback from the mobile or desktop app, or open a support ticket with screenshots.', 'A signed-in account.', 'None.'),
];

class FeaturesPage extends StatelessWidget {
  const FeaturesPage({super.key});
  @override
  Widget build(BuildContext context) => PageContainer(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const PageTitle('Features', subtitle: 'What NeuroDesk Ai can do today, what it needs, and where its limits are.'),
          for (final f in _featureGroups)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: DashCard(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(f.$1, color: C.light, size: 30), const SizedBox(width: 16),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(f.$2, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)), const SizedBox(height: 6),
                  Text(f.$3, style: const TextStyle(height: 1.4)), const SizedBox(height: 8),
                  _kv('Requires', f.$4), _kv('Limits', f.$5),
                ])),
              ])),
            ),
        ]),
      );

  Widget _kv(String k, String v) => Padding(padding: const EdgeInsets.only(top: 2), child: Text.rich(TextSpan(children: [TextSpan(text: '$k: ', style: const TextStyle(color: C.light, fontWeight: FontWeight.w600)), TextSpan(text: v, style: const TextStyle(color: C.subtle))]), style: const TextStyle(fontSize: 13)));
}

// ---------------------------------------------------------------------------------------------- faq / contact / legal
class FaqPage extends ConsumerStatefulWidget {
  const FaqPage({super.key});
  @override
  ConsumerState<FaqPage> createState() => _FaqPageState();
}

class _FaqPageState extends ConsumerState<FaqPage> {
  String q = '';

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 820,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const PageTitle('Frequently asked questions'),
          SearchField(hint: 'Search questions', width: double.infinity, onSearch: (v) => setState(() => q = v.toLowerCase())),
          const SizedBox(height: 16),
          AsyncView<List>(
            load: () async => await ref.read(apiProvider).get('/portal/faqs') as List,
            builder: (c, list, _) {
              final shown = list.where((f) => q.isEmpty || '${f['question']} ${f['answer']}'.toLowerCase().contains(q)).toList();
              if (shown.isEmpty) return const EmptyState(icon: Icons.search_off, title: 'No questions match your search');
              return Column(children: [
                for (final f in shown)
                  Padding(padding: const EdgeInsets.only(bottom: 10), child: Card(child: Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(title: Text('${f['question']}', style: const TextStyle(fontWeight: FontWeight.w600)), childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16), expandedAlignment: Alignment.centerLeft,
                        children: [Text('${f['answer']}', style: const TextStyle(color: C.subtle, height: 1.5))]),
                  ))),
              ]);
            },
          ),
        ]),
      );
}

class ContactPage extends ConsumerWidget {
  const ContactPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(sessionProvider).signedIn;
    return PageContainer(
      maxWidth: 760,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageTitle('Contact us', subtitle: 'The fastest way to reach support is a ticket. You can attach screenshots.'),
        DashCard(title: 'Open a support ticket', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Tickets keep the whole conversation in one place and you are notified when support replies.', style: TextStyle(color: C.subtle)),
          const SizedBox(height: 14),
          FilledButton(onPressed: () => context.go(signedIn ? '/app/support/new' : '/login'), child: Text(signedIn ? 'Create a ticket' : 'Sign in to create a ticket')),
        ])),
        const SizedBox(height: 14),
        DashCard(title: 'Self-service help', child: Wrap(spacing: 10, runSpacing: 10, children: [
          OutlinedButton(onPressed: () => context.go('/documentation'), child: const Text('Documentation')),
          OutlinedButton(onPressed: () => context.go('/faq'), child: const Text('FAQ')),
          OutlinedButton(onPressed: () => context.go('/documentation/troubleshooting'), child: const Text('Troubleshooting')),
        ])),
      ]),
    );
  }
}

class LegalPage extends StatelessWidget {
  final String kind;
  const LegalPage(this.kind, {super.key});

  @override
  Widget build(BuildContext context) {
    final privacy = kind == 'privacy';
    final sections = privacy
        ? const [
            ('What we store', 'Your name, e-mail, a hashed password, your paired devices, your task history and the pictures you attach to payments and support tickets.'),
            ('What we do not do', 'We never ask for your card number or bank password. Payments are bank transfers: you upload a receipt picture and an administrator checks it.'),
            ('Who can see it', 'Only you and, when you contact support or pay, the staff who handle your ticket or payment. Staff actions on accounts are recorded in an audit log.'),
            ('Your choices', 'You can revoke devices, change your password and ask support to delete your account.'),
          ]
        : const [
            ('The service', 'NeuroDesk Ai lets you control your own PC from your phone. You are responsible for the PCs you pair and for the requests you approve.'),
            ('Subscriptions', 'Plans are paid by bank transfer. A subscription starts after an administrator verifies your receipt, usually within 24 to 48 hours. Cancelling keeps your plan until the end of the paid period.'),
            ('Acceptable use', 'Do not use NeuroDesk to access computers or accounts you do not own or have permission to use.'),
            ('Changes', 'Prices and plan limits can change for new subscriptions; an existing subscription keeps the terms it started with.'),
          ];
    return PageContainer(
      maxWidth: 780,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        PageTitle(privacy ? 'Privacy policy' : 'Terms of service'),
        const DashCard(child: Text('This is a plain-language summary and a template. Have it reviewed by a legal adviser before you launch commercially.', style: TextStyle(color: C.warning))),
        const SizedBox(height: 16),
        for (final s in sections) Padding(padding: const EdgeInsets.only(bottom: 16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(s.$1, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)), const SizedBox(height: 4), Text(s.$2, style: const TextStyle(color: C.subtle, height: 1.5))])),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------------------------- ratings poster
/// What people rated and wrote in the apps' rating pop-up: a poster with the average and the split by stars, then the
/// latest written feedback. Shown only when at least one person has rated.
class _Reviews extends ConsumerWidget {
  const _Reviews();

  @override
  Widget build(BuildContext context, WidgetRef ref) => FutureBuilder<dynamic>(
        future: ref.read(apiProvider).get('/portal/reviews'),
        builder: (context, snap) {
          final d = snap.data;
          if (d is! Map || (d['count'] ?? 0) == 0) return const SizedBox.shrink();
          final avg = (d['average'] as num).toDouble();
          final count = d['count'] as int;
          final dist = Map<String, dynamic>.from(d['distribution'] as Map);
          final items = (d['reviews'] as List).cast<Map>();
          final mobile = isMobile(context);
          Widget stars(double v, double size) => Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 1; i <= 5; i++) Icon(v >= i - 0.25 ? Icons.star_rounded : (v >= i - 0.75 ? Icons.star_half_rounded : Icons.star_outline_rounded), size: size, color: const Color(0xFFFBBF24)),
              ]);
          final poster = Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(gradient: C.gradient, borderRadius: BorderRadius.circular(24)),
            child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 40, runSpacing: 20, children: [
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text(avg.toStringAsFixed(1), style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w900, color: Colors.white, height: 1)),
                const SizedBox(height: 8),
                stars(avg, 26),
                const SizedBox(height: 6),
                Text('Rated by $count ${count == 1 ? 'user' : 'users'}', style: const TextStyle(color: Colors.white70)),
              ]),
              SizedBox(width: 260, child: Column(children: [
                for (var s = 5; s >= 1; s--)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
                    SizedBox(width: 14, child: Text('$s', style: const TextStyle(color: Colors.white))),
                    const Icon(Icons.star_rounded, size: 14, color: Color(0xFFFBBF24)),
                    const SizedBox(width: 8),
                    Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(minHeight: 8, value: count == 0 ? 0 : ((dist['$s'] ?? 0) as int) / count, backgroundColor: Colors.white24, color: Colors.white))),
                    const SizedBox(width: 8),
                    SizedBox(width: 26, child: Text('${dist['$s'] ?? 0}', textAlign: TextAlign.end, style: const TextStyle(color: Colors.white70, fontSize: 12))),
                  ])),
              ])),
            ]),
          );
          return _Section(title: 'Loved by our users', child: Column(children: [
            poster,
            if (items.isNotEmpty) ...[
              const SizedBox(height: 18),
              Wrap(spacing: 16, runSpacing: 16, children: [
                for (final r in items)
                  SizedBox(
                    width: mobile ? double.infinity : 340,
                    child: DashCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      stars((r['rating'] as int).toDouble(), 18),
                      const SizedBox(height: 8),
                      Text('"${r['message']}"', style: const TextStyle(height: 1.45)),
                      const SizedBox(height: 10),
                      Text(r['name'] as String, style: const TextStyle(color: C.subtle, fontWeight: FontWeight.w600, fontSize: 13)),
                    ])),
                  ),
              ]),
            ],
          ]));
        },
      );
}
