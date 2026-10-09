import 'package:flutter/material.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/core/i18n.dart';

/// This build's version: keep in step with `version:` in pubspec.yaml.
const appVersion = '1.0.0';
const appBuild = '1';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  void _open(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final tiles = <(IconData, String, VoidCallback)>[
      (Icons.article_outlined, "What's New", () => _open(context, const _TextPage('What\'s New', _changes))),
      (Icons.description_outlined, 'Terms of Service', () => _open(context, const _TextPage('Terms of Service', _terms))),
      (Icons.privacy_tip_outlined, 'Privacy Policy', () => _open(context, const _TextPage('Privacy Policy', _privacy))),
      (Icons.code, 'Open Source Licenses', () => showLicensePage(context: context, applicationName: 'NeuroDesk AI', applicationVersion: '$appVersion ($appBuild)')),
    ];
    return SubScreen(
      title: tr('About NeuroDesk AI'),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Center(child: Image.asset('assets/images/app_logo.png', height: 72, errorBuilder: (_, __, ___) => Icon(Icons.memory, size: 72, color: accentOf(context)))),
          const SizedBox(height: 12),
          Center(child: Text(tr('NeuroDesk AI'), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
          Center(child: Text(tr('Think. Command. Done.'), style: TextStyle(color: AppTheme.textLight))),
          const SizedBox(height: 20),
          SoftCard(
            child: Column(children: [
              _kv('Version', appVersion),
              const SizedBox(height: 10),
              _kv('Build', appBuild),
            ]),
          ),
          const SizedBox(height: 14),
          for (final t in tiles)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SoftCard(
                onTap: t.$3,
                child: Row(children: [
                  Icon(t.$1, color: accentOf(context)),
                  const SizedBox(width: 14),
                  Expanded(child: Text(tr(t.$2), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: AppTheme.textDark))),
                  Icon(Icons.chevron_right, color: AppTheme.textLight),
                ]),
              ),
            ),
          const SizedBox(height: 20),
          Center(child: Text(tr('© 2026 NeuroDesk AI'), style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Row(children: [
        Expanded(child: Text(tr(k), style: TextStyle(fontSize: 16, color: AppTheme.textDark, fontWeight: FontWeight.w600))),
        Text(tr(v), style: TextStyle(fontSize: 15, color: AppTheme.textLight)),
      ]);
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
  ('Your control', 'Delete conversations and notes at any time, change permissions in Data & Privacy, and see every permission decision in the Activity log. To delete your account, contact the project through Help & Support.'),
];
