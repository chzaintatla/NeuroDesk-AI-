import 'rating_and_legal.dart';
import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/config/app_config.dart';
import '../../../core/network/api_client.dart';

/// Opens a web address in the default browser.
Future<void> openUrl(String url) => Process.start('explorer.exe', [url]);

/// True when [latest] is a higher version than [current] ("1.2.0" > "1.1.9").
bool isNewer(String latest, String current) {
  List<int> parts(String v) => v.split(RegExp(r'[.+-]')).take(3).map((p) => int.tryParse(p) ?? 0).toList();
  final a = parts(latest), b = parts(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

class AboutScreen extends ConsumerStatefulWidget {
  const AboutScreen({super.key});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  bool _checking = false;
  String? _update; // what the last check found
  String? _downloadUrl;

  Future<void> _check() async {
    setState(() { _checking = true; _update = null; _downloadUrl = null; });
    try {
      final res = await apiClient.get('/app/version').timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final d = (jsonDecode(res.body) as Map)['desktop'] as Map;
      final latest = '${d['latest']}';
      if (isNewer(latest, AppConfig.appVersion)) {
        _downloadUrl = d['download_url'] as String?;
        _update = trf('Version {v} is available.', {'v': latest});
      } else {
        _update = tr('You have the latest version.');
      }
    } catch (e) {
      _update = trf('Could not check for updates: {e}', {'e': e});
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Container(
            width: responsive.isWeb ? 520 : double.infinity,
            padding: EdgeInsets.all(responsive.paddingMargin40),
            decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Image.asset('assets/images/applogo.png', width: 100, height: 100,
                  errorBuilder: (context, error, stackTrace) => const Icon(Icons.memory, size: 100, color: AppTheme.primaryBlue)),
              const SizedBox(height: 24),
              Text('NeuroDesk Ai Agent', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: AppTheme.textDark)),
              const SizedBox(height: 8),
              Text(trf('Version {v}', {'v': AppConfig.appVersion}), style: TextStyle(fontSize: 14, color: AppTheme.textLight, fontWeight: FontWeight.w600)),
              const SizedBox(height: 24),
              Text(tr('Control this PC from your phone in plain language: open apps, files and websites, run projects, send email, and see the result.'),
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppTheme.textLight, height: 1.5)),
              const SizedBox(height: 24),
              if (_update != null) ...[
                Text(_update!, textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w600)),
                if (_downloadUrl != null) ...[
                  const SizedBox(height: 8),
                  ElevatedButton.icon(onPressed: () => openUrl(_downloadUrl!), icon: const Icon(Icons.download, size: 18), label: Text(tr('Download the update'))),
                ],
                const SizedBox(height: 16),
              ],
              Divider(color: AppTheme.borderGrey),
              const SizedBox(height: 16),
              Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                TextButton.icon(onPressed: () => showRatingDialog(context), icon: const Icon(Icons.star_rounded, size: 18), label: Text(tr('Rate the app'))),
                TextButton.icon(onPressed: () => showRatingDialog(context), icon: const Icon(Icons.feedback_outlined, size: 18), label: Text(tr('Send feedback'))),
                TextButton.icon(onPressed: () => showLegalDialog(context, privacy: true), icon: const Icon(Icons.privacy_tip_outlined, size: 18), label: Text(tr('Privacy Policy'))),
                TextButton.icon(onPressed: () => showLegalDialog(context, privacy: false), icon: const Icon(Icons.description_outlined, size: 18), label: Text(tr('Terms of Service'))),
                TextButton.icon(onPressed: () => openUrl(AppConfig.projectUrl), icon: const Icon(Icons.code, size: 18), label: Text(tr('Project page'))),
                TextButton.icon(onPressed: () => openUrl('${AppConfig.backendUrl}/docs'), icon: const Icon(Icons.menu_book_outlined, size: 18), label: Text(tr('API documentation'))),
                TextButton.icon(onPressed: () => openUrl('${AppConfig.projectUrl}/issues'), icon: const Icon(Icons.bug_report_outlined, size: 18), label: Text(tr('Report a problem'))),
                Shimmer(active: _checking, child: TextButton.icon(
                  onPressed: _checking ? null : _check,
                  icon: _checking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.system_update_alt, size: 18),
                  label: Text(tr('Check for Updates')),
                )),
              ]),
              const SizedBox(height: 16),
              Text('© 2026 NeuroDesk Ai', style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
            ]),
          ),
        ),
      ),
    );
  }
}
