import 'package:neurodesk/features/rating/rating_dialog.dart';
import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// This build's version: keep in step with `version:` in pubspec.yaml. (Not shown on the About screen; the support message and the menu use it.)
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
          Text(tr('You have the latest NeuroDesk Ai'), textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: NeuroColors.title(ctx))),
          const SizedBox(height: 6),
          Text(tr('New versions arrive through the place you installed the app from. Turn on automatic updates there to get them first.'), textAlign: TextAlign.center, style: TextStyle(height: 1.4, color: NeuroColors.muted(ctx))),
          const SizedBox(height: 18),
          GradientPillButton(label: 'OK', expand: true, onTap: () => Navigator.of(ctx).pop()),
        ]),
      );

  Future<void> _share(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: tr('I control my PC from my phone with NeuroDesk Ai. Write what you want done, and it happens on your computer.')));
    if (context.mounted) showStatusSnackBar(context, tr('Invite text copied. Paste it in any chat to share NeuroDesk Ai.'));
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
                child: Image.asset('assets/images/applogo.png', height: 84, errorBuilder: (_, _, _) => Icon(Icons.memory, size: 84, color: NeuroColors.accent(context))),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Center(child: Text(tr('NeuroDesk Ai'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: NeuroColors.title(context)))),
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
              SettingsRow(icon: Icons.code_rounded, colors: const [Color(0xFF94A3B8), Color(0xFF64748B)], title: 'Open-source licenses', onTap: () => _open(context, const LicensesScreen())),
            ]),
          ),
          const SizedBox(height: 20),
          FadeSlideIn.stagger(
            index: 2,
            child: SettingsGroup(children: [
              SettingsRow(icon: Icons.star_rounded, colors: NeuroColors.amber, title: 'Rate the app', onTap: () => showRatingDialog(context)),
              SettingsRow(icon: Icons.share_rounded, colors: NeuroColors.email, title: 'Share the app', onTap: () => _share(context)),
            ]),
          ),
          const SizedBox(height: 28),
          Center(child: Text(tr('Made with 💜'), style: TextStyle(fontSize: 13, color: NeuroColors.muted(context)))),
          const SizedBox(height: 4),
          Center(child: Text(tr('© 2026 NeuroDesk Ai'), style: TextStyle(color: NeuroColors.muted(context), fontSize: 12))),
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
  ('23 November 2026', '• Remote Desktop can trust a phone: after your first Yes on the PC, that phone starts without asking again. You can remove trusted phones in the desktop app (Settings > Permissions).\n'
      '• Remote Desktop: rotate the screen and zoom in or out from the toolbar; in landscape the buttons sit down both sides.\n'
      '• One bottom sheet design for messages, questions and the exit sheet.\n'
      '• The greeting follows the time of day, and every screen shows the connected PC under its title.\n'
      '• Firefox profiles open by name, and "default" and "default-release" can be told apart.'),
  ('22 November 2026', '• Remote Desktop: see and control the whole PC from your phone, with mouse, keyboard, windows and apps. The PC always asks first, and a banner shows while it runs.\n'
      '• The AI can work while you watch, and you can pause or stop it.\n'
      '• Chat understands requests better and plans several steps with tool calls.'),
  ('19 November 2026', '• Faster live view of the PC.\n'
      '• App control, an Outlook summary, YouTube results with pictures, and form questions as buttons.'),
  ('6 November 2026', '• Stronger security: the PC agent only answers the NeuroDesk apps, and permission rules are checked on every task.\n'
      '• More steps for forms, files and apps.'),
  ('19 October 2026', '• Better understanding of what you write: "it", "that file" and unclear requests are resolved or asked about.\n'
      '• Fill web forms from your phone, with your approval before anything is submitted.'),
  ('12 October 2026', '• Browser automation: Chrome, Edge and Brave tabs, windows, search and page actions.\n'
      '• Real list of installed and running apps; open apps and arrange windows.\n'
      '• Windows terminal and software install, with administrator approval.'),
  ('11 October 2026', '• Safer commands, Markdown and copyable code in chat, Enter to send, and a Stop button.\n'
      '• File manager automation, email accounts in the browser, and coding apps such as VS Code.'),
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
  ('6 October 2026', '• First hosted version: the server, a one-click Windows installer, and email verification.\n• Schedules and app controls.\n• Forgot-password.\n• Light, dark and system themes.'),
  ('11 July 2026', '• The first working version of the phone app, the desktop app, the server and the PC agent.'),
  ('May 2026', '• The project started: the idea, the design and the plan for NeuroDesk Ai.'),
];

const _terms = <(String, String)>[
  ('What NeuroDesk is', 'NeuroDesk Ai lets you control your own Windows PC from this app by writing requests in plain language. It is a final-year project, offered as it is during early access.'),
  ('Your account', 'Keep your password private and use your own email address. You are responsible for what happens under your account.'),
  ('Your PC, your responsibility', 'Only pair PCs that you own or are allowed to control. Tasks run with your Windows account\'s rights. Read approval requests before you allow them: NeuroDesk shows what it is about to do, and critical actions such as shutting down or deleting always ask first.'),
  ('Remote Desktop', 'Remote Desktop lets this phone see and control the whole PC. The PC asks the person sitting at it first, and a banner stays on screen while it runs. If you choose to trust a phone, that phone starts without the question until you remove it or 30 days pass without use. Only trust phones you hold yourself.'),
  ('Acceptable use', 'Do not use NeuroDesk to access other people\'s devices or accounts, to get around security settings, or to send messages people did not ask for. NeuroDesk refuses commands that turn off the PC\'s protection or touch saved passwords.'),
  ('The assistant can be wrong', 'The AI can misunderstand a request. Every task is checked against a fixed list of safe actions and your permission settings, but you remain responsible for what you approve.'),
  ('Availability', 'NeuroDesk needs your PC to be on and connected. During early access the service can change or pause without notice.'),
  ('Plans and changes', 'NeuroDesk is free during early access. If paid plans are introduced, you will be told before they apply to you. These terms may change as the project develops.'),
];

const _privacy = <(String, String)>[
  ('What is stored', 'Your name, email and (if you add one) profile picture; your conversations and the tasks you ran, with their results; notes you save in Neuro Memory; your defaults and permission settings; the PCs you paired; and how many AI requests you made, with their cost. Passwords are stored only as secure hashes.'),
  ('Screenshots and files', 'When a task sends you a screenshot or file, it is uploaded to the NeuroDesk server so your phone can download it, and kept only temporarily. You can turn off the screenshot after each task in Settings > Defaults.'),
  ('The AI', 'To understand a request, the text of the request, recent messages in that conversation, your notes and what NeuroDesk knows is open on your PC are sent to an AI service (OpenAI, with Groq as a backup). Passwords, browser cookies and saved credentials are never sent.'),
  ('Remote Desktop', 'The picture of your screen and your touches go straight from the PC to the phone, encrypted. The server only introduces the two and passes setup messages, and it never records the picture or what you type. The PC keeps its own log of what was done, without what you typed.'),
  ('Your phone\'s ID', 'The app makes a random ID for this phone. It is only used so a PC that you chose to trust recognises this phone; it is not your advertising ID and is not shared with anyone else.'),
  ('Your PC', 'The NeuroDesk agent on your PC accepts requests only from the NeuroDesk apps on that PC and from the server over your signed-in, encrypted connection. Unpairing a PC revokes its access at once.'),
  ('Your control', 'Delete conversations and notes at any time, change permissions in Privacy Settings, and see every permission decision in the Activity log. To delete your account, use Privacy Settings > Delete account.'),
];

/// The open-source licences, grouped by package, with a search box; a package opens its licence text.
class LicensesScreen extends StatefulWidget {
  const LicensesScreen({super.key});

  @override
  State<LicensesScreen> createState() => _LicensesScreenState();
}

class _LicensesScreenState extends State<LicensesScreen> {
  final Map<String, List<String>> _byPackage = {};
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await for (final entry in LicenseRegistry.licenses) {
      final text = entry.paragraphs.map((p) => '${'  ' * p.indent}${p.text}').join('\n');
      for (final package in entry.packages) {
        (_byPackage[package] ??= []).add(text);
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final names = _byPackage.keys.where((n) => _query.isEmpty || n.toLowerCase().contains(_query.toLowerCase())).toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return SubScreen(
      title: 'Open-source licenses',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                GlassSearchField(hint: tr('Search packages'), onChanged: (v) => setState(() => _query = v)),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  child: Text(trf('{n} packages', {'n': '${names.length}'}), style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
                ),
                if (names.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(tr('No package matches.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context)))),
                if (names.isNotEmpty)
                  GlassCard(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    blur: false,
                    child: Column(children: [
                      for (var i = 0; i < names.length; i++) ...[
                        if (i > 0) Divider(height: 1, indent: 16, color: NeuroColors.border(context)),
                        ListTile(
                          title: Text(names[i], style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                          subtitle: Text(trf('{n} licenses', {'n': '${_byPackage[names[i]]!.length}'}), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
                          trailing: Icon(Icons.chevron_right_rounded, color: NeuroColors.muted(context)),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => _TextPage(names[i], [for (final t in _byPackage[names[i]]!) ('', t)]),
                          )),
                        ),
                      ],
                    ]),
                  ),
              ],
            ),
    );
  }
}
