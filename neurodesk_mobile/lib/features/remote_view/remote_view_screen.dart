import 'package:flutter/material.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_view/remote_view_controller.dart';
import 'package:neurodesk/features/remote_view/rtc_link.dart';

/// The PC's browser window on the phone: tap, long-press (right click), drag to scroll, type, and a big Stop button. The PC shows a red
/// "phone is viewing" banner the whole time and can end it too.
class RemoteViewScreen extends StatefulWidget {
  const RemoteViewScreen({super.key, required this.deviceId, this.controller});
  final int deviceId;
  final RemoteViewController? controller; // tests

  @override
  State<RemoteViewScreen> createState() => _RemoteViewScreenState();
}

class _RemoteViewScreenState extends State<RemoteViewScreen> {
  late final RemoteViewController c = widget.controller ?? RemoteViewController(deviceId: widget.deviceId, rtcFactory: WebRtcLink.new);

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    if (c.sessionId == null && c.phase == RemoteViewPhase.starting) c.start();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    c.dispose();
    super.dispose();
  }

  Future<void> _typeSheet() async {
    final text = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Type into the page'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 4),
          Text(tr('Tap the field on the screen first, then type here.'), style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 10),
          TextField(key: const ValueKey('rv_text'), controller: text, autofocus: true, maxLines: 3, minLines: 1, decoration: const InputDecoration(border: OutlineInputBorder())),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ElevatedButton(key: const ValueKey('rv_send'), onPressed: () { c.typeText(text.text); text.clear(); }, child: Text(tr('Send'))),
            OutlinedButton(onPressed: () { c.typeText(text.text); c.key('enter'); text.clear(); Navigator.pop(ctx); }, child: Text(tr('Send + Enter'))),
            for (final k in const [('Enter', 'enter'), ('Backspace', 'backspace'), ('Tab', 'tab'), ('Esc', 'escape')])
              OutlinedButton(key: ValueKey('rv_key_${k.$2}'), onPressed: () => c.key(k.$2), child: Text(k.$1)),
          ]),
        ]),
      ),
    );
    text.dispose();
  }

  Future<void> _addressSheet() async {
    final text = TextEditingController();
    final go = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Go to')),
        content: TextField(key: const ValueKey('rv_url'), controller: text, autofocus: true, keyboardType: TextInputType.url, decoration: InputDecoration(hintText: tr('Address or search words'))),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))), TextButton(onPressed: () => Navigator.pop(ctx, text.text), child: Text(tr('Go')))],
      ),
    );
    text.dispose();
    if (go != null && go.trim().isNotEmpty) await c.goTo(go);
  }

  Widget _screen() {
    final f = c.frame;
    final l = c.direct ? c.link : null; // a direct video connection, when there is one; else the relay's pictures
    if (f == null && l == null) return const SizedBox.shrink();
    return Center(
      child: ValueListenableBuilder<double?>(
        valueListenable: l?.aspect ?? ValueNotifier<double?>(null),
        builder: (context, videoAspect, _) => AspectRatio(
        aspectRatio: l != null ? (videoAspect ?? c.aspect) : c.aspect,
        child: LayoutBuilder(builder: (context, box) {
          // the touch position as a share of the picture, which is what the PC needs whatever the phone's screen size
          Offset norm(Offset p) => Offset((p.dx / box.maxWidth).clamp(0.0, 1.0), (p.dy / box.maxHeight).clamp(0.0, 1.0));
          return GestureDetector(
            key: const ValueKey('rv_surface'),
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) { final n = norm(d.localPosition); c.tap(n.dx, n.dy); },
            // no double-tap gesture here: it would make every single tap wait for a second one. Two quick taps are a double-click on the PC anyway.
            onLongPressStart: (d) { final n = norm(d.localPosition); c.longPress(n.dx, n.dy); },
            onVerticalDragUpdate: (d) { final n = norm(d.localPosition); c.scroll(n.dx, n.dy, d.delta.dy); },
            child: l != null ? IgnorePointer(child: l.buildVideo()) : Image.memory(f!, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium),
          );
        }),
      )),
    );
  }

  Widget _status() {
    final icon = c.phase == RemoteViewPhase.error ? Icons.error_outline_rounded : c.phase == RemoteViewPhase.ended ? Icons.stop_circle_outlined : null;
    final text = switch (c.phase) {
      RemoteViewPhase.starting => tr('Opening…'),
      RemoteViewPhase.waiting => tr('Waiting for the PC to start sharing its browser…'),
      _ => tr(c.message ?? 'Ended'),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (icon == null) const CircularProgressIndicator(color: Colors.white) else Icon(icon, color: Colors.white70, size: 48),
          const SizedBox(height: 16),
          Text(text, key: const ValueKey('rv_status'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4)),
          if (c.phase == RemoteViewPhase.error || c.phase == RemoteViewPhase.ended) ...[
            const SizedBox(height: 18),
            ElevatedButton(onPressed: () => Navigator.of(context).maybePop(), child: Text(tr('Close'))),
          ],
        ]),
      ),
    );
  }

  Widget _bar() {
    Widget b(IconData i, String tip, VoidCallback f, {Key? key, bool on = false}) => IconButton(
          key: key,
          tooltip: tr(tip),
          icon: Icon(i, color: on ? Colors.lightBlueAccent : Colors.white),
          onPressed: c.live ? f : null,
        );
    return Container(
      color: const Color(0xFF111827),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          b(Icons.arrow_back_rounded, 'Back', c.back, key: const ValueKey('rv_back')),
          b(Icons.arrow_forward_rounded, 'Forward', c.forward, key: const ValueKey('rv_forward')),
          b(Icons.refresh_rounded, 'Reload', c.reload, key: const ValueKey('rv_reload')),
          b(Icons.link_rounded, 'Address', _addressSheet, key: const ValueKey('rv_address')),
          b(Icons.keyboard_rounded, 'Keyboard', _typeSheet, key: const ValueKey('rv_keyboard')),
          b(Icons.zoom_in_rounded, 'Zoom in', c.zoomIn),
          b(Icons.zoom_out_rounded, 'Zoom out', c.zoomOut),
          b(Icons.smartphone_rounded, 'Phone layout', () => c.setPhoneView(!c.phoneView), key: const ValueKey('rv_phoneview'), on: c.phoneView),
          PopupMenuButton<String>(
            key: const ValueKey('rv_quality'),
            tooltip: tr('Picture quality'),
            icon: const Icon(Icons.high_quality_rounded, color: Colors.white),
            initialValue: c.quality,
            onSelected: c.setQuality,
            itemBuilder: (_) => [for (final q in const [('low', 'Low (saves data)'), ('normal', 'Normal'), ('high', 'High')]) PopupMenuItem(value: q.$1, child: Text(tr(q.$2)))],
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (_, _) {},
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: const Color(0xFF111827),
          foregroundColor: Colors.white,
          title: Text(tr('PC browser'), style: const TextStyle(fontSize: 16)),
          actions: [
            if (c.live)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FilledButton.icon(
                  key: const ValueKey('rv_stop'),
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white, minimumSize: const Size(0, 40)),
                  icon: const Icon(Icons.stop_rounded),
                  label: Text(tr('Stop sharing'), style: const TextStyle(fontWeight: FontWeight.w800)),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    await c.stop();
                    nav.maybePop();
                  },
                ),
              ),
          ],
        ),
        body: Column(children: [
          Expanded(child: c.phase == RemoteViewPhase.live ? _screen() : _status()),
          _bar(),
        ]),
      ),
    );
  }
}
