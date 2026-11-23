import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/i18n.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme.dart';

const _emoji = ['🙂', '😡', '😕', '😐', '😊', '🤩'];
const _mood = ['How do you like NeuroDesk?', 'Very bad', 'Could be better', 'It is okay', 'Good', 'Excellent!'];
const _gold = Color(0xFFFBBF24);

/// The rating pop-up: an emoji that follows the stars, 1 to 5 stars (all empty at first), an optional note and a Rate button.
/// Clicking outside or pressing Esc does not close it; the close button appears 3 seconds after it opens.
Future<void> showRatingDialog(BuildContext context) => showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const _RatingDialog());

class _RatingDialog extends StatefulWidget {
  const _RatingDialog();

  @override
  State<_RatingDialog> createState() => _RatingDialogState();
}

class _RatingDialogState extends State<_RatingDialog> {
  int _stars = 0;
  bool _closeVisible = false, _sending = false;
  String? _error;
  final _note = TextEditingController();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _closeVisible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _note.dispose();
    super.dispose();
  }

  /// Clicking the last filled star empties it (and so on down to none).
  void _tap(int i) => setState(() => _stars = _stars == i ? i - 1 : i);

  Future<void> _rate() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final req = http.MultipartRequest('POST', Uri.parse('${ApiClient.baseUrl}/support/messages'))
        ..headers['Authorization'] = 'Bearer ${prefs.getString('access_token') ?? ''}'
        ..fields.addAll({'kind': 'feedback', 'rating': '$_stars', 'message': _note.text.trim(), 'diagnostics': 'desktop'});
      final res = await http.Response.fromStream(await req.send());
      if (res.statusCode >= 300) {
        String msg = tr('Could not send. Check your connection and try again.');
        try {
          msg = '${jsonDecode(res.body)['detail']}';
        } catch (_) {}
        throw Exception(msg);
      }
      if (!mounted) return;
      final nav = Navigator.of(context);
      nav.pop();
      ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(SnackBar(content: Text(tr('Thank you for rating NeuroDesk!'))));
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: AppTheme.backgroundWhite,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Stack(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 36, 28, 24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: c)),
                  child: Text(_emoji[_stars], key: ValueKey(_stars), style: const TextStyle(fontSize: 64)),
                ),
                const SizedBox(height: 10),
                Text(tr(_mood[_stars]), textAlign: TextAlign.center, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                const SizedBox(height: 4),
                Text(tr('Click a star to rate'), style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
                const SizedBox(height: 14),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (var i = 1; i <= 5; i++)
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: _sending ? null : () => _tap(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: AnimatedScale(
                            duration: const Duration(milliseconds: 160),
                            scale: i <= _stars ? 1.12 : 1,
                            child: Icon(i <= _stars ? Icons.star_rounded : Icons.star_outline_rounded, size: 42, color: i <= _stars ? _gold : AppTheme.textLight.withValues(alpha: 0.6)),
                          ),
                        ),
                      ),
                    ),
                ]),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  child: _stars == 0
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: TextField(
                            controller: _note,
                            maxLines: 3,
                            maxLength: 500,
                            decoration: InputDecoration(hintText: tr('Tell us more (optional)'), filled: true, fillColor: AppTheme.fill, border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)),
                          ),
                        ),
                ),
                if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.errorRed, fontSize: 13))),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: DecoratedBox(
                    decoration: BoxDecoration(gradient: _stars == 0 ? null : AppTheme.brandGradient, color: _stars == 0 ? AppTheme.fill : null, borderRadius: BorderRadius.circular(24)),
                    child: TextButton(
                      onPressed: _stars == 0 || _sending ? null : _rate,
                      child: Text(_sending ? tr('Sending…') : tr('Rate'), style: TextStyle(color: _stars == 0 ? AppTheme.textLight : Colors.white, fontWeight: FontWeight.w700, fontSize: 15)),
                    ),
                  ),
                ),
              ]),
            ),
            Positioned(
              right: 6,
              top: 6,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 400),
                opacity: _closeVisible ? 1 : 0,
                child: IgnorePointer(ignoring: !_closeVisible, child: IconButton(tooltip: tr('Close'), icon: Icon(Icons.close_rounded, color: AppTheme.textLight), onPressed: () => Navigator.of(context).pop())),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

const _privacy = <(String, String)>[
  ('What is stored', 'Your name, email, the PCs you paired, your tasks and their results, and the settings you choose. Passwords are stored only as secure hashes.'),
  ('Screenshots and files', 'A screenshot or file a task sends to your phone goes through the NeuroDesk server and is kept only temporarily.'),
  ('Who can see it', 'Only you, and the staff who handle a support ticket or payment you open. Nothing is sold or shared with advertisers.'),
  ('Your choices', 'You can unpair this PC, change your password and ask support to delete your account.'),
];

const _terms = <(String, String)>[
  ('What NeuroDesk is', 'NeuroDesk Ai lets you control your own Windows PC from your phone by writing requests in plain language.'),
  ('Your PC, your responsibility', 'Only pair PCs you own or may control. Read approval requests before you allow them; critical actions always ask first.'),
  ('Acceptable use', 'Do not use NeuroDesk to access other people\'s devices or accounts, or to get around security settings.'),
  ('Subscriptions', 'Pro costs \$10 per month, paid by bank transfer. It starts within 24 to 48 hours after your receipt is verified.'),
];

/// Privacy policy or Terms of service in a pop-up.
Future<void> showLegalDialog(BuildContext context, {required bool privacy}) {
  final sections = privacy ? _privacy : _terms;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.backgroundWhite,
      title: Text(tr(privacy ? 'Privacy Policy' : 'Terms of Service'), style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w800)),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            for (final s in sections)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(s.$1), style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
                  const SizedBox(height: 3),
                  Text(tr(s.$2), style: TextStyle(color: AppTheme.textLight, height: 1.45)),
                ]),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close')))],
    ),
  );
}
