import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf, pairedDeviceId;
import 'package:neurodesk/core/i18n.dart';

/// The Gmail accounts open in the browser profiles on your PC that NeuroDesk can use, as last reported by the
/// NeuroDesk extension there. Connecting a profile is done on the PC (desktop app: Settings → Browser email).
/// Only what the extension reported is shown; an address appears only when Gmail itself showed it.
class EmailAccountsScreen extends StatefulWidget {
  const EmailAccountsScreen({super.key});

  @override
  State<EmailAccountsScreen> createState() => _EmailAccountsScreenState();
}

class _EmailAccountsScreenState extends State<EmailAccountsScreen> {
  List<Map<String, dynamic>>? _sessions;
  String? _error;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await apiClient.get('/email/browser-sessions');
      if (mounted) {
        setState(() {
          _sessions = (r.data as List).cast<Map<String, dynamic>>();
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    }
  }

  /// Asks the PC to look again (the answer arrives as a task result a few seconds later).
  Future<void> _checkAgain() async {
    final deviceId = await pairedDeviceId();
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, tr('Pair your PC first.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _checking = true);
    try {
      await apiClient.post('/email/browser-sessions/discover', body: {'device_id': deviceId});
      for (var i = 0; i < 6 && mounted; i++) {
        await Future.delayed(const Duration(seconds: 3));
        await _load();
      }
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Widget _session(Map<String, dynamic> s) {
    final available = s['status'] == 'available';
    final verified = s['verified'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SoftCard(
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Icon(Icons.circle, size: 10, color: available ? Colors.green : Colors.redAccent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(verified ? '${s['email']}' : trf('Gmail account {n} (address not shown — unverified)', {'n': '${s['account_index']}'}),
                  style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textDark)),
              Text('${s['browser']} · ${(s['profile_label'] as String?)?.isNotEmpty == true ? s['profile_label'] : tr('unnamed profile')}',
                  style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
              Text(available ? tr('Available') : (s['last_error'] as String? ?? tr('Not available')),
                  style: TextStyle(fontSize: 12, color: available ? Colors.green : AppTheme.textLight)),
            ]),
          ),
        ]),
      ),
    );
  }

  /// A numbered list of steps, one per line, so how to set it up can be followed with the phone in one hand.
  Widget _steps(String heading, List<String> steps) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: SoftCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(heading), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5, color: AppTheme.textDark)),
            const SizedBox(height: 10),
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.14), shape: BoxShape.circle),
                    child: Text('${i + 1}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppTheme.primaryBlue)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(tr(steps[i]), style: TextStyle(fontSize: 13.5, height: 1.4, color: AppTheme.textLight))),
                ]),
              ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final list = _sessions;
    return SubScreen(
      title: tr('Email accounts'),
      // the one action of this screen stays at the bottom, above the system bar
      bottom: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: SizedBox(
            height: 52,
            child: ElevatedButton.icon(
              onPressed: _checking ? null : _checkAgain,
              icon: _checking ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.refresh_rounded),
              label: Text(tr(_checking ? 'Checking your PC…' : 'Check my PC again'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            if (_error != null) Text(tr(_error!), style: TextStyle(color: AppTheme.textLight)),
            if (list == null && _error == null) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            if (list != null && list.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Text(tr('No email accounts found yet. Follow the steps below, open Gmail on your PC, then tap "Check my PC again".'), style: TextStyle(color: AppTheme.textLight, height: 1.4)),
              ),
            for (final s in list ?? const <Map<String, dynamic>>[]) _session(s),
            const SizedBox(height: 6),
            _steps('How to connect an account', const [
              'On your PC, open the NeuroDesk desktop app and go to Settings > Browser email.',
              'Install the NeuroDesk extension in the browser profile you use for Gmail.',
              'Enter the pairing code shown in the desktop app into the extension.',
              'Open Gmail in that browser profile and sign in.',
              'Come back here and tap "Check my PC again".',
            ]),
            _steps('How to use it', const [
              'In a chat, write something like "summarise yesterday\'s emails".',
              'With more than one account open, NeuroDesk asks which one to use and remembers it for that chat.',
              'Say "switch email account" to change it.',
              'Replies are shown first and sent only when you say "send it".',
            ]),
            Text(tr('NeuroDesk uses the Gmail accounts already open in your browsers and never reads your cookies or passwords.'), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight, height: 1.4)),
          ],
        ),
      ),
    );
  }
}
