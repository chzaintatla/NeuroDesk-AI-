import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// Dialling codes offered for the phone number: (flag, country, code).
const dialCodes = <(String, String, String)>[
  ('🇵🇰', 'Pakistan', '+92'),
  ('🇬🇧', 'United Kingdom', '+44'),
  ('🇺🇸', 'United States', '+1'),
  ('🇮🇳', 'India', '+91'),
  ('🇧🇩', 'Bangladesh', '+880'),
  ('🇸🇦', 'Saudi Arabia', '+966'),
  ('🇦🇪', 'United Arab Emirates', '+971'),
  ('🇹🇷', 'Türkiye', '+90'),
  ('🇩🇪', 'Germany', '+49'),
  ('🇫🇷', 'France', '+33'),
  ('🇪🇸', 'Spain', '+34'),
  ('🇲🇽', 'Mexico', '+52'),
  ('🇧🇷', 'Brazil', '+55'),
  ('🇨🇳', 'China', '+86'),
  ('🇯🇵', 'Japan', '+81'),
  ('🇰🇷', 'South Korea', '+82'),
  ('🇷🇺', 'Russia', '+7'),
  ('🇮🇩', 'Indonesia', '+62'),
  ('🇨🇦', 'Canada', '+1 '),
  ('🇦🇺', 'Australia', '+61'),
];

class EditProfileScreen extends ConsumerStatefulWidget {
  const EditProfileScreen({super.key});

  @override
  ConsumerState<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends ConsumerState<EditProfileScreen> {
  late final _name = TextEditingController(text: ref.read(profileViewModelProvider).value?.name ?? '');
  late final _bio = TextEditingController(text: ref.read(localProfileProvider).bio);
  late final _phone = TextEditingController(text: ref.read(localProfileProvider).phone);
  late String _dial = ref.read(localProfileProvider).dialCode;
  bool _saving = false;
  bool _saved = false;
  String? _nameError;

  // what is stored now, to tell whether anything changed
  String get _origName => ref.read(profileViewModelProvider).value?.name ?? '';
  LocalProfile get _orig => ref.read(localProfileProvider);

  bool get _dirty =>
      _name.text.trim() != _origName.trim() || _bio.text.trim() != _orig.bio || _phone.text.trim() != _orig.phone || (_phone.text.trim().isNotEmpty && _dial != _orig.dialCode);

  @override
  void initState() {
    super.initState();
    // the profile may still be loading when this screen opens: fill the fields once it arrives, unless already edited
    ref.listenManual(profileViewModelProvider, (prev, next) {
      final n = next.value?.name;
      if (n != null && _name.text == (prev?.value?.name ?? '')) setState(() => _name.text = n);
    });
    ref.listenManual(localProfileProvider, (prev, next) {
      setState(() {
        if (_bio.text == (prev?.bio ?? '')) _bio.text = next.bio;
        if (_phone.text == (prev?.phone ?? '')) _phone.text = next.phone;
        if (prev == null || _dial == prev.dialCode) _dial = next.dialCode;
      });
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.length < 2) {
      setState(() => _nameError = 'Please enter your name');
      return;
    }
    final phone = _phone.text.trim();
    if (phone.isNotEmpty && !RegExp(r'^[0-9 ]{6,15}$').hasMatch(phone)) {
      showStatusSnackBar(context, tr('Enter the phone number with digits only.'), kind: StatusKind.failed);
      return;
    }
    setState(() {
      _saving = true;
      _nameError = null;
    });
    var ok = true;
    if (name != _origName) ok = await ref.read(profileViewModelProvider.notifier).updateProfile(name);
    final local = ref.read(localProfileProvider.notifier);
    await local.setBio(_bio.text.trim());
    await local.setPhone(phone, _dial);
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      showStatusSnackBar(context, tr('Your phone and bio were saved, but the name could not be updated. Check your connection.'), kind: StatusKind.failed);
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() => _saved = true);
    showStatusSnackBar(context, tr('Profile saved.'));
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickDial() async {
    final picked = await showGlassSheet<String>(
      context,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.6,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Country code'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
          const SizedBox(height: 10),
          Expanded(
            child: ListView(children: [
              for (final d in dialCodes)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Text(d.$1, style: const TextStyle(fontSize: 26)),
                  title: Text(d.$2, style: TextStyle(color: NeuroColors.title(ctx), fontWeight: FontWeight.w600)),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(d.$3.trim(), style: TextStyle(color: NeuroColors.muted(ctx))),
                    if ('${d.$1}${d.$3}' == _dial) ...[const SizedBox(width: 8), Icon(Icons.check_circle_rounded, color: NeuroColors.accent(ctx))],
                  ]),
                  onTap: () => Navigator.of(ctx).pop('${d.$1}${d.$3}'),
                ),
            ]),
          ),
        ]),
      ),
    );
    if (picked != null) setState(() => _dial = picked);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(profileViewModelProvider).value;
    final flag = _dial.isEmpty ? '🌐' : _dial.substring(0, _dial.indexOf('+'));
    final code = _dial.isEmpty ? '+' : _dial.substring(_dial.indexOf('+')).trim();

    return SubScreen(
      title: 'Edit Profile',
      bottom: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: AnimatedSwitcher(
          duration: kAnimFast,
          transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
          child: _saved
              ? Container(
                  key: const ValueKey('done'),
                  height: 52,
                  decoration: BoxDecoration(gradient: const LinearGradient(colors: NeuroColors.files), borderRadius: BorderRadius.circular(26)),
                  child: const Icon(Icons.check_rounded, color: Colors.white, size: 30),
                )
              : GradientPillButton(key: const ValueKey('save'), label: 'Save changes', expand: true, loading: _saving, onTap: _dirty ? _save : null),
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Center(
            child: FadeSlideIn(
              child: GestureDetector(
                onTap: () => showAvatarSheet(context, ref),
                child: Stack(clipBehavior: Clip.none, children: [
                  RotatingGradientRing(size: 108, child: AvatarView(size: 108, name: _name.text.isEmpty ? (user?.name ?? '') : _name.text)),
                  PositionedDirectional(
                    end: 2,
                    bottom: 2,
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(gradient: kBrandGradient, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF140B33) : Colors.white, width: 3)),
                      child: const Icon(Icons.photo_camera_rounded, color: Colors.white, size: 18),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Center(child: TextButton(onPressed: () => showAvatarSheet(context, ref), child: Text(tr('Change photo')))),
          const SizedBox(height: 10),
          FadeSlideIn.stagger(
            index: 1,
            child: GlassField(
              label: 'Full name',
              controller: _name,
              capitalization: TextCapitalization.words,
              errorText: _nameError,
              prefix: const Icon(Icons.person_outline_rounded),
              onChanged: (_) => setState(() => _nameError = null),
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn.stagger(
            index: 2,
            child: GlassField(
              label: 'Email',
              controller: TextEditingController(text: user?.email ?? ''),
              readOnly: true,
              prefix: const Icon(Icons.mail_outline_rounded),
              suffix: Padding(
                padding: const EdgeInsetsDirectional.only(end: 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.verified_rounded, color: Color(0xFF10B981), size: 18),
                  const SizedBox(width: 4),
                  Text(tr('Verified'), style: const TextStyle(color: Color(0xFF10B981), fontWeight: FontWeight.w700, fontSize: 12.5)),
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 6, top: 6),
            child: Text(tr('Your email is how you sign in, so it cannot be changed here.'), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
          ),
          const SizedBox(height: 16),
          FadeSlideIn.stagger(
            index: 3,
            child: GlassField(
              label: 'Phone (optional)',
              controller: _phone,
              keyboardType: TextInputType.phone,
              hint: '300 1234567',
              onChanged: (_) => setState(() {}),
              prefix: InkWell(
                onTap: _pickDial,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 8, 0),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(flag, style: const TextStyle(fontSize: 20)),
                    const SizedBox(width: 4),
                    Text(code, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.body(context))),
                    const Icon(Icons.arrow_drop_down_rounded, color: kChevronGrey),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn.stagger(
            index: 4,
            child: GlassField(label: 'Bio', controller: _bio, hint: 'A line about you', maxLines: 3, maxLength: 100, capitalization: TextCapitalization.sentences, onChanged: (_) => setState(() {})),
          ),
        ],
      ),
    );
  }
}
