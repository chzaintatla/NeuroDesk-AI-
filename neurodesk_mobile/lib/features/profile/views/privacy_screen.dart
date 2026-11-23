import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/core/app_lock.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/notifications/notification_prefs.dart';
import 'package:neurodesk/core/widgets/neuro_kit.dart';
import 'package:neurodesk/features/history/viewmodels/history_viewmodel.dart';
import 'package:neurodesk/features/profile/views/neuro_memory_screen.dart';
import 'package:neurodesk/features/profile/views/profile_screens.dart';
import 'package:neurodesk/features/profile/widgets/profile_kit.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;

/// Privacy choices (chat history, habit learning, confirmation for system actions, hidden lock-screen
/// text), the app lock, and the user's data: download, clear chats or tasks, delete the account.
class PrivacySettingsScreen extends ConsumerStatefulWidget {
  const PrivacySettingsScreen({super.key});

  @override
  ConsumerState<PrivacySettingsScreen> createState() => _PrivacySettingsScreenState();
}

class _PrivacySettingsScreenState extends ConsumerState<PrivacySettingsScreen> {
  bool _saveChats = true;
  bool _learnHabits = true;
  bool? _confirmSystem; // null while loading from the server
  bool _approvalsElsewhere = false; // show approvals on my other device when the app that started the task is not connected
  bool _hideContent = false;
  bool _pinOn = false;
  String? _busy; // which data action is running

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final hide = await NotificationPrefs.hideContent();
    final pin = await AppLockStore.pin();
    if (!mounted) return;
    setState(() {
      _saveChats = p.getBool('privacy_save_chats') ?? true;
      _hideContent = hide;
      _pinOn = pin != null;
    });
    try {
      final prefs = (await apiClient.get('/preferences')).data;
      if (mounted) {
        setState(() {
          _learnHabits = (prefs is Map ? prefs['learn_habits'] : null) != 'off';
          _approvalsElsewhere = (prefs is Map ? prefs['permission_notify_other_devices'] : null) == 'on';
        });
      }
    } catch (_) {}
    try {
      final r = await apiClient.get('/permissions/settings');
      final system = (r.data as List).cast<Map>().where((m) => m['category'] == 'system').firstOrNull;
      if (mounted) setState(() => _confirmSystem = (system?['mode'] ?? 'ask_every_time') != 'always_allow');
    } catch (_) {
      if (mounted) setState(() => _confirmSystem = true);
    }
  }

  Future<void> _local(String key, bool v) async => (await SharedPreferences.getInstance()).setBool(key, v);

  Future<void> _setConfirmSystem(bool v) async {
    final before = _confirmSystem;
    setState(() => _confirmSystem = v);
    try {
      await apiClient.put('/permissions/settings', body: {'category': 'system', 'mode': v ? 'ask_every_time' : 'always_allow'});
    } catch (e) {
      if (!mounted) return;
      setState(() => _confirmSystem = before);
      showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    }
  }

  Future<void> _setPin(bool on) async {
    if (!on) {
      if (!await confirmAction(context, title: 'Turn off app lock?', message: 'NeuroDesk will open without asking for your PIN.', confirmLabel: 'Turn off', danger: false)) return;
      await AppLockStore.setPin(null);
      if (mounted) setState(() => _pinOn = false);
      return;
    }
    String? first;
    final pin = await Navigator.of(context).push<String>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => PinPad(
          key: ValueKey(first),
          title: first == null ? 'Choose a 4-digit PIN' : 'Enter it again',
          onCancel: () => Navigator.of(ctx).pop(),
          onDone: (typed) {
            if (first == null) {
              set(() => first = typed);
            } else if (typed == first) {
              Navigator.of(ctx).pop(typed);
            } else {
              set(() => first = null);
              showStatusSnackBar(ctx, tr('The PINs did not match. Try again.'), kind: StatusKind.failed);
            }
          },
        ),
      ),
    ));
    if (pin == null) return;
    await AppLockStore.setPin(pin);
    if (!mounted) return;
    setState(() => _pinOn = true);
    showStatusSnackBar(context, tr('App lock is on.'));
  }

  Future<void> _run(String id, Future<String> Function() action) async {
    setState(() => _busy = id);
    try {
      final done = await action();
      if (mounted) showStatusSnackBar(context, done);
    } catch (e) {
      if (mounted) showStatusSnackBar(context, errorMessageOf(e), kind: StatusKind.failed);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<List<Map>> _allConversations() async {
    final out = <Map>[];
    for (final archived in [false, true]) {
      for (var offset = 0;; offset += 200) {
        final page = ((await apiClient.get('/conversations?archived=$archived&limit=200&offset=$offset')).data as List).cast<Map>();
        out.addAll(page);
        if (page.length < 200) break;
      }
    }
    return out;
  }

  Future<String> _download() async {
    final profile = (await apiClient.get('/auth/profile')).data;
    final conversations = <Map>[];
    for (final c in await _allConversations()) {
      final messages = (await apiClient.get('/conversations/${c['id']}/messages?limit=100')).data;
      conversations.add({...c, 'messages': messages is Map ? messages['messages'] : messages});
    }
    final tasks = (await apiClient.get('/commands/history')).data;
    final memory = (await apiClient.get('/memory/?limit=500')).data;
    final export = {'exported_at': DateTime.now().toUtc().toIso8601String(), 'profile': profile, 'conversations': conversations, 'tasks': tasks, 'memory': memory};
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/neurodesk-data-${DateTime.now().millisecondsSinceEpoch}.json');
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(export));
    final saved = await FlutterFileDialog.saveFile(params: SaveFileDialogParams(sourceFilePath: file.path, fileName: 'neurodesk-data.json'));
    return saved == null ? tr('Download cancelled.') : tr('Your data was saved.');
  }

  Future<String> _clearChats() async {
    final all = await _allConversations();
    for (final c in all) {
      await apiClient.delete('/conversations/${c['id']}');
    }
    return trf('{n} conversations deleted.', {'n': all.length});
  }

  Future<String> _clearTasks() async {
    final tasks = ((await apiClient.get('/commands/history')).data as List).cast<Map>();
    var n = 0;
    for (final t in tasks) {
      if (const {'running', 'queued', 'pending', 'awaiting_confirmation'}.contains(t['status'])) continue; // still in progress
      await apiClient.delete('/commands/${t['id']}');
      n++;
    }
    ref.read(historyViewModelProvider.notifier).refresh();
    return trf('{n} tasks deleted.', {'n': n});
  }

  Future<void> _confirmThen(String id, String title, String message, String label, Future<String> Function() action) async {
    if (await confirmAction(context, title: title, message: message, confirmLabel: label, icon: Icons.delete_sweep_rounded)) _run(id, action);
  }

  Future<void> _deleteAccount() async {
    final ok = await confirmAction(
      context,
      title: 'Delete your account?',
      message: 'We will delete your account, conversations, tasks and paired PCs, and email you when it is done. This cannot be undone.',
      confirmLabel: 'Request deletion',
      icon: Icons.person_remove_rounded,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = 'delete');
    final ref = await sendSupportMessage(context, 'delete_account', message: 'Please delete my account and all its data.');
    if (!mounted) return;
    setState(() => _busy = null);
    if (ref != null) showStatusSnackBar(context, trf('Deletion requested (reference {r}). We will email you to confirm.', {'r': ref}));
  }

  Widget _spinnerOr(String id) => _busy == id ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.chevron_right_rounded, color: kChevronGrey);

  @override
  Widget build(BuildContext context) {
    void open(Widget s) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => s));
    final sections = <Widget>[
      SettingsGroup(header: 'Privacy', dividerIndent: 16, children: [
        ToggleRow(
          title: 'Save chat history',
          description: 'Keep your conversations so you can come back to them. When off, this phone forgets each chat once you leave it.',
          value: _saveChats,
          onChanged: (v) {
            setState(() => _saveChats = v);
            _local('privacy_save_chats', v);
          },
        ),
        ToggleRow(
          title: 'Allow AI to learn my habits',
          description: 'Powers Smart Habits: NeuroDesk notices what you do often and suggests it.',
          value: _learnHabits,
          onChanged: (v) async {
            setState(() => _learnHabits = v);
            try {
              await apiClient.put('/preferences', body: {'key': 'learn_habits', 'value': v ? 'on' : 'off'});
            } catch (e) {
              if (!mounted) return;
              setState(() => _learnHabits = !v);
              showStatusSnackBar(this.context, errorMessageOf(e), kind: StatusKind.failed);
            }
          },
        ),
        ToggleRow(
          title: 'Require confirmation for system actions',
          description: 'Ask before shutting down, deleting or closing things. Critical actions always ask.',
          value: _confirmSystem ?? true,
          onChanged: _confirmSystem == null ? null : _setConfirmSystem,
        ),
        ToggleRow(
          title: 'Show approvals on my other device',
          description: 'If the app you started a task in is not connected, also ask on your other NeuroDesk device. Off by default: the request waits for the right app.',
          value: _approvalsElsewhere,
          onChanged: (v) async {
            setState(() => _approvalsElsewhere = v);
            try {
              await apiClient.put('/preferences', body: {'key': 'permission_notify_other_devices', 'value': v ? 'on' : 'off'});
            } catch (e) {
              if (!mounted) return;
              setState(() => _approvalsElsewhere = !v);
              showStatusSnackBar(this.context, errorMessageOf(e), kind: StatusKind.failed);
            }
          },
        ),
        ToggleRow(
          title: 'Hide notification content on lock screen',
          description: 'Show only "NeuroDesk Ai" until the phone is unlocked.',
          value: _hideContent,
          onChanged: (v) {
            setState(() => _hideContent = v);
            NotificationPrefs.setHideContent(v);
          },
        ),
      ]),
      SettingsGroup(header: 'App lock', children: [
        ToggleRow(icon: Icons.pin_rounded, colors: const [Color(0xFF3B82F6), Color(0xFF2563EB)], title: 'PIN lock', description: 'Ask for a 4-digit PIN when NeuroDesk opens', value: _pinOn, onChanged: _setPin),
      ]),
      SettingsGroup(header: 'Your PC', children: [
        SettingsRow(icon: Icons.shield_rounded, colors: NeuroColors.system, title: 'What NeuroDesk may do', subtitle: 'Ask, allow or block each kind of task', onTap: () => open(const DataPrivacyScreen())),
        SettingsRow(icon: Icons.memory_rounded, colors: NeuroColors.habits, title: 'Neuro Memory', subtitle: 'What the AI remembers about you', onTap: () => open(const NeuroMemoryScreen())),
        SettingsRow(icon: Icons.history_edu_rounded, colors: NeuroColors.schedules, title: 'Activity log', subtitle: 'Every task and approval, newest first', onTap: () => open(const ActivityLogScreen())),
      ]),
      SettingsGroup(header: 'Data', children: [
        SettingsRow(icon: Icons.download_rounded, colors: NeuroColors.files, title: 'Download my data', subtitle: 'Profile, chats, tasks and notes as a file', trailing: _spinnerOr('download'), onTap: _busy != null ? null : () => _run('download', _download)),
        SettingsRow(
          icon: Icons.chat_bubble_rounded,
          colors: NeuroColors.amber,
          title: 'Clear chat history',
          trailing: _spinnerOr('chats'),
          onTap: _busy != null ? null : () => _confirmThen('chats', 'Clear chat history?', 'Every conversation, including archived ones, is deleted on all your devices.', 'Clear', _clearChats),
        ),
        SettingsRow(
          icon: Icons.checklist_rounded,
          colors: NeuroColors.automation,
          title: 'Clear task history',
          trailing: _spinnerOr('tasks'),
          onTap: _busy != null ? null : () => _confirmThen('tasks', 'Clear task history?', 'Finished tasks and their results are deleted. Tasks still running are kept.', 'Clear', _clearTasks),
        ),
      ]),
      DangerOutlineButton(label: 'Delete account', icon: Icons.person_remove_rounded, onPressed: _busy != null ? null : _deleteAccount),
    ];
    return SubScreen(
      title: 'Privacy Settings',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [for (var i = 0; i < sections.length; i++) Padding(padding: const EdgeInsets.only(bottom: 20), child: FadeSlideIn.stagger(index: i, child: sections[i]))],
      ),
    );
  }
}
