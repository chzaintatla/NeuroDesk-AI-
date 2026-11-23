import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/task_origin.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/chat/chat_return.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';

/// "Fill a web form" from the phone. NeuroDesk opens the form in the chosen browser profile on the PC, fills it
/// WITHOUT submitting, shows the whole draft in the chat, and submits only after you approve that exact draft.
///
/// This screen starts it the same way typing in the chat does ("Fill this form <address> ..."), so the questions,
/// the review and the approval all happen in the chat, where the whole conversation is kept.
class FormFillScreen extends ConsumerStatefulWidget {
  const FormFillScreen({super.key});

  @override
  ConsumerState<FormFillScreen> createState() => _FormFillScreenState();
}

/// A web address NeuroDesk may open: http or https, with a host that has a dot.
bool looksLikeFormAddress(String text) {
  final t = text.trim(); // a pasted address often has a space or newline around it
  final uri = Uri.tryParse(t);
  return uri != null && (uri.scheme == 'https' || uri.scheme == 'http') && uri.host.contains('.') && t.length <= 2000 && !t.contains(RegExp(r'\s'));
}

/// The message that starts a form in the chat: the address, then any details to fill in, one per line.
String formStartMessage(String address, String details) {
  final d = details.trim();
  return d.isEmpty ? 'Fill this form ${address.trim()}' : 'Fill this form ${address.trim()}\n$d';
}

String formStatusLabel(String status) => switch (status) {
      'WAITING_FOR_APPROVAL' => tr('Waiting for your approval'),
      'READY_FOR_REVIEW' => tr('Ready for your review'),
      'WAITING_FOR_PAGE_CONFIRMATION' => tr('Confirm this page to continue'),
      'WAITING_FOR_USER_INPUT' => tr('Needs your details'),
      'WAITING_FOR_FILES' => tr('Needs a file'),
      'APPROVAL_INVALIDATED' => tr('Changed: needs approval again'),
      'VALIDATION_FAILED' => tr('Some fields need fixing'),
      'COMPLETED' => tr('Submitted'),
      'CANCELLED' => tr('Cancelled'),
      'BLOCKED' => tr('Blocked'),
      'SUBMISSION_FAILED' => tr('Submission failed'),
      'RESULT_UNKNOWN' => tr('Result not confirmed'),
      'SUBMITTING' || 'VERIFYING_SUBMISSION' => tr('Submitting'),
      _ => tr('Working on it'),
    };

class _FormFillScreenState extends ConsumerState<FormFillScreen> with TaskOriginScreen<FormFillScreen> {
  @override
  String get originSurface => 'form_automation';
  @override
  String get originRoute => 'tools/forms';

  final _address = TextEditingController();
  final _details = TextEditingController();
  String? _browser; // the profile this chat automates, or null
  bool _checking = true;
  bool _starting = false;
  List<Map<String, dynamic>> _recent = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _address.dispose();
    _details.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final active = ref.read(conversationControllerProvider).activeId;
    String? browser;
    var recent = <Map<String, dynamic>>[];
    try {
      if (active != null) {
        final r = await apiClient.get('/conversations/$active');
        browser = r.data is Map ? r.data['browser_label'] as String? : null;
      }
    } catch (_) {}
    try {
      final r = await apiClient.get('/form-automation/sessions');
      recent = (r.data as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).take(6).toList();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _browser = browser;
      _recent = recent;
      _checking = false;
    });
  }

  /// Sends [text] as a chat message and shows the chat, where the answer, the review and the approval appear.
  Future<void> _sendToChat(String text) async {
    if (_starting) return;
    setState(() => _starting = true);
    final nav = Navigator.of(context);
    try {
      ref.read(conversationControllerProvider.notifier).startNew(forget: false);
      await ref.read(conversationControllerProvider.notifier).ensureActive();
      rememberScreenForChat(context); // the browser and the file are chosen in the chat: it brings the user back here afterwards
      ref.read(mainTabProvider.notifier).go(MainTab.chat);
      nav.popUntil((r) => r.isFirst);
      unawaited(ref.read(chatViewModelProvider.notifier).sendToDesktop(text));
    } catch (_) {
      if (mounted) {
        setState(() => _starting = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Could not reach the server. Check your connection and try again.'))));
      }
    }
  }

  Future<void> _openForm(Map<String, dynamic> session) async {
    final conv = (session['conversation_id'] as num?)?.toInt();
    final nav = Navigator.of(context);
    ref.read(mainTabProvider.notifier).go(MainTab.chat);
    nav.popUntil((r) => r.isFirst);
    if (conv != null) await ref.read(conversationControllerProvider.notifier).open(conv);
  }

  @override
  Widget build(BuildContext context) {
    final addressOk = looksLikeFormAddress(_address.text);
    final canStart = addressOk && _browser != null && !_starting;
    return NeuroScaffold(
      title: tr('Fill a web form'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        children: [
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('How it works'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: NeuroColors.title(context))),
              const SizedBox(height: 8),
              for (final (n, t) in [
                (1, 'Choose the browser profile on your PC (with the NeuroDesk extension).'),
                (2, 'Paste the form address and, if you like, the details to fill in.'),
                (3, 'NeuroDesk fills the form without submitting and shows you everything in the chat.'),
                (4, 'Check it, then say "approve". Nothing is submitted before that, and any change asks you again.'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('$n. ${tr(t)}', style: TextStyle(fontSize: 13, height: 1.35, color: NeuroColors.muted(context))),
                ),
            ]),
          ),
          const SizedBox(height: 16),
          // 1. the browser
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Icon(_browser != null ? Icons.check_circle : Icons.info_outline, color: _browser != null ? AppTheme.successGreen : Colors.orange),
              const SizedBox(width: 10),
              Expanded(
                child: _checking
                    ? Text(tr('Checking…'), style: TextStyle(color: NeuroColors.muted(context)))
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(_browser != null ? tr('Browser: $_browser') : tr('No browser chosen yet'),
                            style: TextStyle(fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
                        if (_browser == null)
                          Text(tr('Pick one first; the form is filled in that profile on your PC.'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                      ]),
              ),
              TextButton(
                onPressed: _starting ? null : () => _sendToChat('browser automation'),
                child: Text(tr(_browser == null ? 'Choose a browser' : 'Change')),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          // 2. the form
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('Form address'),
              hintText: 'https://…',
              errorText: _address.text.isNotEmpty && !addressOk ? tr('Enter a web address that starts with https://') : null,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _details,
            minLines: 4,
            maxLines: 10,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: tr('Details to fill in (optional)'),
              hintText: tr('Full name: Zain Ahmed\nEmail: zain@example.com\n\nOr leave this empty and NeuroDesk will ask for what is missing.'),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 6),
          Text(tr('Don\'t type passwords or card numbers here. NeuroDesk never fills those for you.'), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
          const SizedBox(height: 16),
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: canStart ? () => _sendToChat(formStartMessage(_address.text, _details.text)) : null,
              icon: _starting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.play_arrow_rounded),
              label: Text(tr('Start filling the form'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            ),
          ),
          if (!_checking && _browser == null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(tr('Choose a browser above to start.'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context)))),
          if (_recent.isNotEmpty) ...[
            const SizedBox(height: 24),
            SectionTitle(tr('Recent forms')),
            for (final s in _recent)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: GlassCard(
                  padding: const EdgeInsets.all(12),
                  onTap: () => _openForm(s),
                  child: Row(children: [
                    Icon(Icons.assignment_outlined, color: NeuroColors.muted(context)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text((s['form_title'] ?? s['domain'] ?? tr('Form')).toString(), maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                        Text(formStatusLabel('${s['workflow_status']}'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                      ]),
                    ),
                    Icon(Icons.chevron_right, color: NeuroColors.muted(context)),
                  ]),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
