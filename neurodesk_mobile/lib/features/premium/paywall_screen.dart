import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart' show showStatusSnackBar;
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/crown_icon.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/premium/premium_service.dart';

const kGold = Color(0xFFFBBF24);
const kGoldDeep = Color(0xFFD97706);

const _features = [
  'Remote desktop control',
  'Browser and email automation',
  'Terminal commands with approval',
  'Up to 3 connected PCs',
  'Priority support',
];

/// Slow zoom in / zoom out, forever.
class ZoomPulse extends StatefulWidget {
  const ZoomPulse({super.key, required this.child, this.amount = 0.06});
  final Widget child;
  final double amount;

  @override
  State<ZoomPulse> createState() => _ZoomPulseState();
}

class _ZoomPulseState extends State<ZoomPulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(scale: Tween(begin: 1.0, end: 1.0 + widget.amount).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)), child: widget.child);
}

/// A light band sweeping across [child], clipped to [radius].
class ShimmerSweep extends StatefulWidget {
  const ShimmerSweep({super.key, required this.child, this.radius = 22});
  final Widget child;
  final double radius;

  @override
  State<ShimmerSweep> createState() => _ShimmerSweepState();
}

class _ShimmerSweepState extends State<ShimmerSweep> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: Stack(children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _c,
                builder: (_, _) => FractionallySizedBox(
                  alignment: Alignment(-2 + 4 * _c.value, 0),
                  widthFactor: 0.35,
                  child: Transform(
                    transform: Matrix4.skewX(-0.35),
                    child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.28), Colors.white.withValues(alpha: 0)]))),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}

/// The gold "Upgrade" style button used by the Pro card and chip.
class GoldButton extends StatelessWidget {
  const GoldButton({super.key, required this.label, required this.onTap, this.height = 40});
  final String label;
  final VoidCallback onTap;
  final double height;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xFFFDE68A), kGold, kGoldDeep]),
            borderRadius: BorderRadius.circular(height / 2),
            boxShadow: [BoxShadow(color: kGold.withValues(alpha: 0.45), blurRadius: 14, offset: const Offset(0, 4))],
          ),
          child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF3B2300))),
        ),
      );
}

/// Opens the paywall over the current screen (from the Pro chip or the Settings card).
Future<void> openPaywall(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const PaywallScreen()));

/// Full-screen premium offer. [next] is the screen to continue to (start-up flow); without it the paywall just closes.
/// The close button appears three seconds after the screen opens.
class PaywallScreen extends ConsumerStatefulWidget {
  const PaywallScreen({super.key, this.next});
  final Widget? next;

  @override
  ConsumerState<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends ConsumerState<PaywallScreen> {
  bool _closeVisible = false;
  Timer? _timer;
  late final Future<PaymentInfo> _info = loadPaymentInfo();
  PaymentInfo? _loaded;

  @override
  void initState() {
    super.initState();
    _info.then((v) {
      if (mounted) setState(() => _loaded = v);
    });
    _timer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _closeVisible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _leave() {
    final next = widget.next;
    if (next == null) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).pushReplacement(PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (_, _, _) => next,
        transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
      ));
    }
  }

  Future<void> _continue(PaymentInfo info) async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if ((prefs.getString('access_token') ?? '').isEmpty) {
      // Paying needs an account: go on to sign-in; the Pro button inside the app comes back here.
      showStatusSnackBar(context, tr('Sign in first, then tap Pro to subscribe.'));
      _leave();
      return;
    }
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      showDragHandle: true,
      builder: (_) => PaymentSheet(info: info),
    );
    if (done == true && mounted) _leave();
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppTheme.textLight;
    return PopScope(
      canPop: _closeVisible,
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: SafeArea(
          child: Stack(children: [
            Positioned(
              left: 8,
              top: 8,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 400),
                opacity: _closeVisible ? 1 : 0,
                child: IgnorePointer(ignoring: !_closeVisible, child: IconButton(tooltip: tr('Close'), icon: Icon(Icons.close_rounded, color: muted), onPressed: _leave)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 56, 24, 16),
              child: Column(children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(children: [
                      const SizedBox(height: 12),
                      Container(
                        width: 84,
                        height: 84,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: kGold.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(26), border: Border.all(color: kGold.withValues(alpha: 0.35))),
                        child: const CrownIcon(size: 46),
                      ),
                      const SizedBox(height: 22),
                      Text(tr('NeuroDesk Premium'), textAlign: TextAlign.center, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                      const SizedBox(height: 6),
                      Text(tr('Everything unlocked'), style: TextStyle(fontSize: 14, color: muted)),
                      const SizedBox(height: 36),
                      // One block, centred as a whole; every tick and every text starts at the same point.
                      IntrinsicWidth(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          for (final f in (_loaded != null && _loaded!.features.isNotEmpty ? _loaded!.features : _features))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 9),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                const Icon(Icons.check_rounded, color: AppTheme.successGreen, size: 22),
                                const SizedBox(width: 12),
                                Text(tr(f), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: AppTheme.textDark)),
                              ]),
                            ),
                        ]),
                      ),
                    ]),
                  ),
                ),
                FutureBuilder<PaymentInfo>(
                  future: _info,
                  builder: (context, snap) {
                    final info = snap.data;
                    return Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(info?.priceLabel ?? kMonthlyPriceLabel, style: TextStyle(fontSize: 14, color: muted)),
                      const SizedBox(height: 14),
                      GradientPillButton(label: tr('Continue'), expand: true, height: 56, onTap: info == null ? null : () => _continue(info)),
                    ]);
                  },
                ),
                const SizedBox(height: 14),
                Text(tr('Cancel anytime  |  Activated within 24 to 48 hours'), textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: muted)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Account details to pay into, then the receipt picture. Pops `true` once the receipt is sent.
class PaymentSheet extends ConsumerStatefulWidget {
  const PaymentSheet({super.key, required this.info});
  final PaymentInfo info;

  @override
  ConsumerState<PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends ConsumerState<PaymentSheet> {
  XFile? _receipt;
  bool _sending = false;
  String? _error;

  Future<void> _pick() async {
    final f = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (f != null && mounted) setState(() => _receipt = f);
  }

  Future<void> _send() async {
    final id = widget.info.planId;
    final r = _receipt;
    if (r == null) return;
    if (id == null) {
      setState(() => _error = tr('The plan could not be loaded. Check your connection and try again.'));
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await submitReceipt(planId: id, receiptPath: r.path);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      showStatusSnackBar(context, tr(kActivationPolicy));
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _row(String label, String value, {bool copy = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Text(tr(label), style: TextStyle(fontSize: 13, color: AppTheme.textLight))),
          Flexible(child: Text(value, textAlign: TextAlign.end, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textDark))),
          // Same-width slot on every row, so all values end on the same right edge.
          SizedBox(
            width: 36,
            height: 36,
            child: copy
                ? IconButton(
                    padding: EdgeInsets.zero,
                    icon: Icon(Icons.copy_rounded, size: 18, color: accentOf(context)),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: value));
                      showStatusSnackBar(context, tr('Copied'));
                    },
                  )
                : null,
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final i = widget.info;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Pay by bank transfer'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
          const SizedBox(height: 4),
          Text('${tr('Send')} ${i.priceLabel.split(' ').first} ${tr('to this account, then upload the receipt.')}', style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: AppTheme.border)),
            child: Column(children: [
              _row('Bank', i.bank),
              Divider(height: 1, color: AppTheme.border),
              _row('Account title', i.title),
              Divider(height: 1, color: AppTheme.border),
              _row('Account number', i.number, copy: true),
              Divider(height: 1, color: AppTheme.border),
              _row('Amount', i.priceLabel.split(' ').first),
            ]),
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: _sending ? null : _pick,
            child: Container(
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(16), border: Border.all(color: _receipt == null ? AppTheme.border : AppTheme.successGreen)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_receipt == null ? Icons.upload_file_rounded : Icons.check_circle_rounded, color: _receipt == null ? accentOf(context) : AppTheme.successGreen),
                const SizedBox(width: 10),
                Flexible(child: Text(_receipt == null ? tr('Choose receipt picture') : _receipt!.name, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
              ]),
            ),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Color(0xFFDC2626), fontSize: 13))),
          const SizedBox(height: 14),
          GradientPillButton(label: tr('I have paid, submit receipt'), expand: true, loading: _sending, onTap: _receipt == null ? null : _send),
          const SizedBox(height: 12),
          Text(tr(kActivationPolicy), textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight, height: 1.4)),
        ]),
      ),
    );
  }
}
