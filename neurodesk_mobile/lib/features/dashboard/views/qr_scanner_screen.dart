import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/core/i18n.dart';

/// A NeuroDesk pairing code (version 2) is JSON with a one-time pairing id and code and the server address.
/// It carries no login token or permanent secret. Older codes (a bare device_id) are not accepted.
({String pairingId, String code, String serverUrl})? parsePairingCode(String raw) {
  try {
    final json = jsonDecode(raw);
    if (json is! Map) return null;
    final id = json['pairing_id'];
    final code = json['code'];
    final url = json['server_url'];
    if (json['v'] == 2 && id is String && id.isNotEmpty && code is String && code.isNotEmpty && url is String && url.startsWith('http')) {
      return (pairingId: id, code: code, serverUrl: url);
    }
  } catch (_) {}
  return null;
}

/// True for the old pairing QR (device id only), so the user can be told to update the desktop app.
bool isLegacyPairingCode(String raw) {
  try {
    final json = jsonDecode(raw);
    return json is Map && json['device_id'] is int && json['pairing_id'] == null;
  } catch (_) {
    return false;
  }
}

/// Pairs the phone with a PC: point the camera at the QR code on the desktop app, then tap Scan.
/// Only a real NeuroDesk pairing code is accepted; anything else is ignored with a message.
class QRScannerScreen extends ConsumerStatefulWidget {
  const QRScannerScreen({super.key});

  @override
  ConsumerState<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends ConsumerState<QRScannerScreen> {
  static const _scanWindow = Duration(seconds: 12);

  final MobileScannerController controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _scanning = false; // the Scan button was tapped and we are listening for a code
  bool _connecting = false;
  bool? _cameraGranted; // null while we're checking / asking
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    // Ask for the camera only now, as the user opens the scanner.
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestCamera());
  }

  Future<void> _requestCamera() async {
    final granted = await PermissionGate.ensure(context, AppPermission.camera);
    if (mounted) setState(() => _cameraGranted = granted);
  }

  void _startScan() {
    if (_scanning || _connecting) return;
    setState(() => _scanning = true);
    _timeout?.cancel();
    _timeout = Timer(_scanWindow, () {
      if (!mounted || !_scanning) return;
      setState(() => _scanning = false);
      showStatusSnackBar(context, tr('No QR code found. Hold your phone steady in front of the code on your PC and tap Scan again.'), kind: StatusKind.failed);
    });
  }

  void _stopScan() {
    _timeout?.cancel();
    if (mounted) setState(() => _scanning = false);
  }

  void _onDetect(BarcodeCapture capture) {
    if (!_scanning || _connecting) return; // codes seen before the Scan button is tapped are ignored
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final code = parsePairingCode(raw);
      if (code == null) {
        _stopScan();
        showStatusSnackBar(
            context,
            isLegacyPairingCode(raw)
                ? 'This QR code is from an older NeuroDesk desktop app. Update the desktop app and show the new code.'
                : 'That is not a NeuroDesk pairing code. Use the QR code shown in the NeuroDesk desktop app.',
            kind: StatusKind.failed);
        return;
      }
      _timeout?.cancel();
      setState(() {
        _scanning = false;
        _connecting = true;
      });
      _pair(code.pairingId, code.code);
      return;
    }
  }

  /// Claim the one-time code, ask the user to confirm the PC, approve it, then connect.
  Future<void> _pair(String pairingId, String code) async {
    final api = ApiClient();
    try {
      final claim = await api.post('/pairing/claim', body: {'pairing_id': pairingId, 'code': code});
      final device = (claim.data['device'] as Map?) ?? const {};
      final deviceId = device['id'] as int?;
      if (deviceId == null || !mounted) throw StateError('no device');
      final approved = await _confirmPc(device['name']?.toString() ?? 'this PC', device['os']?.toString() ?? '');
      if (!approved) {
        await api.post('/pairing/requests/$pairingId/reject');
        if (mounted) {
          setState(() => _connecting = false);
          showStatusSnackBar(context, tr('Pairing cancelled. Nothing was linked.'), kind: StatusKind.failed);
        }
        return;
      }
      await api.post('/pairing/requests/$pairingId/approve');
      await _connect(deviceId);
    } on DioException catch (e) {
      if (mounted) {
        setState(() => _connecting = false);
        final detail = e.response?.data is Map ? e.response?.data['detail']?.toString() : null;
        showStatusSnackBar(context, detail ?? 'Could not reach the NeuroDesk server. Check your internet and try again.', kind: StatusKind.failed);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _connecting = false);
        showStatusSnackBar(context, tr('Pairing failed. Show a new QR code on the PC and try again.'), kind: StatusKind.failed);
      }
    }
  }

  Future<bool> _confirmPc(String name, String os) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.computer_rounded),
        title: Text(tr('Link this PC?')),
        content: Text('$name${os.isNotEmpty ? ' ($os)' : ''} will be controlled from this phone. '
            'Only approve a PC you own and are signed in to.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(tr('Approve'))),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _connect(int deviceId) async {
    try {
      await ref.read(webSocketServiceProvider).connect(deviceId);
      // Persist pairing so splash skips QR next time
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('paired_device_id', deviceId);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const MainLayout()), (_) => false);
    } catch (e) {
      if (mounted) {
        setState(() => _connecting = false);
        showStatusSnackBar(context, tr('The PC is linked, but the connection failed. Check your internet and try again.'), kind: StatusKind.failed);
      }
    }
  }

  @override
  void dispose() {
    _timeout?.cancel();
    controller.dispose();
    super.dispose();
  }

  Widget _permissionPanel() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_cameraGranted == null)
              const CircularProgressIndicator()
            else ...[
              Icon(Icons.no_photography_outlined, size: 52, color: AppTheme.textLight),
              const SizedBox(height: 14),
              Text(tr('Camera access is needed to scan the QR code'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark, fontSize: 16)),
              const SizedBox(height: 18),
              ElevatedButton.icon(onPressed: _requestCamera, icon: const Icon(Icons.photo_camera_outlined), label: Text(tr('Allow camera'))),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    const frame = 270.0;
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 16, 4),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).maybePop()),
                  Text(tr('Scan QR Code'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                ]),
              ),
              Expanded(
                child: _cameraGranted != true
                    ? _permissionPanel()
                    : Center(
                        child: SizedBox(
                          width: frame + 30,
                          height: frame + 30,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(26),
                                child: SizedBox(
                                  width: frame,
                                  height: frame,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      MobileScanner(controller: controller, onDetect: _onDetect),
                                      if (_scanning) const _ScanLine(),
                                      AnimatedOpacity(
                                        duration: kAnimFast,
                                        opacity: _connecting ? 1 : 0,
                                        child: Container(
                                          color: Colors.black54,
                                          child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(color: Colors.white), SizedBox(height: 12), Text(tr('Connecting...'), style: TextStyle(color: Colors.white, fontSize: 16))])),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              IgnorePointer(child: CustomPaint(size: const Size(frame + 30, frame + 30), painter: _CornerPainter(color: AppTheme.primaryBlue))),
                            ],
                          ),
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: SoftCard(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                  child: Column(children: [
                    Text(tr('Point your camera at a QR code'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                    const SizedBox(height: 6),
                    Text(tr('Open NeuroDesk on your PC, then tap Scan to connect this phone.'), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textLight)),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
                child: SizedBox(
                  height: 58,
                  width: double.infinity,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: AppTheme.brandGradient,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: dark ? 0.5 : 0.35), blurRadius: 18, offset: const Offset(0, 8))],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: _cameraGranted != true || _connecting ? null : (_scanning ? _stopScan : _startScan),
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: kAnimFast,
                            child: Row(
                              key: ValueKey('$_scanning$_connecting'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_scanning || _connecting)
                                  const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.4))
                                else
                                  const Icon(Icons.qr_code_scanner, color: Colors.white, size: 26),
                                const SizedBox(width: 12),
                                Text(_connecting ? 'Connecting...' : _scanning ? 'Scanning... (tap to stop)' : 'Scan', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A line sweeping up and down while the app is listening for a code.
class _ScanLine extends StatefulWidget {
  const _ScanLine();

  @override
  State<_ScanLine> createState() => _ScanLineState();
}

class _ScanLineState extends State<_ScanLine> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Align(
        alignment: Alignment(0, -1 + 2 * Curves.easeInOut.transform(_c.value)),
        child: Container(
          height: 3,
          margin: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0x006D4AFF), Color(0xFF8B5CF6), Color(0x006D4AFF)]),
            boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.6), blurRadius: 10)],
          ),
        ),
      ),
    );
  }
}

class _CornerPainter extends CustomPainter {
  final Color color;
  _CornerPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const len = 44.0;
    const r = 22.0;
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(0, len)..lineTo(0, r)..arcToPoint(const Offset(r, 0), radius: const Radius.circular(r))..lineTo(len, 0)
      ..moveTo(w - len, 0)..lineTo(w - r, 0)..arcToPoint(Offset(w, r), radius: const Radius.circular(r))..lineTo(w, len)
      ..moveTo(w, h - len)..lineTo(w, h - r)..arcToPoint(Offset(w - r, h), radius: const Radius.circular(r))..lineTo(w - len, h)
      ..moveTo(len, h)..lineTo(r, h)..arcToPoint(Offset(0, h - r), radius: const Radius.circular(r))..lineTo(0, h - len);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.color != color;
}
