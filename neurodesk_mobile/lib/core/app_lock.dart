import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';

/// An optional 4-digit PIN asked for when the app opens and when it comes back after more than
/// 30 seconds in the background. Turned on in Profile > Privacy Settings. The PIN is kept on this
/// phone only; it keeps other people out of the app, not out of the account.
class AppLockStore {
  static const _key = 'app_lock_pin';

  static Future<String?> pin() async => (await SharedPreferences.getInstance()).getString(_key);
  static Future<void> setPin(String? pin) async {
    final p = await SharedPreferences.getInstance();
    pin == null ? await p.remove(_key) : await p.setString(_key, pin);
  }
}

class AppLock extends StatefulWidget {
  const AppLock({super.key, required this.child});
  final Widget child;

  @override
  State<AppLock> createState() => _AppLockState();
}

class _AppLockState extends State<AppLock> with WidgetsBindingObserver {
  static const _grace = Duration(seconds: 30);
  String? _pin;
  bool _locked = false;
  DateTime? _leftAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLockStore.pin().then((p) {
      if (mounted) setState(() => _locked = (_pin = p) != null);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused) _leftAt = DateTime.now();
    if (state == AppLifecycleState.resumed) {
      _pin = await AppLockStore.pin(); // it may have been changed in Privacy Settings
      final away = _leftAt == null ? Duration.zero : DateTime.now().difference(_leftAt!);
      if (mounted && _pin != null && away > _grace) setState(() => _locked = true);
    }
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        widget.child,
        if (_locked && _pin != null) Positioned.fill(child: PinPad(title: 'Enter your PIN', expected: _pin, onDone: (_) => setState(() => _locked = false))),
      ]);
}

/// Full-screen 4-digit PIN entry. With [expected] it checks the PIN (and shakes on a wrong one);
/// without it, it returns what was typed.
class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.title, required this.onDone, this.expected, this.onCancel});
  final String title;
  final String? expected;
  final ValueChanged<String> onDone;
  final VoidCallback? onCancel;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _typed = '';
  bool _wrong = false;

  void _key(String k) {
    if (_typed.length >= 4) return;
    HapticFeedback.selectionClick();
    setState(() {
      _typed += k;
      _wrong = false;
    });
    if (_typed.length == 4) {
      if (widget.expected == null || widget.expected == _typed) {
        widget.onDone(_typed);
      } else {
        HapticFeedback.heavyImpact();
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          if (!mounted) return;
          setState(() {
            _typed = '';
            _wrong = true;
          });
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget key(String k) => SizedBox(
          width: 76,
          height: 76,
          child: TextButton(
            style: TextButton.styleFrom(shape: const CircleBorder(), backgroundColor: NeuroColors.glass(context)),
            onPressed: () => _key(k),
            child: Text(k, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
          ),
        );
    return Material(
      color: Colors.transparent,
      child: Stack(children: [
        const Positioned.fill(child: NeuroBackground()),
        SafeArea(
          child: Column(children: [
            if (widget.onCancel != null) Align(alignment: AlignmentDirectional.centerStart, child: Padding(padding: const EdgeInsets.all(12), child: GlassBackButton(onPressed: widget.onCancel, icon: Icons.close_rounded))),
            const Spacer(),
            const IconTile(icon: Icons.lock_rounded, colors: [Color(0xFF3B82F6), Color(0xFF2563EB)], size: 60),
            const SizedBox(height: 18),
            Text(tr(widget.title), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
            const SizedBox(height: 6),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: _wrong ? 1 : 0,
              child: Text(tr('Wrong PIN. Try again.'), style: const TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 18),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 0; i < 4; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  margin: const EdgeInsets.symmetric(horizontal: 9),
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(shape: BoxShape.circle, gradient: i < _typed.length ? kBrandGradient : null, border: i < _typed.length ? null : Border.all(color: NeuroColors.muted(context), width: 1.6)),
                ),
            ]),
            const Spacer(),
            for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9']])
              Padding(padding: const EdgeInsets.only(bottom: 14), child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [for (final k in row) key(k)])),
            Padding(
              padding: const EdgeInsets.only(bottom: 30),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                const SizedBox(width: 76),
                key('0'),
                SizedBox(
                  width: 76,
                  height: 76,
                  child: IconButton(
                    tooltip: tr('Delete'),
                    onPressed: _typed.isEmpty ? null : () => setState(() => _typed = _typed.substring(0, _typed.length - 1)),
                    icon: Icon(Icons.backspace_outlined, color: NeuroColors.muted(context)),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ]),
    );
  }
}
