import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/history/views/history_screen.dart' show statusLook;

/// Everything about one task, from the server: what was asked, when, how it ended, and the PC's answer.
class TaskDetailScreen extends StatefulWidget {
  final CommandModel command;
  const TaskDetailScreen({super.key, required this.command});

  @override
  State<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends State<TaskDetailScreen> {
  late Future<Map<String, dynamic>> _result = _load();
  String _output = '';

  Future<Map<String, dynamic>> _load() async {
    final r = await apiClient.get('/commands/${widget.command.id}/result');
    return Map<String, dynamic>.from(r.data as Map);
  }

  String _clean(String s) {
    final cut = s.indexOf('At line:');
    return (cut > 0 ? s.substring(0, cut) : s).trim();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.command;
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: Text('Task #${c.id.toString().padLeft(3, '0')}'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Copy task and result',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: '${c.command}\n\n$_output'.trim()));
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
            },
          ),
        ],
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _result,
        builder: (context, snap) {
          final data = snap.data;
          final status = (data?['status'] as String?) ?? c.status;
          _output = _clean((data?['output'] as String?) ?? c.result ?? '');
          final look = statusLook(status);
          final loading = snap.connectionState != ConnectionState.done;
          final started = DateTime.tryParse(c.createdAt.endsWith('Z') ? c.createdAt : '${c.createdAt}Z')?.toLocal();

          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              FadeSlideIn.stagger(
                index: 0,
                child: _Card(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: look.color.withOpacity(0.12), shape: BoxShape.circle),
                      child: Icon(look.icon, color: look.color, size: 30),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SelectableText(c.command, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppTheme.textDark, height: 1.3)),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(color: look.color.withOpacity(0.12), borderRadius: BorderRadius.circular(20)),
                          child: Text(look.label, style: TextStyle(color: look.color, fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              FadeSlideIn.stagger(
                index: 1,
                child: _Card(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    _Row('Task number', '#${c.id}'),
                    const Divider(height: 1, color: Color(0xFFE2E8F0)),
                    _Row('Sent', started == null ? 'Unknown' : '${DateFormat('d MMM yyyy').format(started)} · ${c.formattedTime}'),
                    const Divider(height: 1, color: Color(0xFFE2E8F0)),
                    _Row('Status', look.label),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              FadeSlideIn.stagger(
                index: 2,
                child: _Card(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Result', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 12),
                    if (loading)
                      const LinearProgressIndicator()
                    else if (snap.hasError && _output.isEmpty)
                      Row(children: [
                        const Expanded(child: Text('Could not load the result.', style: TextStyle(color: AppTheme.textLight))),
                        TextButton(onPressed: () => setState(() => _result = _load()), child: const Text('Retry')),
                      ])
                    else
                      SelectableText(
                        _output.isEmpty ? (look.label == 'Completed' ? 'The task finished. It did not return any text.' : 'No result yet.') : _output,
                        style: TextStyle(fontSize: 15, height: 1.5, color: look.color == Colors.red ? Colors.red : AppTheme.textDark),
                      ),
                  ]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const _Card({required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE2E8F0)),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: child,
      );
}

class _Row extends StatelessWidget {
  final String label;
  final String value;
  const _Row(this.label, this.value);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Text(label, style: const TextStyle(fontSize: 15, color: AppTheme.textDark, fontWeight: FontWeight.w500)),
          const SizedBox(width: 12),
          Expanded(child: Text(value, textAlign: TextAlign.right, style: const TextStyle(fontSize: 15, color: AppTheme.textLight))),
        ]),
      );
}
