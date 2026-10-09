import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/animations.dart';
import '../../../core/network/api_client.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';

/// "Smart Habits": the commands you use most, learned automatically from tasks that succeeded.
/// One click runs a habit again.
class HabitsScreen extends StatefulWidget {
  const HabitsScreen({super.key});

  @override
  State<HabitsScreen> createState() => _HabitsScreenState();
}

class _HabitsScreenState extends State<HabitsScreen> {
  List<Map<String, dynamic>> _habits = [];
  bool _loading = true;
  String? _error;
  int? _runningIndex;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await apiClient.get('/habits/').timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) throw Exception('status ${res.statusCode}');
      setState(() {
        _habits = (jsonDecode(res.body) as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (_) {
      setState(() {
        _error = 'Could not load your habits. Check your internet connection.';
        _loading = false;
      });
    }
  }

  Future<void> _run(int index) async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('device_id');
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, 'This PC is not registered yet. Open the Connection screen first.', kind: StatusKind.failed);
      return;
    }
    setState(() => _runningIndex = index);
    try {
      final res = await apiClient.post('/commands/send', body: {'command': _habits[index]['habit'], 'device_id': deviceId, 'source': 'desktop'});
      if (!mounted) return;
      if (res.statusCode == 200) {
        showStatusSnackBar(context, 'Sent. Track it in Task History.');
      } else {
        final detail = (jsonDecode(res.body) as Map)['detail'];
        showStatusSnackBar(context, detail is String ? detail : 'Could not run that habit', kind: StatusKind.failed);
      }
    } catch (_) {
      if (mounted) showStatusSnackBar(context, 'Could not reach the server. Try again.', kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _runningIndex = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          FadeSlideIn(
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(14)),
                child: const Icon(Icons.auto_awesome, color: AppTheme.primaryBlue, size: 28),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('Smart Habits'), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                  SizedBox(height: 4),
                  Text(tr('Your most-used commands. NeuroDesk learns them as tasks succeed.'), style: TextStyle(color: AppTheme.textLight)),
                ]),
              ),
              IconButton(tooltip: tr('Refresh'), onPressed: _load, icon: const Icon(Icons.refresh)),
            ]),
          ),
          const SizedBox(height: 24),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.textLight)))
                    : _habits.isEmpty
                        ? Center(
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.auto_awesome_outlined, size: 56, color: AppTheme.borderGrey),
                              SizedBox(height: 12),
                              Text(tr('No habits yet'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                              SizedBox(height: 4),
                              Text(tr('Run a few tasks from the chat. The ones that succeed will show up here.'), style: TextStyle(color: AppTheme.textLight)),
                            ]),
                          )
                        : ListView.separated(
                            itemCount: _habits.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 10),
                            itemBuilder: (context, i) {
                              final h = _habits[i];
                              return FadeSlideIn.stagger(
                                index: i,
                                child: HoverLift(
                                  lift: 2,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                                    decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppTheme.borderGrey)),
                                    child: Row(children: [
                                      Container(
                                        width: 40,
                                        height: 40,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(color: AppTheme.secondaryBlue, borderRadius: BorderRadius.circular(10)),
                                        child: Text('${h['frequency']}×', style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.primaryBlue)),
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(child: Text(h['habit'] as String, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                                      _runningIndex == i
                                          ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                                          : ElevatedButton.icon(
                                              onPressed: _runningIndex != null ? null : () => _run(i),
                                              icon: const Icon(Icons.play_arrow_rounded, size: 20),
                                              label: Text(tr('Run again')),
                                            ),
                                    ]),
                                  ),
                                ),
                              );
                            },
                          ),
          ),
        ]),
      ),
    );
  }
}
