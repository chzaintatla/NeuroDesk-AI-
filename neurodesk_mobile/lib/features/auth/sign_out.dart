import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/auth/viewmodels/auth_viewmodel.dart';
import 'package:neurodesk/features/auth/views/login_screen.dart';
import 'package:neurodesk/features/profile/profile_local.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/premium/premium_service.dart';

/// Asks first, then signs out, forgets the pairing and the local profile, and returns to sign-in.
Future<void> confirmSignOut(BuildContext context, WidgetRef ref) async {
  final confirm = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
      title: Text(tr('Sign out')),
      content: Text(tr('Are you sure you want to sign out?')),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'), style: TextStyle(color: AppTheme.textLight))),
        ElevatedButton(onPressed: () => Navigator.of(ctx).pop(true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: Text(tr('Sign out'))),
      ],
    ),
  );
  if (confirm != true) return;
  await ref.read(authViewModelProvider.notifier).logout();
  await ref.read(localProfileProvider.notifier).clear();
  await ref.read(premiumProvider.notifier).clear();
  // Clear pairing so the next sign-in scans the QR code again
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('paired_device_id');
  if (context.mounted) Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
}
