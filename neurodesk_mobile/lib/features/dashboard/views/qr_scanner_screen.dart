import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/dashboard/views/main_layout.dart';

class QRScannerScreen extends ConsumerStatefulWidget {
  const QRScannerScreen({super.key});

  @override
  ConsumerState<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends ConsumerState<QRScannerScreen> {
  final MobileScannerController controller = MobileScannerController();
  bool _isConnecting = false;
  String? _statusMessage;
  bool? _cameraGranted; // null while we're checking / asking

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

  /// Scan a QR code from a saved screenshot / photo instead of the live camera.
  Future<void> _pickFromGallery() async {
    if (!await PermissionGate.ensure(context, AppPermission.gallery)) return;
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final capture = await controller.analyzeImage(picked.path);
    if (!mounted) return;
    if (capture == null || capture.barcodes.isEmpty) {
      showStatusSnackBar(context, 'No QR code found in that image.', kind: StatusKind.failed);
      return;
    }
    _onDetect(capture);
  }

  Widget _permissionPanel() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_cameraGranted == null)
              const CircularProgressIndicator(color: AppTheme.primaryBlue)
            else ...[
              const Icon(Icons.no_photography_outlined, size: 56, color: Colors.white54),
              const SizedBox(height: 16),
              const Text('Camera access is needed to scan the QR code',
                  textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 16)),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: _requestCamera,
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('Allow camera'),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _pickFromGallery,
                icon: const Icon(Icons.photo_library_outlined, color: Colors.white70),
                label: const Text('Choose a QR image instead', style: TextStyle(color: Colors.white70)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _onDetect(BarcodeCapture capture) {
    if (_isConnecting) return;

    for (final barcode in capture.barcodes) {
      final rawValue = barcode.rawValue;
      if (rawValue == null) continue;

      setState(() { _isConnecting = true; _statusMessage = 'Connecting...'; });

      int? deviceId;
      String? serverUrl;

      // Try JSON payload: {"server_url": "http://...", "device_id": 1}
      try {
        final json = jsonDecode(rawValue) as Map<String, dynamic>;
        deviceId = json['device_id'] as int?;
        serverUrl = json['server_url'] as String?;
      } catch (_) {
        // Fallback: plain integer device_id
        deviceId = int.tryParse(rawValue);
      }

      if (deviceId != null) {
        _connect(deviceId, serverUrl);
        return;
      } else {
        setState(() { _isConnecting = false; _statusMessage = null; });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Invalid QR Code. Please scan the NeuroDesk desktop QR.')),
        );
      }
    }
  }

  Future<void> _connect(int deviceId, String? serverUrl) async {
    try {
      if (serverUrl != null && serverUrl.isNotEmpty) {
        await setServerUrl(serverUrl);
        apiClient.refreshBaseUrl();
        setState(() => _statusMessage = 'Server configured. Connecting...');
      }

      await ref.read(webSocketServiceProvider).connect(deviceId);

      // Persist pairing so splash skips QR next time
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('paired_device_id', deviceId);

      if (!mounted) return;
      
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const MainLayout()),
      );
    } catch (e) {
      if (mounted) {
        setState(() { _isConnecting = false; _statusMessage = null; });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Connection failed: $e')),
        );
      }
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text('Scan Desktop QR', style: TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            tooltip: 'Choose QR image from gallery',
            icon: const Icon(Icons.photo_library_outlined, color: Colors.white),
            onPressed: _pickFromGallery,
          ),
        ],
      ),
      body: (_cameraGranted == true) ? Stack(
        children: [
          // Camera
          MobileScanner(
            controller: controller,
            onDetect: _onDetect,
          ),

          // Dimmed overlay with scan window
          ColorFiltered(
            colorFilter: ColorFilter.mode(Colors.black.withOpacity(0.55), BlendMode.srcOut),
            child: Stack(
              children: [
                Container(color: Colors.transparent),
                Center(
                  child: Container(
                    width: 260,
                    height: 260,
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Corner border around scan area
          Center(
            child: SizedBox(
              width: 260,
              height: 260,
              child: CustomPaint(painter: _CornerPainter()),
            ),
          ),

          // Loading overlay
          if (_isConnecting)
            Container(
              color: Colors.black54,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: AppTheme.primaryBlue),
                    const SizedBox(height: 16),
                    Text(
                      _statusMessage ?? 'Connecting...',
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ],
                ),
              ),
            ),

          // Bottom instructions
          if (!_isConnecting)
            Positioned(
              bottom: 60,
              left: 0,
              right: 0,
              child: Column(
                children: const [
                  Text(
                    'Point camera at the QR code\non your desktop app',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: 15),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Login on desktop → QR code appears automatically',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white60, fontSize: 13),
                  ),
                ],
              ),
            ),
        ],
      ) : _permissionPanel(),
    );
  }
}

class _CornerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppTheme.primaryBlue
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const len = 36.0;
    const r = 12.0;

    // Top-left
    canvas.drawLine(Offset(r, 0), Offset(len, 0), paint);
    canvas.drawLine(Offset(0, r), Offset(0, len), paint);
    canvas.drawArc(const Rect.fromLTWH(0, 0, r * 2, r * 2), 3.14, 1.57, false, paint);

    // Top-right
    canvas.drawLine(Offset(size.width - len, 0), Offset(size.width - r, 0), paint);
    canvas.drawLine(Offset(size.width, r), Offset(size.width, len), paint);
    canvas.drawArc(Rect.fromLTWH(size.width - r * 2, 0, r * 2, r * 2), -1.57, 1.57, false, paint);

    // Bottom-left
    canvas.drawLine(Offset(0, size.height - len), Offset(0, size.height - r), paint);
    canvas.drawLine(Offset(r, size.height), Offset(len, size.height), paint);
    canvas.drawArc(Rect.fromLTWH(0, size.height - r * 2, r * 2, r * 2), 1.57, 1.57, false, paint);

    // Bottom-right
    canvas.drawLine(Offset(size.width, size.height - len), Offset(size.width, size.height - r), paint);
    canvas.drawLine(Offset(size.width - len, size.height), Offset(size.width - r, size.height), paint);
    canvas.drawArc(Rect.fromLTWH(size.width - r * 2, size.height - r * 2, r * 2, r * 2), 0, 1.57, false, paint);
  }

  @override
  bool shouldRepaint(_) => false;
}
