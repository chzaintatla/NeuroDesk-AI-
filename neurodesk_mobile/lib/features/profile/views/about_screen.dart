import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/profile/views/help_screen.dart' show openSupportCompose;
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// This build's version: keep in step with `version:` in pubspec.yaml.
const appVersion = '1.0.0';
const appBuild = '1';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  void _open(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  void _checkUpdates(BuildContext context) => showGlassSheet<void>(
        context,
        builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
          const IconTile(icon: Icons.system_update_rounded, colors: NeuroColors.files, size: 52),
          const SizedBox(height: 12),
          Text(trf('You have NeuroDesk AI {v}', {'v': '$appVersion ($appBuild)'}), textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
          const SizedBox(height: 6),
          Text(tr('New versions arrive through the place you installed the app from. Turn on automatic updates there to get them first.'), textAlign: TextAlign.center, style: TextStyle(height: 1.4, color: NeuroColors.muted(ctx))),
          const SizedBox(height: 18),
          GradientPillButton(label: 'OK', expand: true, onTap: () => Navigator.of(ctx).pop()),
        ]),
      );

  Future<void> _share(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: tr('I control my PC from my phone with NeuroDesk AI. Write what you want done, and it happens on your computer.')));
    if (context.mounted) showStatusSnackBar(context, tr('Invite text copied. Paste it in any chat to share NeuroDesk AI.'));
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'About',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const SizedBox(height: 12),
          Center(
            child: FadeSlideIn(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 48, spreadRadius: 6)],
                ),
                child: Image.asset('assets/images/app_logo.png', height: 84, errorBuilder: (_, _, _) => Icon(Icons.memory, size: 84, color: NeuroColors.accent(context))),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Center(child: Text(tr('NeuroDesk AI'), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: NeuroColors.title(context)))),
          const SizedBox(height: 2),
          Center(child: Text(trf('Version {v} · Build {b}', {'v': appVersion, 'b': appBuild}), style: TextStyle(fontSize: 13.5, color: NeuroColors.muted(context)))),
          const SizedBox(height: 4),
          Center(child: Text(tr('Think. Command. Done.'), style: TextStyle(fontSize: 13, color: NeuroColors.muted(context)))),
          const SizedBox(height: 18),
          Center(child: SizedBox(width: 220, child: GradientPillButton(label: 'Check for updates', icon: Icons.refresh_rounded, height: 46, expand: true, onTap: () => _checkUpdates(context)))),
          const SizedBox(height: 26),
          FadeSlideIn.stagger(
            index: 1,
            child: SettingsGroup(children: [
              SettingsRow(icon: Icons.new_releases_rounded, colors: NeuroColors.habits, title: "What's New", onTap: () => _open(context, const _TextPage("What's New", _changes))),
              SettingsRow(icon: Icons.description_rounded, colors: NeuroColors.web, title: 'Terms of Service', onTap: () => _open(context, const _TextPage('Terms of Service', _terms))),
              SettingsRow(icon: Icons.privacy_tip_rounded, colors: const [Color(0xFF3B82F6), Color(0xFF2563EB)], title: 'Privacy Policy', onTap: () => _open(context, const _TextPage('Privacy Policy', _privacy))),
              SettingsRow(icon: Icons.code_rounded, colors: const [Color(0xFF94A3B8), Color(0xFF64748B)], title: 'Open-source licenses', onTap: () => showLicensePage(context: context, applicationName: 'NeuroDesk AI', applicationVersion: '$appVersion ($appBuild)')),
            ]),
          ),
          const SizedBox(height: 20),
          FadeSlideIn.stagger(
            index: 2,
            child: SettingsGroup(children: [
              SettingsRow(icon: Icons.star_rounded, colors: NeuroColors.amber, title: 'Rate the app', onTap: () => openSupportCompose(context, 'feedback')),
              SettingsRow(icon: Icons.share_rounded, colors: NeuroColors.email, title: 'Share the app', onTap: () => _share(context)),
            ]),
          ),
          const SizedBox(height: 28),
          Center(child: Text(tr('Made with 💜'), style: TextStyle(fontSize: 13, color: NeuroColors.muted(context)))),
          const SizedBox(height: 4),
          Center(child: Text(tr('© 2026 NeuroDesk AI'), style: TextStyle(color: NeuroColors.muted(context), fontSize: 12))),
        ],
      ),
    );
  }
}

/// A page of headed paragraphs.
class _TextPage extends StatelessWidget {
  final String title;
  final List<(String, String)> sections;
  const _TextPage(this.title, this.sections);

  @override
  Widget build(BuildContext context) => SubScreen(
        title: title,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(22, 8, 22, 30),
          children: [
            for (final s in sections) ...[
              Text(tr(s.$1), style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
              const SizedBox(height: 6),
              // line by line, so each bullet of a list is translated on its own
              Text(s.$2.split('\n').map(tr).join('\n'), style: TextStyle(fontSize: 14.5, height: 1.5, color: AppTheme.textLight)),
              const SizedBox(height: 18),
            ],
          ],
        ),
      );
}

const _changes = <(String, String)>[
  ('9 October 2026', '• Your defaults: choose the browser, browser profiles and PC NeuroDesk uses, and whether a screenshot is sent after each task (Settings > Defaults).\n'
      '• Neuro Memory: add and delete notes for the assistant; it reads them when it plans a task.\n'
      '• Chat-only mode is saved in your conversations.\n'
      '• Screenshots stay in a chat when you open it again.\n'
      '• Urdu language.'),
  ('8 October 2026', '• NeuroDesk asks which browser, profile or PC to use when it does not know, and remembers "always ..." answers.\n'
      '• Requests with several steps run one step at a time, each with its own progress and approval.\n'
      '• A screenshot of the result is sent to the chat after each task.\n'
      '• "Allow for this session" in approvals.\n'
      '• Secure QR pairing with one-time codes; profile pictures.'),
  ('7 October 2026', '• Saved conversations with follow-up context.\n• Browse files on your PC, zip folders, send email.\n• New chat, tools, history and profile screens.'),
  ('6 October 2026', '• Schedules and app controls.\n• Forgot-password.\n• Light, dark and system themes.'),
];

const _terms = <(String, String)>[
  ('What NeuroDesk is', 'NeuroDesk AI lets you control your own Windows PC from this app by writing requests in plain language. It is a final-year project offered as it is, during early access, free of charge.'),
  ('Your PC, your responsibility', 'Only pair PCs that you own or are allowed to control. Tasks run with your Windows account\'s rights. Read approval requests before you allow them: NeuroDesk shows what it is about to do, and critical actions such as shutting down or deleting always ask first.'),
  ('Acceptable use', 'Do not use NeuroDesk to access other people\'s devices or accounts, to get around security settings, or to send messages people did not ask for. NeuroDesk refuses commands that turn off the PC\'s protection or touch saved passwords.'),
  ('The assistant can be wrong', 'The AI can misunderstand a request. Every task is checked against a fixed list of safe actions and your permission settings, but you remain responsible for what you approve.'),
  ('Changes', 'These terms may change as the project develops. Paid plans do not exist; you will be told before that ever changes.'),
];

const _privacy = <(String, String)>[
  ('What is stored', 'Your name, email and (if you add one) profile picture; your conversations and the tasks you ran, with their results; notes you save in Neuro Memory; your defaults and permission settings; and the list of PCs you paired. Passwords are stored only as secure hashes.'),
  ('Screenshots and files', 'When a task sends you a screenshot or file, it is uploaded to the NeuroDesk server so your phone can download it, and kept only temporarily. You can turn off the screenshot after each task in Settings > Defaults.'),
  ('The AI', 'To understand a request, the text of the request, recent messages in that conversation, your notes and what NeuroDesk knows is open on your PC are sent to the AI service (Groq). Passwords, browser cookies and saved credentials are never sent.'),
  ('Your PC', 'The NeuroDesk agent on your PC accepts requests only from the NeuroDesk apps on that PC and from the server over your signed-in, encrypted connection. Unpairing a PC revokes its access at once.'),
  ('Your control', 'Delete conversations and notes at any time, change permissions in Privacy Settings, and see every permission decision in the Activity log. To delete your account, use Privacy Settings > Delete account.'),
];
