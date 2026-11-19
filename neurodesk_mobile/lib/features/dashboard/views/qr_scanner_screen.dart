import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/core/widgets/success_burst.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';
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

/// The 8 characters of a typed pairing code, upper case, without dashes or spaces.
String normalizeShortCode(String raw) => raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// Types XXXX-XXXX as the user enters it: upper case, only letters and numbers, a dash after four.
class _ShortCodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final raw = normalizeShortCode(newValue.text);
    final s = raw.length > 8 ? raw.substring(0, 8) : raw;
    final text = s.length > 4 ? '${s.substring(0, 4)}-${s.substring(4)}' : s;
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }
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

/// Pairs the phone with a PC: full-screen camera with a framed scan area. Point it at the QR code in the
/// NeuroDesk desktop app (or paste the copied details with "Enter code manually"). Only a real NeuroDesk
/// pairing code is accepted, and the PC is linked only after the user confirms it.
class QRScannerScreen extends ConsumerStatefulWidget {
  const QRScannerScreen({super.key});

  @override
  ConsumerState<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends ConsumerState<QRScannerScreen> {
  static const _scanWindow = Duration(seconds: 20);
  static const _green = Color(0xFF10B981);

  final MobileScannerController controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _scanning = false; // listening for a code
  bool _connecting = false;
  bool _success = false;
  bool _torch = false;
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
    if (!mounted) return;
    setState(() => _cameraGranted = granted);
    if (granted) _startScan();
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
    if (!_scanning || _connecting) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      _handle(raw);
      return;
    }
  }

  void _handle(String raw) {
    final code = parsePairingCode(raw.trim());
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
  }

  Future<void> _enterManually() async {
    final text = TextEditingController();
    final value = await showGlassSheet<String>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr('Enter code manually'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
        const SizedBox(height: 4),
        Text(tr('On your PC, open NeuroDesk, tap "Use manual connection" and type the 8-character code shown there.'), style: TextStyle(fontSize: 13, height: 1.4, color: NeuroColors.muted(ctx))),
        const SizedBox(height: 14),
        GlassField(label: 'Pairing code', controller: text, hint: 'XXXX-XXXX', inputFormatters: [_ShortCodeFormatter()]),
        const SizedBox(height: 14),
        GradientPillButton(label: 'Connect', icon: Icons.link_rounded, expand: true, onTap: () => Navigator.of(ctx).pop(text.text)),
      ]),
    );
    if (value == null || value.trim().isEmpty || !mounted) return;
    _stopScan();
    final typed = value.trim();
    if (typed.startsWith('{')) {
      _handle(typed); // the old way: the copied details
      return;
    }
    if (normalizeShortCode(typed).length != 8) {
      showStatusSnackBar(context, tr('The code has 8 letters and numbers, like K7P4-9QXM.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _connecting = true);
    _pair(null, null, shortCode: typed);
  }

  /// Claim the one-time code, ask the user to confirm the PC, approve it, then connect.
  Future<void> _pair(String? pairingId, String? code, {String? shortCode}) async {
    final api = ApiClient();
    try {
      final claim = shortCode != null
          ? await api.post('/pairing/claim-code', body: {'short_code': normalizeShortCode(shortCode)})
          : await api.post('/pairing/claim', body: {'pairing_id': pairingId, 'code': code});
      pairingId = claim.data['pairing_id']?.toString() ?? pairingId;
      final device = (claim.data['device'] as Map?) ?? const {};
      final deviceId = device['id'] as int?;
      if (deviceId == null || !mounted) throw StateError('no device');
      final name = device['name']?.toString() ?? 'this PC';
      final approved = await _confirmPc(name, device['os']?.toString() ?? '');
      if (!approved) {
        await api.post('/pairing/requests/$pairingId/reject');
        if (mounted) {
          setState(() => _connecting = false);
          showStatusSnackBar(context, tr('Pairing cancelled. Nothing was linked.'), kind: StatusKind.failed);
        }
        return;
      }
      await api.post('/pairing/requests/$pairingId/approve');
      await _connect(deviceId, name);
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

  Future<bool> _confirmPc(String name, String os) => confirmAction(
        context,
        title: 'Link this PC?',
        message: '$name${os.isNotEmpty ? ' ($os)' : ''} will be controlled from this phone. Only approve a PC you own and are signed in to.',
        confirmLabel: 'Approve',
        danger: false,
        icon: Icons.computer_rounded,
      );

  Future<void> _connect(int deviceId, String name) async {
    try {
      final ws = ref.read(webSocketServiceProvider);
      if (ws.deviceId != null && ws.deviceId != deviceId) ws.disconnect();
      await ws.connect(deviceId);
      // Persist pairing so splash skips QR next time
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('paired_device_id', deviceId);
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      setState(() {
        _connecting = false;
        _success = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (!mounted) return;
      await showGlassSheet<void>(
        context,
        builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
          const SuccessBurst(size: 72),
          Text(trf('Connected to {n}', {'n': name}), textAlign: TextAlign.center, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
          const SizedBox(height: 6),
          Text(tr('You can now run tasks on this PC from your phone.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(ctx))),
          const SizedBox(height: 18),
          GradientPillButton(label: 'Continue', expand: true, onTap: () => Navigator.of(ctx).pop()),
        ]),
      );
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

  Widget _permissionPanel() => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_cameraGranted == null)
              const CircularProgressIndicator(color: Colors.white)
            else ...[
              const Icon(Icons.no_photography_outlined, size: 52, color: Colors.white70),
              const SizedBox(height: 14),
              Text(tr('Camera access is needed to scan the QR code'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16)),
              const SizedBox(height: 18),
              SizedBox(width: 220, child: GradientPillButton(label: 'Allow camera', icon: Icons.photo_camera_outlined, expand: true, onTap: _requestCamera)),
            ],
          ]),
        ),
      );

  /// The camera could not start: say what to do, never the raw platform error.
  Widget _cameraError(MobileScannerException error) {
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return ColoredBox(
      color: const Color(0xFF0A0618),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.videocam_off_outlined, size: 52, color: Colors.white70),
            const SizedBox(height: 14),
            Text(
              tr(denied ? 'Camera access is blocked. Allow it in your phone settings, or enter the code manually.' : 'The camera could not start. Close other apps that use it, then try again, or enter the code manually.'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 16),
            SizedBox(width: 200, child: GradientPillButton(label: 'Try again', icon: Icons.refresh_rounded, height: 46, expand: true, onTap: () => controller.start())),
          ]),
        ),
      ),
    );
  }

  Widget _round(IconData icon, String tip, VoidCallback? onTap, {bool on = false}) => Tooltip(
        message: tr(tip),
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(shape: BoxShape.circle, color: on ? Colors.white : Colors.white.withValues(alpha: 0.16), border: Border.all(color: Colors.white24)),
            child: Icon(icon, color: on ? Colors.black87 : Colors.white, semanticLabel: tr(tip)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final frame = (size.width * 0.72).clamp(220.0, 320.0);
    const lift = -40.0; // the frame sits a little above the middle
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // the camera is dark: light status bar icons on this screen
      value: AppTheme.overlayFor(Brightness.dark),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(fit: StackFit.expand, children: [
          if (_cameraGranted == true) MobileScanner(controller: controller, onDetect: _onDetect, fit: BoxFit.cover, errorBuilder: (context, error) => _cameraError(error)) else const ColoredBox(color: Color(0xFF0A0618)),
          if (_cameraGranted == true) ...[
            IgnorePointer(child: CustomPaint(painter: _OverlayPainter(frame: frame, offsetY: lift))),
            Center(
              child: Transform.translate(
                offset: const Offset(0, lift),
                child: SizedBox(
                  width: frame,
                  height: frame,
                  child: Stack(fit: StackFit.expand, children: [
                    if (_scanning) ClipRRect(borderRadius: BorderRadius.circular(24), child: const _ScanLine()),
                    IgnorePointer(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: _success ? 1 : 0),
                        duration: kAnimMedium,
                        builder: (_, v, _) => CustomPaint(painter: _CornerPainter(green: v)),
                      ),
                    ),
                    if (_connecting) const Center(child: CircularProgressIndicator(color: Colors.white)),
                    if (_success)
                      Center(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: 1),
                          duration: kAnimMedium,
                          curve: Curves.easeOutBack,
                          builder: (_, v, _) => Transform.scale(
                            scale: v,
                            child: Container(width: 84, height: 84, decoration: const BoxDecoration(color: _green, shape: BoxShape.circle), child: const Icon(Icons.check_rounded, color: Colors.white, size: 50)),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ] else
            _permissionPanel(),
          SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(children: [
                  _round(Icons.arrow_back_rounded, 'Back', () => Navigator.of(context).maybePop()),
                  Expanded(child: Text(tr('Scan QR Code'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700))),
                  _round(
                    _torch ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                    'Flashlight',
                    _cameraGranted != true
                        ? null
                        : () async {
                            await controller.toggleTorch();
                            if (mounted) setState(() => _torch = !_torch);
                          },
                    on: _torch,
                  ),
                ]),
              ),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  tr(_success
                      ? 'Connected!'
                      : _connecting
                          ? 'Connecting…'
                          : 'Open NeuroDesk on your PC and scan the QR code'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600, height: 1.4),
                ),
              ),
              const SizedBox(height: 18),
              if (_cameraGranted == true && !_scanning && !_connecting && !_success)
                Padding(padding: const EdgeInsets.only(bottom: 10), child: SizedBox(width: 200, child: GradientPillButton(label: 'Scan again', icon: Icons.qr_code_scanner_rounded, height: 48, expand: true, onTap: _startScan))),
              TextButton(
                onPressed: _connecting || _success ? null : _enterManually,
                child: Text(tr('Enter code manually'), style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600, decoration: TextDecoration.underline, decorationColor: Colors.white70)),
              ),
              const SizedBox(height: 18),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Darkens everything except a rounded square around the scan frame.
class _OverlayPainter extends CustomPainter {
  _OverlayPainter({required this.frame, required this.offsetY});
  final double frame;
  final double offsetY;

  @override
  void paint(Canvas canvas, Size size) {
    final hole = RRect.fromRectAndRadius(Rect.fromCenter(center: size.center(Offset(0, offsetY)), width: frame, height: frame), const Radius.circular(24));
    final path = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(hole)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, Paint()..color = Colors.black.withValues(alpha: 0.62));
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => old.frame != frame || old.offsetY != offsetY;
}

/// A purple → cyan line sweeping up and down while the app is listening for a code.
class _ScanLine extends StatefulWidget {
  const _ScanLine();

  @override
  State<_ScanLine> createState() => _ScanLineState();
}

class _ScanLineState extends State<_ScanLine> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, _) => Align(
          alignment: Alignment(0, -0.92 + 1.84 * Curves.easeInOut.transform(_c.value)),
          child: Container(
            height: 3,
            margin: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              gradient: const LinearGradient(colors: [Color(0x007C3AED), Color(0xFF8B5CF6), Color(0xFF22D3EE), Color(0x0022D3EE)]),
              boxShadow: [BoxShadow(color: const Color(0xFF22D3EE).withValues(alpha: 0.6), blurRadius: 12)],
            ),
          ),
        ),
      );
}

/// Rounded corner brackets in the brand gradient (purple → cyan), turning green as [green] goes to 1.
class _CornerPainter extends CustomPainter {
  _CornerPainter({required this.green});
  final double green;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    const g = Color(0xFF10B981);
    final paint = Paint()
      ..strokeWidth = 5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        colors: [Color.lerp(const Color(0xFF8B5CF6), g, green)!, Color.lerp(const Color(0xFF22D3EE), g, green)!],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(rect);
    const len = 40.0;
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
  bool shouldRepaint(_CornerPainter old) => old.green != green;
}
