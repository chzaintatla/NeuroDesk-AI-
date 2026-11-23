import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/widgets/crown_icon.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/premium/paywall_screen.dart';
import 'package:neurodesk/features/premium/premium_service.dart';

/// Small gold "PRO" pill for the Home app bar. Zooms in and out; opens the paywall. Hidden for premium users.
class ProChip extends ConsumerWidget {
  const ProChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(premiumProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: ZoomPulse(
        amount: 0.08,
        child: GestureDetector(
          onTap: () => openPaywall(context),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFFFDE68A), kGold, kGoldDeep]),
              borderRadius: BorderRadius.circular(14),
              boxShadow: [BoxShadow(color: kGold.withValues(alpha: 0.4), blurRadius: 10)],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const CrownIcon(size: 16, color: Colors.black), // black on the gold chip: the gold crown vanished into it
              const SizedBox(width: 4),
              Text(tr('PRO'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: Colors.black, letterSpacing: 0.6)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The upgrade card on top of Settings: brand-gradient background (the bottom navigation's highlight), crown, title,
/// subtitle and a gold zooming Upgrade button, with a shimmer sweeping over the card. Hidden for premium users.
class ProCard extends ConsumerWidget {
  const ProCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(premiumProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: ShimmerSweep(
        radius: 22,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: const BoxDecoration(gradient: kBrandGradient),
          child: Row(children: [
            Container(
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(14)),
              child: const CrownIcon(size: 28),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(tr('NeuroDesk Pro'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white)),
                const SizedBox(height: 2),
                Text(tr('Unlock every feature for \$10 / month'), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, height: 1.25, color: Colors.white.withValues(alpha: 0.85))),
              ]),
            ),
            const SizedBox(width: 12),
            ZoomPulse(child: GoldButton(label: tr('Upgrade'), height: 36, onTap: () => openPaywall(context))),
          ]),
        ),
      ),
    );
  }
}
