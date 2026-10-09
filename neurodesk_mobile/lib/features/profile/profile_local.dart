import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/network/network_config.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/permissions/permission_gate.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/core/i18n.dart';

/// The user's picture and one-line bio. A photo is kept on this phone and uploaded to the account
/// ([remoteUrl] is the server's copy), so it also shows on other phones; presets and the bio stay local.
class LocalProfile {
  final String? photoPath;
  final String? remoteUrl; // full address of the uploaded picture, if any
  final int preset; // -1 = none
  final String bio;
  const LocalProfile({this.photoPath, this.remoteUrl, this.preset = -1, this.bio = ''});

  LocalProfile copyWith({String? photoPath, int? preset, String? bio, bool clearPhoto = false}) => LocalProfile(
      photoPath: clearPhoto ? null : (photoPath ?? this.photoPath),
      remoteUrl: clearPhoto ? null : remoteUrl,
      preset: preset ?? this.preset,
      bio: bio ?? this.bio);
}

class LocalProfileController extends Notifier<LocalProfile> {
  static const _photo = 'profile_photo';
  static const _preset = 'profile_preset';
  static const _bio = 'profile_bio';

  @override
  LocalProfile build() {
    _load();
    return const LocalProfile();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    var photo = p.getString(_photo);
    if (photo != null && !await File(photo).exists()) photo = null;
    state = LocalProfile(photoPath: photo, preset: p.getInt(_preset) ?? -1, bio: p.getString(_bio) ?? '');
    await _loadRemote();
  }

  /// The picture saved on the account (e.g. uploaded from another phone).
  Future<void> _loadRemote() async {
    try {
      final r = await apiClient.get('/auth/profile');
      final url = r.data is Map ? r.data['avatar_url'] as String? : null;
      final base = await getServerUrl();
      state = LocalProfile(photoPath: state.photoPath, preset: state.preset, bio: state.bio,
          remoteUrl: (url == null || url.isEmpty) ? null : '$base$url');
    } catch (_) {
      // offline or signed out: the local picture, if any, is shown
    }
  }

  Future<void> setBio(String bio) async {
    state = state.copyWith(bio: bio);
    await (await SharedPreferences.getInstance()).setString(_bio, bio);
  }

  Future<void> setPreset(int i) async {
    state = state.copyWith(preset: i, clearPhoto: true);
    _deleteRemote();
    final p = await SharedPreferences.getInstance();
    await p.setInt(_preset, i);
    await p.remove(_photo);
  }

  /// Shows the picture at once, then uploads it to the account. Returns an error message if the upload
  /// failed (the picture is still kept on this phone).
  Future<String?> setPhoto(String path) async {
    state = LocalProfile(photoPath: path, preset: -1, bio: state.bio);
    final p = await SharedPreferences.getInstance();
    await p.setString(_photo, path);
    await p.remove(_preset);
    try {
      final r = await apiClient.postFile('/auth/avatar', path);
      final url = r.data['avatar_url'] as String?;
      final base = await getServerUrl();
      state = LocalProfile(photoPath: path, preset: -1, bio: state.bio, remoteUrl: url == null ? null : '$base$url');
      return null;
    } on DioException catch (e) {
      final data = e.response?.data;
      return (data is Map ? data['detail']?.toString() : null) ?? 'Saved on this phone, but the upload failed.';
    } catch (_) {
      return 'Saved on this phone, but the upload failed.';
    }
  }

  Future<void> _deleteRemote() async {
    try {
      await apiClient.delete('/auth/avatar');
    } catch (_) {}
  }

  Future<void> removeAvatar() async {
    state = LocalProfile(bio: state.bio);
    _deleteRemote();
    final p = await SharedPreferences.getInstance();
    await p.remove(_photo);
    await p.remove(_preset);
  }

  /// Signing out removes everything stored for this account.
  Future<void> clear() async {
    state = const LocalProfile();
    final p = await SharedPreferences.getInstance();
    await p.remove(_photo);
    await p.remove(_preset);
    await p.remove(_bio);
  }
}

final localProfileProvider = NotifierProvider<LocalProfileController, LocalProfile>(LocalProfileController.new);

/// Ready-made pictures for people who do not want to use a photo.
const avatarPresets = <({IconData icon, List<Color> colors, bool robot})>[
  (icon: Icons.smart_toy, colors: [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], robot: true),
  (icon: Icons.rocket_launch, colors: [Color(0xFFFB923C), Color(0xFFEA580C)], robot: false),
  (icon: Icons.bolt, colors: [Color(0xFFFBBF24), Color(0xFFF59E0B)], robot: false),
  (icon: Icons.auto_awesome, colors: [Color(0xFFF472B6), Color(0xFFDB2777)], robot: false),
  (icon: Icons.code, colors: [Color(0xFF38BDF8), Color(0xFF2563EB)], robot: false),
  (icon: Icons.eco, colors: [Color(0xFF34D399), Color(0xFF059669)], robot: false),
  (icon: Icons.sports_esports, colors: [Color(0xFFA78BFA), Color(0xFF7C3AED)], robot: false),
  (icon: Icons.diamond, colors: [Color(0xFF2DD4BF), Color(0xFF0D9488)], robot: false),
];

/// The user's picture: their photo, a chosen preset, or their initial.
class AvatarView extends ConsumerWidget {
  final double size;
  final String name;
  final bool ring;
  const AvatarView({super.key, required this.size, required this.name, this.ring = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lp = ref.watch(localProfileProvider);
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    Widget inner;
    if (lp.photoPath != null) {
      inner = ClipOval(child: Image.file(File(lp.photoPath!), width: size, height: size, fit: BoxFit.cover, key: ValueKey(lp.photoPath), errorBuilder: (_, __, ___) => _initial(initial)));
    } else if (lp.remoteUrl != null) {
      inner = ClipOval(child: Image.network(lp.remoteUrl!, width: size, height: size, fit: BoxFit.cover, key: ValueKey(lp.remoteUrl), errorBuilder: (_, __, ___) => _initial(initial)));
    } else if (lp.preset >= 0 && lp.preset < avatarPresets.length) {
      final p = avatarPresets[lp.preset];
      inner = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: p.colors, begin: Alignment.topLeft, end: Alignment.bottomRight)),
        child: p.robot
            ? Padding(padding: EdgeInsets.all(size * 0.12), child: Image.asset('assets/images/Robot.png', fit: BoxFit.contain))
            : Icon(p.icon, color: Colors.white, size: size * 0.5),
      );
    } else {
      inner = _initial(initial);
    }
    if (!ring) return inner;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppTheme.primaryBlue.withOpacity(0.6), width: 2.5)),
      child: inner,
    );
  }

  Widget _initial(String initial) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: const BoxDecoration(shape: BoxShape.circle, gradient: AppTheme.brandGradient),
        child: Text(tr(initial), style: TextStyle(color: Colors.white, fontSize: size * 0.45, fontWeight: FontWeight.w800)),
      );
}

/// Photo (camera / gallery), a preset, or remove: the one place the picture is changed.
Future<void> showAvatarSheet(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(localProfileProvider.notifier);

  Future<void> pick(ImageSource source) async {
    final ok = await PermissionGate.ensure(context, source == ImageSource.camera ? AppPermission.camera : AppPermission.gallery);
    if (!ok) return;
    try {
      final picked = await ImagePicker().pickImage(source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 90);
      if (picked == null) return;
      // crop to a square (shown as a circle), small enough to upload quickly
      final cropped = await ImageCropper().cropImage(
        sourcePath: picked.path,
        aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
        maxWidth: 512,
        maxHeight: 512,
        compressFormat: ImageCompressFormat.jpg,
        compressQuality: 85,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop picture',
            toolbarColor: AppTheme.primaryBlue,
            toolbarWidgetColor: Colors.white,
            cropStyle: CropStyle.circle,
            lockAspectRatio: true,
          ),
          IOSUiSettings(title: tr('Crop picture'), cropStyle: CropStyle.circle, aspectRatioLockEnabled: true, resetAspectRatioEnabled: false),
        ],
      );
      if (cropped == null) return; // cancelled: nothing changes
      final dir = await getApplicationDocumentsDirectory();
      final saved = await File(cropped.path).copy('${dir.path}/avatar_${DateTime.now().millisecondsSinceEpoch}.jpg');
      final error = await controller.setPhoto(saved.path);
      if (context.mounted) {
        showStatusSnackBar(context, error ?? 'Profile picture updated.', kind: error == null ? StatusKind.success : StatusKind.failed);
      }
    } catch (_) {
      if (context.mounted) showStatusSnackBar(context, tr('Could not use that picture.'), kind: StatusKind.failed);
    }
  }

  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
            const SizedBox(height: 16),
            Text(tr('Profile picture'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: GradientIcon(icon: Icons.photo_camera, colors: const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)], size: 42),
              title: Text(tr('Take a photo'), style: TextStyle(fontWeight: FontWeight.w600)),
              onTap: () {
                Navigator.pop(ctx);
                pick(ImageSource.camera);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: GradientIcon(icon: Icons.photo_library, colors: const [Color(0xFFF472B6), Color(0xFFDB2777)], size: 42),
              title: Text(tr('Choose from gallery'), style: TextStyle(fontWeight: FontWeight.w600)),
              onTap: () {
                Navigator.pop(ctx);
                pick(ImageSource.gallery);
              },
            ),
            const SizedBox(height: 6),
            Text(tr('Or pick one'), style: TextStyle(color: AppTheme.textLight, fontWeight: FontWeight.w600)),
            const SizedBox(height: 10),
            AvatarPresetRow(onPicked: (i) {
              controller.setPreset(i);
              Navigator.pop(ctx);
            }),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                controller.removeAvatar();
                Navigator.pop(ctx);
              },
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              label: Text(tr('Remove picture'), style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The row of ready-made pictures (selected one is ringed).
class AvatarPresetRow extends ConsumerWidget {
  final ValueChanged<int> onPicked;
  const AvatarPresetRow({super.key, required this.onPicked});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(localProfileProvider).preset;
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: avatarPresets.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final p = avatarPresets[i];
          return GestureDetector(
            onTap: () => onPicked(i),
            child: AnimatedContainer(
              duration: kAnimFast,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: selected == i ? AppTheme.primaryBlue : Colors.transparent, width: 2.5)),
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: p.colors, begin: Alignment.topLeft, end: Alignment.bottomRight)),
                child: p.robot ? Padding(padding: const EdgeInsets.all(6), child: Image.asset('assets/images/Robot.png')) : Icon(p.icon, color: Colors.white, size: 24),
              ),
            ),
          );
        },
      ),
    );
  }
}
