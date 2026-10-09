import 'package:flutter/material.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:neurodesk/core/i18n.dart';

/// The OS-level permissions the app can use, each requested only when the user
/// reaches the feature that needs it, after a short explanation of why.
enum AppPermission { camera, gallery, notifications }

class _Info {
  final IconData icon;
  final String title;
  final String why;
  final String settingsHint;
  const _Info(this.icon, this.title, this.why, this.settingsHint);
}

const _info = {
  AppPermission.camera: _Info(
    Icons.photo_camera_outlined,
    'Allow camera access',
    'NeuroDesk AI uses the camera to scan the QR code that pairs this phone with your computer. Nothing is recorded or stored.',
    'Camera',
  ),
  AppPermission.gallery: _Info(
    Icons.photo_library_outlined,
    'Allow photo access',
    'NeuroDesk AI needs access to your photos and videos so you can choose an image, such as a saved QR code. Only the item you pick is read.',
    'Photos',
  ),
  AppPermission.notifications: _Info(
    Icons.notifications_active_outlined,
    'Turn on notifications',
    'Get notified when your computer finishes a task or needs your approval, even when the app is closed.',
    'Notifications',
  ),
};

class PermissionGate {
  PermissionGate._();

  static Permission _permission(AppPermission p) {
    switch (p) {
      case AppPermission.camera:
        return Permission.camera;
      case AppPermission.gallery:
        return Permission.photos;
      case AppPermission.notifications:
        return Permission.notification;
    }
  }

  static Future<bool> isGranted(AppPermission p) async {
    final s = await _permission(p).status;
    return s.isGranted || s.isLimited || s.isProvisional;
  }

  /// Returns true once the permission is granted. Explains why first, then shows the
  /// system prompt; if the user has blocked it for good, offers to open Settings.
  static Future<bool> ensure(BuildContext context, AppPermission p) async {
    if (await isGranted(p)) return true;
    final status = await _permission(p).status;

    if (!status.isPermanentlyDenied) {
      if (!context.mounted) return false;
      final go = await _showSheet(context, p, blocked: false);
      if (go != true) return false;
      final granted = p == AppPermission.notifications
          ? await NotificationService.instance.requestPermission()
          : (await _permission(p).request()).let((s) => s.isGranted || s.isLimited);
      if (granted) return true;
      if (!(await _permission(p).status).isPermanentlyDenied) return false;
    }

    if (!context.mounted) return false;
    final open = await _showSheet(context, p, blocked: true);
    if (open == true) await openAppSettings();
    return false;
  }

  static Future<bool?> _showSheet(BuildContext context, AppPermission p, {required bool blocked}) {
    final info = _info[p]!;
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ScaleIn(
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), shape: BoxShape.circle),
                  child: Icon(info.icon, size: 40, color: AppTheme.primaryBlue),
                ),
              ),
              const SizedBox(height: 16),
              FadeSlideIn(
                delay: const Duration(milliseconds: 120),
                child: Text(tr(blocked ? '${info.settingsHint} access is turned off' : info.title),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.textDark),
                ),
              ),
              const SizedBox(height: 8),
              FadeSlideIn(
                delay: const Duration(milliseconds: 220),
                child: Text(
                  blocked
                      ? 'To use this, open Settings → NeuroDesk AI → ${info.settingsHint} and switch it on.'
                      : info.why,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: AppTheme.textLight, height: 1.4),
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text(tr(blocked ? 'Open Settings' : 'Continue'), style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Not now'))),
            ],
          ),
        ),
      ),
    );
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
