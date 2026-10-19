import 'dart:async';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/pc_status.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/chat/run_in_chat.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/desktop_pairing_screen.dart';
import 'package:neurodesk/features/profile/views/settings_screens.dart';
import 'package:neurodesk/features/tasks/task_screens.dart';
import 'package:neurodesk/features/tools/views/schedules_screen.dart';

// ----------------------------------------------------------------------------- types

enum _Type { done, failed, schedule, pcOn, pcOff, suggestion, security, update }

enum _Filter { all, unread, tasks, devices, system }

_Type _typeOf(NotificationModel n) {
  final t = '${n.title} ${n.kind}'.toLowerCase();
  if (n.kind == 'task') return t.contains('fail') ? _Type.failed : _Type.done;
  if (n.kind == 'schedule') return _Type.schedule;
  if (n.kind == 'permission' || RegExp(r'security|emergency|approval|blocked').hasMatch(t)) return _Type.security;
  if (RegExp(r'disconnect|offline').hasMatch(t)) return _Type.pcOff;
  if (RegExp(r'connect|online|paired').hasMatch(t)) return _Type.pcOn;
  if (n.kind == 'suggestion' || t.contains('suggest')) return _Type.suggestion;
  return _Type.update;
}

({IconData icon, List<Color> colors}) _look(_Type t) => switch (t) {
      _Type.done => (icon: Icons.check_rounded, colors: const [Color(0xFF34D399), Color(0xFF059669)]),
      _Type.failed => (icon: Icons.close_rounded, colors: NeuroColors.danger),
      _Type.schedule => (icon: Icons.schedule_rounded, colors: NeuroColors.schedules),
      _Type.pcOn => (icon: Icons.desktop_windows_rounded, colors: const [Color(0xFF60A5FA), Color(0xFF2563EB)]),
      _Type.pcOff => (icon: Icons.desktop_access_disabled_rounded, colors: const [Color(0xFFCBD5E1), Color(0xFF64748B)]),
      _Type.suggestion => (icon: Icons.auto_awesome_rounded, colors: NeuroColors.system),
      _Type.security => (icon: Icons.shield_rounded, colors: NeuroColors.danger),
      _Type.update => (icon: Icons.campaign_rounded, colors: NeuroColors.screen),
    };

bool _matches(_Filter f, NotificationModel n) {
  final t = _typeOf(n);
  return switch (f) {
    _Filter.all => true,
    _Filter.unread => !n.isRead,
    _Filter.tasks => t == _Type.done || t == _Type.failed || t == _Type.schedule,
    _Filter.devices => t == _Type.pcOn || t == _Type.pcOff,
    _Filter.system => t == _Type.suggestion || t == _Type.security || t == _Type.update,
  };
}

String _section(DateTime? d) {
  if (d == null) return 'Earlier';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return 'This week';
  return 'Earlier';
}

/// The task text: the first line of a task message (the second line is the error).
String _firstLine(String s) => s.split('\n').first.trim();

/// Same alert repeated in one section (e.g. three identical task failures) shows as one card.
List<(String, List<List<NotificationModel>>)> _grouped(List<NotificationModel> items) {
  final out = <(String, List<List<NotificationModel>>)>[];
  for (final n in items) {
    final s = _section(n.createdAt);
    if (out.isEmpty || out.last.$1 != s) out.add((s, []));
    final groups = out.last.$2;
    final key = '${n.title}|${_firstLine(n.message)}';
    final same = groups.where((g) => '${g.first.title}|${_firstLine(g.first.message)}' == key);
    if (same.isNotEmpty) {
      same.first.add(n);
    } else {
      groups.add([n]);
    }
  }
  return out;
}

const _ink = Color(0xFF1E1B4B);
const _purple = Color(0xFF7C3AED);

// ----------------------------------------------------------------------------- screen

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: _Filter.values.length, vsync: this);
  _Filter _filter = _Filter.all;
  bool _scrolled = false;
  final Set<int> _selected = {};
  final Set<String> _expanded = {};
  final Set<int> _fresh = {}; // arrived while the screen is open: brief purple glow
  bool _cascade = false; // "Mark all read": dots fade top to bottom

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (_tabs.index != _filter.index) setState(() => _filter = _Filter.values[_tabs.index]);
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  NotificationsViewModel get _vm => ref.read(notificationsViewModelProvider.notifier);

  void _markAll() {
    HapticFeedback.lightImpact();
    setState(() => _cascade = true);
    _vm.markAllAsRead();
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _cascade = false);
    });
  }

  void _delete(List<NotificationModel> items, {String? message}) {
    final ids = items.map((n) => n.id).toSet();
    _vm.hide(ids);
    var undone = false;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger
        .showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(message ?? tr('Notification deleted')),
          action: SnackBarAction(label: tr('Undo'), onPressed: () {
            undone = true;
            _vm.restore(items);
          }),
        ))
        .closed
        .then((_) {
      if (!undone) _vm.commitDelete(ids);
    });
  }

  void _toggleRead(List<NotificationModel> items) {
    HapticFeedback.selectionClick();
    final unread = items.any((n) => !n.isRead);
    for (final n in items) {
      unread ? _vm.markAsRead(n.id) : _vm.markAsUnread(n.id);
    }
  }

  void _select(List<NotificationModel> items) {
    HapticFeedback.mediumImpact();
    setState(() {
      final ids = items.map((n) => n.id);
      if (ids.every(_selected.contains)) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  void _open(NotificationModel n) {
    if (!n.isRead) _vm.markAsRead(n.id);
    final nav = Navigator.of(context);
    switch (_typeOf(n)) {
      case _Type.done || _Type.failed || _Type.security:
        if (n.commandId != null) {
          nav.push(MaterialPageRoute(builder: (_) => TaskResultScreen(commandId: n.commandId!, command: _firstLine(n.message))));
        } else {
          _showDetails(n);
        }
      case _Type.schedule:
        nav.push(MaterialPageRoute(builder: (_) => const SchedulesScreen()));
      case _Type.pcOn || _Type.pcOff:
        nav.push(MaterialPageRoute(builder: (_) => const DesktopPairingScreen()));
      case _Type.suggestion:
        runCommandInChat(context, n.message);
      case _Type.update:
        _showDetails(n);
    }
  }

  void _showDetails(NotificationModel n) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (c) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          decoration: BoxDecoration(color: isDark(c) ? const Color(0xFF17153B) : Colors.white, borderRadius: BorderRadius.circular(24)),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              IconTile(icon: _look(_typeOf(n)).icon, colors: _look(_typeOf(n)).colors, size: 40),
              const SizedBox(width: 12),
              Expanded(child: Text(tr(n.title), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: NeuroColors.title(c)))),
            ]),
            const SizedBox(height: 14),
            SelectableText(n.message, style: TextStyle(fontSize: 14, height: 1.45, color: NeuroColors.body(c))),
            if (n.timeAgo.isNotEmpty) ...[const SizedBox(height: 10), Text(tr(n.timeAgo), style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)))],
          ]),
        ),
      ),
    );
  }

  Future<void> _reconnect() async {
    await ref.read(pcStatusProvider.notifier).refresh();
    if (!mounted) return;
    final ok = ref.read(pcStatusProvider).reachable;
    showActionResult(context, ok ? tr('Your PC is connected') : tr('Still can\'t reach your PC. Make sure NeuroDesk is running on it.'), ok: ok, retry: ok ? null : _reconnect);
  }

  Future<void> _clearAll() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Clear all notifications?')),
        content: Text(tr('This removes every notification from this list.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Clear all'), style: const TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (yes == true) _vm.clearAll();
  }

  void _openSettings() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationPrefsScreen()));

  @override
  Widget build(BuildContext context) {
    ref.listen(notificationsViewModelProvider, (prev, next) {
      final before = prev?.value;
      final now = next.value;
      if (before == null || now == null) return;
      final added = now.where((n) => !before.any((b) => b.id == n.id) && n.id > (before.isEmpty ? 0 : before.first.id)).map((n) => n.id).toList();
      if (added.isEmpty) return;
      setState(() => _fresh.addAll(added));
      Future.delayed(const Duration(milliseconds: 1600), () {
        if (mounted) setState(() => _fresh.removeAll(added));
      });
    });

    final state = ref.watch(notificationsViewModelProvider);
    final unread = ref.watch(unreadNotificationsProvider);
    final offline = ref.watch(notificationsOfflineProvider);
    final all = state.value ?? const <NotificationModel>[];
    final dark = isDark(context);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.overlayFor(Theme.of(context).brightness),
      child: PopScope(
        canPop: _selected.isEmpty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) setState(_selected.clear);
        },
        child: Scaffold(
          backgroundColor: Colors.transparent,
          extendBody: true,
          body: PageBackground(
            child: SafeArea(
              bottom: false,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(dark, unread, all),
                AnimatedSize(
                  duration: kAnimFast,
                  child: offline ? const _OfflineBanner() : const SizedBox(width: double.infinity),
                ),
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                        final s = n.metrics.pixels > 4;
                        if (s != _scrolled) setState(() => _scrolled = s);
                      }
                      return false;
                    },
                    child: RefreshIndicator(
                      color: _purple,
                      backgroundColor: dark ? const Color(0xFF1C1745) : Colors.white,
                      onRefresh: _vm.refresh,
                      child: state.when(
                        loading: () => const _Shimmer(),
                        error: (e, _) => _message(icon: Icons.cloud_off_rounded, title: tr('Can\'t reach server'), body: '$e', button: tr('Try again'), onButton: _vm.refresh),
                        data: (items) => AnimatedSwitcher(
                          duration: kAnimFast,
                          child: KeyedSubtree(key: ValueKey(_filter), child: _list(items)),
                        ),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
          bottomNavigationBar: AnimatedSwitcher(
            duration: kAnimFast,
            transitionBuilder: (c, a) => SizeTransition(sizeFactor: a, child: c),
            child: _selected.isEmpty ? const SizedBox.shrink() : _bulkBar(all),
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------- header

  Widget _header(bool dark, int unread, List<NotificationModel> all) {
    final selecting = _selected.isNotEmpty;
    return AnimatedContainer(
      duration: kAnimFast,
      decoration: BoxDecoration(boxShadow: _scrolled ? [BoxShadow(color: _ink.withValues(alpha: dark ? 0.4 : 0.08), blurRadius: 14, offset: const Offset(0, 6))] : null),
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: AnimatedContainer(
            duration: kAnimFast,
            color: _scrolled ? (dark ? const Color(0xFF0F0C2E) : Colors.white).withValues(alpha: 0.85) : Colors.transparent,
            padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                GlassBackButton(icon: selecting ? Icons.close_rounded : Icons.arrow_back_rounded, onPressed: selecting ? () => setState(_selected.clear) : null),
                const SizedBox(width: 12),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: kAnimFast,
                    child: Column(
                      key: ValueKey(selecting),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(selecting ? trf('{n} selected', {'n': _selected.length}) : tr('Notifications'),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: dark ? NeuroColors.title(context) : _ink, height: 1.15)),
                        if (!selecting)
                          Text(unread == 0 ? tr('All caught up') : trf('{n} unread', {'n': unread}),
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: dark ? const Color(0xFFB9A6FF) : _purple)),
                      ],
                    ),
                  ),
                ),
                if (!selecting) ...[
                  AnimatedOpacity(
                    duration: kAnimFast,
                    opacity: unread > 0 ? 1 : 0.4,
                    child: _GlassIconButton(icon: Icons.done_all_rounded, tooltip: tr('Mark all read'), onTap: unread > 0 ? _markAll : null),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    tooltip: tr('More'),
                    offset: const Offset(0, 46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    color: dark ? const Color(0xFF1C1745) : Colors.white,
                    onSelected: (v) => v == 'settings' ? _openSettings() : _clearAll(),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'settings', child: Row(children: [const Icon(Icons.tune_rounded, size: 20), const SizedBox(width: 12), Text(tr('Notification settings'))])),
                      PopupMenuItem(
                        value: 'clear',
                        enabled: all.isNotEmpty,
                        child: Row(children: [const Icon(Icons.delete_sweep_rounded, size: 20, color: Colors.red), const SizedBox(width: 12), Text(tr('Clear all'), style: const TextStyle(color: Colors.red))]),
                      ),
                    ],
                    child: const _GlassIconButton(icon: Icons.more_vert_rounded),
                  ),
                ] else
                  TextButton(
                    onPressed: () => setState(() => _selected.addAll(all.where((n) => _matches(_filter, n)).map((n) => n.id))),
                    child: Text(tr('Select all'), style: TextStyle(color: accentOf(context), fontWeight: FontWeight.w700)),
                  ),
              ]),
              const SizedBox(height: 12),
              _tabBar(dark, all, unread),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _tabBar(bool dark, List<NotificationModel> all, int unread) {
    final counts = {for (final f in _Filter.values) f: f == _Filter.unread ? unread : all.where((n) => _matches(f, n) && !n.isRead).length};
    const labels = {_Filter.all: 'All', _Filter.unread: 'Unread', _Filter.tasks: 'Tasks', _Filter.devices: 'Devices', _Filter.system: 'System'};
    return Container(
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: NeuroColors.glass(context), borderRadius: BorderRadius.circular(22), border: Border.all(color: NeuroColors.border(context))),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        dividerColor: Colors.transparent,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        splashFactory: NoSplash.splashFactory,
        indicatorSize: TabBarIndicatorSize.tab,
        indicator: BoxDecoration(
          gradient: kBrandGradient,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        labelPadding: const EdgeInsets.symmetric(horizontal: 14),
        labelColor: Colors.white,
        unselectedLabelColor: NeuroColors.muted(context),
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        tabs: [
          for (final f in _Filter.values)
            Tab(
              height: 36,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(tr(labels[f]!)),
                if (f != _Filter.all && counts[f]! > 0) ...[
                  const SizedBox(width: 6),
                  AnimatedContainer(
                    duration: kAnimFast,
                    constraints: const BoxConstraints(minWidth: 20),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: _filter == f ? Colors.white.withValues(alpha: 0.25) : _purple.withValues(alpha: dark ? 0.3 : 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(badgeCount(counts[f]!),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _filter == f ? Colors.white : (dark ? const Color(0xFFB9A6FF) : _purple))),
                  ),
                ],
              ]),
            ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------- list

  Widget _list(List<NotificationModel> items) {
    if (items.isEmpty) return const _AllCaughtUp();
    final visible = items.where((n) => _matches(_filter, n)).toList();
    if (visible.isEmpty) {
      final what = switch (_filter) {
        _Filter.unread => 'No unread notifications',
        _Filter.tasks => 'No task notifications',
        _Filter.devices => 'No device notifications',
        _ => 'No system notifications',
      };
      return _message(icon: Icons.notifications_off_outlined, title: tr(what), body: tr('Try another tab, or pull down to refresh.'));
    }
    final bottom = MediaQuery.paddingOf(context).bottom + (_selected.isEmpty ? 24 : 96);
    var index = 0;
    final unreadOrder = {for (final (i, n) in visible.where((n) => !n.isRead).indexed) n.id: i};
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        for (final (section, groups) in _grouped(visible))
          SliverMainAxisGroup(slivers: [
            SliverPersistentHeader(pinned: true, delegate: _SectionHeader(tr(section))),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.list(children: [
                for (final g in groups) _card(g, index++, unreadOrder),
              ]),
            ),
          ]),
        SliverToBoxAdapter(child: SizedBox(height: bottom)),
      ],
    );
  }

  Widget _card(List<NotificationModel> group, int index, Map<int, int> unreadOrder) {
    final n = group.first;
    final key = '${n.title}|${_firstLine(n.message)}|${n.id}';
    final expanded = _expanded.contains(key);
    final selecting = _selected.isNotEmpty;
    final selected = group.every((g) => _selected.contains(g.id));
    final cascadeDelay = _cascade ? Duration(milliseconds: 40 * (unreadOrder[n.id] ?? 0).clamp(0, 15)) : Duration.zero;

    Widget one(NotificationModel m, {int count = 1, bool child = false}) => _NotificationCard(
          n: m,
          type: _typeOf(m),
          count: count,
          expanded: expanded,
          nested: child,
          selected: selected,
          fresh: _fresh.contains(m.id),
          dotDelay: cascadeDelay,
          onTap: selecting ? () => _select(group) : () => _open(m),
          onLongPress: () => _select(group),
          onToggleExpand: count > 1 ? () => setState(() => expanded ? _expanded.remove(key) : _expanded.add(key)) : null,
          actions: selecting ? const [] : _actionsFor(m, group),
        );

    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      one(n, count: group.length),
      AnimatedSize(
        duration: kAnimFast,
        curve: kAnimCurve,
        alignment: Alignment.topCenter,
        child: expanded && group.length > 1
            ? Padding(
                padding: const EdgeInsets.only(left: 20, top: 6),
                child: Column(children: [
                  for (final m in group.skip(1)) Padding(padding: const EdgeInsets.only(bottom: 6), child: one(m, child: true)),
                ]),
              )
            : const SizedBox(width: double.infinity),
      ),
    ]);

    return FadeSlideIn.stagger(
      key: ValueKey('n-${n.id}'),
      index: index,
      step: const Duration(milliseconds: 40),
      offset: const Offset(0, 12),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: selecting
            ? body
            : Dismissible(
                key: ValueKey('d-${n.id}'),
                resizeDuration: const Duration(milliseconds: 250),
                movementDuration: const Duration(milliseconds: 250),
                background: const _SwipeBg(left: true),
                secondaryBackground: const _SwipeBg(left: false),
                confirmDismiss: (dir) async {
                  if (dir == DismissDirection.startToEnd) {
                    _toggleRead(group);
                    return false;
                  }
                  return true;
                },
                onDismissed: (_) => _delete(group, message: group.length > 1 ? trf('{n} notifications deleted', {'n': group.length}) : null),
                child: body,
              ),
      ),
    );
  }

  List<Widget> _actionsFor(NotificationModel n, List<NotificationModel> group) {
    switch (_typeOf(n)) {
      case _Type.failed:
        return [
          _Pill(label: tr('Retry'), icon: Icons.refresh_rounded, primary: true, onTap: () {
            if (!n.isRead) _vm.markAsRead(n.id);
            runCommandInChat(context, _firstLine(n.message));
          }),
          _Pill(label: tr('Details'), onTap: () => _open(n)),
        ];
      case _Type.pcOff:
        return [_Pill(label: tr('Reconnect'), icon: Icons.sync_rounded, primary: true, onTap: _reconnect)];
      case _Type.suggestion:
        return [
          _Pill(label: tr('Do it'), icon: Icons.bolt_rounded, primary: true, onTap: () => _open(n)),
          _Pill(label: tr('Dismiss'), onTap: () => _delete(group)),
        ];
      case _Type.schedule:
        return [_Pill(label: tr('View schedule'), onTap: () => _open(n))];
      default:
        return const [];
    }
  }

  Widget _bulkBar(List<NotificationModel> all) {
    final chosen = all.where((n) => _selected.contains(n.id)).toList();
    final anyUnread = chosen.any((n) => !n.isRead);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.paddingOf(context).bottom + 12),
      child: GlassCard(
        radius: 22,
        padding: const EdgeInsets.all(8),
        child: Row(children: [
          Expanded(
            child: _Pill(
              label: anyUnread ? tr('Mark read') : tr('Mark unread'),
              icon: anyUnread ? Icons.done_all_rounded : Icons.mark_email_unread_outlined,
              primary: true,
              big: true,
              onTap: () {
                if (anyUnread) {
                  _vm.markManyRead(_selected.toList());
                } else {
                  for (final n in chosen) {
                    _vm.markAsUnread(n.id);
                  }
                }
                setState(_selected.clear);
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Pill(
              label: tr('Delete'),
              icon: Icons.delete_outline_rounded,
              danger: true,
              big: true,
              onTap: () {
                _delete(chosen, message: trf('{n} notifications deleted', {'n': chosen.length}));
                setState(_selected.clear);
              },
            ),
          ),
        ]),
      ),
    );
  }

  Widget _message({required IconData icon, required String title, required String body, String? button, Future<void> Function()? onButton}) {
    return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
      SizedBox(height: MediaQuery.sizeOf(context).height * 0.16),
      Center(child: IconTile(icon: icon, colors: NeuroColors.system, size: 64)),
      const SizedBox(height: 16),
      Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
      const SizedBox(height: 6),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 40), child: Text(body, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: NeuroColors.muted(context)))),
      if (button != null) ...[const SizedBox(height: 18), Center(child: GradientPillButton(label: button, height: 44, onTap: () => onButton?.call()))],
    ]);
  }
}

// ----------------------------------------------------------------------------- card

class _NotificationCard extends StatefulWidget {
  const _NotificationCard({
    required this.n,
    required this.type,
    required this.count,
    required this.expanded,
    required this.nested,
    required this.selected,
    required this.fresh,
    required this.dotDelay,
    required this.onTap,
    required this.onLongPress,
    required this.onToggleExpand,
    required this.actions,
  });
  final NotificationModel n;
  final _Type type;
  final int count;
  final bool expanded;
  final bool nested;
  final bool selected;
  final bool fresh;
  final Duration dotDelay;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback? onToggleExpand;
  final List<Widget> actions;

  @override
  State<_NotificationCard> createState() => _NotificationCardState();
}

class _NotificationCardState extends State<_NotificationCard> {
  late bool _unread = !widget.n.isRead;
  Timer? _t;

  @override
  void didUpdateWidget(_NotificationCard old) {
    super.didUpdateWidget(old);
    final unread = !widget.n.isRead;
    if (unread == _unread) return;
    _t?.cancel();
    if (!unread && widget.dotDelay > Duration.zero) {
      _t = Timer(widget.dotDelay, () {
        if (mounted) setState(() => _unread = false);
      });
    } else {
      _unread = unread;
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final n = widget.n;
    final look = _look(widget.type);
    final unreadBg = dark ? const Color(0xFF241C57) : const Color(0xFFF5F3FF);
    final glass = NeuroColors.glass(context);
    const dur = Duration(milliseconds: 250);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          widget.fresh
              ? BoxShadow(color: const Color(0xFF8B5CF6).withValues(alpha: 0.55), blurRadius: 22, spreadRadius: 1)
              : BoxShadow(color: _ink.withValues(alpha: dark ? 0.25 : 0.05), blurRadius: 12, offset: const Offset(0, 4)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: AnimatedContainer(
            duration: dur,
            decoration: BoxDecoration(
              color: widget.selected ? _purple.withValues(alpha: dark ? 0.28 : 0.12) : (_unread ? unreadBg : glass),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: widget.selected ? _purple.withValues(alpha: 0.7) : NeuroColors.border(context), width: widget.selected ? 1.5 : 1),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(children: [
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: AnimatedOpacity(
                    duration: dur,
                    opacity: _unread ? 1 : 0,
                    child: Container(width: 4, decoration: const BoxDecoration(gradient: LinearGradient(colors: [AccentColor(0), AccentColor(1)], begin: Alignment.topCenter, end: Alignment.bottomCenter))),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    AnimatedSwitcher(
                      duration: kAnimFast,
                      transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                      child: widget.selected
                          ? const IconTile(key: ValueKey('sel'), icon: Icons.check_rounded, colors: [Color(0xFFA78BFA), Color(0xFF7C3AED)], size: 44)
                          : IconTile(key: const ValueKey('ico'), icon: look.icon, colors: look.colors, size: widget.nested ? 36 : 44),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(
                            child: Text(
                              _titleText(n),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 15, fontWeight: _unread ? FontWeight.w600 : FontWeight.w500, color: NeuroColors.body(context)),
                            ),
                          ),
                          if (widget.count > 1) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: _purple.withValues(alpha: dark ? 0.3 : 0.12), borderRadius: BorderRadius.circular(10)),
                              child: Text('×${widget.count}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: dark ? const Color(0xFFB9A6FF) : _purple)),
                            ),
                          ],
                          const SizedBox(width: 8),
                          AnimatedOpacity(
                            duration: dur,
                            opacity: _unread ? 1 : 0,
                            child: AnimatedScale(
                              duration: dur,
                              scale: _unread ? 1 : 0.4,
                              child: Container(width: 8, height: 8, decoration: const BoxDecoration(shape: BoxShape.circle, gradient: kBrandGradient)),
                            ),
                          ),
                        ]),
                        if (_bodyText(n).isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(_bodyText(n), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, height: 1.35, color: NeuroColors.muted(context))),
                        ],
                        const SizedBox(height: 6),
                        Row(children: [
                          if (n.timeAgo.isNotEmpty) Text(tr(_ago(n)), style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF))),
                          const Spacer(),
                          if (widget.onToggleExpand != null)
                            GestureDetector(
                              onTap: widget.onToggleExpand,
                              behavior: HitTestBehavior.opaque,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: AnimatedRotation(
                                  duration: kAnimFast,
                                  turns: widget.expanded ? 0.5 : 0,
                                  child: Icon(Icons.keyboard_arrow_down_rounded, size: 22, color: NeuroColors.muted(context)),
                                ),
                              ),
                            ),
                        ]),
                        if (widget.actions.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(spacing: 8, runSpacing: 8, children: widget.actions),
                        ],
                      ]),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// "Task failed: Find the apps installed" — tasks show what was run in the title.
  String _titleText(NotificationModel n) {
    if (n.kind == 'task' && n.message.trim().isNotEmpty) return '${tr(n.title)}: ${_firstLine(n.message)}';
    return tr(n.title);
  }

  String _bodyText(NotificationModel n) {
    if (n.kind == 'task') return n.message.split('\n').skip(1).join(' ').trim();
    return tr(n.message);
  }

  /// "5 min ago" style.
  String _ago(NotificationModel n) {
    final d = n.createdAt;
    if (d == null || lang == 'ur') return n.timeAgo;
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} hour${diff.inHours == 1 ? '' : 's'} ago';
    return n.timeAgo;
  }
}

// ----------------------------------------------------------------------------- small pieces

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({required this.icon, this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final b = ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(shape: BoxShape.circle, color: NeuroColors.glass(context), border: Border.all(color: NeuroColors.border(context))),
          child: Icon(icon, size: 20, color: accentOf(context)),
        ),
      ),
    );
    if (onTap == null) return tooltip == null ? b : Tooltip(message: tooltip!, child: b);
    return Tooltip(message: tooltip ?? '', child: PressScale(child: GestureDetector(onTap: onTap, child: b)));
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.onTap, this.icon, this.primary = false, this.danger = false, this.big = false});
  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final fg = primary ? Colors.white : (danger ? const Color(0xFFDC2626) : accentOf(context));
    return PressScale(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: big ? 44 : 30,
          padding: EdgeInsets.symmetric(horizontal: big ? 16 : 12),
          decoration: BoxDecoration(
            gradient: primary ? kBrandGradient : null,
            color: primary ? null : (danger ? const Color(0xFFDC2626).withValues(alpha: 0.1) : NeuroColors.glass(context)),
            borderRadius: BorderRadius.circular(big ? 16 : 15),
            border: primary ? null : Border.all(color: danger ? const Color(0xFFDC2626).withValues(alpha: 0.3) : NeuroColors.border(context)),
            boxShadow: primary ? [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 8, offset: const Offset(0, 3))] : null,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
            if (icon != null) ...[Icon(icon, size: big ? 18 : 15, color: fg), const SizedBox(width: 5)],
            Text(label, style: TextStyle(fontSize: big ? 14 : 12.5, fontWeight: FontWeight.w700, color: fg)),
          ]),
        ),
      ),
    );
  }
}

class _SwipeBg extends StatelessWidget {
  const _SwipeBg({required this.left});
  final bool left; // swiping right: mark read/unread; swiping left: delete

  @override
  Widget build(BuildContext context) {
    final colors = left ? const [Color(0xFF8B5CF6), Color(0xFF6D4AFF)] : const [Color(0xFFF87171), Color(0xFFDC2626)];
    return Container(
      alignment: left ? Alignment.centerLeft : Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(gradient: LinearGradient(colors: left ? colors : colors.reversed.toList()), borderRadius: BorderRadius.circular(16)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(left ? Icons.mark_email_read_rounded : Icons.delete_outline_rounded, color: Colors.white),
        const SizedBox(width: 8),
        Text(tr(left ? 'Read / unread' : 'Delete'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

class _SectionHeader extends SliverPersistentHeaderDelegate {
  _SectionHeader(this.label);
  final String label;

  @override
  double get minExtent => 36;
  @override
  double get maxExtent => 36;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final dark = isDark(context);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: overlapsContent ? 14 : 0, sigmaY: overlapsContent ? 14 : 0),
        child: Container(
          color: overlapsContent ? (dark ? const Color(0xFF0F0C2E) : const Color(0xFFF5F3FF)).withValues(alpha: 0.8) : Colors.transparent,
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
          alignment: Alignment.centerLeft,
          child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280))),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_SectionHeader old) => old.label != label;
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFBBF24).withValues(alpha: isDark(context) ? 0.18 : 0.16),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.5)),
        ),
        child: Row(children: [
          const Icon(Icons.cloud_off_rounded, size: 18, color: Color(0xFFD97706)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(tr('Can\'t reach server — showing saved notifications'),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: isDark(context) ? const Color(0xFFFCD34D) : const Color(0xFF92400E))),
          ),
        ]),
      );
}

class _AllCaughtUp extends StatelessWidget {
  const _AllCaughtUp();

  @override
  Widget build(BuildContext context) {
    return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
      SizedBox(height: MediaQuery.sizeOf(context).height * 0.14),
      Center(
        child: Floating(
          child: SizedBox(
            width: 120,
            height: 110,
            child: Stack(alignment: Alignment.center, children: [
              Image.asset('assets/images/Robot.png', width: 96, height: 96, fit: BoxFit.contain, errorBuilder: (_, _, _) => const Icon(Icons.smart_toy, size: 80, color: _purple)),
              const Positioned(right: 4, bottom: 4, child: IconTile(icon: Icons.notifications_rounded, colors: NeuroColors.amber, size: 36)),
            ]),
          ),
        ),
      ),
      const SizedBox(height: 18),
      Text('${tr('You\'re all caught up')} 🎉', textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: NeuroColors.title(context))),
      const SizedBox(height: 6),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Text(tr('We\'ll let you know when your PC finishes a task'), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: NeuroColors.muted(context))),
      ),
      const SizedBox(height: 22),
      Center(
        child: GlassCard(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationPrefsScreen())),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.tune_rounded, size: 18, color: accentOf(context)),
            const SizedBox(width: 8),
            Text(tr('Notification settings'), style: TextStyle(fontWeight: FontWeight.w700, color: accentOf(context))),
          ]),
        ),
      ),
    ]);
  }
}

/// Glass placeholder cards with a light sweep while loading.
class _Shimmer extends StatefulWidget {
  const _Shimmer();

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final base = dark ? const Color(0xFF1C1745) : const Color(0xFFEDE9FE);
    final hi = dark ? const Color(0xFF2E2766) : Colors.white;
    Widget bar(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: base, borderRadius: BorderRadius.circular(6)));
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (r) => LinearGradient(
          colors: [base, hi, base],
          stops: const [0.35, 0.5, 0.65],
          begin: Alignment(-1.6 + 3.2 * _c.value, -0.3),
          end: Alignment(-0.6 + 3.2 * _c.value, 0.3),
        ).createShader(r),
        child: child,
      ),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        children: [
          for (var i = 0; i < 6; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: NeuroColors.glass(context), borderRadius: BorderRadius.circular(16), border: Border.all(color: NeuroColors.border(context))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(width: 44, height: 44, decoration: BoxDecoration(color: base, borderRadius: BorderRadius.circular(13))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    bar(160, 14),
                    const SizedBox(height: 8),
                    bar(double.infinity, 11),
                    const SizedBox(height: 6),
                    bar(120, 11),
                  ]),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}
