import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/widgets.dart';
import '../public/public.dart';

Map<String, dynamic> _m(dynamic v) => Map<String, dynamic>.from(v as Map);
List<Map<String, dynamic>> _l(dynamic v) => (v as List).map((e) => _m(e)).toList();

// ---------------------------------------------------------------------------------------------- dashboard
class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    return PageContainer(
      child: AsyncView<Map<String, dynamic>>(
        load: () async => _m(await ref.read(apiProvider).get('/portal/dashboard')),
        builder: (c, d, _) {
          final sub = d['subscription'] == null ? null : _m(d['subscription']);
          final devices = _l(d['devices']), cmds = _l(d['recent_commands']), tickets = _l(d['recent_tickets']);
          final online = devices.where((x) => x['status'] == 'online').length;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            PageTitle('Welcome, ${s.name.split(' ').first}', subtitle: 'Here is what is happening with your account.'),
            FutureBuilder(
              future: ref.read(apiProvider).get('/portal/announcements'),
              builder: (c, a) {
                final list = a.data is List ? _l(a.data) : <Map<String, dynamic>>[];
                if (list.isEmpty) return const SizedBox.shrink();
                final x = list.first;
                return Padding(padding: const EdgeInsets.only(bottom: 16), child: DashCard(child: Row(children: [
                  const Icon(Icons.campaign_outlined, color: C.warning), const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${x['title']}', style: const TextStyle(fontWeight: FontWeight.w700)), if ('${x['body']}'.isNotEmpty) Text('${x['body']}', style: const TextStyle(color: C.subtle))])),
                ])));
              },
            ),
            StatGrid([
              StatCard(label: 'Subscription', value: sub == null ? 'No plan' : '${sub['plan_name']}', icon: Icons.workspace_premium_outlined, hint: sub == null ? 'Choose a plan' : titleCase('${sub['status']}')),
              StatCard(label: sub?['cancel_at_period_end'] == true ? 'Ends on' : 'Renews / ends', value: sub == null ? '—' : fmtDate(sub['current_period_end']), icon: Icons.event_outlined),
              StatCard(label: 'Connected PCs', value: '${devices.length}', icon: Icons.desktop_windows_outlined, hint: '$online online'),
              StatCard(label: 'Unread notifications', value: '${d['unread_notifications']}', icon: Icons.notifications_outlined),
            ]),
            const SizedBox(height: 18),
            LayoutBuilder(builder: (c, box) {
              final two = box.maxWidth > 760;
              final left = DashCard(title: 'Recent activity', child: cmds.isEmpty
                  ? const EmptyState(icon: Icons.history, title: 'No commands yet', message: 'Send a request from the mobile app and it shows up here.')
                  : Column(children: [for (final x in cmds) ListTile(contentPadding: EdgeInsets.zero, dense: true, title: Text('${x['command']}', maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(fmtDate(x['created_at'], time: true)), trailing: StatusBadge('${x['status']}'))]));
              final right = DashCard(title: 'Recent tickets', trailing: TextButton(onPressed: () => context.go('/app/support'), child: const Text('All')), child: tickets.isEmpty
                  ? EmptyState(icon: Icons.support_agent, title: 'No tickets', message: 'Need help? Open a ticket and attach a screenshot.', action: OutlinedButton(onPressed: () => context.go('/app/support/new'), child: const Text('New ticket')))
                  : Column(children: [for (final t in tickets) ListTile(contentPadding: EdgeInsets.zero, dense: true, title: Text('${t['subject']}', maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(fmtDate(t['updated_at'])), trailing: StatusBadge('${t['status']}'), onTap: () => context.go('/app/support/${t['id']}'))]));
              return two ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: left), const SizedBox(width: 16), Expanded(child: right)]) : Column(children: [left, const SizedBox(height: 16), right]);
            }),
            const SizedBox(height: 18),
            DashCard(title: 'Quick links', child: Wrap(spacing: 10, runSpacing: 10, children: [
              OutlinedButton.icon(onPressed: () => context.go('/app/subscription'), icon: const Icon(Icons.workspace_premium_outlined, size: 18), label: const Text('Subscription')),
              OutlinedButton.icon(onPressed: () => context.go('/app/devices'), icon: const Icon(Icons.desktop_windows_outlined, size: 18), label: const Text('Devices')),
              OutlinedButton.icon(onPressed: () => context.go('/documentation/install-agent'), icon: const Icon(Icons.download_outlined, size: 18), label: const Text('Install the agent')),
              OutlinedButton.icon(onPressed: () => context.go('/app/support/new'), icon: const Icon(Icons.support_agent, size: 18), label: const Text('Get help')),
            ])),
          ]);
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------- subscription
class SubscriptionPage extends ConsumerStatefulWidget {
  final int? planId;
  final String? cycle;
  const SubscriptionPage({super.key, this.planId, this.cycle});
  @override
  ConsumerState<SubscriptionPage> createState() => _SubscriptionPageState();
}

class _SubscriptionPageState extends ConsumerState<SubscriptionPage> {
  static const cycle = 'monthly'; // plans are billed monthly
  int _version = 0;
  bool _opened = false;

  Future<Map<String, dynamic>> _load() async {
    final api = ref.read(apiProvider);
    final r = await Future.wait([api.get('/portal/subscription'), api.get('/portal/plans'), api.get('/portal/payment-info')]);
    return {'sub': _m(r[0]), 'plans': _l(r[1]), 'bank': _m(r[2])};
  }

  Future<void> _cancel(Map<String, dynamic> sub) async {
    final ok = await confirm(context, 'Cancel subscription?', 'Your ${sub['plan_name']} plan stays active until ${fmtDate(sub['current_period_end'])}, then it ends. You can undo this before then.', action: 'Cancel subscription', danger: true);
    if (!ok) return;
    try { await ref.read(apiProvider).post('/portal/subscription/cancel'); if (mounted) { toast(context, 'Cancellation scheduled.'); setState(() => _version++); } } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  Future<void> _resume() async {
    try { await ref.read(apiProvider).post('/portal/subscription/resume'); if (mounted) { toast(context, 'Your subscription will continue.'); setState(() => _version++); } } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  Future<void> _pay(Map<String, dynamic> plan, Map<String, dynamic> bank, Map<String, dynamic>? sub) async {
    final change = sub == null ? 'Subscribe to' : (sub['plan_id'] == plan['id'] ? 'Renew' : ((plan['price_monthly_cents'] as int) >= (sub['terms']?['price_monthly_cents'] ?? 0) ? 'Upgrade to' : 'Switch to'));
    final done = await showDialog<bool>(context: context, builder: (c) => _PayDialog(plan: plan, cycle: cycle, bank: bank, title: '$change ${plan['name']}'));
    if (done == true && mounted) setState(() => _version++);
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        child: AsyncView<Map<String, dynamic>>(
          key: ValueKey(_version),
          load: _load,
          builder: (c, d, reload) {
            final subInfo = _m(d['sub']);
            final sub = subInfo['subscription'] == null ? null : _m(subInfo['subscription']);
            final plans = _l(d['plans']);
            final bank = _m(d['bank']);
            if (!_opened && widget.planId != null) {
              _opened = true;
              final p = plans.where((x) => x['id'] == widget.planId).toList();
              if (p.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _pay(p.first, bank, sub));
            }
            final history = _l(subInfo['history']);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const PageTitle('My subscription', subtitle: 'Plans are paid by bank transfer. Upload your receipt and an admin activates your plan within 24 to 48 hours.'),
              if ((subInfo['pending_payments'] ?? 0) > 0)
                Padding(padding: const EdgeInsets.only(bottom: 14), child: DashCard(child: Row(children: [
                  const Icon(Icons.hourglass_top, color: C.warning), const SizedBox(width: 12),
                  Expanded(child: Text('${subInfo['pending_payments']} payment(s) waiting for verification. This usually takes 24 to 48 hours; you will get a notification.')),
                  TextButton(onPressed: () => context.go('/app/billing'), child: const Text('View')),
                ]))),
              DashCard(title: 'Current plan', child: sub == null
                  ? const EmptyState(icon: Icons.workspace_premium_outlined, title: 'You have no active plan', message: 'Choose a plan below to get started.')
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [Text('${sub['plan_name']}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)), const SizedBox(width: 10), StatusBadge('${sub['status']}'), if (sub['is_complimentary'] == true) ...[const SizedBox(width: 8), const StatusBadge('trialing', label: 'Complimentary')]]),
                      const SizedBox(height: 14),
                      Wrap(spacing: 32, runSpacing: 12, children: [
                        _fact('Billing cycle', titleCase('${sub['billing_cycle']}')), _fact('Started', fmtDate(sub['started_at'])),
                        _fact(sub['cancel_at_period_end'] == true ? 'Ends on' : 'Renews / expires', fmtDate(sub['current_period_end'])),
                        _fact('Devices', '${subInfo['entitlements']['devices_used']} of ${subInfo['entitlements']['max_devices'] ?? 'unlimited'}'),
                      ]),
                      if (sub['cancel_at_period_end'] == true) const Padding(padding: EdgeInsets.only(top: 12), child: Text('Cancellation scheduled: the plan ends at the end of the paid period.', style: TextStyle(color: C.warning))),
                      const SizedBox(height: 16),
                      Wrap(spacing: 10, runSpacing: 10, children: [
                        for (final p in plans) if (p['id'] == sub['plan_id']) FilledButton(onPressed: () => _pay(p, bank, sub), child: const Text('Renew')),
                        if (sub['cancel_at_period_end'] == true) OutlinedButton(onPressed: _resume, child: const Text('Keep my subscription')) else OutlinedButton(onPressed: () => _cancel(sub), child: const Text('Cancel subscription')),
                      ]),
                    ])),
              const SizedBox(height: 22),
              const Text('Plans', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              PlanGrid(plans: plans, currentPlanId: sub?['plan_id'] as int?, actionLabel: sub == null ? 'Subscribe' : 'Switch to this plan', onChoose: (p) => _pay(p, bank, sub)),
              const SizedBox(height: 22),
              DashCard(title: 'Subscription history', child: history.isEmpty
                  ? const Text('Nothing yet.', style: TextStyle(color: C.subtle))
                  : Column(children: [for (final h in history) ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.circle, size: 8, color: C.light), title: Text(titleCase('${h['event']}')), subtitle: Text('${h['detail']}'), trailing: Text(fmtDate(h['at'], time: true), style: const TextStyle(color: C.subtle, fontSize: 12)))])),
            ]);
          },
        ),
      );

  Widget _fact(String k, String v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(k, style: const TextStyle(color: C.subtle, fontSize: 12)), const SizedBox(height: 2), Text(v, style: const TextStyle(fontWeight: FontWeight.w700))]);
}

class _PayDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic> plan;
  final String cycle;
  final Map<String, dynamic> bank;
  final String title;
  const _PayDialog({required this.plan, required this.cycle, required this.bank, required this.title});
  @override
  ConsumerState<_PayDialog> createState() => _PayDialogState();
}

class _PayDialogState extends ConsumerState<_PayDialog> {
  final _ref = TextEditingController(), _payer = TextEditingController();
  String get cycle => widget.cycle;
  PickedFile? file;
  bool busy = false;
  String? error;

  int get amount => widget.plan['price_monthly_cents'] as int;

  Future<void> _submit() async {
    if (file == null) return setState(() => error = 'Upload a picture of your payment receipt.');
    setState(() { busy = true; error = null; });
    try {
      await ref.read(apiProvider).form('/portal/subscription/payments', {'plan_id': widget.plan['id'], 'billing_cycle': cycle, 'transaction_ref': _ref.text.trim(), 'payer_name': _payer.text.trim()}, fileField: 'receipt', bytes: file!.bytes, fileName: file!.name);
      if (mounted) { toast(context, 'Receipt received. Your plan is activated within 24 to 48 hours after verification.'); Navigator.pop(context, true); }
    } on ApiError catch (e) {
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.bank;
    final rows = [('Account title', b['account_title']), ('Bank', b['bank_name']), ('Account number', b['account_number']), ('IBAN', b['iban'])].where((r) => '${r.$2 ?? ''}'.isNotEmpty).toList();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(width: 480, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: C.fill, borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('1. Send this amount by bank transfer', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(money(amount, '${widget.plan['currency']}'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: C.light)),
          const SizedBox(height: 8),
          if (rows.isEmpty) const Text('The payment account details have not been set yet. Please contact support before paying.', style: TextStyle(color: C.warning))
          else for (final r in rows) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Row(children: [SizedBox(width: 120, child: Text('${r.$1}', style: const TextStyle(color: C.subtle))), Expanded(child: SelectableText('${r.$2}', style: const TextStyle(fontWeight: FontWeight.w600)))])),
          if ('${b['instructions'] ?? ''}'.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${b['instructions']}', style: const TextStyle(color: C.subtle, fontSize: 12))),
        ])),
        const SizedBox(height: 14),
        const Text('2. Upload your receipt', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        TextField(controller: _payer, decoration: const InputDecoration(labelText: 'Name on the payment (optional)')),
        const SizedBox(height: 10),
        TextField(controller: _ref, decoration: const InputDecoration(labelText: 'Transaction ID / reference (optional)')),
        const SizedBox(height: 10),
        Row(children: [
          OutlinedButton.icon(onPressed: () async { final f = await pickImage(); if (f != null) setState(() => file = f); }, icon: const Icon(Icons.upload_file), label: Text(file == null ? 'Choose receipt picture' : 'Change picture')),
          const SizedBox(width: 10),
          if (file != null) Expanded(child: Text(file!.name, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.subtle))),
        ]),
        if (file != null) Padding(padding: const EdgeInsets.only(top: 10), child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(file!.bytes, height: 140, fit: BoxFit.contain))),
        const SizedBox(height: 10),
        const Text('3. An admin verifies it within 24 to 48 hours and your plan is activated.', style: TextStyle(color: C.subtle, fontSize: 12)),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(error!, style: const TextStyle(color: C.error))),
      ]))),
      actions: [TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: busy ? null : _submit, child: Text(busy ? 'Sending…' : 'Submit receipt'))],
    );
  }
}

// ---------------------------------------------------------------------------------------------- billing
class BillingPage extends ConsumerStatefulWidget {
  const BillingPage({super.key});
  @override
  ConsumerState<BillingPage> createState() => _BillingPageState();
}

class _BillingPageState extends ConsumerState<BillingPage> {
  String? status;
  int page = 1;

  Future<void> _invoice(Map<String, dynamic> p) async {
    try {
      final i = _m(await ref.read(apiProvider).get('/portal/payments/${p['id']}/invoice'));
      if (!mounted) return;
      showDialog(context: context, builder: (c) => AlertDialog(
        title: Text('Invoice ${i['invoice_number']}'),
        content: SizedBox(width: 380, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final r in [('Date', fmtDate(i['date'])), ('Customer', '${i['customer']['name']} (${i['customer']['email']})'), ('Plan', '${i['plan']} · ${titleCase('${i['billing_cycle']}')}'), ('Amount', money(i['amount_cents'], '${i['currency']}')), ('Payment method', '${i['payment_method']}'), ('Reference', '${i['transaction_ref']}'.isEmpty ? '—' : '${i['transaction_ref']}'), ('Status', 'Paid')])
            Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [SizedBox(width: 120, child: Text(r.$1, style: const TextStyle(color: C.subtle))), Expanded(child: Text(r.$2))])),
          const SizedBox(height: 10), const Text('Use your browser\'s print function to save this page as a PDF.', style: TextStyle(color: C.subtle, fontSize: 12)),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ));
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const PageTitle('Billing and payments', subtitle: 'Your bank-transfer receipts and their verification status.'),
          Padding(padding: const EdgeInsets.only(bottom: 14), child: FilterDropdown(label: 'Status', value: status, options: const ['pending', 'approved', 'rejected'], onChanged: (v) => setState(() { status = v; page = 1; }))),
          AsyncView<Map<String, dynamic>>(
            key: ValueKey('$status$page'),
            load: () async => _m(await ref.read(apiProvider).get('/portal/payments', q: {'status': status, 'page': page})),
            builder: (c, d, _) {
              final items = _l(d['items']);
              if (items.isEmpty) return const EmptyState(icon: Icons.receipt_long_outlined, title: 'No payments yet', message: 'When you pay for a plan, your receipt and its status appear here.');
              return Column(children: [
                AppTable(
                  columns: const ['Invoice', 'Date', 'Plan', 'Amount', 'Status', ''],
                  flex: const [1.2, 1.2, 1.4, 1, 1.4, 1.6],
                  rows: [for (final p in items) [
                    cellText(p['invoice_number'] ?? 'Awaiting verification', subtle: p['invoice_number'] == null), cellText(fmtDate(p['created_at'])), cellText('${p['plan_name']} · ${titleCase('${p['billing_cycle']}')}'), cellText(money(p['amount_cents'], '${p['currency']}')),
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [StatusBadge('${p['status']}'), if (p['reject_reason'] != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${p['reject_reason']}', style: const TextStyle(color: C.error, fontSize: 12)))]),
                    Wrap(spacing: 4, children: [
                      TextButton(onPressed: () => showDialog(context: context, builder: (c) => AlertDialog(title: const Text('Your receipt'), content: SizedBox(width: 420, child: AuthImage('/portal/payments/${p['id']}/receipt', height: 360)), actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))])), child: const Text('Receipt')),
                      if (p['status'] == 'approved') TextButton(onPressed: () => _invoice(p), child: const Text('Invoice')),
                    ]),
                  ]],
                ),
                PaginationControls(page: page, total: d['total'] as int, pageSize: d['page_size'] as int, onPage: (p) => setState(() => page = p)),
              ]);
            },
          ),
        ]),
      );
}

// ---------------------------------------------------------------------------------------------- devices
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});
  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  int _v = 0;

  Future<void> _revoke(Map<String, dynamic> d) async {
    final ok = await confirm(context, 'Revoke "${d['device_name']}"?', 'This PC will be disconnected and its queued tasks cancelled. To use it again you must pair it with a new QR code.', action: 'Revoke access', danger: true);
    if (!ok) return;
    try { await ref.read(apiProvider).post('/devices/${d['id']}/revoke'); if (mounted) { toast(context, 'Device revoked.'); setState(() => _v++); } } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const PageTitle('Connected devices', subtitle: 'A device shows as online only while it reports in to the server.'),
          AsyncView<List>(
            key: ValueKey(_v),
            load: () async => await ref.read(apiProvider).get('/devices/') as List,
            builder: (c, list, _) {
              final items = _l(list);
              if (items.isEmpty) return EmptyState(icon: Icons.desktop_windows_outlined, title: 'No devices yet', message: 'Install the Windows agent and scan its QR code from the mobile app.', action: OutlinedButton(onPressed: () => context.go('/documentation/install-agent'), child: const Text('Installation guide')));
              return AppTable(
                columns: const ['Device', 'System', 'Status', 'Last active', ''],
                flex: const [1.6, 1, 1, 1.4, 1.2],
                rows: [for (final d in items) [
                  Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.desktop_windows_outlined, size: 18, color: C.light), const SizedBox(width: 8), Flexible(child: cellText('${d['device_name']}'))]),
                  cellText('${d['os']}'), StatusBadge('${d['status']}'), cellText(fmtDate(d['last_seen'], time: true)),
                  d['status'] == 'revoked' ? const SizedBox.shrink() : TextButton(onPressed: () => _revoke(d), child: const Text('Revoke', style: TextStyle(color: C.error))),
                ]],
              );
            },
          ),
        ]),
      );
}

// ---------------------------------------------------------------------------------------------- profile
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});
  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  final _name = TextEditingController(), _cur = TextEditingController(), _new = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _name.text = ref.read(sessionProvider).name;
  }

  Future<void> _saveName() async {
    if (_name.text.trim().length < 2) return toast(context, 'Enter your name.', error: true);
    setState(() => busy = true);
    try {
      await ref.read(apiProvider).put('/auth/update-profile?name=${Uri.encodeQueryComponent(_name.text.trim())}');
      await ref.read(sessionProvider.notifier).refresh();
      if (mounted) toast(context, 'Profile updated.');
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _password() async {
    setState(() => busy = true);
    try {
      await ref.read(apiProvider).form('/portal/change-password', {'current_password': _cur.text, 'new_password': _new.text});
      _cur.clear(); _new.clear();
      if (mounted) toast(context, 'Password changed.');
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); } finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider);
    return PageContainer(
      maxWidth: 760,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageTitle('Profile and security'),
        DashCard(title: 'Account', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [UserAvatar(s.name, size: 56), const SizedBox(width: 16), Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(s.email, style: const TextStyle(fontWeight: FontWeight.w700)), const SizedBox(height: 4), Wrap(spacing: 8, children: [StatusBadge('${s.me?['status'] ?? 'active'}'), StatusBadge('trialing', label: titleCase(s.role))]), const SizedBox(height: 4), Text('Member since ${fmtDate(s.me?['created_at'])}', style: const TextStyle(color: C.subtle, fontSize: 12))])]),
          const SizedBox(height: 18),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Full name')),
          const SizedBox(height: 12),
          FilledButton(onPressed: busy ? null : _saveName, child: const Text('Save name')),
          const SizedBox(height: 6),
          const Text('Your profile picture is changed in the mobile app.', style: TextStyle(color: C.subtle, fontSize: 12)),
        ])),
        const SizedBox(height: 16),
        DashCard(title: 'Change password', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: _cur, obscureText: true, decoration: const InputDecoration(labelText: 'Current password')),
          const SizedBox(height: 12),
          TextField(controller: _new, obscureText: true, decoration: const InputDecoration(labelText: 'New password', helperText: 'At least 8 characters with an uppercase letter, a lowercase letter, a digit and one of @\$!%*?&', helperMaxLines: 2)),
          const SizedBox(height: 12),
          FilledButton(onPressed: busy ? null : _password, child: const Text('Change password')),
        ])),
        const SizedBox(height: 16),
        DashCard(title: 'Sessions', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Signing out removes this browser\'s sign-in. To disconnect a PC, revoke it under Devices.', style: TextStyle(color: C.subtle)),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () async { await ref.read(sessionProvider.notifier).signOut(); if (context.mounted) context.go('/'); }, icon: const Icon(Icons.logout), label: const Text('Sign out')),
        ])),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------------------------- notifications
class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key});
  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  int _v = 0;

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 820,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageTitle('Notifications', subtitle: 'Payments, subscription, support replies, security and announcements.', actions: [
            OutlinedButton(onPressed: () async { await ref.read(apiProvider).put('/notifications/read-all'); if (mounted) setState(() => _v++); }, child: const Text('Mark all as read')),
          ]),
          AsyncView<List>(
            key: ValueKey(_v),
            load: () async => await ref.read(apiProvider).get('/notifications/') as List,
            builder: (c, list, _) {
              final items = _l(list);
              if (items.isEmpty) return const EmptyState(icon: Icons.notifications_none, title: 'You are all caught up');
              return Column(children: [
                for (final n in items.take(100))
                  Padding(padding: const EdgeInsets.only(bottom: 10), child: Card(child: ListTile(
                    leading: Icon(n['is_read'] == true ? Icons.notifications_none : Icons.notifications_active, color: n['is_read'] == true ? C.subtle : C.light),
                    title: Text('${n['title']}', style: TextStyle(fontWeight: n['is_read'] == true ? FontWeight.w500 : FontWeight.w800)),
                    subtitle: Text('${n['message']}'), trailing: Text(fmtDate(n['created_at'], time: true), style: const TextStyle(color: C.subtle, fontSize: 12)),
                    onTap: n['is_read'] == true ? null : () async { await ref.read(apiProvider).put('/notifications/read?notification_id=${n['id']}'); if (mounted) setState(() => _v++); },
                  ))),
              ]);
            },
          ),
        ]),
      );
}
