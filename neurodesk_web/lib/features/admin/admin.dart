import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/widgets.dart';
import '../support/support.dart';

Map<String, dynamic> _m(dynamic v) => Map<String, dynamic>.from(v as Map);
List<Map<String, dynamic>> _l(dynamic v) => (v as List).map((e) => _m(e)).toList();

Future<void> _try(BuildContext context, Future<dynamic> Function() f, {String? ok, VoidCallback? then}) async {
  try {
    await f();
    if (context.mounted && ok != null) toast(context, ok);
    then?.call();
  } on ApiError catch (e) {
    if (context.mounted) toast(context, e.message, error: true);
  }
}

// ---------------------------------------------------------------------------------------------- dashboard
class AdminDashboardPage extends ConsumerWidget {
  const AdminDashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => PageContainer(
        maxWidth: 1250,
        child: AsyncView<Map<String, dynamic>>(
          load: () async => _m(await ref.read(apiProvider).get('/portal/admin/stats')),
          builder: (c, s, _) {
            final u = _m(s['users']), sub = _m(s['subscriptions']), p = _m(s['payments']), t = _m(s['tickets']), d = _m(s['devices']), ch = _m(s['charts']);
            String usd(num v) => money(v, '${s['currency']}');
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const PageTitle('Admin dashboard', subtitle: 'Live numbers from the NeuroDesk database.'),
              if ((p['pending'] ?? 0) > 0) Padding(padding: const EdgeInsets.only(bottom: 14), child: DashCard(child: Row(children: [
                const Icon(Icons.pending_actions, color: C.warning), const SizedBox(width: 12),
                Expanded(child: Text('${p['pending']} payment receipt(s) are waiting for verification.')),
                FilledButton(onPressed: () => context.go('/admin/payments'), child: const Text('Review')),
              ]))),
              StatGrid([
                StatCard(label: 'Registered users', value: '${u['total']}', icon: Icons.people_outline, hint: '${u['active']} active · ${u['suspended']} suspended'),
                StatCard(label: 'Active subscriptions', value: '${sub['active']}', icon: Icons.workspace_premium_outlined, hint: '${sub['trialing']} trial · ${sub['expired']} expired'),
                StatCard(label: 'Revenue (approved)', value: usd(s['revenue_cents']), icon: Icons.payments_outlined, color: C.success, hint: 'MRR ${usd(s['mrr_cents'])}'),
                StatCard(label: 'Payments', value: '${p['total']}', icon: Icons.receipt_long_outlined, hint: '${p['pending']} pending · ${p['rejected']} rejected'),
                StatCard(label: 'Open tickets', value: '${t['open']}', icon: Icons.support_agent, hint: '${t['awaiting_response']} awaiting a reply'),
                StatCard(label: 'Registered PCs', value: '${d['total']}', icon: Icons.desktop_windows_outlined, hint: '${d['seen_last_5_min']} seen in the last 5 min'),
              ]),
              const SizedBox(height: 18),
              Text(s['note'] as String, style: const TextStyle(color: C.subtle, fontSize: 12)),
              const SizedBox(height: 14),
              LayoutBuilder(builder: (c, box) {
                final cols = box.maxWidth > 900 ? 2 : 1;
                final w = (box.maxWidth - (cols - 1) * 16) / cols;
                Widget card(String title, List data, {String Function(num)? fmt}) => SizedBox(width: w, child: DashCard(title: title, child: BarChart(data, fmt: fmt)));
                return Wrap(spacing: 16, runSpacing: 16, children: [
                  card('User registrations (6 months)', ch['registrations']),
                  card('Subscriptions started (6 months)', ch['subscriptions_started']),
                  card('Revenue by month', ch['revenue_cents'], fmt: (v) => usd(v)),
                  card('Plan distribution (live subscriptions)', ch['plan_distribution']),
                  card('Payment status', ch['payment_status']),
                  card('Ticket status', ch['ticket_status']),
                ]);
              }),
            ]);
          },
        ),
      );
}

// ---------------------------------------------------------------------------------------------- generic paged list
class _Paged extends ConsumerStatefulWidget {
  final String title, subtitle, path;
  final List<Widget> Function(void Function(String key, String? value) set, Map<String, String?> q)? filters;
  final Widget Function(BuildContext, Map<String, dynamic> data, VoidCallback reload) builder;
  final List<Widget> actions;
  const _Paged({required this.title, required this.subtitle, required this.path, required this.builder, this.filters, this.actions = const []});
  @override
  ConsumerState<_Paged> createState() => _PagedState();
}

class _PagedState extends ConsumerState<_Paged> {
  final Map<String, String?> q = {};
  int page = 1, v = 0;

  void _set(String k, String? val) => setState(() { q[k] = val; page = 1; });

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 1250,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageTitle(widget.title, subtitle: widget.subtitle, actions: widget.actions),
          if (widget.filters != null) Padding(padding: const EdgeInsets.only(bottom: 14), child: Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.end, children: widget.filters!(_set, q))),
          AsyncView<Map<String, dynamic>>(
            key: ValueKey('$v$page${q.toString()}'),
            load: () async => _m(await ref.read(apiProvider).get(widget.path, q: {...q, 'page': page})),
            builder: (c, d, reload) => Column(children: [
              widget.builder(c, d, () => setState(() => v++)),
              PaginationControls(page: page, total: d['total'] as int, pageSize: d['page_size'] as int, onPage: (p) => setState(() => page = p)),
            ]),
          ),
        ]),
      );
}

Widget _empty(String t) => EmptyState(icon: Icons.inbox_outlined, title: t);

// ---------------------------------------------------------------------------------------------- users
class AdminUsersPage extends ConsumerWidget {
  const AdminUsersPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _Paged(
        title: 'Users', subtitle: 'Search accounts, see their plan, devices, payments and tickets.', path: '/portal/admin/users',
        filters: (set, q) => [SearchField(hint: 'Search name or e-mail', onSearch: (v) => set('q', v)), FilterDropdown(label: 'Status', value: q['status'], options: const ['active', 'suspended'], onChanged: (v) => set('status', v)), FilterDropdown(label: 'Role', value: q['role'], options: const ['user', 'support', 'admin', 'superadmin'], onChanged: (v) => set('role', v))],
        builder: (c, d, reload) {
          final items = _l(d['items']);
          if (items.isEmpty) return _empty('No users match');
          return AppTable(
            columns: const ['User', 'Role', 'Status', 'Plan', 'Joined'], flex: const [2.2, 1, 1, 1.4, 1.2],
            onTap: (i) => showDialog(context: context, builder: (_) => _UserDialog(id: items[i]['id'] as int)).then((_) => reload()),
            rows: [for (final u in items) [Row(mainAxisSize: MainAxisSize.min, children: [UserAvatar('${u['name']}', size: 30), const SizedBox(width: 10), Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [cellText('${u['name']}', lines: 1), cellText('${u['email']}', subtle: true, lines: 1)]))]), StatusBadge('${u['role']}'), StatusBadge('${u['status']}'), cellText(u['subscription'] == null ? 'No plan' : '${u['subscription']['plan']}'), cellText(fmtDate(u['created_at']))]],
          );
        },
      );
}

class _UserDialog extends ConsumerStatefulWidget {
  final int id;
  const _UserDialog({required this.id});
  @override
  ConsumerState<_UserDialog> createState() => _UserDialogState();
}

class _UserDialogState extends ConsumerState<_UserDialog> {
  int v = 0;

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    final me = ref.read(sessionProvider);
    return AlertDialog(
      title: const Text('User'),
      content: SizedBox(width: 640, child: AsyncView<Map<String, dynamic>>(
        key: ValueKey(v),
        load: () async => _m(await api.get('/portal/admin/users/${widget.id}')),
        builder: (c, u, _) {
          final suspended = u['status'] == 'suspended';
          return SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [UserAvatar('${u['name']}', size: 48), const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${u['name']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)), Text('${u['email']}', style: const TextStyle(color: C.subtle))])), StatusBadge('${u['status']}')]),
            const SizedBox(height: 6),
            Text('Joined ${fmtDate(u['created_at'])} · role ${titleCase('${u['role']}')} · e-mail ${u['verified'] == true ? 'verified' : 'not verified'}', style: const TextStyle(color: C.subtle, fontSize: 12)),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (suspended) FilledButton(onPressed: () async { final r = await askReason(context, 'Reactivate this account?', action: 'Reactivate'); if (r != null && context.mounted) _try(context, () => api.post('/portal/admin/users/${widget.id}/reactivate', json: {'reason': r}), ok: 'Account reactivated.', then: () => setState(() => v++)); }, child: const Text('Reactivate'))
              else OutlinedButton(onPressed: () async { final r = await askReason(context, 'Suspend this account?', hint: 'Reason (kept in the audit log)', danger: true, action: 'Suspend'); if (r != null && context.mounted) _try(context, () => api.post('/portal/admin/users/${widget.id}/suspend', json: {'reason': r}), ok: 'Account suspended.', then: () => setState(() => v++)); }, child: const Text('Suspend')),
              OutlinedButton(onPressed: () async { if (await confirm(context, 'Send a password reset code?', 'The user gets the normal reset code by e-mail. You never see or set the password.', action: 'Send') && context.mounted) _try(context, () => api.post('/portal/admin/users/${widget.id}/reset-password'), ok: 'Reset code sent.'); }, child: const Text('Send password reset')),
              OutlinedButton(onPressed: () async { final r = await askReason(context, 'Revoke all of this user\'s devices?', danger: true, action: 'Revoke all'); if (r != null && context.mounted) _try(context, () => api.post('/portal/admin/users/${widget.id}/revoke-devices', json: {'reason': r}), ok: 'Devices revoked.', then: () => setState(() => v++)); }, child: const Text('Revoke devices')),
              if (me.isSuper) PopupMenuButton<String>(tooltip: 'Change role', color: C.fill, onSelected: (r) => _try(context, () => api.put('/portal/admin/users/${widget.id}/role', json: {'role': r}), ok: 'Role changed.', then: () => setState(() => v++)), itemBuilder: (_) => [for (final r in ['user', 'support', 'admin', 'superadmin']) PopupMenuItem(value: r, child: Text('Make ${titleCase(r)}'))], child: const Chip(label: Text('Change role'), avatar: Icon(Icons.shield_outlined, size: 16))),
            ]),
            const Divider(height: 28),
            _block('Subscription', u['subscription_detail'] == null ? const Text('No active subscription', style: TextStyle(color: C.subtle)) : Text('${u['subscription_detail']['plan_name']} · ${titleCase('${u['subscription_detail']['status']}')} · until ${fmtDate(u['subscription_detail']['current_period_end'])}')),
            _block('Devices (${(u['devices'] as List).length})', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final d in _l(u['devices'])) Text('${d['name']} · ${d['os']} · ${d['revoked'] == true ? 'revoked' : d['status']}', style: const TextStyle(color: C.subtle))])),
            _block('Payments (${(u['payments'] as List).length})', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final p in _l(u['payments'])) Text('${fmtDate(p['created_at'])} · ${p['plan_name']} · ${money(p['amount_cents'])} · ${p['status']}', style: const TextStyle(color: C.subtle))])),
            _block('Tickets (${(u['tickets'] as List).length})', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final t in _l(u['tickets'])) Text('#${t['id']} ${t['subject']} · ${t['status']}', style: const TextStyle(color: C.subtle))])),
          ]));
        },
      )),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }

  Widget _block(String t, Widget child) => Padding(padding: const EdgeInsets.only(bottom: 14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(t, style: const TextStyle(fontWeight: FontWeight.w700)), const SizedBox(height: 4), child]));
}

// ---------------------------------------------------------------------------------------------- plans
class AdminPlansPage extends ConsumerStatefulWidget {
  const AdminPlansPage({super.key});
  @override
  ConsumerState<AdminPlansPage> createState() => _AdminPlansPageState();
}

class _AdminPlansPageState extends ConsumerState<AdminPlansPage> {
  int v = 0;

  Future<void> _edit([Map<String, dynamic>? plan]) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _PlanDialog(plan: plan));
    if (saved == true && mounted) setState(() => v++);
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 1250,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageTitle('Subscription plans', subtitle: 'Prices and limits live here, never in the app. Editing a plan only affects new subscriptions.', actions: [FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.add), label: const Text('New plan'))]),
          AsyncView<List>(
            key: ValueKey(v),
            load: () async => await ref.read(apiProvider).get('/portal/admin/plans') as List,
            builder: (c, list, _) {
              final items = _l(list);
              if (items.isEmpty) return _empty('No plans yet');
              return AppTable(
                columns: const ['Plan', 'Monthly price', 'Devices', 'Status', ''], flex: const [1.8, 1.2, 1, 1.4, 1.6],
                rows: [for (final p in items) [Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${p['name']}${p['is_featured'] == true ? '  ★' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)), cellText('v${p['version']} · ${p['support_level']} support', subtle: true)]), cellText(money(p['price_monthly_cents'], '${p['currency']}')), cellText('${p['max_devices']}'),
                  StatusBadge(p['is_archived'] == true ? 'cancelled' : (p['is_active'] == true ? 'active' : 'draft'), label: p['is_archived'] == true ? 'Archived' : (p['is_active'] == true ? 'Active' : 'Inactive')),
                  Wrap(children: [TextButton(onPressed: () => _edit(p), child: const Text('Edit')), if (p['is_archived'] != true) TextButton(onPressed: () async { if (await confirm(context, 'Archive "${p['name']}"?', 'It disappears from the pricing page. Existing subscribers keep their terms.', action: 'Archive', danger: true) && context.mounted) _try(context, () => ref.read(apiProvider).post('/portal/admin/plans/${p['id']}/archive'), ok: 'Plan archived.', then: () => setState(() => v++)); }, child: const Text('Archive', style: TextStyle(color: C.error)))]),
                ]],
              );
            },
          ),
        ]),
      );
}

class _PlanDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic>? plan;
  const _PlanDialog({this.plan});
  @override
  ConsumerState<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends ConsumerState<_PlanDialog> {
  late final Map<String, dynamic> p = widget.plan ?? {};
  late final name = TextEditingController(text: p['name'] ?? '');
  late final desc = TextEditingController(text: p['description'] ?? '');
  late final monthly = TextEditingController(text: p['price_monthly_cents'] == null ? '' : '${(p['price_monthly_cents'] as int) / 100}');
  late final devices = TextEditingController(text: '${p['max_devices'] ?? 1}');
  late final ai = TextEditingController(text: p['ai_requests_per_month']?.toString() ?? '');
  late final tasks = TextEditingController(text: p['automation_tasks_per_month']?.toString() ?? '');
  late final storage = TextEditingController(text: p['storage_mb']?.toString() ?? '');
  late final trial = TextEditingController(text: '${p['trial_days'] ?? 0}');
  late final order = TextEditingController(text: '${p['sort_order'] ?? 0}');
  late final features = TextEditingController(text: ((p['features'] as List?) ?? []).join('\n'));
  late bool browser = p['browser_automation'] ?? true, featured = p['is_featured'] ?? false, active = p['is_active'] ?? true;
  late String support = p['support_level'] ?? 'standard';
  String? error;

  int? _cents(String s) => s.trim().isEmpty ? null : (double.parse(s.trim()) * 100).round();
  int? _int(String s) => s.trim().isEmpty ? null : int.parse(s.trim());

  Future<void> _save() async {
    try {
      final body = {
        'name': name.text.trim(), 'description': desc.text.trim(), 'price_monthly_cents': _cents(monthly.text) ?? 0, 'price_yearly_cents': null, 'currency': p['currency'] ?? 'USD',
        'trial_days': _int(trial.text) ?? 0, 'features': features.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(), 'max_devices': _int(devices.text) ?? 1,
        'ai_requests_per_month': _int(ai.text), 'automation_tasks_per_month': _int(tasks.text), 'storage_mb': _int(storage.text), 'browser_automation': browser, 'support_level': support,
        'is_featured': featured, 'is_active': active, 'sort_order': _int(order.text) ?? 0,
      };
      final api = ref.read(apiProvider);
      if (widget.plan == null) { await api.post('/portal/admin/plans', json: body); } else { await api.put('/portal/admin/plans/${p['id']}', json: body); }
      if (mounted) Navigator.pop(context, true);
    } on FormatException { setState(() => error = 'Check the numbers you entered.'); } on ApiError catch (e) { setState(() => error = e.message); }
  }

  Widget _f(TextEditingController c, String label, {double w = 170, String? hint}) => SizedBox(width: w, child: TextField(controller: c, decoration: InputDecoration(labelText: label, helperText: hint, isDense: true)));

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.plan == null ? 'New plan' : 'Edit ${p['name']}'),
        content: SizedBox(width: 560, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Plan name')),
          const SizedBox(height: 10),
          TextField(controller: desc, decoration: const InputDecoration(labelText: 'Short description')),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 12, children: [_f(monthly, 'Monthly price (USD)', hint: 'e.g. 10'), _f(trial, 'Trial days'), _f(devices, 'Max devices'), _f(ai, 'AI requests / month', hint: 'empty: unlimited'), _f(tasks, 'Automation tasks / month', hint: 'empty: unlimited'), _f(storage, 'Storage (MB)', hint: 'empty: unlimited'), _f(order, 'Display order')]),
          const SizedBox(height: 12),
          TextField(controller: features, minLines: 4, maxLines: 8, decoration: const InputDecoration(labelText: 'Features (one per line)', alignLabelWithHint: true)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(initialValue: support, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Support level'), items: const [DropdownMenuItem(value: 'standard', child: Text('Standard')), DropdownMenuItem(value: 'priority', child: Text('Priority'))], onChanged: (v) => setState(() => support = v!)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Browser automation included'), value: browser, onChanged: (v) => setState(() => browser = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Featured (highlighted on pricing)'), value: featured, onChanged: (v) => setState(() => featured = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Active (visible and purchasable)'), value: active, onChanged: (v) => setState(() => active = v)),
          if (error != null) Text(error!, style: const TextStyle(color: C.error)),
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: _save, child: const Text('Save plan'))],
      );
}

// ---------------------------------------------------------------------------------------------- subscriptions
class AdminSubscriptionsPage extends ConsumerWidget {
  const AdminSubscriptionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(apiProvider);
    return _Paged(
      title: 'Subscriptions', subtitle: 'Payment status is never edited here: payments are verified on the Payments page.', path: '/portal/admin/subscriptions',
      actions: [FilledButton.icon(onPressed: () => showDialog(context: context, builder: (_) => const _GrantDialog()), icon: const Icon(Icons.card_giftcard), label: const Text('Grant complimentary'))],
      filters: (set, q) => [SearchField(hint: 'Search user', onSearch: (v) => set('q', v)), FilterDropdown(label: 'Status', value: q['status'], options: const ['active', 'trialing', 'expired', 'cancelled', 'past_due', 'suspended'], onChanged: (v) => set('status', v))],
      builder: (c, d, reload) {
        final items = _l(d['items']);
        if (items.isEmpty) return _empty('No subscriptions match');
        return AppTable(
          columns: const ['User', 'Plan', 'Status', 'Period ends', ''], flex: const [2, 1.2, 1.2, 1.2, 1.8],
          rows: [for (final s in items) [Column(crossAxisAlignment: CrossAxisAlignment.start, children: [cellText('${s['user']?['name']}', lines: 1), cellText('${s['user']?['email']}', subtle: true, lines: 1)]), cellText('${s['plan_name']} · ${s['billing_cycle']}${s['is_complimentary'] == true ? ' · complimentary' : ''}'), StatusBadge('${s['status']}'), cellText(fmtDate(s['current_period_end'])),
            if (s['status'] == 'active' || s['status'] == 'trialing') Wrap(children: [
              TextButton(onPressed: () async { final r = await askReason(context, 'Extend by how many days? Write: days, reason', hint: 'e.g. 7, service outage'); if (r == null || !context.mounted) return; final parts = r.split(','); final days = int.tryParse(parts.first.trim()); if (days == null || parts.length < 2) { toast(context, 'Write it as: 7, reason', error: true); return; } _try(context, () => api.post('/portal/admin/subscriptions/${s['id']}/extend', json: {'days': days, 'reason': parts.sublist(1).join(',').trim()}), ok: 'Extended.', then: reload); }, child: const Text('Extend')),
              TextButton(onPressed: () async { final r = await askReason(context, 'Cancel this subscription now?', hint: 'Reason (kept in the audit log)', danger: true, action: 'Cancel now'); if (r != null && context.mounted) _try(context, () => api.post('/portal/admin/subscriptions/${s['id']}/cancel', json: {'reason': r}), ok: 'Cancelled.', then: reload); }, child: const Text('Cancel', style: TextStyle(color: C.error))),
            ]) else const SizedBox.shrink(),
          ]],
        );
      },
    );
  }
}

class _GrantDialog extends ConsumerStatefulWidget {
  const _GrantDialog();
  @override
  ConsumerState<_GrantDialog> createState() => _GrantDialogState();
}

class _GrantDialogState extends ConsumerState<_GrantDialog> {
  final email = TextEditingController(), days = TextEditingController(text: '30'), reason = TextEditingController();
  int? planId;
  List<Map<String, dynamic>> plans = [];
  String? error;

  @override
  void initState() {
    super.initState();
    ref.read(apiProvider).get('/portal/admin/plans').then((v) { if (mounted) setState(() { plans = _l(v).where((p) => p['is_archived'] != true).toList(); }); });
  }

  Future<void> _go() async {
    try {
      final api = ref.read(apiProvider);
      final found = _l((await api.get('/portal/admin/users', q: {'q': email.text.trim()}))['items']).where((u) => '${u['email']}'.toLowerCase() == email.text.trim().toLowerCase()).toList();
      if (found.isEmpty) return setState(() => error = 'No user has that exact e-mail.');
      await api.post('/portal/admin/subscriptions/grant', json: {'user_id': found.first['id'], 'plan_id': planId, 'days': int.tryParse(days.text) ?? 30, 'reason': reason.text.trim()});
      if (mounted) { toast(context, 'Subscription granted.'); Navigator.pop(context); }
    } on ApiError catch (e) { setState(() => error = e.message); }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Grant a complimentary subscription'),
        content: SizedBox(width: 440, child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: email, decoration: const InputDecoration(labelText: 'User e-mail')),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(initialValue: planId, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Plan'), items: [for (final p in plans) DropdownMenuItem(value: p['id'] as int, child: Text('${p['name']}'))], onChanged: (v) => setState(() => planId = v)),
          const SizedBox(height: 10),
          TextField(controller: days, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Days')),
          const SizedBox(height: 10),
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (required, audited)')),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(error!, style: const TextStyle(color: C.error))),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: planId == null ? null : _go, child: const Text('Grant'))],
      );
}

// ---------------------------------------------------------------------------------------------- payments
class AdminPaymentsPage extends ConsumerWidget {
  const AdminPaymentsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Paged(
        title: 'Payments', subtitle: 'Compare each receipt picture with the bank account, then approve or reject it.', path: '/portal/admin/payments',
        actions: [OutlinedButton.icon(onPressed: () => showDialog(context: context, builder: (_) => const _BankDialog()), icon: const Icon(Icons.account_balance_outlined), label: const Text('Bank account details'))],
        filters: (set, q) => [SearchField(hint: 'User, reference or invoice', onSearch: (v) => set('q', v)), FilterDropdown(label: 'Status', value: q['status'], options: const ['pending', 'approved', 'rejected'], onChanged: (v) => set('status', v))],
        builder: (c, d, reload) {
          final items = _l(d['items']);
          if (items.isEmpty) return _empty('No payments match');
          return AppTable(
            columns: const ['ID', 'User', 'Plan', 'Amount', 'Date', 'Status', ''], flex: const [0.6, 2, 1.4, 1, 1.2, 1.1, 1],
            onTap: (i) => showDialog(context: context, builder: (_) => _PaymentDialog(p: items[i])).then((_) => reload()),
            rows: [for (final p in items) [cellText('#${p['id']}'), Column(crossAxisAlignment: CrossAxisAlignment.start, children: [cellText('${p['user']?['name']}', lines: 1), cellText('${p['user']?['email']}', subtle: true, lines: 1)]), cellText('${p['plan_name']}'), cellText(money(p['amount_cents'], '${p['currency']}')), cellText(fmtDate(p['created_at'], time: true)), StatusBadge('${p['status']}'), TextButton(onPressed: () => showDialog(context: context, builder: (_) => _PaymentDialog(p: p)).then((_) => reload()), child: Text(p['status'] == 'pending' ? 'Review' : 'View'))]],
          );
        },
      );
}

class _PaymentDialog extends ConsumerWidget {
  final Map<String, dynamic> p;
  const _PaymentDialog({required this.p});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(apiProvider);
    final pending = p['status'] == 'pending';
    Widget row(String k, String v) => Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [SizedBox(width: 130, child: Text(k, style: const TextStyle(color: C.subtle))), Expanded(child: SelectableText(v))]));
    return AlertDialog(
      title: Text('Payment #${p['id']}'),
      content: SizedBox(width: 560, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        row('Customer', '${p['user']?['name']} (${p['user']?['email']})'), row('Plan', '${p['plan_name']}'), row('Amount expected', money(p['amount_cents'], '${p['currency']}')), row('Payer name', '${p['payer_name']}'.isEmpty ? '—' : '${p['payer_name']}'), row('Transaction ref', '${p['transaction_ref']}'.isEmpty ? '—' : '${p['transaction_ref']}'), row('Submitted', fmtDate(p['created_at'], time: true)), row('Status', titleCase('${p['status']}')), if (p['invoice_number'] != null) row('Invoice', '${p['invoice_number']}'), if (p['reject_reason'] != null) row('Rejection reason', '${p['reject_reason']}'),
        const SizedBox(height: 12),
        const Text('Receipt picture', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        AuthImage('/portal/admin/payments/${p['id']}/receipt', height: 380),
        if (pending) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Approve only after you see the same amount in the bank account.', style: TextStyle(color: C.warning, fontSize: 12))),
      ]))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        if (pending) OutlinedButton(onPressed: () async { final r = await askReason(context, 'Reject this receipt', hint: 'Tell the customer why (shown to them)', danger: true, action: 'Reject'); if (r != null && context.mounted) { await _try(context, () => api.post('/portal/admin/payments/${p['id']}/reject', json: {'reason': r}), ok: 'Rejected. The customer was notified.'); if (context.mounted) Navigator.pop(context); } }, child: const Text('Reject', style: TextStyle(color: C.error))),
        if (pending) FilledButton(onPressed: () async { if (await confirm(context, 'Approve and activate?', 'This activates ${p['plan_name']} for ${p['user']?['email']} and creates the invoice.', action: 'Approve') && context.mounted) { await _try(context, () => api.post('/portal/admin/payments/${p['id']}/approve'), ok: 'Approved. Subscription activated.'); if (context.mounted) Navigator.pop(context); } }, child: const Text('Approve')),
      ],
    );
  }
}

class _BankDialog extends ConsumerStatefulWidget {
  const _BankDialog();
  @override
  ConsumerState<_BankDialog> createState() => _BankDialogState();
}

class _BankDialogState extends ConsumerState<_BankDialog> {
  final Map<String, TextEditingController> c = {for (final k in ['account_title', 'bank_name', 'account_number', 'iban', 'instructions', 'verification_hours']) k: TextEditingController()};
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    ref.read(apiProvider).get('/portal/admin/settings/bank').then((v) { final m = _m(v); if (mounted) setState(() { for (final k in c.keys) { c[k]!.text = '${m[k] ?? ''}'; } loaded = true; }); });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Bank account shown to customers'),
        content: SizedBox(width: 460, child: !loaded ? const LinearProgressIndicator() : SingleChildScrollView(child: Column(children: [
          for (final e in {'account_title': 'Account title', 'bank_name': 'Bank name', 'account_number': 'Account number', 'iban': 'IBAN (optional)', 'verification_hours': 'Verification time (hours)'}.entries) Padding(padding: const EdgeInsets.only(bottom: 10), child: TextField(controller: c[e.key], decoration: InputDecoration(labelText: e.value))),
          TextField(controller: c['instructions'], minLines: 3, maxLines: 5, decoration: const InputDecoration(labelText: 'Instructions')),
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: () async { await _try(context, () => ref.read(apiProvider).put('/portal/admin/settings/bank', json: {for (final e in c.entries) e.key: e.value.text}), ok: 'Saved.'); if (context.mounted) Navigator.pop(context); }, child: const Text('Save'))],
      );
}

// ---------------------------------------------------------------------------------------------- tickets
class AdminTicketsPage extends ConsumerWidget {
  const AdminTicketsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _Paged(
        title: 'Support tickets', subtitle: 'Reply publicly, or add an internal note the customer never sees.', path: '/portal/admin/tickets',
        filters: (set, q) => [SearchField(hint: 'Search subject', onSearch: (v) => set('q', v)), FilterDropdown(label: 'Status', value: q['status'], options: ticketStatuses, onChanged: (v) => set('status', v)), FilterDropdown(label: 'Priority', value: q['priority'], options: const ['low', 'normal', 'high', 'urgent'], onChanged: (v) => set('priority', v)), FilterDropdown(label: 'Category', value: q['category'], options: ticketCategories, onChanged: (v) => set('category', v)), FilterDropdown(label: 'Assignment', value: q['assigned'], options: const ['me', 'unassigned'], onChanged: (v) => set('assigned', v))],
        builder: (c, d, reload) {
          final items = _l(d['items']);
          if (items.isEmpty) return _empty('No tickets match');
          return Column(children: [for (final t in items) Padding(padding: const EdgeInsets.only(bottom: 10), child: TicketCard(t, staff: true, onTap: () => context.go('/admin/tickets/${t['id']}')))]);
        },
      );
}

// ---------------------------------------------------------------------------------------------- documentation CMS
class AdminDocsPage extends ConsumerStatefulWidget {
  const AdminDocsPage({super.key});
  @override
  ConsumerState<AdminDocsPage> createState() => _AdminDocsPageState();
}

class _AdminDocsPageState extends ConsumerState<AdminDocsPage> {
  int v = 0;

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    return PageContainer(
      maxWidth: 1250,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        PageTitle('Documentation', subtitle: 'Write guides in Markdown. Raw HTML is removed for safety.', actions: [
          OutlinedButton.icon(onPressed: () async { final n = await askReason(context, 'New category', hint: 'Category name', action: 'Create'); if (n != null && n.isNotEmpty && context.mounted) _try(context, () => api.post('/portal/admin/docs/categories', json: {'name': n}), ok: 'Category created.', then: () => setState(() => v++)); }, icon: const Icon(Icons.create_new_folder_outlined), label: const Text('New category')),
          OutlinedButton.icon(onPressed: () => showDialog(context: context, builder: (_) => const _FaqDialog()), icon: const Icon(Icons.quiz_outlined), label: const Text('Manage FAQ')),
          FilledButton.icon(onPressed: () async { final r = await showDialog<bool>(context: context, builder: (_) => const _ArticleDialog()); if (r == true && mounted) setState(() => v++); }, icon: const Icon(Icons.add), label: const Text('New article')),
        ]),
        AsyncView<Map<String, dynamic>>(
          key: ValueKey(v),
          load: () async => _m(await api.get('/portal/admin/docs')),
          builder: (c, d, _) {
            final cats = _l(d['categories']), arts = _l(d['articles']);
            if (arts.isEmpty) return _empty('No articles yet');
            return Column(children: [
              for (final cat in cats) ...[
                Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(top: 12, bottom: 8), child: Text('${cat['name']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)))),
                AppTable(
                  columns: const ['Title', 'Status', 'Helpful', 'Updated', ''], flex: const [2.4, 1, 1, 1.2, 1.4],
                  rows: [for (final a in arts.where((a) => a['category_id'] == cat['id'])) [Column(crossAxisAlignment: CrossAxisAlignment.start, children: [cellText('${a['title']}', lines: 1), cellText('/${a['slug']}', subtle: true, lines: 1)]), StatusBadge('${a['status']}'), cellText('👍 ${a['helpful_yes']}  👎 ${a['helpful_no']}'), cellText(fmtDate(a['updated_at'])),
                    TextButton(onPressed: () async { final full = _m(await api.get('/portal/admin/docs/articles/${a['id']}')); if (!context.mounted) return; final r = await showDialog<bool>(context: context, builder: (_) => _ArticleDialog(article: full)); if (r == true && mounted) setState(() => v++); }, child: const Text('Edit'))]],
                ),
              ],
            ]);
          },
        ),
      ]),
    );
  }
}

class _ArticleDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic>? article;
  const _ArticleDialog({this.article});
  @override
  ConsumerState<_ArticleDialog> createState() => _ArticleDialogState();
}

class _ArticleDialogState extends ConsumerState<_ArticleDialog> {
  late final a = widget.article ?? {};
  late final title = TextEditingController(text: a['title'] ?? '');
  late final summary = TextEditingController(text: a['summary'] ?? '');
  late final body = TextEditingController(text: a['body_md'] ?? '');
  late final tags = TextEditingController(text: a['tags'] ?? '');
  late final order = TextEditingController(text: '${a['sort_order'] ?? 0}');
  late String status = a['status'] ?? 'draft';
  int? category;
  List<Map<String, dynamic>> cats = [];
  bool preview = false;
  String? error;

  @override
  void initState() {
    super.initState();
    category = a['category_id'] as int?;
    ref.read(apiProvider).get('/portal/admin/docs').then((v) { if (mounted) setState(() { cats = _l(_m(v)['categories']); category ??= cats.isEmpty ? null : cats.first['id'] as int; }); });
  }

  Future<void> _save() async {
    try {
      final json = {'category_id': category, 'title': title.text.trim(), 'summary': summary.text.trim(), 'body_md': body.text, 'tags': tags.text.trim(), 'status': status, 'sort_order': int.tryParse(order.text) ?? 0};
      final api = ref.read(apiProvider);
      if (widget.article == null) { await api.post('/portal/admin/docs/articles', json: json); } else { await api.put('/portal/admin/docs/articles/${a['id']}', json: json); }
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) { setState(() => error = e.message); }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.article == null ? 'New article' : 'Edit article'),
        content: SizedBox(width: 760, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
          const SizedBox(height: 10),
          TextField(controller: summary, decoration: const InputDecoration(labelText: 'Summary (shown in lists and search)')),
          const SizedBox(height: 10),
          Wrap(spacing: 12, runSpacing: 10, children: [
            SizedBox(width: 240, child: DropdownButtonFormField<int>(initialValue: category, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Category'), items: [for (final c in cats) DropdownMenuItem(value: c['id'] as int, child: Text('${c['name']}'))], onChanged: (v) => setState(() => category = v))),
            SizedBox(width: 180, child: DropdownButtonFormField<String>(initialValue: status, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Status'), items: const [DropdownMenuItem(value: 'draft', child: Text('Draft')), DropdownMenuItem(value: 'published', child: Text('Published')), DropdownMenuItem(value: 'archived', child: Text('Archived'))], onChanged: (v) => setState(() => status = v!))),
            SizedBox(width: 200, child: TextField(controller: tags, decoration: const InputDecoration(labelText: 'Tags (comma separated)'))),
            SizedBox(width: 110, child: TextField(controller: order, decoration: const InputDecoration(labelText: 'Order'))),
          ]),
          const SizedBox(height: 12),
          Row(children: [const Text('Content (Markdown)', style: TextStyle(fontWeight: FontWeight.w700)), const Spacer(), SegmentedButton<bool>(segments: const [ButtonSegment(value: false, label: Text('Edit')), ButtonSegment(value: true, label: Text('Preview'))], selected: {preview}, onSelectionChanged: (s) => setState(() => preview = s.first))]),
          const SizedBox(height: 8),
          if (preview) Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)), child: MarkdownView(body.text)) else TextField(controller: body, minLines: 12, maxLines: 22, style: const TextStyle(fontFamily: 'monospace', fontSize: 13), decoration: const InputDecoration(hintText: '## Heading\n\nWrite the guide here…')),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(error!, style: const TextStyle(color: C.error))),
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: _save, child: const Text('Save'))],
      );
}

class _FaqDialog extends ConsumerStatefulWidget {
  const _FaqDialog();
  @override
  ConsumerState<_FaqDialog> createState() => _FaqDialogState();
}

class _FaqDialogState extends ConsumerState<_FaqDialog> {
  int v = 0;
  final q = TextEditingController(), a = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    return AlertDialog(
      title: const Text('FAQ'),
      content: SizedBox(width: 640, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(controller: q, decoration: const InputDecoration(labelText: 'New question')),
        const SizedBox(height: 8),
        TextField(controller: a, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'Answer')),
        const SizedBox(height: 8),
        FilledButton(onPressed: () => _try(context, () => api.post('/portal/admin/faqs', json: {'question': q.text.trim(), 'answer': a.text.trim()}), ok: 'Added.', then: () { q.clear(); a.clear(); setState(() => v++); }), child: const Text('Add')),
        const Divider(height: 28),
        AsyncView<List>(key: ValueKey(v), load: () async => await api.get('/portal/admin/faqs') as List, builder: (c, list, _) => Column(children: [
          for (final f in _l(list)) ListTile(contentPadding: EdgeInsets.zero, title: Text('${f['question']}'), subtitle: Text('${f['answer']}', maxLines: 2, overflow: TextOverflow.ellipsis), trailing: IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline, color: C.error), onPressed: () async { if (await confirm(context, 'Delete this question?', '${f['question']}', action: 'Delete', danger: true) && context.mounted) _try(context, () => api.delete('/portal/admin/faqs/${f['id']}'), then: () => setState(() => v++)); })),
        ])),
      ]))),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

// ---------------------------------------------------------------------------------------------- announcements
class AdminAnnouncementsPage extends ConsumerStatefulWidget {
  const AdminAnnouncementsPage({super.key});
  @override
  ConsumerState<AdminAnnouncementsPage> createState() => _AdminAnnouncementsPageState();
}

class _AdminAnnouncementsPageState extends ConsumerState<AdminAnnouncementsPage> {
  int v = 0;

  Future<void> _edit([Map<String, dynamic>? a]) async {
    final r = await showDialog<bool>(context: context, builder: (_) => _AnnouncementDialog(a: a));
    if (r == true && mounted) setState(() => v++);
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 1000,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageTitle('Announcements', subtitle: 'Publishing also sends each user a notification, once.', actions: [FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.add), label: const Text('New announcement'))]),
          AsyncView<List>(
            key: ValueKey(v),
            load: () async => await ref.read(apiProvider).get('/portal/admin/announcements') as List,
            builder: (c, list, _) {
              final items = _l(list);
              if (items.isEmpty) return _empty('No announcements yet');
              return AppTable(
                columns: const ['Title', 'Type', 'Audience', 'Status', ''], flex: const [2.4, 1, 1, 1, 1.4],
                rows: [for (final a in items) [cellText('${a['title']}', lines: 1), cellText(titleCase('${a['kind']}')), cellText(titleCase('${a['audience']}')), StatusBadge(a['is_published'] == true ? 'published' : 'draft'),
                  Wrap(children: [TextButton(onPressed: () => _edit(a), child: const Text('Edit')), TextButton(onPressed: () async { if (await confirm(context, 'Delete "${a['title']}"?', 'This cannot be undone.', action: 'Delete', danger: true) && context.mounted) _try(context, () => ref.read(apiProvider).delete('/portal/admin/announcements/${a['id']}'), then: () => setState(() => v++)); }, child: const Text('Delete', style: TextStyle(color: C.error)))]),
                ]],
              );
            },
          ),
        ]),
      );
}

class _AnnouncementDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic>? a;
  const _AnnouncementDialog({this.a});
  @override
  ConsumerState<_AnnouncementDialog> createState() => _AnnouncementDialogState();
}

class _AnnouncementDialogState extends ConsumerState<_AnnouncementDialog> {
  late final a = widget.a ?? {};
  late final title = TextEditingController(text: a['title'] ?? '');
  late final body = TextEditingController(text: a['body'] ?? '');
  late String kind = a['kind'] ?? 'news', audience = a['audience'] ?? 'all', priority = a['priority'] ?? 'normal';
  late bool published = a['is_published'] ?? false;
  String? error;

  Future<void> _save() async {
    try {
      final json = {'title': title.text.trim(), 'body': body.text.trim(), 'kind': kind, 'audience': audience, 'priority': priority, 'is_published': published};
      final api = ref.read(apiProvider);
      if (widget.a == null) { await api.post('/portal/admin/announcements', json: json); } else { await api.put('/portal/admin/announcements/${a['id']}', json: json); }
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) { setState(() => error = e.message); }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.a == null ? 'New announcement' : 'Edit announcement'),
        content: SizedBox(width: 500, child: SingleChildScrollView(child: Column(children: [
          TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
          const SizedBox(height: 10),
          TextField(controller: body, minLines: 3, maxLines: 6, decoration: const InputDecoration(labelText: 'Message')),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(initialValue: kind, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Type'), items: [for (final k in ['news', 'feature', 'release', 'maintenance', 'downtime', 'security', 'billing']) DropdownMenuItem(value: k, child: Text(titleCase(k)))], onChanged: (v) => setState(() => kind = v!)),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(initialValue: audience, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Audience'), items: const [DropdownMenuItem(value: 'all', child: Text('Everyone')), DropdownMenuItem(value: 'subscribers', child: Text('Subscribers only'))], onChanged: (v) => setState(() => audience = v!)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Published'), value: published, onChanged: (v) => setState(() => published = v)),
          if (error != null) Text(error!, style: const TextStyle(color: C.error)),
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), FilledButton(onPressed: _save, child: const Text('Save'))],
      );
}

// ---------------------------------------------------------------------------------------------- system and audit
class AdminSystemPage extends ConsumerWidget {
  const AdminSystemPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => PageContainer(
        child: AsyncView<Map<String, dynamic>>(
          load: () async => _m(await ref.read(apiProvider).get('/portal/admin/system')),
          builder: (c, s, reload) {
            final d = _m(s['devices']);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              PageTitle('System', subtitle: 'Checked ${fmtDate(s['checked_at'], time: true)}', actions: [OutlinedButton.icon(onPressed: reload, icon: const Icon(Icons.refresh), label: const Text('Refresh'))]),
              StatGrid([
                StatCard(label: 'API', value: '${s['api']}'.toUpperCase(), icon: Icons.api, color: C.success, hint: 'Version ${s['version']}'),
                StatCard(label: 'Database', value: '${s['database']}'.toUpperCase(), icon: Icons.storage_outlined, color: s['database'] == 'ok' ? C.success : C.error),
                StatCard(label: 'Registered PCs', value: '${d['registered']}', icon: Icons.desktop_windows_outlined, hint: '${d['seen_last_5_min']} seen in the last 5 min'),
                StatCard(label: 'Pending payments', value: '${s['pending_payments']}', icon: Icons.pending_actions, color: C.warning),
                StatCard(label: 'Tickets awaiting reply', value: '${s['tickets_awaiting_response']}', icon: Icons.support_agent),
              ]),
              const SizedBox(height: 14),
              Text('${s['note']}', style: const TextStyle(color: C.subtle, fontSize: 12)),
            ]);
          },
        ),
      );
}

class AdminAuditPage extends ConsumerWidget {
  const AdminAuditPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _Paged(
        title: 'Audit log', subtitle: 'Every sensitive admin action: who, what, when. Entries cannot be edited.', path: '/portal/admin/audit',
        filters: (set, q) => [SearchField(hint: 'Filter by action, e.g. payment', onSearch: (v) => set('action', v))],
        builder: (c, d, _) {
          final items = _l(d['items']);
          if (items.isEmpty) return _empty('Nothing recorded yet');
          return AppTable(columns: const ['When', 'Admin', 'Action', 'Target', 'Detail'], flex: const [1.3, 1.6, 1.4, 1.2, 2.4], rows: [for (final r in items) [cellText(fmtDate(r['at'], time: true)), cellText('${r['actor']}', lines: 1), StatusBadge('active', label: '${r['action']}'), cellText('${r['target']}'), cellText('${r['detail']}', subtle: true)]]);
        },
      );
}

// ---------------------------------------------------------------------------------------------- feedback from the apps
class AdminFeedbackPage extends ConsumerWidget {
  const AdminFeedbackPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _Paged(
        title: 'App feedback', subtitle: 'Star ratings, bug reports and messages sent from the mobile app, the desktop app and this website.', path: '/portal/admin/feedback',
        filters: (set, q) => [FilterDropdown(label: 'Type', value: q['kind'], options: const ['feedback', 'bug', 'support', 'delete_account'], onChanged: (v) => set('kind', v))],
        builder: (c, d, _) {
          final items = _l(d['items']);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            StatGrid([
              StatCard(label: 'Average rating', value: d['average_rating'] == null ? '—' : '${d['average_rating']} / 5', icon: Icons.star_outline, color: C.warning, hint: '${d['rating_count']} ratings'),
              StatCard(label: 'Messages', value: '${d['total']}', icon: Icons.forum_outlined),
            ]),
            const SizedBox(height: 16),
            if (items.isEmpty) _empty('No feedback yet') else AppTable(
              columns: const ['When', 'From', 'Type', 'Rating', 'Message', ''], flex: const [1.2, 1.6, 0.9, 0.9, 2.6, 1],
              rows: [for (final f in items) [cellText(fmtDate(f['at'], time: true)), cellText('${f['email']}', lines: 1), StatusBadge(f['kind'] == 'bug' ? 'failed' : 'trialing', label: titleCase('${f['kind']}')), cellText(f['rating'] == null ? '—' : '${'★' * (f['rating'] as int)}'), cellText('${f['message']}', subtle: true, lines: 3),
                f['has_screenshot'] == true ? TextButton(onPressed: () => showDialog(context: context, builder: (x) => AlertDialog(title: const Text('Screenshot'), content: SizedBox(width: 420, child: AuthImage('/portal/admin/feedback/${f['id']}/screenshot', height: 380)), actions: [TextButton(onPressed: () => Navigator.pop(x), child: const Text('Close'))])), child: const Text('Screenshot')) : const SizedBox.shrink()]],
            ),
          ]);
        },
      );
}
