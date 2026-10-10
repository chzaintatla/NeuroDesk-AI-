import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart' show GradientButton;
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/core/i18n.dart';

class EditProfileScreen extends ConsumerStatefulWidget {
  const EditProfileScreen({super.key});

  @override
  ConsumerState<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends ConsumerState<EditProfileScreen> {
  late final TextEditingController _name = TextEditingController(text: ref.read(profileViewModelProvider).value?.name ?? '');
  late final TextEditingController _bio = TextEditingController(text: ref.read(localProfileProvider).bio);
  bool _saving = false;
  bool _nameTouched = false;
  bool _bioTouched = false;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    // the profile may still be loading when this screen opens: fill the fields in once it arrives, unless the user already typed
    ref.listenManual(profileViewModelProvider, (_, next) {
      final n = next.value?.name;
      if (!_nameTouched && n != null) setState(() => _name.text = n);
    });
    ref.listenManual(localProfileProvider, (_, next) {
      if (!_bioTouched) setState(() => _bio.text = next.bio);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.length < 2) {
      setState(() => _nameError = 'Please enter your name');
      return;
    }
    setState(() {
      _saving = true;
      _nameError = null;
    });
    var ok = true;
    if (name != ref.read(profileViewModelProvider).value?.name) ok = await ref.read(profileViewModelProvider.notifier).updateProfile(name);
    await ref.read(localProfileProvider.notifier).setBio(_bio.text.trim());
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      showStatusSnackBar(context, tr('Profile saved.'));
      Navigator.of(context).pop();
    } else {
      showStatusSnackBar(context, tr('Your picture and bio were saved, but the name could not be updated. Check your connection.'), kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(profileViewModelProvider).value;
    final dark = isDark(context);
    return SubScreen(
      title: tr('Edit Profile'),
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(22, 10, 22, 16),
              children: [
                Center(
                  child: FadeSlideIn(
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AvatarView(size: 112, name: _name.text.isEmpty ? (user?.name ?? '') : _name.text, ring: true),
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: GestureDetector(
                            onTap: () => showAvatarSheet(context, ref),
                            child: Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(gradient: AppTheme.brandGradient, shape: BoxShape.circle, border: Border.all(color: AppTheme.bg, width: 3)),
                              child: const Icon(Icons.photo_camera, color: Colors.white, size: 20),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                _label('Full Name'),
                TextField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  onChanged: (_) => setState(() {
                    _nameTouched = true;
                    _nameError = null;
                  }),
                  style: TextStyle(color: AppTheme.textDark),
                  decoration: InputDecoration(errorText: _nameError, fillColor: dark ? const Color(0xFF14123A) : Colors.white.withValues(alpha: 0.9)),
                ),
                const SizedBox(height: 16),
                _label('Email'),
                TextField(
                  controller: TextEditingController(text: user?.email ?? ''),
                  enabled: false,
                  style: TextStyle(color: AppTheme.textLight),
                  decoration: InputDecoration(suffixIcon: Icon(Icons.lock_outline, size: 18, color: AppTheme.textLight), fillColor: AppTheme.fill, disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)),
                ),
                const SizedBox(height: 16),
                _label('Bio'),
                TextField(
                  controller: _bio,
                  onChanged: (_) => _bioTouched = true,
                  minLines: 3,
                  maxLines: 4,
                  maxLength: 100,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(color: AppTheme.textDark),
                  decoration: InputDecoration(hintText: tr('A line about you'), fillColor: dark ? const Color(0xFF14123A) : Colors.white.withValues(alpha: 0.9)),
                ),
                const SizedBox(height: 8),
                _label('Profile Image'),
                Row(children: [
                  Expanded(child: AvatarPresetRow(onPicked: (i) => ref.read(localProfileProvider.notifier).setPreset(i))),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => showAvatarSheet(context, ref),
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: AppTheme.primaryBlue.withValues(alpha: 0.14)),
                      child: Icon(Icons.add, color: accentOf(context)),
                    ),
                  ),
                ]),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 6, 22, 16),
            child: GradientButton(label: tr('Save Changes'), arrow: false, loading: _saving, onPressed: _save),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(tr(t), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textDark)));
}
