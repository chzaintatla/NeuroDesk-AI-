import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/auth/widgets/auth_widgets.dart' show GradientButton;
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// "Create Custom Task": describe a job once, then run it now, at a set time, or on a repeating schedule.
class CreateTaskScreen extends StatefulWidget {
  const CreateTaskScreen({super.key});

  @override
  State<CreateTaskScreen> createState() => _CreateTaskScreenState();
}

enum _Frequency { daily, weekly }

class _CreateTaskScreenState extends State<CreateTaskScreen> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _instructions = TextEditingController();

  bool _recurring = false;
  bool _later = false; // one-time: wait for a chosen moment instead of running right away
  bool _background = false;
  _Frequency _frequency = _Frequency.daily;
  final Set<int> _days = {0, 1, 2, 3, 4};
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  DateTime _date = DateTime.now().add(const Duration(days: 1));
  bool _saving = false;
  String? _nameError;
  String? _instructionsError;

  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _instructions.dispose();
    super.dispose();
  }

  /// What is actually sent to the PC's AI planner.
  String get _commandText {
    final i = _instructions.text.trim();
    if (i.isNotEmpty) return i;
    final d = _description.text.trim();
    return d.isNotEmpty ? d : _name.text.trim();
  }

  String _hhmm() => '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: _time);
    if (t != null) setState(() => _time = t);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
    if (d != null) setState(() => _date = d);
  }

  Future<void> _create() async {
    setState(() {
      _nameError = _name.text.trim().isEmpty ? 'Give your task a name' : null;
      _instructionsError = _commandText.isEmpty ? 'Tell the AI what to do' : null;
    });
    if (_nameError != null || _instructionsError != null) return;
    if (_recurring && _frequency == _Frequency.weekly && _days.isEmpty) {
      showStatusSnackBar(context, tr('Pick at least one day.'), kind: StatusKind.failed);
      return;
    }
    final deviceId = await pairedDeviceId();
    if (!mounted) return;
    if (deviceId == null) {
      showStatusSnackBar(context, tr('Pair your PC first (Home > Scan QR).'), kind: StatusKind.failed);
      return;
    }

    setState(() => _saving = true);
    try {
      final scheduled = _recurring || _later;
      if (scheduled) {
        final kind = _recurring ? (_frequency == _Frequency.daily ? 'daily' : 'weekly') : 'once';
        await apiClient.post('/schedules/', body: {
          'device_id': deviceId,
          'name': _name.text.trim(),
          'command': _commandText,
          'action_id': null,
          'params': <String, String>{},
          'kind': kind,
          'time': _hhmm(),
          if (kind == 'once') 'date': DateFormat('yyyy-MM-dd').format(_date),
          if (kind == 'weekly') 'days': _days.toList()..sort(),
          // "09:00" means 9 AM where the user is
          'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
        });
        if (!mounted) return;
        showStatusSnackBar(context, _recurring ? 'Scheduled. It will run by itself.' : 'Scheduled for ${DateFormat('d MMM').format(_date)} at ${_time.format(context)}.');
        Navigator.of(context).pop();
      } else {
        if (_background) {
          // still saved in the open chat (or a new one), just without taking the user there
          final conversationId = await ProviderScope.containerOf(context, listen: false).read(conversationControllerProvider.notifier).ensureActive();
          await apiClient.post('/commands/send', body: {'command': _commandText, 'device_id': deviceId, 'source': 'mobile', 'conversation_id': conversationId});
          if (!mounted) return;
          showStatusSnackBar(context, tr('Running in the background. You will get a notification when it finishes.'));
          Navigator.of(context).pop();
        } else {
          await runCommandInChat(context, _commandText);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 16, 4),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
                  Text(tr('Create Custom Task'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
                ]),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 10, 22, 16),
                  children: staggerList([
                    _label('Task Name'),
                    _field(_name, 'e.g. Daily Report Generator', error: _nameError, onChanged: (_) => setState(() => _nameError = null)),
                    const SizedBox(height: 18),
                    _label('Description'),
                    _field(_description, 'Describe what you want the AI to do...', lines: 3),
                    const SizedBox(height: 18),
                    _label('Task Type'),
                    Row(children: [
                      Expanded(child: _typeButton('One-time', Icons.check_circle, !_recurring, () => setState(() => _recurring = false))),
                      const SizedBox(width: 12),
                      Expanded(child: _typeButton('Recurring', Icons.sync, _recurring, () => setState(() => _recurring = true))),
                    ]),
                    AnimatedSize(
                      duration: kAnimMedium,
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: _recurring ? _recurringOptions() : _oneTimeOptions(),
                    ),
                    const SizedBox(height: 18),
                    _label('Instructions'),
                    _field(_instructions, 'Step by step instructions...', lines: 4, error: _instructionsError, onChanged: (_) => setState(() => _instructionsError = null)),
                    const SizedBox(height: 14),
                    SoftCard(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(tr('Run in background'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
                            Text(tr(_recurring || _later ? 'Scheduled tasks always run in the background' : 'Skip the progress screen; get a notification instead'), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                          ]),
                        ),
                        Switch(value: _recurring || _later ? true : _background, onChanged: _recurring || _later ? null : (v) => setState(() => _background = v)),
                      ]),
                    ),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 16),
                child: GradientButton(label: tr('Create Task'), loading: _saving, onPressed: _create),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _oneTimeOptions() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: _chip('Run now', !_later, () => setState(() => _later = false))),
          const SizedBox(width: 10),
          Expanded(child: _chip('At a set time', _later, () => setState(() => _later = true))),
        ]),
        if (_later) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: _pickerTile(Icons.event, DateFormat('EEE, d MMM').format(_date), _pickDate)),
            const SizedBox(width: 10),
            Expanded(child: _pickerTile(Icons.schedule, _time.format(context), _pickTime)),
          ]),
        ],
      ]),
    );
  }

  Widget _recurringOptions() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: _chip('Every day', _frequency == _Frequency.daily, () => setState(() => _frequency = _Frequency.daily))),
          const SizedBox(width: 10),
          Expanded(child: _chip('Certain days', _frequency == _Frequency.weekly, () => setState(() => _frequency = _Frequency.weekly))),
        ]),
        if (_frequency == _Frequency.weekly) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var d = 0; d < 7; d++)
              FilterChip(
                label: Text(tr(_dayNames[d])),
                selected: _days.contains(d),
                showCheckmark: false,
                selectedColor: AppTheme.primaryBlue.withValues(alpha: 0.2),
                onSelected: (v) => setState(() => v ? _days.add(d) : _days.remove(d)),
              ),
          ]),
        ],
        const SizedBox(height: 10),
        _pickerTile(Icons.schedule, 'Every ${_frequency == _Frequency.daily ? 'day' : 'selected day'} at ${_time.format(context)}', _pickTime),
      ]),
    );
  }

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(tr(t), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppTheme.textDark)));

  Widget _field(TextEditingController c, String hint, {int lines = 1, String? error, ValueChanged<String>? onChanged}) {
    final dark = isDark(context);
    return TextField(
      controller: c,
      minLines: lines,
      maxLines: lines == 1 ? 1 : lines + 3,
      onChanged: onChanged,
      textCapitalization: TextCapitalization.sentences,
      style: TextStyle(color: AppTheme.textDark, fontSize: 15.5),
      decoration: InputDecoration(
        hintText: hint,
        errorText: error,
        fillColor: dark ? const Color(0xFF14123A) : Colors.white.withValues(alpha: 0.85),
      ),
    );
  }

  Widget _typeButton(String text, IconData icon, bool selected, VoidCallback onTap) {
    final accent = accentOf(context);
    return PressScale(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: kAnimFast,
          height: 54,
          decoration: BoxDecoration(
            color: selected ? AppTheme.primaryBlue.withValues(alpha: 0.1) : AppTheme.surface.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected ? AppTheme.primaryBlue : AppTheme.border, width: selected ? 2 : 1),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked, size: 22, color: selected ? accent : AppTheme.textLight),
            const SizedBox(width: 8),
            Text(tr(text), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: selected ? accent : AppTheme.textDark)),
          ]),
        ),
      ),
    );
  }

  Widget _chip(String text, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: kAnimFast,
        padding: const EdgeInsets.symmetric(vertical: 11),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppTheme.primaryBlue.withValues(alpha: 0.14) : AppTheme.fill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? AppTheme.primaryBlue : Colors.transparent),
        ),
        child: Text(tr(text), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: selected ? accentOf(context) : AppTheme.textLight)),
      ),
    );
  }

  Widget _pickerTile(IconData icon, String text, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(color: AppTheme.surface.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.border)),
        child: Row(children: [
          Icon(icon, size: 20, color: accentOf(context)),
          const SizedBox(width: 10),
          Expanded(child: Text(tr(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
        ]),
      ),
    );
  }
}
