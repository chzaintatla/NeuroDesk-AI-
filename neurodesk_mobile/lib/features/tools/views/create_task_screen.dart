import 'package:flutter/material.dart';
import 'package:neurodesk/features/tools/services/schedule_permissions.dart';
import 'package:intl/intl.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/core/i18n.dart';

/// "Create Custom Task": describe a job once, then run it now, at a set time, or on a repeating schedule.
class CreateTaskScreen extends StatefulWidget {
  const CreateTaskScreen({super.key});

  @override
  State<CreateTaskScreen> createState() => _CreateTaskScreenState();
}

enum _Frequency { daily, weekdays, custom }

class _CreateTaskScreenState extends State<CreateTaskScreen> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final List<TextEditingController> _steps = [TextEditingController()];

  bool _recurring = false;
  bool _later = false; // one-time: wait for a chosen moment instead of running right away
  bool _background = false;
  _Frequency _frequency = _Frequency.daily;
  final Set<int> _days = {0, 1, 2, 3, 4};
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  DateTime _date = DateTime.now().add(const Duration(days: 1));
  bool _saving = false;
  bool _done = false;

  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  void initState() {
    super.initState();
    _name.addListener(_refresh);
    _description.addListener(_refresh);
    _steps.first.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    for (final s in _steps) {
      s.dispose();
    }
    super.dispose();
  }

  List<String> get _stepTexts => [for (final s in _steps) if (s.text.trim().isNotEmpty) s.text.trim()];

  /// What is actually sent to the PC's AI planner.
  String get _commandText {
    final steps = _stepTexts;
    if (steps.length == 1) return steps.first;
    if (steps.isNotEmpty) return [for (final (i, s) in steps.indexed) '${i + 1}. $s'].join('\n');
    final d = _description.text.trim();
    return d.isNotEmpty ? d : _name.text.trim();
  }

  bool get _ready => _name.text.trim().isNotEmpty && _commandText.isNotEmpty;

  Set<int> get _effectiveDays => switch (_frequency) {
        _Frequency.daily => {0, 1, 2, 3, 4, 5, 6},
        _Frequency.weekdays => {0, 1, 2, 3, 4},
        _Frequency.custom => _days,
      };

  String _hhmm() => '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: _time);
    if (t != null) setState(() => _time = t);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
    if (d != null) setState(() => _date = d);
  }

  void _addStep() {
    final c = TextEditingController()..addListener(_refresh);
    setState(() => _steps.add(c));
  }

  void _removeStep(int i) {
    if (_steps.length == 1) {
      _steps.first.clear();
      return;
    }
    final c = _steps.removeAt(i);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => c.dispose());
  }

  Future<void> _create() async {
    if (!_ready) return;
    if (_recurring && _effectiveDays.isEmpty) {
      showActionResult(context, tr('Pick at least one day.'), ok: false);
      return;
    }
    final deviceId = await pairedDeviceId();
    if (!mounted) return;
    if (deviceId == null) {
      showActionResult(context, tr('Pair your PC first (Home > Scan QR).'), ok: false);
      return;
    }

    // a schedule runs while nobody is at the phone: its permissions are asked for now, once
    List<String> grants = const [];
    if (_recurring || _later) {
      final asked = await approveScheduleNeeds(context, deviceId: deviceId, command: _commandText);
      if (asked == null || !mounted) return; // cancelled: nothing is saved
      grants = asked;
    }
    setState(() => _saving = true);
    try {
      final scheduled = _recurring || _later;
      if (scheduled) {
        final days = _effectiveDays.toList()..sort();
        final kind = _recurring ? (days.length == 7 ? 'daily' : 'weekly') : 'once';
        await apiClient.post('/schedules/', body: {
          'grants': grants,
          'device_id': deviceId,
          'name': _name.text.trim(),
          'command': _commandText,
          'action_id': null,
          'params': <String, String>{},
          'kind': kind,
          'time': _hhmm(),
          if (kind == 'once') 'date': DateFormat('yyyy-MM-dd').format(_date),
          if (kind == 'weekly') 'days': days,
          // "09:00" means 9 AM where the user is
          'tz_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
        });
        if (!mounted) return;
        await _success(_recurring ? tr('Scheduled. It will run by itself.') : trf('Scheduled for {d} at {t}.', {'d': DateFormat('d MMM').format(_date), 't': _time.format(context)}));
      } else {
        if (_background) {
          // still saved in the open chat (or a new one), just without taking the user there
          final conversationId = await ProviderScope.containerOf(context, listen: false).read(conversationControllerProvider.notifier).ensureActive();
          await apiClient.post('/commands/send', body: {'command': _commandText, 'device_id': deviceId, 'source': 'mobile', 'conversation_id': conversationId});
          if (!mounted) return;
          await _success(tr('Running in the background. You will get a notification when it finishes.'));
        } else {
          await runCommandInChat(context, _commandText);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showActionResult(context, errorMessageOf(e), ok: false, retry: _create);
      }
    }
  }

  /// Checkmark on the button for a moment, then back.
  Future<void> _success(String message) async {
    setState(() {
      _saving = false;
      _done = true;
    });
    showActionResult(context, message);
    await Future.delayed(const Duration(milliseconds: 900));
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return NeuroScaffold(
      title: tr('Create Custom Task'),
      bottom: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: _done
            ? Container(
                height: 56,
                decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF34D399), Color(0xFF059669)]), borderRadius: BorderRadius.circular(28)),
                child: const Center(child: ScaleIn(child: Icon(Icons.check_rounded, color: Colors.white, size: 30))),
              )
            : GradientPillButton(expand: true, height: 56, label: 'Create task', icon: Icons.arrow_forward_rounded, loading: _saving, onTap: _ready ? _create : null),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        children: staggerList(step: const Duration(milliseconds: 40), [
          _label('Task name'),
          _GlassField(controller: _name, hint: 'e.g. Daily report generator', maxLength: 60),
          const SizedBox(height: 20),
          _label('Description'),
          _GlassField(controller: _description, hint: 'Describe what you want the AI to do...', lines: 3, maxLength: 300),
          const SizedBox(height: 20),
          _label('Task type'),
          SegmentedPill<bool>(options: const [(false, 'One-time'), (true, 'Recurring')], selected: _recurring, onChanged: (v) => setState(() => _recurring = v)),
          AnimatedSize(
            duration: kAnimMedium,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _recurring ? _recurringOptions() : _oneTimeOptions(),
          ),
          const SizedBox(height: 20),
          _label('Instructions', trailing: Text(tr('Steps run in order'), style: TextStyle(fontSize: 12, color: NeuroColors.muted(context)))),
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorderItem: (a, b) => setState(() => _steps.insert(b, _steps.removeAt(a))),
            children: [for (final (i, c) in _steps.indexed) _stepRow(i, c)],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: _addStep, icon: const Icon(Icons.add_rounded), label: Text(tr('Add step'))),
          ),
          const SizedBox(height: 8),
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
            child: Row(children: [
              const IconTile(icon: Icons.notifications_active_rounded, colors: NeuroColors.system, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('Run in background'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: NeuroColors.title(context))),
                  Text(tr(_recurring || _later ? 'Scheduled tasks always run in the background' : 'Skip the progress screen; get a notification instead'), style: TextStyle(fontSize: 12.5, color: NeuroColors.muted(context))),
                ]),
              ),
              Switch(value: _recurring || _later ? true : _background, onChanged: _recurring || _later ? null : (v) => setState(() => _background = v)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _stepRow(int i, TextEditingController c) => Padding(
        key: ObjectKey(c),
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 28,
            height: 28,
            margin: const EdgeInsets.only(top: 12, right: 10),
            alignment: Alignment.center,
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: kBrandGradient),
            child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
          ),
          Expanded(child: _GlassField(controller: c, hint: i == 0 ? 'e.g. Open Excel and the sales sheet' : 'Next step', lines: 1)),
          if (_steps.length > 1)
            IconButton(tooltip: tr('Remove step'), onPressed: () => _removeStep(i), icon: Icon(Icons.close_rounded, size: 20, color: NeuroColors.muted(context))),
          ReorderableDragStartListener(
            index: i,
            child: Padding(padding: const EdgeInsets.fromLTRB(4, 14, 0, 0), child: Icon(Icons.drag_indicator_rounded, color: NeuroColors.muted(context), semanticLabel: tr('Drag to reorder'))),
          ),
        ]),
      );

  Widget _oneTimeOptions() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SegmentedPill<bool>(options: const [(false, 'Run now'), (true, 'At a set time')], selected: _later, onChanged: (v) => setState(() => _later = v)),
        if (_later) ...[
          const SizedBox(height: 12),
          FadeSlideIn(
            offset: const Offset(0, 12),
            duration: kAnimFast,
            child: Row(children: [
              Expanded(child: _pickerTile(Icons.event_rounded, DateFormat('EEE, d MMM').format(_date), _pickDate)),
              const SizedBox(width: 12),
              Expanded(child: _pickerTile(Icons.schedule_rounded, _time.format(context), _pickTime)),
            ]),
          ),
        ],
      ]),
    );
  }

  Widget _recurringOptions() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: FadeSlideIn(
        offset: const Offset(0, 12),
        duration: kAnimFast,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            NeuroChip(label: 'Daily', selected: _frequency == _Frequency.daily, onTap: () => setState(() => _frequency = _Frequency.daily)),
            NeuroChip(label: 'Weekdays', selected: _frequency == _Frequency.weekdays, onTap: () => setState(() => _frequency = _Frequency.weekdays)),
            NeuroChip(label: 'Custom days', selected: _frequency == _Frequency.custom, onTap: () => setState(() => _frequency = _Frequency.custom)),
          ]),
          if (_frequency == _Frequency.custom) ...[
            const SizedBox(height: 12),
            Row(children: [
              for (var d = 0; d < 7; d++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: GestureDetector(
                      onTap: () => setState(() => _days.contains(d) ? _days.remove(d) : _days.add(d)),
                      child: AnimatedContainer(
                        duration: kAnimFast,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          gradient: _days.contains(d) ? kBrandGradient : null,
                          color: _days.contains(d) ? null : NeuroColors.glass(context),
                          borderRadius: BorderRadius.circular(12),
                          border: _days.contains(d) ? null : Border.all(color: NeuroColors.border(context)),
                        ),
                        child: Text(tr(_dayNames[d]), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _days.contains(d) ? Colors.white : NeuroColors.muted(context))),
                      ),
                    ),
                  ),
                ),
            ]),
          ],
          const SizedBox(height: 12),
          _pickerTile(Icons.schedule_rounded, trf('At {t}', {'t': _time.format(context)}), _pickTime),
        ]),
      ),
    );
  }

  Widget _label(String t, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Expanded(child: Text(tr(t), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: NeuroColors.title(context)))),
          ?trailing,
        ]),
      );

  Widget _pickerTile(IconData icon, String text, VoidCallback onTap) => GlassCard(
        onTap: onTap,
        radius: 16,
        blur: false,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Row(children: [
          Icon(icon, size: 20, color: NeuroColors.accent(context)),
          const SizedBox(width: 10),
          Expanded(child: Text(tr(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: NeuroColors.title(context)))),
          Icon(Icons.expand_more_rounded, size: 20, color: NeuroColors.muted(context)),
        ]),
      );
}

/// Glass text field: 16px radius, purple border with a soft glow when focused, character count below.
class _GlassField extends StatefulWidget {
  const _GlassField({required this.controller, required this.hint, this.lines = 1, this.maxLength});
  final TextEditingController controller;
  final String hint;
  final int lines;
  final int? maxLength;

  @override
  State<_GlassField> createState() => _GlassFieldState();
}

class _GlassFieldState extends State<_GlassField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = _focus.hasFocus;
    return AnimatedContainer(
      duration: kAnimFast,
      decoration: BoxDecoration(
        color: NeuroColors.glass(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: on ? const Color(0xFF7C3AED) : NeuroColors.border(context), width: on ? 1.5 : 1),
        boxShadow: on ? [BoxShadow(color: const Color(0xFF7C3AED).withValues(alpha: 0.18), blurRadius: 14, offset: const Offset(0, 4))] : null,
      ),
      child: TextField(
        controller: widget.controller,
        focusNode: _focus,
        minLines: widget.lines,
        maxLines: widget.lines == 1 ? 1 : widget.lines + 3,
        maxLength: widget.maxLength,
        textCapitalization: TextCapitalization.sentences,
        style: TextStyle(color: NeuroColors.body(context), fontSize: 15),
        decoration: InputDecoration(
          hintText: tr(widget.hint),
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.fromLTRB(14, 14, 14, widget.maxLength == null ? 14 : 4),
          counterStyle: TextStyle(fontSize: 11, color: NeuroColors.muted(context)),
        ),
      ),
    );
  }
}
