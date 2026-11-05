import 'package:neurodesk_desktop/core/widgets/shimmer_kit.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../core/i18n.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/network/api_client.dart';
import '../../chat/viewmodels/chat_viewmodel.dart';
import '../viewmodels/memory_viewmodel.dart';

/// What NeuroDesk remembers about the user: habits it learned, the defaults it uses, and notes the
/// user wrote for it (the AI planner reads the notes, so "my project is in F:\Fyp" is understood later).
class MemoryScreen extends ConsumerStatefulWidget {
  const MemoryScreen({super.key});

  @override
  ConsumerState<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends ConsumerState<MemoryScreen> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(screenWidth: MediaQuery.of(context).size.width, screenHeight: MediaQuery.of(context).size.height);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: EdgeInsets.all(responsive.paddingMargin30),
        child: Container(
          decoration: BoxDecoration(color: AppTheme.backgroundWhite, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.borderGrey)),
          child: Column(children: [
            TabBar(
              controller: _tabs,
              labelColor: AppTheme.accent,
              unselectedLabelColor: AppTheme.textLight,
              indicatorColor: AppTheme.accent,
              tabs: [Tab(text: tr('Habits')), Tab(text: tr('Preferences')), Tab(text: tr('Notes'))],
            ),
            Expanded(child: TabBarView(controller: _tabs, children: const [_HabitsTab(), _PreferencesTab(), _NotesTab()])),
          ]),
        ),
      ),
    );
  }
}

String? _detail(String body) {
  try {
    final d = jsonDecode(body);
    if (d is Map && d['detail'] != null) return d['detail'].toString();
  } catch (_) {}
  return null;
}

// ------------------------------------------------------------------ habits

class _HabitsTab extends ConsumerWidget {
  const _HabitsTab();

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final c = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Add a habit')),
        content: SizedBox(
          width: 420,
          child: TextField(controller: c, autofocus: true, decoration: InputDecoration(labelText: tr('Something you ask for often'), hintText: tr('e.g. Open my FYP project in VS Code'))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr('Add'))),
        ],
      ),
    );
    if (text == null || text.trim().length < 3) return;
    final res = await apiClient.post('/habits/', body: {'habit': text.trim(), 'frequency': 1});
    if (res.statusCode != 200 && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_detail(res.body) ?? tr('Could not save it.'))));
    }
    await ref.read(memoryProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(memoryProvider);
    return RefreshIndicator(
      onRefresh: () => ref.read(memoryProvider.notifier).refresh(),
      child: ListView(padding: const EdgeInsets.all(24), children: [
        Text(tr('Requests you make often. NeuroDesk learns these as tasks succeed; run one again with a click.'), style: TextStyle(color: AppTheme.textLight)),
        const SizedBox(height: 16),
        async.when(
          loading: () => const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
          error: (e, _) => Column(children: [
            Text(trf('Could not load habits: {e}', {'e': e}), style: const TextStyle(color: AppTheme.errorRed)),
            TextButton(onPressed: () => ref.read(memoryProvider.notifier).refresh(), child: Text(tr('Retry'))),
          ]),
          data: (habits) => Column(children: [
            if (habits.isEmpty)
              Padding(padding: const EdgeInsets.all(30), child: Text(tr('No habits yet.'), style: TextStyle(color: AppTheme.textLight))),
            for (final h in habits)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.repeat, color: AppTheme.accent),
                title: Text(h.habit, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark)),
                subtitle: Text(trf('Used {n} times · last {d}', {'n': h.frequency, 'd': '${h.lastUsed.day}/${h.lastUsed.month}/${h.lastUsed.year}'}),
                    style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
                trailing: TextButton.icon(
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: Text(tr('Run')),
                  onPressed: () {
                    ref.read(chatViewModelProvider.notifier).sendCommand(h.habit);
                    context.go('/chat');
                  },
                ),
              ),
          ]),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(onPressed: () => _add(context, ref), icon: const Icon(Icons.add), label: Text(tr('Add New Habit'))),
      ]),
    );
  }
}

// ------------------------------------------------------------------ preferences

const _prefLabels = {
  'preferred_browser': 'Default browser',
  'preferred_device': 'Default PC',
  'auto_screenshot': 'Screenshot after each task',
  'preferred_terminal': 'Default terminal',
  'preferred_dev_environment': 'Default development environment',
};

class _PreferencesTab extends StatefulWidget {
  const _PreferencesTab();

  @override
  State<_PreferencesTab> createState() => _PreferencesTabState();
}

class _PreferencesTabState extends State<_PreferencesTab> {
  Map<String, dynamic>? _prefs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await apiClient.get('/preferences');
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      if (mounted) setState(() => _prefs = jsonDecode(res.body) as Map<String, dynamic>);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _clear(String key) async {
    final res = await apiClient.put('/preferences', body: {'key': key, 'value': null});
    if (res.statusCode == 200 && mounted) setState(() => _prefs = jsonDecode(res.body) as Map<String, dynamic>);
  }

  String _label(String key) {
    if (key.startsWith('preferred_profile:')) return trf('{browser} profile', {'browser': key.split(':').last});
    return tr(_prefLabels[key] ?? key);
  }

  @override
  Widget build(BuildContext context) {
    final p = _prefs;
    return ListView(padding: const EdgeInsets.all(24), children: [
      Text(tr('Choices NeuroDesk remembers so it does not ask again. Saying "always ..." in the chat adds one.'), style: TextStyle(color: AppTheme.textLight)),
      const SizedBox(height: 16),
      if (_error != null) Text(trf('Could not load: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
      if (p == null && _error == null) const SkeletonList(),
      if (p != null)
        for (final e in p.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.tune, color: AppTheme.accent),
            title: Text(_label(e.key), style: TextStyle(color: AppTheme.textDark)),
            subtitle: Text('${e.value}', style: TextStyle(color: AppTheme.textLight)),
            trailing: e.key == 'auto_screenshot' ? null : IconButton(tooltip: tr('Forget'), icon: const Icon(Icons.close), onPressed: () => _clear(e.key)),
          ),
      const SizedBox(height: 12),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(onPressed: () => context.go('/settings?section=defaults'), icon: const Icon(Icons.settings, size: 18), label: Text(tr('Change defaults in Settings'))),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ notes

class _NotesTab extends StatefulWidget {
  const _NotesTab();

  @override
  State<_NotesTab> createState() => _NotesTabState();
}

class _NotesTabState extends State<_NotesTab> {
  final _new = TextEditingController();
  final _search = TextEditingController();
  List<Map<String, dynamic>>? _notes;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final q = _search.text.trim();
      final res = await apiClient.get(q.isEmpty ? '/memory/' : '/memory/search?query=${Uri.encodeQueryComponent(q)}');
      if (res.statusCode != 200) throw _detail(res.body) ?? 'HTTP ${res.statusCode}';
      final body = jsonDecode(res.body);
      final list = (body is Map ? body['results'] as List : body as List).cast<Map<String, dynamic>>();
      if (mounted) setState(() { _notes = list; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _add() async {
    final text = _new.text.trim();
    if (text.isEmpty) return;
    final res = await apiClient.post('/memory/store', body: {'content': text});
    if (res.statusCode == 200) {
      _new.clear();
      await _load();
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_detail(res.body) ?? tr('Could not save it.'))));
    }
  }

  Future<void> _delete(int id) async {
    await apiClient.delete('/memory/$id');
    await _load();
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(24), children: [
        Text(tr('Facts NeuroDesk should know, such as where your projects are or which account to use. The assistant reads these when it plans a task.'),
            style: TextStyle(color: AppTheme.textLight)),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _new,
              maxLength: 500,
              onSubmitted: (_) => _add(),
              decoration: InputDecoration(hintText: tr('e.g. My FYP project is in F:\\Fyp'), border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 10),
          Padding(padding: const EdgeInsets.only(bottom: 22), child: ElevatedButton(onPressed: _add, child: Text(tr('Save')))),
        ]),
        TextField(
          controller: _search,
          onChanged: (_) => _load(),
          decoration: InputDecoration(isDense: true, prefixIcon: const Icon(Icons.search, size: 20), hintText: tr('Search notes'), border: const OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        if (_error != null) Text(trf('Could not load notes: {e}', {'e': _error}), style: const TextStyle(color: AppTheme.errorRed)),
        if (_notes == null && _error == null) const SkeletonList(),
        if (_notes != null && _notes!.isEmpty) Padding(padding: const EdgeInsets.all(20), child: Text(tr('No notes yet.'), style: TextStyle(color: AppTheme.textLight))),
        for (final n in _notes ?? const <Map<String, dynamic>>[])
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.sticky_note_2_outlined, color: AppTheme.accent),
            title: SelectableText('${n['content'] ?? ''}', style: TextStyle(color: AppTheme.textDark)),
            trailing: IconButton(tooltip: tr('Delete'), icon: const Icon(Icons.delete_outline, color: AppTheme.errorRed), onPressed: () => _delete(n['id'] as int)),
          ),
      ]);
}
