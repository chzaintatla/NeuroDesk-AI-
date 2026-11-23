import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/auth/utils/password_validator.dart';
import 'package:neurodesk/features/auth/views/forgot_password_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;

/// Change the password from inside the app: the current one, then the new one twice. The rules are the ones sign-up uses, and each is
/// ticked off as the new password meets it. Someone who forgot the current password goes to the email-code reset instead.
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _again = TextEditingController();
  bool _showCurrent = false, _showNew = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _again.dispose();
    super.dispose();
  }

  List<(String, bool)> get _rules {
    final p = _new.text;
    return [
      ('At least 8 characters', p.length >= 8),
      ('A lowercase letter', RegExp(r'[a-z]').hasMatch(p)),
      ('An uppercase letter', RegExp(r'[A-Z]').hasMatch(p)),
      ('A digit', RegExp(r'\d').hasMatch(p)),
      ('A special character (@\$!%*?&)', RegExp(r'[@$!%*?&]').hasMatch(p)),
    ];
  }

  bool get _ready => _current.text.isNotEmpty && isPasswordValid(_new.text) && _new.text == _again.text && _new.text != _current.text && !_busy;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await apiClient.post('/auth/change-password', body: {'current_password': _current.text, 'new_password': _new.text});
      if (!mounted) return;
      final navigator = Navigator.of(context);
      navigator.pop();
      showStatusSnackBar(navigator.context, 'Your password was changed.');
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(String label, TextEditingController c, bool shown, VoidCallback toggle, {String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextField(
          controller: c,
          obscureText: !shown,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() => _error = null),
          decoration: InputDecoration(
            labelText: tr(label),
            hintText: hint == null ? null : tr(hint),
            prefixIcon: const Icon(Icons.lock_outline_rounded),
            suffixIcon: IconButton(icon: Icon(shown ? Icons.visibility_off_rounded : Icons.visibility_rounded), tooltip: tr(shown ? 'Hide' : 'Show'), onPressed: toggle),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final mismatch = _again.text.isNotEmpty && _new.text != _again.text;
    return SubScreen(
      title: 'Change password',
      bottom: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: SizedBox(
            height: 52,
            child: ElevatedButton(
              key: const ValueKey('save_password'),
              onPressed: _ready ? _save : null,
              child: _busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(tr('Change password'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          _field('Current password', _current, _showCurrent, () => setState(() => _showCurrent = !_showCurrent)),
          _field('New password', _new, _showNew, () => setState(() => _showNew = !_showNew)),
          Padding(
            padding: const EdgeInsets.only(bottom: 16, left: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final r in _rules)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(children: [
                    Icon(r.$2 ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, size: 16, color: r.$2 ? const Color(0xFF10B981) : NeuroColors.muted(context)),
                    const SizedBox(width: 8),
                    Text(tr(r.$1), style: TextStyle(fontSize: 13, color: r.$2 ? AppTheme.textDark : NeuroColors.muted(context))),
                  ]),
                ),
            ]),
          ),
          _field('Confirm new password', _again, _showNew, () => setState(() => _showNew = !_showNew)),
          if (mismatch) Padding(padding: const EdgeInsets.only(bottom: 10, left: 4), child: Text(tr('The two passwords do not match.'), style: const TextStyle(color: Color(0xFFEF4444), fontSize: 13))),
          if (_new.text.isNotEmpty && _new.text == _current.text)
            Padding(padding: const EdgeInsets.only(bottom: 10, left: 4), child: Text(tr('The new password must be different from the current one.'), style: const TextStyle(color: Color(0xFFEF4444), fontSize: 13))),
          if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10, left: 4), child: Text(tr(_error!), key: const ValueKey('password_error'), style: const TextStyle(color: Color(0xFFEF4444), fontSize: 13.5))),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ForgotPasswordScreen())),
              child: Text(tr('I forgot my current password')),
            ),
          ),
          const SizedBox(height: 4),
          Text(tr('You stay signed in on this phone. If you did not ask for this change, contact support.'), style: TextStyle(fontSize: 12.5, height: 1.4, color: NeuroColors.muted(context))),
        ],
      ),
    );
  }
}
