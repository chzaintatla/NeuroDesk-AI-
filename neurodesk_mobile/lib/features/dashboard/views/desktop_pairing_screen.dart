import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/qr_scanner_screen.dart';
import 'package:neurodesk/features/profile/device_names.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';

/// My Devices: every paired PC with its status and when it was last active. The one this phone controls
/// is marked Active; ⋮ sets another as active, renames it (on this phone) or unpairs it.
class DesktopPairingScreen extends ConsumerWidget {
  const DesktopPairingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(deviceViewModelProvider);
    final names = ref.watch(deviceNamesProvider);
    final activeId = ref.watch(webSocketServiceProvider).deviceId;

    return NeuroScaffold(
      title: tr('My Devices'),
      showPc: false,
      bottom: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: GradientPillButton(
          label: 'Add new PC',
          icon: Icons.add_rounded,
          expand: true,
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QRScannerScreen())),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(deviceViewModelProvider.notifier).refresh(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: state.when(
            loading: () => [const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))],
            error: (_, _) => [
              GlassCard(
                child: Column(children: [
                  Text(tr('Could not load your PCs.'), style: TextStyle(color: NeuroColors.body(context))),
                  TextButton(onPressed: () => ref.read(deviceViewModelProvider.notifier).refresh(), child: Text(tr('Try again'))),
                ]),
              ),
            ],
            data: (devices) => devices.isEmpty
                ? [
                    GlassCard(
                      padding: const EdgeInsets.all(24),
                      child: Column(children: [
                        const IconTile(icon: Icons.desktop_windows_rounded, colors: NeuroColors.web, size: 56),
                        const SizedBox(height: 14),
                        Text(tr('No PC paired yet'), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
                        const SizedBox(height: 6),
                        Text(tr('Open NeuroDesk on your PC, sign in with this account, and scan the QR code it shows.'), textAlign: TextAlign.center, style: TextStyle(color: NeuroColors.muted(context), height: 1.4)),
                      ]),
                    ),
                  ]
                : [
                    for (var i = 0; i < devices.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: FadeSlideIn.stagger(
                          index: i,
                          child: _DeviceCard(device: devices[i], name: deviceDisplayName(devices[i], names), active: devices[i].id == activeId || (activeId == null && i == 0)),
                        ),
                      ),
                  ],
          ),
        ),
      ),
    );
  }
}

class _DeviceCard extends ConsumerWidget {
  const _DeviceCard({required this.device, required this.name, required this.active});
  final DeviceModel device;
  final String name;
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = PcStatus(device.status.toLowerCase(), DateTime.tryParse(device.lastSeen));
    final inv = ref.watch(deviceInventoryProvider(device.id)).value;
    final (label, color) = switch (pc.status) {
      'online' => ('Online', const Color(0xFF10B981)),
      'locked' => ('Locked', const Color(0xFFF59E0B)),
      _ => ('Offline', const Color(0xFFEF4444)),
    };
    return GlassCard(
      borderColor: active ? const Color(0xFF8B5CF6).withValues(alpha: 0.6) : null,
      padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 4, 14),
      child: Row(children: [
        const IconTile(icon: Icons.desktop_windows_rounded, colors: NeuroColors.web, size: 48),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: NeuroColors.title(context)))),
              if (active) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(gradient: kBrandGradient, borderRadius: BorderRadius.circular(10)),
                  child: Text(tr('Active'), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ],
            ]),
            const SizedBox(height: 2),
            Text(osLabel(inv, device.os), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context))),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              StatusPill(label: label, color: color, pulse: pc.online),
              Text(trf('Last active {t}', {'t': _lastActive(device.lastSeen)}), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context))),
            ]),
          ]),
        ),
        PopupMenuButton<String>(
          tooltip: tr('More'),
          icon: const Icon(Icons.more_vert_rounded, color: kChevronGrey),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          onSelected: (v) => switch (v) {
            'active' => _setActive(context, ref),
            'rename' => _rename(context, ref),
            _ => _unpair(context, ref),
          },
          itemBuilder: (_) => [
            if (!active) PopupMenuItem(value: 'active', child: Row(children: [const Icon(Icons.check_circle_outline_rounded, size: 20), const SizedBox(width: 10), Text(tr('Set as active'))])),
            PopupMenuItem(value: 'rename', child: Row(children: [const Icon(Icons.edit_outlined, size: 20), const SizedBox(width: 10), Text(tr('Rename'))])),
            PopupMenuItem(value: 'unpair', child: Row(children: [const Icon(Icons.link_off_rounded, size: 20, color: kDangerRed), const SizedBox(width: 10), Text(tr('Unpair'), style: const TextStyle(color: kDangerRed))])),
          ],
        ),
      ]),
    );
  }

  Future<void> _setActive(BuildContext context, WidgetRef ref) async {
    final ws = ref.read(webSocketServiceProvider);
    try {
      if (ws.deviceId != device.id) ws.disconnect();
      await ws.connect(device.id);
      await (await SharedPreferences.getInstance()).setInt('paired_device_id', device.id);
      ref.read(pcStatusProvider.notifier).refresh();
      ref.read(deviceViewModelProvider.notifier).refresh(); // redraws the list with the new Active badge
      if (context.mounted) showStatusSnackBar(context, trf('{n} is now the PC this phone controls.', {'n': name}));
    } catch (_) {
      if (context.mounted) showStatusSnackBar(context, tr('Could not connect to that PC. Check your internet and try again.'), kind: StatusKind.failed);
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController(text: name);
    final picked = await showGlassSheet<String>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr('Rename PC'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(ctx))),
        const SizedBox(height: 4),
        Text(trf('Shown on this phone instead of "{n}". Leave it empty to use the PC\'s own name.', {'n': device.deviceName}), style: TextStyle(fontSize: 13, color: NeuroColors.muted(ctx))),
        const SizedBox(height: 14),
        GlassField(label: 'Name', controller: controller, capitalization: TextCapitalization.words, maxLength: 40),
        const SizedBox(height: 10),
        GradientPillButton(label: 'Save', expand: true, onTap: () => Navigator.of(ctx).pop(controller.text)),
      ]),
    );
    if (picked == null) return;
    await ref.read(deviceNamesProvider.notifier).rename(device.id, picked);
    if (context.mounted) showStatusSnackBar(context, tr('Name saved.'));
  }

  Future<void> _unpair(BuildContext context, WidgetRef ref) async {
    final ok = await confirmAction(
      context,
      title: trf('Unpair {n}?', {'n': name}),
      message: 'This PC will be disconnected and can no longer be controlled from NeuroDesk. Any tasks waiting for it are cancelled. To use it again, pair it with a new QR code.',
      confirmLabel: 'Unpair',
      icon: Icons.link_off_rounded,
    );
    if (!ok) return;
    final ws = ref.read(webSocketServiceProvider);
    final error = await ref.read(deviceViewModelProvider.notifier).removeDevice(device.id);
    if (error == null && ws.deviceId == device.id) ws.disconnect();
    if (error == null) await ref.read(deviceNamesProvider.notifier).rename(device.id, '');
    if (context.mounted) showStatusSnackBar(context, error ?? trf('{n} was unpaired.', {'n': name}), kind: error == null ? StatusKind.success : StatusKind.failed);
  }
}

/// "Today 14:05", "Yesterday 09:30" or "3 Oct, 18:20" in the phone's time (the server sends UTC).
String _lastActive(String raw) {
  final d = DateTime.tryParse(raw.isEmpty ? '' : (raw.endsWith('Z') ? raw : '${raw}Z'))?.toLocal();
  if (d == null) return tr('unknown');
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  final time = DateFormat('HH:mm').format(d);
  if (days == 0) return trf('today {t}', {'t': time});
  if (days == 1) return trf('yesterday {t}', {'t': time});
  return DateFormat('d MMM, HH:mm').format(d);
}
