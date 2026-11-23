import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/api.dart';
import '../../core/widgets.dart';

Map<String, dynamic> _m(dynamic v) => Map<String, dynamic>.from(v as Map);
List<Map<String, dynamic>> _l(dynamic v) => (v as List).map((e) => _m(e)).toList();

const ticketCategories = ['account', 'login', 'subscription', 'payment', 'installation', 'desktop_agent', 'ai_commands', 'file_manager', 'browser_automation', 'technical', 'other'];
const ticketStatuses = ['open', 'in_progress', 'waiting_user', 'waiting_support', 'resolved', 'closed'];

class SupportListPage extends ConsumerStatefulWidget {
  const SupportListPage({super.key});
  @override
  ConsumerState<SupportListPage> createState() => _SupportListPageState();
}

class _SupportListPageState extends ConsumerState<SupportListPage> {
  String? status;
  int page = 1;

  @override
  Widget build(BuildContext context) => PageContainer(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          PageTitle('Support', subtitle: 'Report a problem, send feedback or ask for help. You can attach screenshots.', actions: [FilledButton.icon(onPressed: () => context.go('/app/support/new'), icon: const Icon(Icons.add), label: const Text('New ticket'))]),
          Padding(padding: const EdgeInsets.only(bottom: 14), child: FilterDropdown(label: 'Status', value: status, options: ticketStatuses, onChanged: (v) => setState(() { status = v; page = 1; }))),
          const FeedbackCard(),
          const SizedBox(height: 18),
          AsyncView<Map<String, dynamic>>(
            key: ValueKey('$status$page'),
            load: () async => _m(await ref.read(apiProvider).get('/portal/tickets', q: {'status': status, 'page': page})),
            builder: (c, d, _) {
              final items = _l(d['items']);
              if (items.isEmpty) return EmptyState(icon: Icons.support_agent, title: 'No tickets', message: 'Having a problem? Open a ticket and we will help.', action: FilledButton(onPressed: () => context.go('/app/support/new'), child: const Text('Create a ticket')));
              return Column(children: [
                for (final t in items) Padding(padding: const EdgeInsets.only(bottom: 10), child: TicketCard(t, onTap: () => context.go('/app/support/${t['id']}'))),
                PaginationControls(page: page, total: d['total'] as int, pageSize: d['page_size'] as int, onPage: (p) => setState(() => page = p)),
              ]);
            },
          ),
        ]),
      );
}

class TicketCard extends StatelessWidget {
  final Map<String, dynamic> t;
  final VoidCallback onTap;
  final bool staff;
  const TicketCard(this.t, {super.key, required this.onTap, this.staff = false});
  @override
  Widget build(BuildContext context) => Card(child: InkWell(
        borderRadius: BorderRadius.circular(16), onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
          const Icon(Icons.confirmation_number_outlined, color: C.light), const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('#${t['id']}  ${t['subject']}', style: const TextStyle(fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 4),
            Text('${titleCase('${t['category']}')} · updated ${fmtDate(t['updated_at'], time: true)}${staff && t['user'] != null ? ' · ${t['user']['email']}' : ''}', style: const TextStyle(color: C.subtle, fontSize: 12)),
          ])),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [StatusBadge('${t['status']}'), if (t['priority'] == 'high' || t['priority'] == 'urgent') Padding(padding: const EdgeInsets.only(top: 4), child: StatusBadge('${t['priority']}'))]),
        ])),
      ));
}

class NewTicketPage extends ConsumerStatefulWidget {
  const NewTicketPage({super.key});
  @override
  ConsumerState<NewTicketPage> createState() => _NewTicketPageState();
}

class _NewTicketPageState extends ConsumerState<NewTicketPage> {
  final _form = GlobalKey<FormState>();
  final _subject = TextEditingController(), _body = TextEditingController();
  String category = 'other', priority = 'normal';
  PickedFile? file;
  bool busy = false;

  Future<void> _send() async {
    if (!_form.currentState!.validate()) return;
    setState(() => busy = true);
    try {
      final t = _m(await ref.read(apiProvider).form('/portal/tickets', {'subject': _subject.text.trim(), 'body': _body.text.trim(), 'category': category, 'priority': priority}, fileField: file == null ? null : 'attachment', bytes: file?.bytes, fileName: file?.name));
      if (mounted) { toast(context, 'Ticket created.'); context.go('/app/support/${t['id']}'); }
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); } finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 720,
        child: Form(key: _form, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Breadcrumbs([('Support', () => context.go('/app/support')), ('New ticket', null)]),
          const PageTitle('New ticket', subtitle: 'Describe what is happening. A screenshot helps us a lot.'),
          DashCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 12, runSpacing: 12, children: [
              SizedBox(width: 260, child: DropdownButtonFormField<String>(initialValue: category, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Category'), items: [for (final c in ticketCategories) DropdownMenuItem(value: c, child: Text(titleCase(c)))], onChanged: (v) => setState(() => category = v!))),
              SizedBox(width: 200, child: DropdownButtonFormField<String>(initialValue: priority, dropdownColor: C.fill, decoration: const InputDecoration(labelText: 'Priority'), items: [for (final c in ['low', 'normal', 'high']) DropdownMenuItem(value: c, child: Text(titleCase(c)))], onChanged: (v) => setState(() => priority = v!))),
            ]),
            const SizedBox(height: 14),
            TextFormField(controller: _subject, maxLength: 160, decoration: const InputDecoration(labelText: 'Subject'), validator: (v) => (v == null || v.trim().length < 3) ? 'Enter a short subject' : null),
            const SizedBox(height: 6),
            TextFormField(controller: _body, minLines: 5, maxLines: 10, maxLength: 4000, decoration: const InputDecoration(labelText: 'What is the problem?', alignLabelWithHint: true), validator: (v) => (v == null || v.trim().length < 10) ? 'Please describe the problem (at least 10 characters)' : null),
            const SizedBox(height: 10),
            Row(children: [
              OutlinedButton.icon(onPressed: () async { final f = await pickImage(); if (f != null) setState(() => file = f); }, icon: const Icon(Icons.image_outlined), label: Text(file == null ? 'Attach a screenshot' : 'Change screenshot')),
              const SizedBox(width: 10),
              if (file != null) ...[Expanded(child: Text(file!.name, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.subtle))), IconButton(tooltip: 'Remove', onPressed: () => setState(() => file = null), icon: const Icon(Icons.close))],
            ]),
            const Text('PNG or JPG, up to 5 MB.', style: TextStyle(color: C.subtle, fontSize: 12)),
            if (file != null) Padding(padding: const EdgeInsets.only(top: 10), child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(file!.bytes, height: 160, fit: BoxFit.contain))),
            const SizedBox(height: 18),
            FilledButton(onPressed: busy ? null : _send, child: Text(busy ? 'Sending…' : 'Submit ticket')),
          ])),
        ])),
      );
}

/// One ticket's conversation, for customers and for staff ([staff] adds internal notes, status, priority and assignment).
class TicketPage extends ConsumerStatefulWidget {
  final int id;
  final bool staff;
  const TicketPage({super.key, required this.id, this.staff = false});
  @override
  ConsumerState<TicketPage> createState() => _TicketPageState();
}

class _TicketPageState extends ConsumerState<TicketPage> {
  final _reply = TextEditingController();
  PickedFile? file;
  bool internal = false, busy = false;
  int _v = 0;

  String get _base => widget.staff ? '/portal/admin/tickets' : '/portal/tickets';

  Future<void> _send() async {
    if (_reply.text.trim().isEmpty) return;
    setState(() => busy = true);
    try {
      await ref.read(apiProvider).form('$_base/${widget.id}/messages', {'body': _reply.text.trim(), if (widget.staff) 'internal': internal}, fileField: file == null ? null : 'attachment', bytes: file?.bytes, fileName: file?.name);
      _reply.clear();
      file = null;
      if (mounted) setState(() => _v++);
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _post(String path, [Map<String, dynamic>? fields]) async {
    try { await ref.read(apiProvider).form('$_base/${widget.id}/$path', fields ?? {}); if (mounted) setState(() => _v++); } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  Future<void> _patch(Map<String, dynamic> body) async {
    try { await ref.read(apiProvider).patch('$_base/${widget.id}', json: body); if (mounted) setState(() => _v++); } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); }
  }

  @override
  Widget build(BuildContext context) => PageContainer(
        maxWidth: 860,
        child: AsyncView<Map<String, dynamic>>(
          key: ValueKey(_v),
          load: () async => _m(await ref.read(apiProvider).get('$_base/${widget.id}')),
          builder: (c, t, _) {
            final msgs = _l(t['messages']);
            final closed = t['status'] == 'closed';
            final done = t['status'] == 'resolved' || closed;
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Breadcrumbs([(widget.staff ? 'Tickets' : 'Support', () => context.go(widget.staff ? '/admin/tickets' : '/app/support')), ('#${t['id']}', null)]),
              PageTitle('${t['subject']}', subtitle: '${titleCase('${t['category']}')} · opened ${fmtDate(t['created_at'], time: true)}${widget.staff && t['user'] != null ? ' · ${t['user']['name']} (${t['user']['email']})' : ''}', actions: [StatusBadge('${t['status']}'), StatusBadge('${t['priority']}')]),
              if (widget.staff) DashCard(title: 'Manage', child: Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SizedBox(width: 190, child: DropdownButtonFormField<String>(initialValue: '${t['status']}', dropdownColor: C.fill, isDense: true, decoration: const InputDecoration(labelText: 'Status', isDense: true), items: [for (final s in ticketStatuses) DropdownMenuItem(value: s, child: Text(titleCase(s)))], onChanged: (v) => _patch({'status': v}))),
                SizedBox(width: 150, child: DropdownButtonFormField<String>(initialValue: '${t['priority']}', dropdownColor: C.fill, isDense: true, decoration: const InputDecoration(labelText: 'Priority', isDense: true), items: [for (final s in ['low', 'normal', 'high', 'urgent']) DropdownMenuItem(value: s, child: Text(titleCase(s)))], onChanged: (v) => _patch({'priority': v}))),
                OutlinedButton(onPressed: () => _patch({'assigned_to': ref.read(sessionProvider).me!['id']}), child: Text(t['assigned_to'] == null ? 'Assign to me' : 'Assigned: ${t['assignee_name'] ?? ''}')),
                FilledButton(onPressed: () => _patch({'status': 'resolved'}), child: const Text('Resolve')),
                OutlinedButton(onPressed: () => _patch({'status': 'closed'}), child: const Text('Close')),
              ])),
              const SizedBox(height: 14),
              for (final m in msgs) _Bubble(m, staffView: widget.staff),
              const SizedBox(height: 8),
              if (!widget.staff && done) DashCard(title: t['rating'] == null ? 'How was our support?' : 'You rated this ${t['rating']} / 5', child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (t['rating'] == null) for (var i = 1; i <= 5; i++) IconButton(tooltip: '$i star${i > 1 ? 's' : ''}', icon: const Icon(Icons.star_border, color: C.warning), onPressed: () => _post('rate', {'rating': i})),
                OutlinedButton(onPressed: () => _post('reopen'), child: const Text('Reopen ticket')),
              ])),
              if (!closed || widget.staff) DashCard(title: widget.staff ? (internal ? 'Internal note (the customer cannot see this)' : 'Reply to customer') : 'Reply', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(controller: _reply, minLines: 3, maxLines: 8, maxLength: 4000, decoration: InputDecoration(hintText: internal ? 'Write an internal note…' : 'Write your message…')),
                Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  OutlinedButton.icon(onPressed: () async { final f = await pickImage(); if (f != null) setState(() => file = f); }, icon: const Icon(Icons.image_outlined, size: 18), label: Text(file == null ? 'Attach picture' : file!.name)),
                  if (widget.staff) FilterChip(label: const Text('Internal note'), selected: internal, onSelected: (v) => setState(() => internal = v)),
                  FilledButton(onPressed: busy ? null : _send, child: Text(internal ? 'Add note' : 'Send')),
                ]),
              ])),
            ]);
          },
        ),
      );
}

class _Bubble extends StatelessWidget {
  final Map<String, dynamic> m;
  final bool staffView;
  const _Bubble(this.m, {required this.staffView});
  @override
  Widget build(BuildContext context) {
    final mine = staffView ? m['author_role'] == 'staff' : m['author_role'] == 'user';
    final internal = m['is_internal'] == true;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 620), margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: internal ? C.warning.withValues(alpha: 0.12) : (mine ? C.primary.withValues(alpha: 0.25) : C.surface), borderRadius: BorderRadius.circular(14), border: Border.all(color: internal ? C.warning : C.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${m['author_role'] == 'staff' ? 'Support' : 'Customer'}${internal ? ' · internal note' : ''} · ${fmtDate(m['created_at'], time: true)}', style: TextStyle(color: internal ? C.warning : C.subtle, fontSize: 11)),
          const SizedBox(height: 6),
          SelectableText('${m['body']}'),
          if (m['has_attachment'] == true) Padding(padding: const EdgeInsets.only(top: 10), child: AuthImage('/portal/tickets/attachments/${m['id']}', height: 180)),
        ]),
      ),
    );
  }
}

class NoAccess extends StatelessWidget {
  const NoAccess({super.key});
  @override
  Widget build(BuildContext context) => const EmptyState(icon: Icons.lock_outline, title: 'You do not have access to this page');
}

/// Star rating and a message, stored with the feedback sent from the mobile and desktop apps (shown to admins under Feedback).
class FeedbackCard extends ConsumerStatefulWidget {
  const FeedbackCard({super.key});
  @override
  ConsumerState<FeedbackCard> createState() => _FeedbackCardState();
}

class _FeedbackCardState extends ConsumerState<FeedbackCard> {
  int rating = 0;
  final _msg = TextEditingController();
  bool busy = false;

  Future<void> _send() async {
    if (rating == 0 && _msg.text.trim().isEmpty) return toast(context, 'Choose a rating or write a message.', error: true);
    setState(() => busy = true);
    try {
      await ref.read(apiProvider).form('/support/messages', {'kind': 'feedback', 'message': _msg.text.trim(), if (rating > 0) 'rating': rating, 'diagnostics': 'NeuroDesk web portal'});
      if (mounted) { toast(context, 'Thank you for your feedback!'); setState(() { rating = 0; _msg.clear(); }); }
    } on ApiError catch (e) { if (mounted) toast(context, e.message, error: true); } finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) => DashCard(title: 'Rate NeuroDesk', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [for (var i = 1; i <= 5; i++) IconButton(tooltip: '$i star${i > 1 ? 's' : ''}', onPressed: () => setState(() => rating = i), icon: Icon(i <= rating ? Icons.star : Icons.star_border, color: C.warning, size: 30))]),
        TextField(controller: _msg, minLines: 2, maxLines: 4, maxLength: 1000, decoration: const InputDecoration(hintText: 'Tell us what you like or what to improve (optional)')),
        FilledButton(onPressed: busy ? null : _send, child: const Text('Send feedback')),
      ]));
}
