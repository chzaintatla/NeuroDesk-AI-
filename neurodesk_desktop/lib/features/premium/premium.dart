import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/i18n.dart';
import '../../core/network/api_client.dart';
import '../../core/theme.dart';

const kGold = Color(0xFFFBBF24);
const kGoldDeep = Color(0xFFD97706);
const kPriceLabel = r'$10.00 / month';
const kActivationPolicy = 'Your subscription is activated within 24 to 48 hours after we verify your payment.';
const _bankFallback = {'bank_name': 'NayaPay', 'account_number': '03245914002', 'account_title': 'Muhammad Zain Ul Abidin'};
const _features = ['Remote desktop control', 'Browser and email automation', 'Terminal commands with approval', 'Up to 3 connected PCs', 'Priority support'];

/// Whether this account has a paid (or granted) plan, decided by the server and cached for offline starts.
class PremiumController extends Notifier<bool> {
  static const _key = 'is_premium';

  @override
  bool build() {
    SharedPreferences.getInstance().then((p) {
      if (p.getBool(_key) == true) state = true;
    });
    return false;
  }

  Future<bool> refresh() async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getString('access_token') ?? '').isEmpty) {
      await prefs.setBool(_key, false);
      return state = false;
    }
    try {
      final r = await apiClient.get('/portal/me');
      if (r.statusCode != 200) return prefs.getBool(_key) ?? false;
      final ok = ((jsonDecode(r.body)['entitlements'] ?? const {})['subscribed'] == true);
      await prefs.setBool(_key, ok);
      return state = ok;
    } catch (_) {
      return prefs.getBool(_key) ?? false;
    }
  }
}

final premiumProvider = NotifierProvider<PremiumController, bool>(PremiumController.new);

class _Info {
  _Info(this.bank, this.title, this.number, this.planId, this.price);
  final String bank, title, number, price;
  final int? planId;
}

Future<_Info> _load() async {
  var bank = _bankFallback['bank_name']!, title = _bankFallback['account_title']!, number = _bankFallback['account_number']!;
  var price = kPriceLabel;
  int? planId;
  try {
    final i = jsonDecode((await apiClient.get('/portal/payment-info')).body);
    if ('${i['bank_name'] ?? ''}'.isNotEmpty) bank = '${i['bank_name']}';
    if ('${i['account_title'] ?? ''}'.isNotEmpty) title = '${i['account_title']}';
    if ('${i['account_number'] ?? ''}'.isNotEmpty) number = '${i['account_number']}';
  } catch (_) {}
  try {
    final plans = jsonDecode((await apiClient.get('/portal/plans')).body) as List;
    final p = plans.cast<Map>().firstWhere((p) => p['slug'] == 'pro', orElse: () => const {});
    if (p.isNotEmpty) {
      planId = p['id'] as int?;
      if (p['price_monthly_cents'] is int) price = '\$${((p['price_monthly_cents'] as int) / 100).toStringAsFixed(2)} / month';
    }
  } catch (_) {}
  return _Info(bank, title, number, planId, price);
}

Future<void> _submit(int planId, PlatformFile file) async {
  final prefs = await SharedPreferences.getInstance();
  final req = http.MultipartRequest('POST', Uri.parse('${ApiClient.baseUrl}/portal/subscription/payments'))
    ..headers['Authorization'] = 'Bearer ${prefs.getString('access_token') ?? ''}'
    ..fields['plan_id'] = '$planId'
    ..fields['billing_cycle'] = 'monthly';
  req.files.add(await http.MultipartFile.fromPath('receipt', file.path!, filename: file.name));
  final res = await http.Response.fromStream(await req.send());
  if (res.statusCode >= 300) {
    String msg = 'Could not send the receipt. Check your connection and try again.';
    try {
      msg = '${jsonDecode(res.body)['detail']}';
    } catch (_) {}
    throw Exception(msg);
  }
}

/// The paywall as a pop-up. Its close button appears three seconds after it opens.
Future<void> showPaywall(BuildContext context) => showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const _PaywallDialog());

class _PaywallDialog extends StatefulWidget {
  const _PaywallDialog();

  @override
  State<_PaywallDialog> createState() => _PaywallDialogState();
}

class _PaywallDialogState extends State<_PaywallDialog> {
  bool _close = false, _paying = false, _sending = false, _done = false;
  String? _error;
  PlatformFile? _file;
  late final Future<_Info> _info = _load();

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) setState(() => _close = true);
    });
  }

  Future<void> _pick() async {
    final r = await FilePicker.pickFiles(type: FileType.image);
    if (r.isNotEmpty && mounted) setState(() => _file = r.first);
  }

  Future<void> _send(_Info i) async {
    if (i.planId == null || _file == null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _submit(i.planId!, _file!);
      if (mounted) setState(() => _done = true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _kv(String k, String v, {bool copy = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(child: Text(tr(k), style: TextStyle(color: AppTheme.textLight, fontSize: 13))),
          SelectableText(v, textAlign: TextAlign.end, style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w700, fontSize: 14)),
          // Same-width slot on every row, so all values end on the same right edge.
          SizedBox(
            width: 32,
            height: 32,
            child: copy ? IconButton(padding: EdgeInsets.zero, icon: Icon(Icons.copy_rounded, size: 16, color: AppTheme.accent), onPressed: () => Clipboard.setData(ClipboardData(text: v))) : null,
          ),
        ]),
      );

  Widget _gradBtn(String label, VoidCallback? onTap) => SizedBox(
        width: double.infinity,
        height: 48,
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: onTap == null ? null : AppTheme.brandGradient, color: onTap == null ? AppTheme.fill : null, borderRadius: BorderRadius.circular(24)),
          child: TextButton(onPressed: onTap, child: Text(label, style: TextStyle(color: onTap == null ? AppTheme.textLight : Colors.white, fontWeight: FontWeight.w700, fontSize: 15))),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.backgroundWhite,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Stack(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 40, 32, 28),
            child: FutureBuilder<_Info>(
              future: _info,
              builder: (context, snap) {
                final i = snap.data;
                if (_done) {
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.check_circle_rounded, color: AppTheme.successGreen, size: 56),
                    const SizedBox(height: 16),
                    Text(tr('Receipt received'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                    const SizedBox(height: 8),
                    Text(tr(kActivationPolicy), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight, height: 1.4)),
                    const SizedBox(height: 20),
                    _gradBtn(tr('Done'), () => Navigator.of(context).pop()),
                  ]);
                }
                if (_paying && i != null) {
                  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(tr('Pay by bank transfer'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                    const SizedBox(height: 4),
                    Text('${tr('Send')} ${i.price.split(' ').first} ${tr('to this account, then upload the receipt.')}', style: TextStyle(color: AppTheme.textLight, fontSize: 13)),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(color: AppTheme.canvas, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppTheme.borderGrey)),
                      child: Column(children: [_kv('Bank', i.bank), _kv('Account title', i.title), _kv('Account number', i.number, copy: true), _kv('Amount', i.price.split(' ').first)]),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _sending ? null : _pick,
                      icon: Icon(_file == null ? Icons.upload_file_rounded : Icons.check_circle_rounded, color: _file == null ? AppTheme.accent : AppTheme.successGreen),
                      label: Text(_file?.name ?? tr('Choose receipt picture'), overflow: TextOverflow.ellipsis),
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    ),
                    if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 13))),
                    const SizedBox(height: 14),
                    _gradBtn(_sending ? tr('Sending…') : tr('I have paid, submit receipt'), _file == null || _sending ? null : () => _send(i)),
                    const SizedBox(height: 12),
                    Text(tr(kActivationPolicy), textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: AppTheme.textLight, height: 1.4)),
                  ]);
                }
                return Column(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 80,
                    height: 80,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: kGold.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(24), border: Border.all(color: kGold.withValues(alpha: 0.35))),
                    child: const CrownIcon(size: 44),
                  ),
                  const SizedBox(height: 20),
                  Text(tr('NeuroDesk Premium'), textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                  const SizedBox(height: 6),
                  Text(tr('Everything unlocked'), style: TextStyle(color: AppTheme.textLight)),
                  const SizedBox(height: 26),
                  // One block, centred as a whole; every tick and every text starts at the same point.
                  IntrinsicWidth(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      for (final f in _features)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            const Icon(Icons.check_rounded, color: AppTheme.successGreen, size: 20),
                            const SizedBox(width: 10),
                            Text(tr(f), style: TextStyle(fontSize: 15, color: AppTheme.textDark)),
                          ]),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 26),
                  Text(i?.price ?? kPriceLabel, style: TextStyle(color: AppTheme.textLight)),
                  const SizedBox(height: 12),
                  _gradBtn(tr('Continue'), i == null ? null : () => setState(() => _paying = true)),
                  const SizedBox(height: 12),
                  Text(tr('Cancel anytime  |  Activated within 24 to 48 hours'), style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
                ]);
              },
            ),
          ),
          Positioned(
            left: 8,
            top: 8,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 400),
              opacity: _close ? 1 : 0,
              child: IgnorePointer(ignoring: !_close, child: IconButton(tooltip: tr('Close'), icon: Icon(Icons.close_rounded, color: AppTheme.textLight), onPressed: () => Navigator.of(context).pop())),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Gold "PRO" pill for the top bar; hidden for premium users.
class ProChip extends ConsumerStatefulWidget {
  const ProChip({super.key});

  @override
  ConsumerState<ProChip> createState() => _ProChipState();
}

class _ProChipState extends ConsumerState<ProChip> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(premiumProvider.notifier).refresh());
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(premiumProvider)) return const SizedBox.shrink();
    return ScaleTransition(
      scale: Tween(begin: 1.0, end: 1.08).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
      child: GestureDetector(
        onTap: () => showPaywall(context),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFFDE68A), kGold, kGoldDeep]), borderRadius: BorderRadius.circular(14)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const CrownIcon(size: 16, color: Colors.black), // black on the gold chip: the gold crown vanished into it
              const SizedBox(width: 4),
              const Text('PRO', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: Colors.black, letterSpacing: 0.6)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Upgrade card for the top of Settings: brand background, crown, title, subtitle and a gold zooming Upgrade button.
class ProCard extends ConsumerStatefulWidget {
  const ProCard({super.key});

  @override
  ConsumerState<ProCard> createState() => _ProCardState();
}

class _ProCardState extends ConsumerState<ProCard> with TickerProviderStateMixin {
  late final _zoom = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  late final _shine = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();

  @override
  void dispose() {
    _zoom.dispose();
    _shine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(premiumProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(gradient: AppTheme.brandGradient),
            child: Row(children: [
              Container(width: 52, height: 52, alignment: Alignment.center, decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(14)), child: const CrownIcon(size: 30)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(tr('NeuroDesk Pro'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Colors.white)),
                  const SizedBox(height: 2),
                  Text(tr('Unlock every feature for \$10 / month'), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.85))),
                ]),
              ),
              const SizedBox(width: 14),
              ScaleTransition(
                scale: Tween(begin: 1.0, end: 1.07).animate(CurvedAnimation(parent: _zoom, curve: Curves.easeInOut)),
                child: GestureDetector(
                  onTap: () => showPaywall(context),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Container(
                      height: 38,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFFDE68A), kGold, kGoldDeep]), borderRadius: BorderRadius.circular(19)),
                      child: Text(tr('Upgrade'), style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF3B2300))),
                    ),
                  ),
                ),
              ),
            ]),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _shine,
                builder: (_, _) => FractionallySizedBox(
                  alignment: Alignment(-2 + 4 * _shine.value, 0),
                  widthFactor: 0.3,
                  child: Transform(transform: Matrix4.skewX(-0.35), child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.26), Colors.white.withValues(alpha: 0)])))),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The premium mark: a king's crown in gold, drawn by hand. With [color] it is drawn in that one colour (black on a gold chip).
class CrownIcon extends StatelessWidget {
  const CrownIcon({super.key, this.size = 24, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(width: size, height: size, child: CustomPaint(painter: _CrownPainter(color)));
}

class _CrownPainter extends CustomPainter {
  const _CrownPainter(this.color);
  final Color? color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    Offset p(double x, double y) => Offset(x * w, y * h);
    final gold = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFFEF3C7), Color(0xFFFBBF24), Color(0xFFD97706)]).createShader(Rect.fromLTWH(0, 0, w, h));
    Paint fill() => color == null ? (Paint()..shader = gold) : (Paint()..color = color!);
    final body = Path()
      ..moveTo(p(0.10, 0.74).dx, p(0.10, 0.74).dy)
      ..lineTo(p(0.06, 0.28).dx, p(0.06, 0.28).dy)
      ..lineTo(p(0.30, 0.50).dx, p(0.30, 0.50).dy)
      ..lineTo(p(0.50, 0.14).dx, p(0.50, 0.14).dy)
      ..lineTo(p(0.70, 0.50).dx, p(0.70, 0.50).dy)
      ..lineTo(p(0.94, 0.28).dx, p(0.94, 0.28).dy)
      ..lineTo(p(0.90, 0.74).dx, p(0.90, 0.74).dy)
      ..close();
    canvas.drawPath(body, fill());
    canvas.drawPath(body, fill()..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round..strokeWidth = w * 0.06);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.10, h * 0.78, w * 0.90, h * 0.92), Radius.circular(h * 0.05)), fill());
    if (color == null) {
      canvas.drawLine(p(0.16, 0.66), p(0.84, 0.66), Paint()..color = const Color(0x33B45309)..strokeWidth = h * 0.03..strokeCap = StrokeCap.round);
      canvas.drawCircle(p(0.50, 0.85), h * 0.033, Paint()..color = const Color(0xFFB45309));
    }
    for (final c in [p(0.06, 0.26), p(0.50, 0.12), p(0.94, 0.26)]) {
      canvas.drawCircle(c, w * 0.075, Paint()..color = color ?? const Color(0xFFF59E0B));
      canvas.drawCircle(c, w * 0.05, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant _CrownPainter oldDelegate) => oldDelegate.color != color;
}
