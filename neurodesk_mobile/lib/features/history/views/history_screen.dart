import 'dart:async';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart' show ScreenTitle;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/tasks/task_screens.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';
import 'package:neurodesk/core/i18n.dart';

enum HistoryFilter { all, completed, failed, running }

bool _isFinished(String s) => const {'completed', 'failed', 'cancelled', 'denied'}.contains(s);
bool _isFailed(String s) => const {'failed', 'cancelled', 'denied'}.contains(s);
bool _isRunning(String s) => !_isFinished(s);

extension HistoryFilterX on HistoryFilter {
  bool matches(String status) {
    switch (this) {
      case HistoryFilter.all:
        return true;
      case HistoryFilter.completed:
        return status == 'completed';
      case HistoryFilter.failed:
        return _isFailed(status);
      case HistoryFilter.running:
        return _isRunning(status);
    }
  }
}

({IconData icon, Color color, String label}) statusLook(String status) {
  switch (status) {
    case 'completed':
      return (icon: Icons.check_circle, color: AppTheme.successGreen, label: tr('Completed'));
    case 'failed':
      return (icon: Icons.error_outline, color: Colors.red, label: tr('Failed'));
    case 'cancelled':
      return (icon: Icons.cancel_outlined, color: Colors.red, label: tr('Cancelled'));
    case 'denied':
      return (icon: Icons.block, color: Colors.red, label: tr('Denied'));
    case 'awaiting_permission':
      return (icon: Icons.shield_outlined, color: Colors.orange, label: tr('Waiting for approval'));
    case 'running':
      return (icon: Icons.autorenew, color: AppTheme.primaryBlue, label: tr('Running'));
    default:
      return (icon: Icons.access_time, color: Colors.orange, label: tr('Pending'));
  }
}

DateTime? _localTime(String createdAt) => DateTime.tryParse(createdAt.endsWith('Z') ? createdAt : '${createdAt}Z')?.toLocal();

String agoOf(String createdAt) {
  final d = _localTime(createdAt);
  if (d == null) return '';
  final diff = DateTime.now().difference(d);
  if (lang == 'ur') return ago(diff);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hour${diff.inHours == 1 ? '' : 's'} ago';
  if (diff.inDays < 30) return '${diff.inDays} day${diff.inDays == 1 ? '' : 's'} ago';
  return '${(diff.inDays / 30).floor()} month${diff.inDays >= 60 ? 's' : ''} ago';
}

/// Finished tasks open their result; ones still going open the live progress screen.
void openTask(BuildContext context, CommandModel c) {
  final route = _isFinished(c.status)
      ? MaterialPageRoute(builder: (_) => TaskResultScreen(commandId: c.id, command: c.command))
      : MaterialPageRoute(builder: (_) => ExecutionScreen(commandId: c.id, command: c.command));
  Navigator.of(context).push(route);
}

// ----------------------------------------------------------------------------- look & data helpers

const _ink = Color(0xFF1E1B4B);
const _grey = Color(0xFF6B7280);
const _red = Color(0xFFDC2626);
const _green = Color(0xFF16A34A);
const _blue = Color(0xFF2563EB);

enum TaskType { files, apps, media, web, system, custom }

/// What kind of task this is, from its wording: picks the icon tile.
TaskType taskTypeOf(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'drive|folder|file|download|document|pdf|organi[sz]e|move|copy|disk|storage').hasMatch(t)) return TaskType.files;
  if (RegExp(r'\bapps?\b|application|install|running|program|open |close |launch|window').hasMatch(t)) return TaskType.apps;
  if (RegExp(r'volume|mute|sound|speaker|screen|brightness|monitor|display|screenshot').hasMatch(t)) return TaskType.media;
  if (RegExp(r'web|browser|chrome|edge|firefox|google|youtube|search|website|url|http').hasMatch(t)) return TaskType.web;
  if (RegExp(r'system|shutdown|restart|lock|sleep|battery|cpu|memory|ram|wifi|network|update|service|setting|clean').hasMatch(t)) return TaskType.system;
  return TaskType.custom;
}

({IconData icon, List<Color> colors, String label}) typeLook(TaskType t, String text) {
  switch (t) {
    case TaskType.files:
      return (icon: Icons.folder_rounded, colors: const [Color(0xFF34D399), Color(0xFF16A34A)], label: 'Drives & files');
    case TaskType.apps:
      return (icon: Icons.grid_view_rounded, colors: const [Color(0xFFFBBF24), Color(0xFFF97316)], label: 'Apps');
    case TaskType.media:
      final screen = RegExp(r'screen|brightness|monitor|display').hasMatch(text.toLowerCase());
      return (icon: screen ? Icons.desktop_windows_rounded : Icons.volume_up_rounded, colors: const [Color(0xFF818CF8), Color(0xFF4F46E5)], label: 'Volume & screen');
    case TaskType.web:
      return (icon: Icons.public, colors: const [Color(0xFF60A5FA), Color(0xFF2563EB)], label: 'Web');
    case TaskType.system:
      return (icon: Icons.settings_rounded, colors: const [Color(0xFFA78BFA), Color(0xFF7C3AED)], label: 'System');
    case TaskType.custom:
      return (icon: Icons.auto_fix_high_rounded, colors: const [Color(0xFFFB923C), Color(0xFFEF4444)], label: 'Custom task');
  }
}

/// "List running apps" from "list running apps".
String _sentence(String s) {
  final t = s.trim();
  return t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);
}

String _shortDuration(Duration d) {
  final ms = d.inMilliseconds;
  if (ms < 0) return '';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(ms < 10000 ? 1 : 0)}s';
  return formatDuration(d);
}

/// Status, output and timing of one task (from /commands/{id}/result), cached per task.
class TaskOutcome {
  final String output;
  final Duration? duration;
  final DateTime? endedAt;
  const TaskOutcome(this.output, this.duration, this.endedAt);

  /// One line explaining a failure, in plain words.
  String reason(String status) {
    final line = output.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty && !l.startsWith('At line:'), orElse: () => '');
    final low = output.toLowerCase();
    if (low.contains('offline') || low.contains('not connected')) return 'PC was offline';
    if (line.isNotEmpty) return line;
    if (status == 'denied') return 'You did not allow it';
    if (status == 'cancelled') return 'It was cancelled';
    return 'Something went wrong on the PC';
  }
}

final taskOutcomeProvider = FutureProvider.family<TaskOutcome, int>((ref, id) async {
  final r = await apiClient.get('/commands/$id/result');
  final m = Map<String, dynamic>.from(r.data as Map);
  DateTime? t(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
  final s = t(m['started_at']), e = t(m['ended_at']);
  return TaskOutcome((m['output'] ?? '').toString(), s != null && e != null ? e.difference(s) : null, e);
});

final taskStepsProvider = FutureProvider.family<List<Map<String, dynamic>>, int>((ref, id) async {
  final r = await apiClient.get('/commands/$id/steps');
  return [for (final s in (r.data as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
});

enum _DateGroup { today, yesterday, week, earlier }

_DateGroup _groupOf(String createdAt) {
  final d = _localTime(createdAt);
  if (d == null) return _DateGroup.earlier;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return _DateGroup.today;
  if (diff == 1) return _DateGroup.yesterday;
  if (diff < 7) return _DateGroup.week;
  return _DateGroup.earlier;
}

const _groupNames = {_DateGroup.today: 'Today', _DateGroup.yesterday: 'Yesterday', _DateGroup.week: 'This week', _DateGroup.earlier: 'Earlier'};

enum _DateRange { any, today, week, month }

/// Glass panel: translucent white + blur.
class _Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double opacity;
  const _Glass({required this.child, this.radius = 16, this.padding = EdgeInsets.zero, this.opacity = 0.72});

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    return Container(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius), boxShadow: dark ? null : [BoxShadow(color: const Color(0xFF6D4AFF).withValues(alpha: 0.07), blurRadius: 18, offset: const Offset(0, 6))]),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: opacity),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: dark ? const Color(0xFF2E2B5C) : Colors.white.withValues(alpha: 0.9)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------- screen

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  String _query = '';
  bool _searching = false;
  bool _scrolled = false;
  HistoryFilter _filter = HistoryFilter.all;
  _DateRange _range = _DateRange.any;
  TaskType? _type;
  int? _device;
  final Set<String> _expanded = {};
  final Set<int> _seen = {};
  final Set<int> _fresh = {};
  bool _loadedOnce = false;
  Timer? _poll;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Keeps running tasks' statuses current; stops once nothing is running.
  void _syncPolling(List<CommandModel> all) {
    final anyRunning = all.any((c) => _isRunning(c.status));
    if (anyRunning && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 4), (_) => ref.read(historyViewModelProvider.notifier).silentRefresh());
    } else if (!anyRunning) {
      _poll?.cancel();
      _poll = null;
    }
  }

  void _trackFresh(List<CommandModel> all) {
    final ids = all.map((c) => c.id).toSet();
    if (_loadedOnce) _fresh.addAll(ids.difference(_seen));
    _seen
      ..clear()
      ..addAll(ids);
    _loadedOnce = true;
  }

  bool _matchesExtra(CommandModel c) {
    if (_query.isNotEmpty && !c.command.toLowerCase().contains(_query)) return false;
    if (_type != null && taskTypeOf(c.command) != _type) return false;
    if (_device != null && c.deviceId != _device) return false;
    if (_range != _DateRange.any) {
      final d = _localTime(c.createdAt);
      if (d == null) return false;
      final now = DateTime.now();
      final from = switch (_range) {
        _DateRange.today => DateTime(now.year, now.month, now.day),
        _DateRange.week => now.subtract(const Duration(days: 7)),
        _ => now.subtract(const Duration(days: 30)),
      };
      if (d.isBefore(from)) return false;
    }
    return true;
  }

  bool get _hasExtraFilters => _range != _DateRange.any || _type != null || _device != null;

  @override
  Widget build(BuildContext context) {
    ref.listen(historyViewModelProvider, (_, next) {
      final v = next.value;
      if (v != null) {
        _trackFresh(v);
        _syncPolling(v);
      }
    });
    final historyState = ref.watch(historyViewModelProvider);
    final dark = isDark(context);
    final all = historyState.value ?? const <CommandModel>[];
    final scoped = all.where(_matchesExtra).toList();
    final counts = {for (final f in HistoryFilter.values) f: scoped.where((c) => f.matches(c.status)).length};

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.overlayFor(Theme.of(context).brightness),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: PageBackground(
          child: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _header(dark),
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.depth == 0) {
                        final s = n.metrics.pixels > 4;
                        if (s != _scrolled) setState(() => _scrolled = s);
                      }
                      return false;
                    },
                    child: RefreshIndicator(
                      color: AppTheme.primaryBlue,
                      backgroundColor: dark ? const Color(0xFF1C1745) : Colors.white,
                      onRefresh: () => ref.read(historyViewModelProvider.notifier).silentRefresh(),
                      child: _body(historyState, all, scoped, counts),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(bool dark) {
    return AnimatedContainer(
      duration: kAnimFast,
      decoration: BoxDecoration(boxShadow: _scrolled ? [BoxShadow(color: const Color(0xFF1E1B4B).withValues(alpha: dark ? 0.4 : 0.08), blurRadius: 14, offset: const Offset(0, 6))] : null),
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: _scrolled ? (dark ? const Color(0xFF0F0C2E) : Colors.white).withValues(alpha: 0.85) : Colors.transparent,
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: const ScreenTitle('Task History'),
                    ),
                    _roundButton(
                      tooltip: _searching ? 'Close search' : 'Search',
                      child: AnimatedSwitcher(duration: kAnimFast, child: Icon(_searching ? Icons.close : Icons.search, key: ValueKey(_searching), size: 20, color: accentOf(context))),
                      onTap: () => setState(() {
                        _searching = !_searching;
                        if (!_searching) _query = '';
                      }),
                    ),
                    const SizedBox(width: 8),
                    _roundButton(
                      tooltip: 'Filter',
                      dot: _hasExtraFilters,
                      child: Icon(Icons.tune_rounded, size: 20, color: accentOf(context)),
                      onTap: _openFilterSheet,
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: kAnimFast,
                  child: _searching
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: TextField(
                            autofocus: true,
                            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                            style: TextStyle(color: AppTheme.textDark),
                            decoration: InputDecoration(
                              hintText: tr('Search tasks...'),
                              prefixIcon: const Icon(Icons.search),
                              isDense: true,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                            ),
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _roundButton({required String tooltip, required Widget child, required VoidCallback onTap, bool dot = false}) {
    return Tooltip(
      message: tr(tooltip),
      child: PressScale(
        child: GestureDetector(
          onTap: onTap,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              SizedBox(width: 40, height: 40, child: Center(child: child)),
              if (dot) Positioned(right: 2, top: 2, child: Container(width: 9, height: 9, decoration: BoxDecoration(color: AppTheme.primaryBlue, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5)))),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(AsyncValue<List<CommandModel>> state, List<CommandModel> all, List<CommandModel> scoped, Map<HistoryFilter, int> counts) {
    final bottomPad = MediaQuery.paddingOf(context).bottom + 96; // clear of the nav bar
    if (state.isLoading && !state.hasValue) {
      return ListView(padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPad), children: [for (var i = 0; i < 7; i++) const _ShimmerCard()]);
    }
    if (state.hasError && !state.hasValue) {
      return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
        const SizedBox(height: 80),
        Icon(Icons.cloud_off, size: 48, color: AppTheme.textLight),
        const SizedBox(height: 12),
        Center(child: Text(tr('Could not load your history'), style: TextStyle(color: AppTheme.textLight))),
        const SizedBox(height: 12),
        Center(child: OutlinedButton(onPressed: () => ref.read(historyViewModelProvider.notifier).refresh(), child: Text(tr('Try again')))),
      ]);
    }
    if (all.isEmpty) return ListView(physics: const AlwaysScrollableScrollPhysics(), children: const [_EmptyHistory()]);

    final items = scoped.where((c) => _filter.matches(c.status)).toList();
    final sections = <Widget>[];
    var index = 0;
    for (final g in _DateGroup.values) {
      final inGroup = items.where((c) => _groupOf(c.createdAt) == g).toList();
      if (inGroup.isEmpty) continue;
      // Identical tasks collapse into one row (the newest), with the rest behind an expand arrow.
      final bundles = <String, List<CommandModel>>{};
      for (final c in inGroup) {
        bundles.putIfAbsent('${g.name}|${c.command.trim().toLowerCase()}|${c.status}', () => []).add(c);
      }
      final rows = <Widget>[];
      for (final e in bundles.entries) {
        final open = _expanded.contains(e.key);
        final shown = open ? e.value : [e.value.first];
        for (var i = 0; i < shown.length; i++) {
          final c = shown[i];
          rows.add(Padding(
            key: ValueKey('${_filter.name}-${c.id}'),
            padding: EdgeInsets.only(bottom: 8, left: i > 0 ? 18 : 0),
            child: FadeSlideIn.stagger(
              index: index++,
              step: const Duration(milliseconds: 40),
              offset: const Offset(0, 12),
              child: _TaskCard(
                item: c,
                repeat: i == 0 ? e.value.length : 1,
                expanded: open,
                highlight: _fresh.remove(c.id) || (_isRunning(c.status) && i == 0),
                onToggle: () => setState(() => open ? _expanded.remove(e.key) : _expanded.add(e.key)),
              ),
            ),
          ));
        }
      }
      sections.add(SliverMainAxisGroup(slivers: [
        SliverPersistentHeader(pinned: true, delegate: _SectionHeader(_groupNames[g]!)),
        SliverPadding(padding: const EdgeInsets.symmetric(horizontal: 16), sliver: SliverList(delegate: SliverChildListDelegate(rows))),
      ]));
    }

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
            child: _SummaryStrip(
              total: scoped.length,
              completed: counts[HistoryFilter.completed]!,
              failed: counts[HistoryFilter.failed]!,
              onTap: (f) => setState(() => _filter = f),
            ),
          ),
        ),
        SliverPersistentHeader(
          pinned: true,
          delegate: _TabsHeader(
            child: _StatusTabs(selected: _filter, counts: counts, onChanged: (f) => setState(() => _filter = f)),
          ),
        ),
        if (sections.isEmpty)
          SliverToBoxAdapter(child: _EmptyFilter(filter: _filter, searching: _query.isNotEmpty || _hasExtraFilters))
        else
          ...sections,
        SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
      ],
    );
  }

  Future<void> _openFilterSheet() async {
    final devices = ref.read(deviceViewModelProvider).value ?? const <DeviceModel>[];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppTheme.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        void set(VoidCallback f) {
          setState(f);
          setSheet(() {});
        }

        Widget chips<T>(String title, List<(T, String)> opts, T value, ValueChanged<T> onPick) => Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(title).toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppTheme.textLight)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final o in opts) ChoiceChip(
                    label: Text(tr(o.$2), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: o.$1 == value ? Colors.white : AppTheme.textDark)),
                    selected: o.$1 == value,
                    showCheckmark: false,
                    selectedColor: AppTheme.primaryBlue,
                    backgroundColor: AppTheme.surface,
                    side: BorderSide(color: o.$1 == value ? AppTheme.primaryBlue : AppTheme.textLight.withValues(alpha: 0.25)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    onSelected: (_) => set(() => onPick(o.$1)),
                  ),
                ]),
              ]),
            );

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(child: Text(tr('Filter tasks'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.textDark))),
                  if (_hasExtraFilters)
                    TextButton(onPressed: () => set(() {
                          _range = _DateRange.any;
                          _type = null;
                          _device = null;
                        }), child: Text(tr('Reset'))),
                ]),
                const SizedBox(height: 12),
                chips<_DateRange>('Date range', const [(_DateRange.any, 'Any time'), (_DateRange.today, 'Today'), (_DateRange.week, 'Last 7 days'), (_DateRange.month, 'Last 30 days')], _range, (v) => _range = v),
                chips<TaskType?>('Task type', [(null, 'All types'), for (final t in TaskType.values) (t, typeLook(t, '').label)], _type, (v) => _type = v),
                if (devices.length > 1) chips<int?>('Device', [(null, 'All devices'), for (final d in devices) (d.id, d.deviceName)], _device, (v) => _device = v),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_sweep_outlined, color: _red),
                  title: Text(tr('Clear history'), style: const TextStyle(color: _red, fontWeight: FontWeight.w600)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _confirmClear();
                  },
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  Future<void> _confirmClear() async {
    final ok = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
        title: Text(tr('Clear history?')),
        content: Text(tr('This removes every task from your history. It cannot be undone.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), style: TextButton.styleFrom(foregroundColor: _red), child: Text(tr('Clear'))),
        ],
      ),
    );
    if (ok != true) return;
    final failed = await ref.read(historyViewModelProvider.notifier).clearAll();
    if (mounted) showStatusSnackBar(context, failed == 0 ? tr('History cleared.') : tr('Some tasks could not be removed.'), kind: failed == 0 ? StatusKind.success : StatusKind.failed);
  }
}

// ----------------------------------------------------------------------------- summary strip

class _SummaryStrip extends StatelessWidget {
  final int total, completed, failed;
  final ValueChanged<HistoryFilter> onTap;
  const _SummaryStrip({required this.total, required this.completed, required this.failed, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final finished = completed + failed;
    final rate = finished == 0 ? 0.0 : completed / finished;
    return Row(children: [
      Expanded(child: _Stat(label: 'Total', value: '$total ${total == 1 ? 'task' : 'tasks'}', color: AppTheme.primaryBlue, icon: Icons.layers_rounded, onTap: () => onTap(HistoryFilter.all))),
      const SizedBox(width: 8),
      Expanded(child: _Stat(label: 'Success rate', value: '${(rate * 100).round()}%', color: _green, ring: rate, onTap: () => onTap(HistoryFilter.completed))),
      const SizedBox(width: 8),
      Expanded(child: _Stat(label: 'Failed', value: '$failed', color: _red, icon: Icons.error_outline_rounded, onTap: () => onTap(HistoryFilter.failed))),
    ]);
  }
}

class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  final IconData? icon;
  final double? ring;
  final VoidCallback onTap;
  const _Stat({required this.label, required this.value, required this.color, required this.onTap, this.icon, this.ring});

  @override
  Widget build(BuildContext context) {
    return PressScale(
      child: GestureDetector(
        onTap: onTap,
        child: _Glass(
          radius: 16,
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(children: [
            SizedBox(
              width: 26,
              height: 26,
              child: ring != null
                  ? TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: ring),
                      duration: kAnimSlow,
                      curve: kAnimCurve,
                      builder: (_, v, _) => CircularProgressIndicator(value: v, strokeWidth: 3.5, color: color, backgroundColor: color.withValues(alpha: 0.15), strokeCap: StrokeCap.round),
                    )
                  : Container(decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle), child: Icon(icon, size: 15, color: color)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: color))),
                Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: AppTheme.textLight, fontWeight: FontWeight.w600)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------- tabs & sticky headers

class _StatusTabs extends StatelessWidget {
  final HistoryFilter selected;
  final Map<HistoryFilter, int> counts;
  final ValueChanged<HistoryFilter> onChanged;
  const _StatusTabs({required this.selected, required this.counts, required this.onChanged});

  static const _names = {HistoryFilter.all: 'All', HistoryFilter.completed: 'Completed', HistoryFilter.failed: 'Failed', HistoryFilter.running: 'Running'};

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final n = HistoryFilter.values.length;
    final i = selected.index;
    return Container(
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: dark ? const Color(0xFF15133A) : const Color(0xFFEEEAFB), borderRadius: BorderRadius.circular(16)),
      child: Stack(children: [
        AnimatedAlign(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutBack, // a little spring at the end
          alignment: Alignment(n == 1 ? 0 : -1 + 2 * i / (n - 1), 0),
          child: FractionallySizedBox(
            widthFactor: 1 / n,
            heightFactor: 1,
            child: Container(decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(12), boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4))])),
          ),
        ),
        Row(children: [
          for (final f in HistoryFilter.values)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(f),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      AnimatedDefaultTextStyle(
                        duration: kAnimFast,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 10, color: f == selected ? Colors.white : AppTheme.textLight, fontFamily: DefaultTextStyle.of(context).style.fontFamily),
                        child: Text(tr(_names[f]!)),
                      ),
                      if (f != HistoryFilter.all && (counts[f] ?? 0) > 0) ...[
                        const SizedBox(width: 4),
                        AnimatedContainer(
                          duration: kAnimFast,
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: f == selected ? Colors.white.withValues(alpha: 0.25) : (f == HistoryFilter.failed ? _red : AppTheme.primaryBlue).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text('${counts[f]}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: f == selected ? Colors.white : (f == HistoryFilter.failed ? _red : accentOf(context)))),
                        ),
                      ],
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ]),
    );
  }
}

class _TabsHeader extends SliverPersistentHeaderDelegate {
  final Widget child;
  _TabsHeader({required this.child});

  @override
  double get minExtent => 60;
  @override
  double get maxExtent => 60;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final dark = isDark(context);
    final under = overlapsContent || shrinkOffset > 0;
    return AnimatedContainer(
      duration: kAnimFast,
      decoration: BoxDecoration(boxShadow: under ? [BoxShadow(color: const Color(0xFF1E1B4B).withValues(alpha: dark ? 0.4 : 0.08), blurRadius: 12, offset: const Offset(0, 5))] : null),
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: (dark ? const Color(0xFF0F0C2E) : Colors.white).withValues(alpha: under ? 0.85 : 0),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_TabsHeader old) => true;
}

class _SectionHeader extends SliverPersistentHeaderDelegate {
  final String title;
  _SectionHeader(this.title);

  @override
  double get minExtent => 36;
  @override
  double get maxExtent => 36;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final dark = isDark(context);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          color: (dark ? const Color(0xFF0F0C2E) : const Color(0xFFFBFAFF)).withValues(alpha: overlapsContent || shrinkOffset > 0 ? 0.85 : 0),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
          alignment: Alignment.centerLeft,
          child: Text(tr(title).toUpperCase(), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 1.2, color: dark ? AppTheme.textLight : _grey)),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_SectionHeader old) => old.title != title;
}

// ----------------------------------------------------------------------------- task card

class _TaskCard extends ConsumerStatefulWidget {
  final CommandModel item;
  final int repeat;
  final bool expanded;
  final bool highlight;
  final VoidCallback onToggle;
  const _TaskCard({required this.item, required this.repeat, required this.expanded, required this.highlight, required this.onToggle});

  @override
  ConsumerState<_TaskCard> createState() => _TaskCardState();
}

class _TaskCardState extends ConsumerState<_TaskCard> {
  bool _retrying = false;

  CommandModel get item => widget.item;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    final deviceId = item.deviceId ?? await pairedDeviceId();
    var ok = false;
    if (deviceId != null) ok = await ref.read(historyViewModelProvider.notifier).sendCommand(deviceId, item.command);
    if (!mounted) return;
    setState(() => _retrying = false);
    showStatusSnackBar(context, ok ? tr('Running it again.') : tr(deviceId == null ? 'Pair your PC first.' : 'Could not start it again.'), kind: ok ? StatusKind.success : StatusKind.failed);
  }

  Future<bool> _delete() async {
    final ok = await ref.read(historyViewModelProvider.notifier).delete(item.id);
    if (mounted) showStatusSnackBar(context, ok ? tr('Removed from history.') : tr('Could not remove it.'), kind: ok ? StatusKind.success : StatusKind.failed);
    return ok;
  }

  Future<void> _copy() async {
    final out = await ref.read(taskOutcomeProvider(item.id).future).then((o) => o.output).catchError((_) => '');
    await Clipboard.setData(ClipboardData(text: out.isEmpty ? item.command : out));
    if (mounted) showStatusSnackBar(context, tr('Result copied.'), kind: StatusKind.success);
  }

  void _openDetails() {
    if (!_isFinished(item.status)) return openTask(context, item);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _TaskDetailSheet(item: item, onRetry: _retry),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final type = typeLook(taskTypeOf(item.command), item.command);
    final failed = _isFailed(item.status);
    final running = _isRunning(item.status);
    final outcome = _isFinished(item.status) ? ref.watch(taskOutcomeProvider(item.id)).value : null;
    final devices = ref.watch(deviceViewModelProvider).value ?? const <DeviceModel>[];
    final device = devices.where((d) => d.id == item.deviceId).map((d) => d.deviceName).firstOrNull;
    final meta = [agoOf(item.createdAt), ?device, if (outcome?.duration != null) _shortDuration(outcome!.duration!)].where((s) => s.isNotEmpty).join(' · ');

    final card = _Glass(
      radius: 16,
      padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _StatusTile(icon: type.icon, colors: type.colors, status: item.status),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: _sentence(tr(item.command))),
                    if (widget.repeat > 1) TextSpan(text: '  ×${widget.repeat}', style: TextStyle(color: accentOf(context), fontWeight: FontWeight.w800)),
                  ]),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, height: 1.3, fontWeight: FontWeight.w600, color: dark ? AppTheme.textDark : _ink),
                ),
                const SizedBox(height: 4),
                Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: dark ? AppTheme.textLight : _grey)),
                if (failed && outcome != null) ...[
                  const SizedBox(height: 2),
                  Text(tr(outcome.reason(item.status)), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textLight, fontStyle: FontStyle.italic)),
                ],
                const SizedBox(height: 8),
                Row(children: [
                  _StatusPill(status: item.status),
                  if (widget.repeat > 1 || widget.expanded) ...[
                    const Spacer(),
                    GestureDetector(
                      onTap: widget.onToggle,
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: AnimatedRotation(turns: widget.expanded ? 0.5 : 0, duration: kAnimFast, child: Icon(Icons.keyboard_arrow_down_rounded, color: AppTheme.textLight)),
                      ),
                    ),
                  ],
                ]),
              ],
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _menu(),
              if (failed) Padding(padding: const EdgeInsets.only(right: 8, top: 2), child: _RetryButton(busy: _retrying, onTap: _retry)),
            ],
          ),
        ],
      ),
    );

    return _Glow(
      active: widget.highlight || running,
      pulse: running,
      child: Dismissible(
        key: ValueKey('swipe-${item.id}'),
        background: _swipeBg(alignLeft: true),
        secondaryBackground: _swipeBg(alignLeft: false),
        confirmDismiss: (dir) async {
          if (dir == DismissDirection.startToEnd) {
            runTaskAgain(context, item.command);
            return false;
          }
          return _delete();
        },
        child: Material(
          color: Colors.transparent,
          child: InkWell(borderRadius: BorderRadius.circular(16), onTap: _openDetails, child: card),
        ),
      ),
    );
  }

  Widget _swipeBg({required bool alignLeft}) => Container(
        decoration: BoxDecoration(
          gradient: alignLeft ? AppTheme.brandGradient : const LinearGradient(colors: [Color(0xFFF87171), Color(0xFFDC2626)]),
          borderRadius: BorderRadius.circular(16),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(alignLeft ? Icons.replay_rounded : Icons.delete_outline_rounded, color: Colors.white),
          const SizedBox(width: 8),
          Text(tr(alignLeft ? 'Run again' : 'Delete'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _menu() => PopupMenuButton<String>(
        icon: Icon(Icons.more_vert, color: AppTheme.textLight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onSelected: (v) {
          if (v == 'again') runTaskAgain(context, item.command);
          if (v == 'details') _openDetails();
          if (v == 'copy') _copy();
          if (v == 'delete') _delete();
        },
        itemBuilder: (_) => [
          _menuItem('again', Icons.replay_rounded, 'Run again'),
          _menuItem('details', Icons.info_outline_rounded, 'View details'),
          _menuItem('copy', Icons.copy_rounded, 'Copy result'),
          _menuItem('delete', Icons.delete_outline_rounded, 'Delete', color: _red),
        ],
      );

  PopupMenuItem<String> _menuItem(String v, IconData icon, String label, {Color? color}) => PopupMenuItem(
        value: v,
        child: Row(children: [Icon(icon, size: 20, color: color ?? AppTheme.textLight), const SizedBox(width: 12), Text(tr(label), style: TextStyle(color: color))]),
      );
}

/// Glow around a new or running card: fades out once, or pulses while running.
class _Glow extends StatefulWidget {
  final bool active;
  final bool pulse;
  final Widget child;
  const _Glow({required this.active, required this.pulse, required this.child});

  @override
  State<_Glow> createState() => _GlowState();
}

class _GlowState extends State<_Glow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(_Glow old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.pulse != widget.pulse) _start();
  }

  void _start() {
    if (!widget.active) {
      _c.value = 1;
      _c.stop();
    } else if (widget.pulse) {
      _c.repeat(reverse: true);
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final a = widget.pulse ? 0.15 + 0.25 * _c.value : (1 - _c.value) * 0.5;
        return DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            boxShadow: a <= 0.01 ? null : [BoxShadow(color: const Color(0xFF6D4AFF).withValues(alpha: a), blurRadius: 18, spreadRadius: 1)],
          ),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

class _StatusTile extends StatelessWidget {
  final IconData icon;
  final List<Color> colors;
  final String status;
  final double size;
  const _StatusTile({required this.icon, required this.colors, required this.status, this.size = 44});

  @override
  Widget build(BuildContext context) {
    final badge = size * 0.4;
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(children: [
        GradientIcon(icon: icon, colors: colors, size: size),
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: badge,
            height: badge,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _isRunning(status) ? Colors.white : (_isFailed(status) ? _red : _green),
              border: Border.all(color: isDark(context) ? const Color(0xFF1C1745) : Colors.white, width: 2),
            ),
            child: _isRunning(status)
                ? const CircularProgressIndicator(strokeWidth: 2, color: _blue)
                : Icon(_isFailed(status) ? Icons.close_rounded : Icons.check_rounded, size: badge * 0.6, color: Colors.white),
          ),
        ),
      ]),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String status;
  const _StatusPill({required this.status});

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final failed = _isFailed(status), running = _isRunning(status);
    final fg = failed ? _red : (running ? _blue : _green);
    final bg = dark ? fg.withValues(alpha: 0.18) : (failed ? const Color(0xFFFEE2E2) : (running ? const Color(0xFFDBEAFE) : const Color(0xFFDCFCE7)));
    return AnimatedContainer(
      duration: kAnimMedium,
      curve: kAnimCurve,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        AnimatedDefaultTextStyle(
          duration: kAnimMedium,
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: dark ? Color.lerp(fg, Colors.white, 0.3) : fg, fontFamily: DefaultTextStyle.of(context).style.fontFamily),
          child: Text(statusLook(status).label),
        ),
        if (running) ...[const SizedBox(width: 5), const TypingDots(color: _blue, size: 4)],
      ]),
    );
  }
}

class _RetryButton extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;
  const _RetryButton({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: kAnimCurve,
        width: busy ? 30 : 66,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(15), boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.3), blurRadius: 8, offset: const Offset(0, 3))]),
        child: AnimatedSwitcher(
          duration: kAnimFast,
          child: busy
              ? const SizedBox(key: ValueKey('s'), width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : FittedBox(key: const ValueKey('t'), child: Text(tr('Retry'), style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700))),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------- detail sheet

class _TaskDetailSheet extends ConsumerWidget {
  final CommandModel item;
  final Future<void> Function() onRetry;
  const _TaskDetailSheet({required this.item, required this.onRetry});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = isDark(context);
    final type = typeLook(taskTypeOf(item.command), item.command);
    final look = statusLook(item.status);
    final failed = _isFailed(item.status);
    final outcome = ref.watch(taskOutcomeProvider(item.id));
    final steps = ref.watch(taskStepsProvider(item.id));
    final devices = ref.watch(deviceViewModelProvider).value ?? const <DeviceModel>[];
    final device = devices.where((d) => d.id == item.deviceId).map((d) => d.deviceName).firstOrNull;
    final o = outcome.value;

    Widget label(String t) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 10),
          child: Text(tr(t).toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppTheme.textLight)),
        );

    return DraggableScrollableSheet(
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scroll) => Container(
        decoration: BoxDecoration(color: dark ? const Color(0xFF15133A) : Colors.white, borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
        child: ListView(
          controller: scroll,
          padding: EdgeInsets.fromLTRB(20, 10, 20, MediaQuery.paddingOf(context).bottom + 24),
          children: [
            Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 18),
            Row(children: [
              _StatusTile(icon: type.icon, colors: type.colors, status: item.status, size: 60),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _StatusPill(status: item.status),
                  const SizedBox(height: 6),
                  Text(_sentence(tr(item.command)), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: dark ? AppTheme.textDark : _ink)),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _chip(Icons.schedule_rounded, agoOf(item.createdAt)),
              if (o?.duration != null) _chip(Icons.timer_outlined, _shortDuration(o!.duration!)),
              if (device != null) _chip(Icons.computer_rounded, device),
              _chip(type.icon, tr(type.label)),
            ]),
            if (failed) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: dark ? _red.withValues(alpha: 0.15) : const Color(0xFFFEF2F2), borderRadius: BorderRadius.circular(16), border: Border.all(color: _red.withValues(alpha: 0.25))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(look.icon, color: _red, size: 20),
                    const SizedBox(width: 8),
                    Expanded(child: Text(tr(o?.reason(item.status) ?? 'Something went wrong on the PC'), style: const TextStyle(color: _red, fontWeight: FontWeight.w700))),
                  ]),
                  const SizedBox(height: 6),
                  Text(tr('NeuroDesk could not finish this task. You can run it again, or ask the AI to work out what went wrong and fix it.'), style: TextStyle(fontSize: 13, color: AppTheme.textLight, height: 1.35)),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: _GradientPill(label: 'Retry', icon: Icons.replay_rounded, onTap: () {
                        Navigator.pop(context);
                        onRetry();
                      }),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                        label: Text(tr('Ask AI to fix')),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                        onPressed: () {
                          Navigator.pop(context);
                          runCommandInChat(context, 'This task failed: "${item.command}". Reason: ${o?.reason(item.status) ?? 'unknown'}. Please find out why and fix it.');
                        },
                      ),
                    ),
                  ]),
                ]),
              ),
            ],
            label('What the AI did'),
            steps.when(
              loading: () => const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
              error: (_, _) => Text(tr('Steps are not available.'), style: TextStyle(color: AppTheme.textLight)),
              data: (list) => list.isEmpty
                  ? _TimelineStep(title: _sentence(item.command), ok: !failed, last: true)
                  : Column(children: [
                      for (var i = 0; i < list.length; i++)
                        _TimelineStep(
                          title: _sentence((list[i]['action'] ?? list[i]['tool_name'] ?? 'Step ${i + 1}').toString()),
                          subtitle: list[i]['tool_name']?.toString(),
                          ok: !_isFailed((list[i]['status'] ?? '').toString()),
                          last: i == list.length - 1,
                        ),
                    ]),
            ),
            label('Result'),
            outcome.when(
              loading: () => const _ShimmerCard(),
              error: (_, _) => Text(tr('Could not load the result.'), style: TextStyle(color: AppTheme.textLight)),
              data: (r) => Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 260),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(14)),
                child: SingleChildScrollView(
                  child: SelectableText(
                    r.output.trim().isEmpty ? tr('No output.') : r.output.trim(),
                    style: TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4, color: AppTheme.textDark),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              icon: const Icon(Icons.open_in_full_rounded, size: 18),
              label: Text(tr('Open full result')),
              onPressed: () {
                Navigator.pop(context);
                openTask(context, item);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(IconData icon, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 14, color: AppTheme.textLight), const SizedBox(width: 5), Text(text, style: TextStyle(fontSize: 12, color: AppTheme.textDark, fontWeight: FontWeight.w600))]),
      );
}

class _TimelineStep extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool ok;
  final bool last;
  const _TimelineStep({required this.title, required this.ok, required this.last, this.subtitle});

  @override
  Widget build(BuildContext context) {
    final c = ok ? _green : _red;
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          Container(width: 22, height: 22, decoration: BoxDecoration(color: c, shape: BoxShape.circle), child: Icon(ok ? Icons.check_rounded : Icons.close_rounded, size: 14, color: Colors.white)),
          if (!last) Expanded(child: Container(width: 2, margin: const EdgeInsets.symmetric(vertical: 2), color: AppTheme.border)),
        ]),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: last ? 0 : 14, top: 1),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(title), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.textDark)),
              if (subtitle != null && subtitle != title) Text(subtitle!, style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _GradientPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  const _GradientPill({required this.label, required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) => PressScale(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(14), boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 4))]),
            child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, color: Colors.white, size: 18),
              const SizedBox(width: 6),
              Text(tr(label), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      );
}

// ----------------------------------------------------------------------------- states

class _ShimmerCard extends StatefulWidget {
  const _ShimmerCard();

  @override
  State<_ShimmerCard> createState() => _ShimmerCardState();
}

class _ShimmerCardState extends State<_ShimmerCard> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final base = dark ? const Color(0xFF1C1745) : const Color(0xFFEDEAFB);
    final shine = dark ? const Color(0xFF2A2560) : Colors.white;
    Widget bar(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(h / 2)));
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (r) => LinearGradient(
          colors: [base, shine, base],
          stops: const [0.35, 0.5, 0.65],
          begin: Alignment(-1 - 2 + 4 * _c.value, 0),
          end: Alignment(1 - 2 + 4 * _c.value, 0),
        ).createShader(r),
        child: child,
      ),
      child: Container(
        height: 84,
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.5), borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          Container(width: 44, height: 44, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(13))),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [bar(180, 12), const SizedBox(height: 8), bar(120, 10), const SizedBox(height: 8), bar(64, 14)])),
        ]),
      ),
    );
  }
}

class _EmptyHistory extends ConsumerWidget {
  const _EmptyHistory();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 70, 32, 40),
      child: Column(children: [
        PulseGlow(color: AppTheme.primaryBlue, radius: 55,
          child: Container(
            width: 110,
            height: 110,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.primaryBlue.withValues(alpha: 0.08),
              boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.25), blurRadius: 40, spreadRadius: 4)],
            ),
            alignment: Alignment.center,
            child: ShaderMask(
              shaderCallback: (r) => const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)], begin: Alignment.topLeft, end: Alignment.bottomRight).createShader(r),
              child: const Icon(Icons.history_rounded, size: 58, color: Colors.white),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text(tr('No tasks yet'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: isDark(context) ? AppTheme.textDark : _ink)),
        const SizedBox(height: 6),
        Text(tr('Try asking NeuroDesk to do something'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textLight)),
        const SizedBox(height: 22),
        _GradientPill(label: 'Open Chat', icon: Icons.chat_bubble_rounded, onTap: () => ref.read(mainTabProvider.notifier).goIndex(1)),
      ]),
    );
  }
}

class _EmptyFilter extends StatelessWidget {
  final HistoryFilter filter;
  final bool searching;
  const _EmptyFilter({required this.filter, required this.searching});

  @override
  Widget build(BuildContext context) {
    final text = searching
        ? 'Nothing matches.'
        : switch (filter) {
            HistoryFilter.failed => 'No failed tasks 🎉',
            HistoryFilter.running => 'Nothing is running right now',
            HistoryFilter.completed => 'No completed tasks yet',
            HistoryFilter.all => 'Nothing here yet',
          };
    return Padding(
      padding: const EdgeInsets.only(top: 60),
      child: Column(children: [
        Icon(searching ? Icons.search_off_rounded : (filter == HistoryFilter.failed ? Icons.celebration_rounded : Icons.inbox_rounded), size: 52, color: AppTheme.textLight.withValues(alpha: 0.7)),
        const SizedBox(height: 12),
        Text(tr(text), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textLight)),
      ]),
    );
  }
}

