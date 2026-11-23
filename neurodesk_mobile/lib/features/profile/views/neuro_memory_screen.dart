import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart' show SubScreen;
import 'package:neurodesk/features/profile/views/defaults_screen.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;
import 'package:neurodesk/core/i18n.dart';

/// What NeuroDesk remembers: notes the user wrote for it (the AI reads them when it plans a task), habits it
/// learned from tasks that worked, and the choices it no longer asks about.
class NeuroMemoryScreen extends StatelessWidget {
  const NeuroMemoryScreen({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: SubScreen(
          title: tr('Neuro Memory'),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Container(
                height: 46,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(16)),
                child: TabBar(
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(12)),
                  labelColor: Colors.white,
                  unselectedLabelColor: AppTheme.textLight,
                  labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  unselectedLabelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  splashBorderRadius: BorderRadius.circular(12),
                  tabs: [Tab(text: tr('Notes')), Tab(text: tr('Habits')), Tab(text: tr('Choices'))],
                ),
              ),
            ),
            const Expanded(child: TabBarView(children: [_Notes(), _Habits(), _Choices()])),
          ]),
        ),
      );
}

Widget _empty(String text) => Padding(padding: const EdgeInsets.all(30), child: Center(child: Text(tr(text), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight))));

Widget _failed(String error, VoidCallback retry) => Padding(
      padding: const EdgeInsets.all(24),
      child: Column(children: [
        Text(tr(error), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
        TextButton(onPressed: retry, child: Text(tr('Try again'))),
      ]),
    );

// ------------------------------------------------------------------ notes

class _Notes extends StatefulWidget {
  const _Notes();

  @override
  State<_Notes> createState() => _NotesState();
}

class _NotesState extends State<_Notes> {
  final _text = TextEditingController();
  final _query = TextEditingController();
  List<Map<String, dynamic>>? _notes;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final q = _query.text.trim();
      final r = await apiClient.get(q.isEmpty ? '/memory/' : '/memory/search?query=${Uri.encodeQueryComponent(q)}');
      final data = r.data;
      final list = (data is Map ? data['results'] as List : data as List).cast<Map<String, dynamic>>();
      if (mounted) setState(() { _notes = list; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    }
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    setState(() => _saving = true);
    try {
      await apiClient.post('/memory/store', body: {'content': text});
      _text.clear();
      if (mounted) FocusScope.of(context).unfocus();
      await _load();
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(int id) async {
    try {
      await apiClient.delete('/memory/$id');
      await _load();
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    }
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          children: [
            Text(tr('Facts NeuroDesk should know, like where your projects are or which account to use. The assistant reads them when it plans a task.'),
                style: TextStyle(color: AppTheme.textLight, height: 1.4)),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              maxLength: 500,
              minLines: 1,
              maxLines: 4,
              style: TextStyle(color: AppTheme.textDark),
              decoration: InputDecoration(
                counterText: '',
                hintText: tr(r'e.g. My FYP project is in F:\Fyp'),
                suffixIcon: _saving
                    ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                    : IconButton(icon: const Icon(Icons.add_circle), color: accentOf(context), tooltip: tr('Save note'), onPressed: _add),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _query,
              onChanged: (_) => _load(),
              style: TextStyle(color: AppTheme.textDark),
              decoration: InputDecoration(prefixIcon: const Icon(Icons.search_rounded), hintText: tr('Search notes')),
            ),
            const SizedBox(height: 16),
            if (_error != null) _failed(_error!, _load),
            if (_notes == null && _error == null) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            if (_notes != null && _notes!.isEmpty) _empty(_query.text.isEmpty ? 'No notes yet. Add one above.' : 'No notes match.'),
            for (final n in _notes ?? const <Map<String, dynamic>>[])
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SoftCard(
                  padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
                  child: Row(children: [
                    Icon(Icons.sticky_note_2_outlined, color: accentOf(context)),
                    const SizedBox(width: 12),
                    Expanded(child: Text('${n['content'] ?? ''}', style: TextStyle(color: AppTheme.textDark, fontSize: 15))),
                    IconButton(
                      tooltip: tr('Delete'),
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: () async {
                        final ok = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
                            title: Text(tr('Delete this note?')),
                            content: Text('${n['content'] ?? ''}'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
                              TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'), style: TextStyle(color: Colors.red))),
                            ],
                          ),
                        );
                        if (ok == true) _delete(n['id'] as int);
                      },
                    ),
                  ]),
                ),
              ),
          ],
        ),
      );
}

// ------------------------------------------------------------------ habits

class _Habits extends ConsumerStatefulWidget {
  const _Habits();

  @override
  ConsumerState<_Habits> createState() => _HabitsState();
}

class _HabitsState extends ConsumerState<_Habits> {
  List<Map<String, dynamic>>? _habits;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await apiClient.get('/habits/');
      if (mounted) setState(() { _habits = (r.data as List).cast<Map<String, dynamic>>(); _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = errorMessageOf(e));
    }
  }

  Future<void> _run(String habit) async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getInt('paired_device_id');
    if (!mounted) return;
    if (deviceId == null) return showStatusSnackBar(context, tr('Pair your PC first.'), kind: StatusKind.failed);
    final ok = await ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, habit);
    if (mounted) showStatusSnackBar(context, ok ? 'Sent to your PC.' : 'Could not send it. Try again.', kind: ok ? StatusKind.success : StatusKind.failed);
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          children: [
            Text(tr('Requests you make often. NeuroDesk learns these as tasks succeed.'), style: TextStyle(color: AppTheme.textLight, height: 1.4)),
            const SizedBox(height: 12),
            if (_error != null) _failed(_error!, _load),
            if (_habits == null && _error == null) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            if (_habits != null && _habits!.isEmpty) _empty('No habits yet. Run a few tasks and the ones that work show up here.'),
            for (final h in _habits ?? const <Map<String, dynamic>>[])
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SoftCard(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  child: Row(children: [
                    Icon(Icons.repeat, color: accentOf(context)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${h['habit']}', style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
                        Text(trf('Used {n} times', {'n': '${h['frequency']}'}), style: TextStyle(fontSize: 12.5, color: AppTheme.textLight)),
                      ]),
                    ),
                    TextButton.icon(onPressed: () => _run('${h['habit']}'), icon: const Icon(Icons.play_arrow, size: 18), label: Text(tr('Run'))),
                  ]),
                ),
              ),
          ],
        ),
      );
}

// ------------------------------------------------------------------ choices it remembers

class _Choices extends StatelessWidget {
  const _Choices();

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        children: [
          Text(tr('Your default browser, browser profiles and PC. Saying "always ..." when NeuroDesk asks also saves one.'),
              style: TextStyle(color: AppTheme.textLight, height: 1.4)),
          const SizedBox(height: 14),
          SoftCard(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DefaultsScreen())),
            child: Row(children: [
              Icon(Icons.tune, color: accentOf(context)),
              const SizedBox(width: 14),
              Expanded(child: Text(tr('View and change your defaults'), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))),
              Icon(Icons.chevron_right, color: AppTheme.textLight),
            ]),
          ),
        ],
      );
}
