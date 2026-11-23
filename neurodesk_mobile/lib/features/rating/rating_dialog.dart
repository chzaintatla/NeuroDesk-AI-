import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart' show showStatusSnackBar;
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';

const _emoji = ['🙂', '😡', '😕', '😐', '😊', '🤩'];
const _mood = ['How do you like NeuroDesk?', 'Very bad', 'Could be better', 'It is okay', 'Good', 'Excellent!'];
const _gold = Color(0xFFFBBF24);

/// Shows the rating pop-up once on the third visit to Home, unless the user already rated or closed it.
Future<void> maybeAskForRating(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool('rating_done') == true) return;
  final opens = (prefs.getInt('home_opens') ?? 0) + 1;
  await prefs.setInt('home_opens', opens);
  if (opens != 3 || !context.mounted) return;
  await Future<void>.delayed(const Duration(seconds: 2));
  if (context.mounted) await showRatingDialog(context);
}

/// The rating pop-up: an emoji that follows the stars, 1 to 5 stars (all empty at first), an optional note and a Rate button.
/// It does not close from the back button or a tap outside; its close button appears 3 seconds after it opens.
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

  /// Tapping the star that is already the last filled one empties it (and so on down to none).
  void _tap(int i) {
    HapticFeedback.selectionClick();
    setState(() => _stars = _stars == i ? i - 1 : i);
  }

  Future<void> _rate() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await apiClient.postForm('/support/messages', {'kind': 'feedback', 'rating': _stars, 'message': _note.text.trim(), 'diagnostics': ''});
      (await SharedPreferences.getInstance()).setBool('rating_done', true);
      if (!mounted) return;
      final nav = Navigator.of(context);
      final messenger = nav.context;
      nav.pop();
      showStatusSnackBar(messenger, tr('Thank you for rating NeuroDesk!'));
    } on DioException catch (e) {
      final d = e.response?.data;
      if (mounted) setState(() => _error = (d is Map ? d['detail']?.toString() : null) ?? tr('Could not send. Check your connection and try again.'));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: AppTheme.bg,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: Stack(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 36, 24, 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (c, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: c)),
                child: Text(_emoji[_stars], key: ValueKey(_stars), style: const TextStyle(fontSize: 68)),
              ),
              const SizedBox(height: 10),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Text(tr(_mood[_stars]), key: ValueKey('m$_stars'), textAlign: TextAlign.center, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
              ),
              const SizedBox(height: 4),
              Text(tr('Tap a star to rate'), style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
              const SizedBox(height: 14),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 1; i <= 5; i++)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _sending ? null : () => _tap(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: AnimatedScale(
                        duration: const Duration(milliseconds: 160),
                        scale: i <= _stars ? 1.12 : 1,
                        child: Icon(i <= _stars ? Icons.star_rounded : Icons.star_outline_rounded, size: 44, color: i <= _stars ? _gold : AppTheme.textLight.withValues(alpha: 0.6)),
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
                          style: TextStyle(color: AppTheme.textDark),
                          decoration: InputDecoration(
                            hintText: tr('Tell us more (optional)'),
                            filled: true,
                            fillColor: AppTheme.fill,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFDC2626), fontSize: 13))),
              const SizedBox(height: 16),
              GradientPillButton(label: tr('Rate'), expand: true, loading: _sending, onTap: _stars == 0 ? null : _rate),
            ]),
          ),
          Positioned(
            right: 6,
            top: 6,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 400),
              opacity: _closeVisible ? 1 : 0,
              child: IgnorePointer(
                ignoring: !_closeVisible,
                child: IconButton(
                  tooltip: tr('Close'),
                  icon: Icon(Icons.close_rounded, color: AppTheme.textLight),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
