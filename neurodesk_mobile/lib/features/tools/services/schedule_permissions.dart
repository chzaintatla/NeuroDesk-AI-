import 'package:flutter/material.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';

const _riskLabel = {'safe': 'Low risk', 'sensitive': 'Changes things', 'dangerous': 'High risk', 'critical': 'Critical'};

Color _riskColor(String risk) => switch (risk) {
      'critical' => const Color(0xFFEF4444),
      'dangerous' => const Color(0xFFF97316),
      'sensitive' => const Color(0xFFF59E0B),
      _ => const Color(0xFF10B981),
    };

/// A schedule runs while nobody is at the phone, so the permissions it needs are asked for now, once, before it is saved.
/// The server works out what the task would touch; this shows it and returns the categories the user approved (to be sent as `grants`),
/// an empty list when nothing needs asking, or null when the user cancels. When the server cannot analyse it (offline, no AI) the
/// schedule is saved as before and asks when it runs.
Future<List<String>?> approveScheduleNeeds(BuildContext context, {required int deviceId, String command = '', String? actionId, Map<String, String> params = const {}}) async {
  Map<String, dynamic> analysis;
  try {
    final r = await apiClient.post('/schedules/preview', body: {'device_id': deviceId, 'command': command, 'action_id': actionId, 'params': params});
    analysis = Map<String, dynamic>.from(r.data as Map);
  } catch (_) {
    return const [];
  }
  final needs = [for (final n in (analysis['needs'] as List? ?? const [])) Map<String, dynamic>.from(n as Map)];
  final blocked = [for (final n in (analysis['blocked'] as List? ?? const [])) Map<String, dynamic>.from(n as Map)];
  final note = analysis['note'] as String?;
  if (needs.isEmpty && blocked.isEmpty && note == null) return const [];
  if (!context.mounted) return null;

  final ok = await AppSheet.show<bool>(
    context,
    builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr(needs.isEmpty ? 'Before you save' : 'This schedule needs your permission'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
      const SizedBox(height: 6),
      if (needs.isNotEmpty) Text(tr('It will run by itself, so allow these now. You are not asked again when it runs.'), style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textLight)),
      for (final n in needs) ...[
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: Text(tr('${n['label']}'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textDark))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: _riskColor('${n['risk']}').withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
            child: Text(tr(_riskLabel['${n['risk']}'] ?? 'Changes things'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _riskColor('${n['risk']}'))),
          ),
        ]),
        for (final a in (n['actions'] as List? ?? const [])) Padding(padding: const EdgeInsets.only(top: 3), child: Text('• $a', style: TextStyle(fontSize: 13.5, color: AppTheme.textLight))),
      ],
      for (final b in blocked) ...[
        const SizedBox(height: 14),
        Text(tr('${b['label']}'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFFEF4444))),
        Text(tr('You set this to "Never allow", so these will not run until you change it in Privacy settings:'), style: TextStyle(fontSize: 13, height: 1.4, color: AppTheme.textLight)),
        for (final a in (b['actions'] as List? ?? const [])) Padding(padding: const EdgeInsets.only(top: 3), child: Text('• $a', style: TextStyle(fontSize: 13.5, color: AppTheme.textLight))),
      ],
      if (note != null) ...[const SizedBox(height: 12), Text(tr(note), style: TextStyle(fontSize: 13, height: 1.4, color: AppTheme.textLight))],
      const SizedBox(height: 20),
      SizedBox(
        height: 52,
        child: ElevatedButton(
          key: const ValueKey('schedule_allow'),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(tr(needs.isEmpty ? 'Save anyway' : 'Allow and save'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        ),
      ),
      const SizedBox(height: 8),
      TextButton(key: const ValueKey('schedule_cancel'), onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr('Cancel'))),
    ]),
  );
  if (ok != true) return null;
  return [for (final n in needs) '${n['category']}'];
}
