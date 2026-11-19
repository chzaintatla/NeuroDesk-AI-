import '../../../core/theme.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';
import '../../../core/config/app_config.dart';
import '../../../core/animations.dart';
import '../../../core/widgets/agent_control_card.dart';
import '../../../core/widgets/auth_widgets.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/network/device_credential.dart';
import '../../agent/viewmodels/agent_provider.dart';
import '../../../core/i18n.dart';

class DesktopConnectionScreen extends ConsumerStatefulWidget {
  const DesktopConnectionScreen({super.key});

  @override
  ConsumerState<DesktopConnectionScreen> createState() => _DesktopConnectionScreenState();
}

class _DesktopConnectionScreenState extends ConsumerState<DesktopConnectionScreen> {
  static const _baseUrl = AppConfig.backendUrl;
  static const _refreshSeconds = 300; // the QR is regenerated every 5 minutes

  String? _error;
  String _deviceName = 'Desktop Agent';
  String? _localIp;
  int? _deviceId;
  bool _loading = true;

  Timer? _timer;
  int _secondsLeft = _refreshSeconds;
  StreamSubscription<Map<String, dynamic>>? _peerSub;
  bool _paired = false;
  // the one-time pairing shown in the QR (see backend app/api/pairing.py)
  String? _pairingId;
  String? _pairingCode;
  // the same pairing as 8 typed characters (XXXX-XXXX) for the phone's "Enter code manually"
  final ValueNotifier<String?> _shortCode = ValueNotifier<String?>(null);
  String? _authToken;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    // Listen before connecting so the "phone connected" notice can't be missed.
    // The phone approved this PC: collect the device credential right away (the poll below is the fallback).
    _peerSub = ref.read(desktopWsServiceProvider).messages.listen((msg) {
      final id = (msg['payload'] as Map?)?['pairing_id'];
      if (id == null || id != _pairingId || _paired || !mounted) return;
      if (msg['type'] == 'pairing.approved') _checkPairing();
      if (msg['type'] == 'pairing.rejected') _setup();
    });
    _setup();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _poll?.cancel();
    _peerSub?.cancel();
    _shortCode.dispose();
    super.dispose();
  }

  /// The phone scanned the code and connected: confirm it, then open the dashboard.
  Future<void> _onPhoneConnected() async {
    _timer?.cancel();
    _poll?.cancel();
    setState(() => _paired = true);
    await Future.delayed(const Duration(milliseconds: 1600));
    if (mounted) context.go('/dashboard');
  }

  void _startTimer() {
    _timer?.cancel();
    setState(() => _secondsLeft = _refreshSeconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_secondsLeft > 1) {
        setState(() => _secondsLeft--);
      } else {
        _setup(); // time's up: refresh the code
      }
    });
  }

  String get _formattedTimer =>
      '${(_secondsLeft ~/ 60).toString().padLeft(2, '0')}:${(_secondsLeft % 60).toString().padLeft(2, '0')}';

  Future<void> _setup() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _localIp = await NetworkInfo().getWifiIP() ?? '127.0.0.1';

      try {
        if (Platform.isWindows) _deviceName = (await DeviceInfoPlugin().windowsInfo).computerName;
      } catch (_) {}

      await ref.read(agentProvider.notifier).startServer(_localIp!);

      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('auth_token') ?? '';
      final deviceId = await _registerDevice(token);
      if (deviceId == null) {
        setState(() {
          _error = 'Could not register this PC with the NeuroDesk server.\nCheck your internet connection and try again.';
          _loading = false;
        });
        return;
      }

      await prefs.setInt('device_id', deviceId);
      ref.read(agentProvider.notifier).connectToBackend(deviceId);
      _authToken = token;
      final pairing = await _createPairing(token, deviceId);
      if (pairing == null) {
        setState(() {
          _error = 'Could not create a pairing code.\nCheck your internet connection and try again.';
          _loading = false;
        });
        return;
      }
      setState(() {
        _deviceId = deviceId;
        _pairingId = pairing.$1;
        _pairingCode = pairing.$2;
        _shortCode.value = pairing.$3;
        _loading = false;
      });
      _startTimer();
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkPairing());
    } catch (e) {
      setState(() {
        _error = 'Setup failed: $e';
        _loading = false;
      });
    }
  }

  Future<int?> _registerDevice(String token) async {
    final headers = {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};
    try {
      final listResp = await http.get(Uri.parse('$_baseUrl/devices/'), headers: headers).timeout(const Duration(seconds: 60));
      if (listResp.statusCode == 200) {
        final desktop = (jsonDecode(listResp.body) as List).where((d) => d['os'] == 'Windows').toList();
        if (desktop.isNotEmpty) {
          final id = desktop.first['id'] as int;
          await http.put(Uri.parse('$_baseUrl/devices/$id'), headers: headers, body: jsonEncode({'status': 'online'}));
          return id;
        }
      }
    } catch (_) {}

    try {
      final regResp = await http
          .post(Uri.parse('$_baseUrl/devices/register'),
              headers: headers, body: jsonEncode({'device_name': _deviceName, 'os': 'Windows', 'status': 'online'}))
          .timeout(const Duration(seconds: 60));
      if (regResp.statusCode == 200) return jsonDecode(regResp.body)['id'] as int?;
    } catch (_) {}
    return null;
  }

  /// A short-lived, one-time pairing request; any older code for this PC stops working.
  Future<(String, String, String?)?> _createPairing(String token, int deviceId) async {
    try {
      final r = await http
          .post(Uri.parse('$_baseUrl/pairing/requests'),
              headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
              body: jsonEncode({'device_id': deviceId}))
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 201) return null;
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      return (body['pairing_id'] as String, body['code'] as String, body['short_code'] as String?);
    } catch (_) {
      return null;
    }
  }

  bool _checking = false;

  /// Once the phone approved, the server hands over this PC's credential exactly once: keep it in the
  /// Windows credential store and reconnect with it.
  Future<void> _checkPairing() async {
    final id = _pairingId, deviceId = _deviceId, token = _authToken;
    if (id == null || deviceId == null || token == null || _paired || _checking) return;
    _checking = true;
    try {
      final r = await http
          .get(Uri.parse('$_baseUrl/pairing/requests/$id'), headers: {'Authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200 || !mounted) return;
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      final deviceToken = body['device_token'] as String?;
      if (deviceToken != null) {
        await DeviceCredential.save(deviceId, deviceToken);
        ref.read(desktopWsServiceProvider).reconnect(deviceId);
        _onPhoneConnected();
      } else if (body['status'] == 'rejected' || body['status'] == 'expired') {
        _setup(); // declined on the phone, or too old: show a fresh code
      }
    } catch (_) {
      // offline for a moment: the next poll tries again
    } finally {
      _checking = false;
    }
  }

  // Version 2: a one-time code, never a login token or a permanent secret.
  String get _qrData => jsonEncode({
        'v': 2,
        'server_url': AppConfig.publicBackendUrl(_localIp),
        'pairing_id': _pairingId,
        'code': _pairingCode,
      });

  void _showManual(AuthPalette p) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.card,
        title: Text(tr('Manual connection'), style: TextStyle(color: p.title, fontWeight: FontWeight.w700)),
        content: ValueListenableBuilder<String?>(
          valueListenable: _shortCode,
          builder: (_, code, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('If scanning does not work, open NeuroDesk on your phone, tap Scan QR, then "Enter code manually" and type this code:'), style: TextStyle(color: p.body, height: 1.4)),
            const SizedBox(height: 16),
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                decoration: BoxDecoration(color: p.softCard, borderRadius: BorderRadius.circular(14), border: Border.all(color: p.accent.withValues(alpha: 0.4))),
                child: SelectableText(code ?? '…', style: TextStyle(color: p.title, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 4, fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
            const SizedBox(height: 14),
            _kv('This PC', _deviceName, p),
            Text(tr('The code works once and expires with the QR code. Your phone must be signed in to the same NeuroDesk account.'), style: TextStyle(color: p.body, fontSize: 12, height: 1.4)),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              final code = _shortCode.value;
              if (code == null) return;
              Clipboard.setData(ClipboardData(text: code));
              showStatusSnackBar(context, 'Code copied');
            },
            child: Text(tr('Copy code')),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
        ],
      ),
    );
  }

  Widget _kv(String k, String v, AuthPalette p) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 90, child: Text(k, style: TextStyle(color: p.body))),
          Flexible(child: SelectableText(v, style: TextStyle(color: p.title, fontWeight: FontWeight.w700))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return AuthShell(
      artAsset: 'assets/images/QR_code.png',
      artFraction: 0.49,
      artFractionDark: 0.49,
      cardStyle: true,
      maxFormWidth: 700,
      builder: (p) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: staggerList([
          AuthTitle(lead: 'Connect Your', accent: 'Mobile App', p: p),
          const SizedBox(height: 10),
          Text('Scan the QR code with your NeuroDesk mobile app\nto link this device.',
              textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 15, height: 1.4)),
          const SizedBox(height: 14),
          Center(child: _qrTile(p)),
          const SizedBox(height: 12),
          _expiryCard(p),
          const SizedBox(height: 10),
          AgentControlCard(p: p, compact: true),
          const SizedBox(height: 14),
          Text(tr('How to Connect'), textAlign: TextAlign.center, style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 18)),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            final narrow = c.maxWidth < 560;
            final cards = [
              _step(1, Icons.smartphone_rounded, 'Open Mobile App', 'Launch the NeuroDesk mobile app on your phone.', p),
              _step(2, Icons.qr_code_scanner_rounded, 'Tap Scan QR', 'Sign in on your phone and scan this QR code.', p),
              _step(3, Icons.link_rounded, 'Get Connected', 'Your device will be securely linked.', p),
            ];
            return narrow
                ? Column(children: [for (final w in cards) Padding(padding: const EdgeInsets.only(bottom: 10), child: w)])
                : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (var i = 0; i < 3; i++) ...[if (i > 0) const SizedBox(width: 12), Expanded(child: cards[i])]
                  ]);
          }),
          const SizedBox(height: 20),
          Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
            Text(tr('Having trouble?'), style: TextStyle(color: p.body)),
            InkWell(
              onTap: () => _showManual(p),
              child: Text(tr('Use manual connection'), style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, decoration: TextDecoration.underline)),
            ),
          ]),
          const SizedBox(height: 14),
          Center(
            child: TextButton.icon(
              onPressed: () => context.go('/dashboard'),
              icon: const Icon(Icons.dashboard_outlined, size: 18),
              label: Text(tr('Go to Dashboard')),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _qrTile(AuthPalette p) {
    return Container(
      width: 210,
      height: 210,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.borderGrey),
        boxShadow: [BoxShadow(color: kPurple.withValues(alpha: 0.16), blurRadius: 28, offset: const Offset(0, 8))],
      ),
      child: AnimatedSwitcher(
        duration: kAnimMedium,
        child: _paired
            ? const Center(key: ValueKey('paired'), child: AnimatedStatusIcon(kind: StatusKind.success, size: 120))
            : _loading
            ? const Center(key: ValueKey('l'), child: CircularProgressIndicator(color: kPurple))
            : _error != null
                ? Column(key: const ValueKey('e'), mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 36),
                    const SizedBox(height: 8),
                    Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFF475569), fontSize: 12)),
                    const SizedBox(height: 8),
                    TextButton.icon(onPressed: _setup, icon: const Icon(Icons.refresh, size: 16), label: Text(tr('Retry'))),
                  ])
                : ScaleIn(
                    key: const ValueKey('q'),
                    child: QrImageView(
                      data: _qrData,
                      version: QrVersions.auto,
                      eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF101522)),
                      dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Color(0xFF101522)),
                    ),
                  ),
      ),
    );
  }

  Widget _expiryCard(AuthPalette p) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(color: p.softCard, borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        Icon(Icons.schedule_rounded, color: p.accent, size: 28),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(
              TextSpan(children: [
                TextSpan(text: _paired ? 'Phone connected! Opening your dashboard...' : 'QR code refreshes in '),
                if (!_paired) TextSpan(text: _formattedTimer, style: TextStyle(color: p.accent)),
              ]),
              style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 15),
            ),
            const SizedBox(height: 2),
            Text(tr('A new code is generated every 5 minutes.'), style: TextStyle(color: p.body, fontSize: 13)),
          ]),
        ),
        IconButton(tooltip: tr('Refresh now'), onPressed: _loading ? null : _setup, icon: Icon(Icons.refresh_rounded, color: p.icon)),
      ]),
    );
  }

  Widget _step(int n, IconData icon, String title, String body, AuthPalette p) {
    return HoverLift(
      lift: 3,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
        decoration: BoxDecoration(
          color: p.softCard.withValues(alpha: p.dark ? 1 : 0.55),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.fieldBorder),
        ),
        child: Column(children: [
          Row(children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: const BoxDecoration(color: kPurple, shape: BoxShape.circle),
              child: Text('$n', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
            ),
            const Spacer(),
          ]),
          Icon(icon, size: 30, color: p.title),
          const SizedBox(height: 8),
          Text(title, textAlign: TextAlign.center, style: TextStyle(color: p.title, fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 4),
          Text(body, textAlign: TextAlign.center, style: TextStyle(color: p.body, fontSize: 12, height: 1.3)),
        ]),
      ),
    );
  }
}
