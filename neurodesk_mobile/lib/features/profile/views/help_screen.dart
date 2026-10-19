import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/profile/views/about_screen.dart' show appVersion, appBuild;
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// Answers by topic with a search, and three ways to reach the project team (support message, bug
/// report with a screenshot, feedback with stars). Messages go to the NeuroDesk server's support inbox.
class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key});

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

const _faq = <(String, IconData, List<Color>, List<(String, String)>)>[
  ('Connecting PC', Icons.desktop_windows_rounded, NeuroColors.web, [
    ('My PC shows as not connected', 'Make sure the NeuroDesk desktop app is running on your PC and signed in to the same account. The agent starts with Windows, so a restart usually fixes it. Then pull down on Home to refresh.'),
    ('How do I pair a new PC?', 'Open NeuroDesk on the PC and show its QR code, then tap Profile > Scan QR and point the camera at it. You can also copy the details on the PC and paste them with "Enter code manually".'),
    ('A task is stuck on "Waiting for your PC"', 'Your PC is offline. The task is kept for 10 minutes and runs as soon as your PC reconnects. After that it is marked failed and you can run it again.'),
  ]),
  ('Tasks', Icons.task_alt_rounded, NeuroColors.files, [
    ('How do I find a file on my PC?', 'In Chat, type something like "find zain cv.pdf in downloads". Pick the right match from the list and it is sent to your phone, where you can open it.'),
    ('How do schedules work?', 'Tools > Schedules (or Create Custom Task > Recurring) runs a task by itself at the time you choose. Your PC must be on and connected.'),
    ('How do I stop everything at once?', 'Profile > Emergency Stop, then hold the button. Every running and queued task is cancelled and the PC takes no new work until you resume it in the desktop app.'),
  ]),
  ('Privacy', Icons.lock_rounded, [Color(0xFF3B82F6), Color(0xFF2563EB)], [
    ('Why does NeuroDesk ask for approval?', 'Tasks that can change your PC need your OK. In Profile > Privacy Settings you can choose which kinds to always allow or block.'),
    ('What does the AI see?', 'The text of your request, recent messages in that conversation, your Neuro Memory notes and what is open on your PC. Passwords, cookies and saved credentials are never sent.'),
    ('Notifications do not appear', 'Allow notifications in Profile > Notifications, and check quiet hours. Tasks that finish while the app is closed are shown when you open it again.'),
  ]),
];

class _HelpScreenState extends State<HelpScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    bool match((String, String) f) => q.isEmpty || tr(f.$1).toLowerCase().contains(q) || tr(f.$2).toLowerCase().contains(q);
    final topics = [for (final t in _faq) (t.$1, t.$2, t.$3, t.$4.where(match).toList())].where((t) => t.$4.isNotEmpty).toList();

    return SubScreen(
      title: 'Help & Support',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          GlassSearchField(hint: tr('How can we help?'), onChanged: (v) => setState(() => _query = v)),
          const SizedBox(height: 20),
          if (topics.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(tr('No answers match. Send us a message below.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context))),
            ),
          for (var i = 0; i < topics.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: FadeSlideIn.stagger(
                index: i,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  GroupHeader(topics[i].$1),
                  GlassCard(
                    padding: EdgeInsets.zero,
                    child: Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                      child: Column(children: [
                        for (var j = 0; j < topics[i].$4.length; j++) ...[
                          if (j > 0) Divider(height: 1, indent: 16, color: NeuroColors.border(context)),
                          ExpansionTile(
                            key: PageStorageKey('${topics[i].$1}$j'),
                            initiallyExpanded: q.isNotEmpty,
                            tilePadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 12, 0),
                            childrenPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 14),
                            iconColor: NeuroColors.accent(context),
                            collapsedIconColor: kChevronGrey,
                            leading: j == 0 ? IconTile(icon: topics[i].$2, colors: topics[i].$3, size: 34) : const SizedBox(width: 34),
                            title: Text(tr(topics[i].$4[j].$1), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: NeuroColors.title(context))),
                            children: [Align(alignment: AlignmentDirectional.centerStart, child: Text(tr(topics[i].$4[j].$2), style: TextStyle(height: 1.5, color: NeuroColors.muted(context), fontSize: 14)))],
                          ),
                        ],
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
          SettingsGroup(header: 'Contact us', children: [
            SettingsRow(icon: Icons.support_agent_rounded, colors: NeuroColors.system, title: 'Chat with support', subtitle: 'Ask the NeuroDesk team anything', onTap: () => openSupportCompose(context, 'support')),
            SettingsRow(icon: Icons.bug_report_rounded, colors: NeuroColors.danger, title: 'Report a bug', subtitle: 'Tell us what went wrong, with a screenshot', onTap: () => openSupportCompose(context, 'bug')),
            SettingsRow(icon: Icons.star_rounded, colors: NeuroColors.amber, title: 'Send feedback', subtitle: 'Rate the app and share ideas', onTap: () => openSupportCompose(context, 'feedback')),
            SettingsRow(icon: Icons.copy_all_rounded, colors: const [Color(0xFF94A3B8), Color(0xFF64748B)], title: 'Copy diagnostics', subtitle: 'App version, server and platform', onTap: () => _copyDiagnostics(context)),
          ]),
        ],
      ),
    );
  }
}

Future<String> diagnosticsText(BuildContext context) async {
  final platform = Theme.of(context).platform.name;
  final url = await getServerUrl();
  return 'NeuroDesk AI mobile $appVersion ($appBuild)\nServer: $url\nTime: ${DateTime.now().toIso8601String()}\nPlatform: $platform\nLanguage: $lang';
}

Future<void> _copyDiagnostics(BuildContext context) async {
  final text = await diagnosticsText(context);
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) showStatusSnackBar(context, tr('Diagnostics copied. Paste them when you report a problem.'));
}

/// Sends a support message (kind support | bug | feedback | delete_account). Returns the reference, or
/// null after showing what went wrong.
Future<String?> sendSupportMessage(BuildContext context, String kind, {String message = '', int? rating, String? screenshot}) async {
  try {
    final diag = await diagnosticsText(context);
    final r = await apiClient.postForm('/support/messages', {'kind': kind, 'message': message, 'rating': ?rating, 'diagnostics': diag}, filePath: screenshot, fileField: 'screenshot');
    return '${r.data['ref']}';
  } on DioException catch (e) {
    final d = e.response?.data;
    if (context.mounted) showStatusSnackBar(context, (d is Map ? d['detail']?.toString() : null) ?? tr('Could not send. Check your connection and try again.'), kind: StatusKind.failed);
  } catch (_) {
    if (context.mounted) showStatusSnackBar(context, tr('Could not send. Check your connection and try again.'), kind: StatusKind.failed);
  }
  return null;
}

Future<void> openSupportCompose(BuildContext context, String kind) async {
  final sent = await showGlassSheet<String>(context, scrollable: true, builder: (ctx) => _ComposeSheet(kind: kind));
  if (sent != null && context.mounted) showStatusSnackBar(context, trf('Sent. Reference {r}: we will reply to your account email.', {'r': sent}));
}

class _ComposeSheet extends StatefulWidget {
  const _ComposeSheet({required this.kind});
  final String kind;

  @override
  State<_ComposeSheet> createState() => _ComposeSheetState();
}

class _ComposeSheetState extends State<_ComposeSheet> {
  final _text = TextEditingController();
  int _stars = 0;
  String? _shot;
  bool _sending = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _ready => widget.kind == 'feedback' ? _stars > 0 || _text.text.trim().isNotEmpty : _text.text.trim().isNotEmpty;

  Future<void> _attach() async {
    if (!await PermissionGate.ensure(context, AppPermission.gallery)) return;
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1800, maxHeight: 1800, imageQuality: 85);
    if (picked != null && mounted) setState(() => _shot = picked.path);
  }

  Future<void> _send() async {
    setState(() => _sending = true);
    final ref = await sendSupportMessage(context, widget.kind, message: _text.text.trim(), rating: _stars == 0 ? null : _stars, screenshot: _shot);
    if (!mounted) return;
    setState(() => _sending = false);
    if (ref != null) Navigator.of(context).pop(ref);
  }

  @override
  Widget build(BuildContext context) {
    final (title, hint) = switch (widget.kind) {
      'bug' => ('Report a bug', 'What happened, and what did you expect?'),
      'feedback' => ('Send feedback', 'What do you like, and what could be better?'),
      _ => ('Chat with support', 'How can we help?'),
    };
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr(title), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
      const SizedBox(height: 4),
      Text(tr('The NeuroDesk team replies to your account email. App diagnostics are included.'), style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
      if (widget.kind == 'feedback') ...[
        const SizedBox(height: 16),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 1; i <= 5; i++)
            IconButton(
              tooltip: trf('{n} stars', {'n': i}),
              iconSize: 38,
              onPressed: () => setState(() => _stars = i),
              icon: AnimatedScale(
                duration: kAnimFast,
                scale: i <= _stars ? 1.1 : 1,
                child: Icon(i <= _stars ? Icons.star_rounded : Icons.star_outline_rounded, color: i <= _stars ? const Color(0xFFFBBF24) : kChevronGrey),
              ),
            ),
        ]),
      ],
      const SizedBox(height: 14),
      GlassField(label: 'Message', controller: _text, hint: hint, maxLines: 5, maxLength: 2000, capitalization: TextCapitalization.sentences, onChanged: (_) => setState(() {})),
      if (widget.kind == 'bug') ...[
        const SizedBox(height: 4),
        _shot == null
            ? GlassOutlineButton(label: 'Attach a screenshot', icon: Icons.add_photo_alternate_rounded, onPressed: _attach)
            : Row(children: [
                ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.file(File(_shot!), width: 56, height: 56, fit: BoxFit.cover)),
                const SizedBox(width: 12),
                Expanded(child: Text(tr('Screenshot attached'), style: TextStyle(color: NeuroColors.body(context)))),
                IconButton(tooltip: tr('Remove'), onPressed: () => setState(() => _shot = null), icon: const Icon(Icons.close_rounded, color: kChevronGrey)),
              ]),
      ],
      const SizedBox(height: 18),
      GradientPillButton(label: 'Send', icon: Icons.send_rounded, expand: true, loading: _sending, onTap: _ready ? _send : null),
    ]);
  }
}
