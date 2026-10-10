import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/widgets/chat_markdown.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import '../viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/views/conversation_drawer.dart';
import 'package:neurodesk/features/chat/views/desktop_state_sheet.dart';
import 'package:neurodesk/core/widgets/ui_kit.dart';
import 'package:neurodesk/features/tasks/task_screens.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:neurodesk/core/widgets/permission_actions.dart';
import 'package:neurodesk/features/files/file_viewer_screen.dart';
import 'package:neurodesk/core/i18n.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scroll = ScrollController();
  Timer? _listRefresh;
  // false = chat mode, true = desktop execution mode
  bool _desktopMode = true;
  StreamSubscription<String>? _wsSub;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels <= 120) _maybeLoadOlder();
    });
    // pick up where the user left off
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(conversationControllerProvider.notifier).restoreLast());
    // Connect WS to paired device channel so command_result events are received.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getInt('paired_device_id');
      final ws = ref.read(webSocketServiceProvider);
      if (deviceId != null && !ws.isConnected) {
        await ws.connect(deviceId);
      }
      _wsSub = ws.messages.listen(_handleWsMessage);
    });
  }

  void _handleWsMessage(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      // Backend messages are wrapped in {message_id, type, task_id, timestamp,
      // payload}; fall back to the older flat {event, ...} shape too.
      final type = data['type'] as String? ?? data['event'] as String? ?? '';
      final payload = (data['payload'] as Map?)?.cast<String, dynamic>() ?? data;

      if (type == 'ws.reconnected') {
        ref.read(chatViewModelProvider.notifier).resyncTasks();
        return;
      }

      if (type == 'task.result' || type == 'command_result') {
        final status = payload['status'] as String? ?? 'unknown';
        final output = payload['output'] as String? ?? '';
        final fileId = payload['file_id'] as String?;
        final fileName = payload['file_name'] as String?;
        final commandId = payload['command_id'] as int?;
        final vm = ref.read(chatViewModelProvider.notifier);
        if (status == 'running') {
          // The PC picked the task up (it may have been queued while offline).
          if (commandId != null) vm.markRunning(commandId);
          return;
        }
        final displayStatus = _mapStatus(status);
        final displayOutput = fileId != null
            ? '$output\n__file_id:$fileId\n__file_name:${fileName ?? "file"}'
            : output;
        vm.updateTaskStatus(commandId, displayStatus, displayOutput);
      } else if (type == 'confirm_required') {
        final commandId = payload['command_id'] as int?;
        final commandText = payload['command_text'] as String? ?? 'destructive operation';
        if (commandId != null) {
          ref.read(chatViewModelProvider.notifier).showConfirmPrompt(commandId, commandText);
        }
      } else if (type == 'clarification') {
        final commandId = payload['command_id'] as int?;
        final intent = payload['intent'] as String? ?? '';
        final options = (payload['options'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
        if (commandId != null) {
          ref.read(chatViewModelProvider.notifier).showClarificationPrompt(commandId, intent, options, question: payload['question'] as String?);
        }
      } else if (type == 'permission.request') {
        final commandId = payload['command_id'] as int?;
        final requestId = payload['request_id'] as int?;
        final commandText = payload['command_text'] as String? ?? 'this action';
        final category = payload['category'] as String? ?? 'general';
        final riskLevel = payload['risk_level'] as String? ?? 'sensitive';
        if (commandId != null && requestId != null) {
          ref.read(chatViewModelProvider.notifier)
              .showPermissionPrompt(requestId, commandId, category, riskLevel, commandText);
        }
      } else if (type == 'conversation.updated') {
        final id = payload['conversation_id'] as int?;
        final title = payload['title'] as String?;
        if (id != null && title != null) ref.read(conversationControllerProvider.notifier).onServerTitle(id, title);
      } else if (type == 'chat.message') {
        final message = (payload['message'] as Map?)?.cast<String, dynamic>();
        if (message != null && message['message_type'] == 'task' && payload['conversation_id'] == ref.read(conversationControllerProvider).activeId) {
          ref.read(chatViewModelProvider.notifier).addServerTask(message);
        }
        _listRefresh?.cancel();
        _listRefresh = Timer(const Duration(seconds: 1), () => ref.read(conversationControllerProvider.notifier).refreshList());
      } else if (type == 'notification.new') {
        // Saved by the server (title, text, time) and shown in the phone's notification shade when the app is in the background.
        ref.read(notificationsViewModelProvider.notifier).onLive(payload);
      } else if (type == 'permission.response') {
        final decision = payload['decision'] as String? ?? 'denied';
        if (decision == 'denied') {
          ref.read(chatViewModelProvider.notifier).updateTaskStatus(
              payload['command_id'] as int?, 'Denied', 'This action was blocked by your permission settings.');
        }
      }
    } catch (_) {}
  }

  String _mapStatus(String status) => taskStatusLabel(status);

  @override
  void dispose() {
    _wsSub?.cancel();
    _inputController.dispose();
    _listRefresh?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _handleSubmitted(String value) {
    if (value.isEmpty) return;
    final vm = ref.read(chatViewModelProvider.notifier);
    if (vm.isLoading) return;

    if (_desktopMode) {
      vm.sendToDesktop(value);
    } else {
      vm.sendCommand(value);
    }
    _inputController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final messages = ref.watch(chatViewModelProvider);
    final vm = ref.read(chatViewModelProvider.notifier);
    final connected = ref.watch(webSocketServiceProvider).isConnected;
    final conv = ref.watch(conversationControllerProvider);

    ref.listen(chatViewModelProvider, (prev, next) {
      if ((prev?.length ?? 0) == next.length) return;
      // older messages added above the current ones must not drag the view to the bottom
      if (prev != null && prev.isNotEmpty && next.isNotEmpty && identical(prev.last, next.last)) return;
      (prev == null || prev.isEmpty) ? _jumpToEnd() : _scrollToEnd();
    });

    return Scaffold(
      drawer: const ConversationDrawer(),
      body: PageBackground(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 6, 8),
                child: Row(
                  children: [
                    Builder(
                      builder: (ctx) => IconButton(icon: const Icon(Icons.menu_rounded), tooltip: tr('Conversations'), onPressed: () => Scaffold.of(ctx).openDrawer()),
                    ),
                    const RobotAvatar(size: 40),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnimatedSwitcher(
                            duration: kAnimFast,
                            child: Text(tr(conv.activeTitle), key: ValueKey(conv.activeTitle), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppTheme.textDark, fontSize: 18, fontWeight: FontWeight.w800)),
                          ),
                          Row(children: [
                            Container(width: 8, height: 8, decoration: BoxDecoration(color: connected ? AppTheme.successGreen : Colors.orange, shape: BoxShape.circle)),
                            const SizedBox(width: 6),
                            Text(tr(connected ? 'Online' : 'Connecting...'), style: TextStyle(color: connected ? AppTheme.successGreen : Colors.orange, fontSize: 12.5, fontWeight: FontWeight.w600)),
                          ]),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: tr('New conversation'),
                      icon: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(gradient: AppTheme.brandGradient, borderRadius: BorderRadius.circular(12)),
                        child: const Icon(Icons.add, color: Colors.white, size: 20),
                      ),
                      onPressed: () => ref.read(conversationControllerProvider.notifier).startNew(),
                    ),
                    PopupMenuButton<String>(
                      tooltip: tr('Options'),
                      icon: Icon(Icons.more_vert, color: AppTheme.textDark),
                      onSelected: _onMenu,
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'mode', child: Text(tr(_desktopMode ? 'Switch to chat only' : 'Run commands on my PC'))),
                        PopupMenuItem(value: 'state', child: Text(tr('What NeuroDesk sees on my PC'))),
                        if (conv.activeId != null) PopupMenuItem(value: 'rename', child: Text(tr('Rename conversation'))),
                        if (conv.activeId != null) PopupMenuItem(value: 'delete', child: Text(tr('Delete conversation'), style: TextStyle(color: Colors.red))),
                      ],
                    ),
                  ],
                ),
              ),
              if (!_desktopMode)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                  child: Text(tr('Chat only: nothing will run on your PC. Use the menu to switch back.'), style: TextStyle(color: Colors.orange, fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              Expanded(
                child: vm.loadingConversation
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        itemCount: messages.length + (messages.isEmpty ? 1 : 0) + ((vm.hasMoreOlder || vm.loadingOlder) ? 1 : 0),
                        itemBuilder: (context, index) {
                          final hasTop = vm.hasMoreOlder || vm.loadingOlder;
                          if (hasTop && index == 0) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Center(
                                child: vm.loadingOlder
                                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
                                    : TextButton(onPressed: _maybeLoadOlder, child: Text(tr('Load earlier messages'))),
                              ),
                            );
                          }
                          final idx = index - (hasTop ? 1 : 0);
                          if (messages.isEmpty) return _buildGreeting(showSuggestions: true);
                          final msg = messages[idx];
                          if (msg.isUser) {
                            return FadeSlideIn(key: ValueKey('u${msg.timestamp}$idx${msg.text.hashCode}'), offset: const Offset(36, 0), duration: kAnimFast * 1.5, child: _buildUserMessage(msg));
                          }
                          if (msg.isTask) {
                            return FadeSlideIn(key: ValueKey('t${msg.commandId ?? idx}'), duration: kAnimFast * 1.5, child: _buildTaskMessage(msg, isLast: idx == messages.length - 1));
                          }
                          return FadeSlideIn(
                            key: ValueKey('s${msg.timestamp}$idx${msg.text.hashCode}'),
                            offset: const Offset(-36, 0),
                            duration: kAnimFast * 1.5,
                            child: _buildSystemMessage(msg, isLoading: idx == messages.length - 1 && vm.isLoading),
                          );
                        },
                      ),
              ),
              _buildInput(vm),
            ],
          ),
        ),
      ),
    );
  }

  void _jumpToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  /// Near the top: fetch older messages and keep the same message under the thumb.
  Future<void> _maybeLoadOlder() async {
    final vm = ref.read(chatViewModelProvider.notifier);
    if (!_scroll.hasClients || !vm.hasMoreOlder || vm.loadingOlder) return;
    final extentBefore = _scroll.position.maxScrollExtent;
    final offsetBefore = _scroll.offset;
    await vm.loadOlder();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(offsetBefore + (_scroll.position.maxScrollExtent - extentBefore));
    });
  }

  Future<void> _onMenu(String v) async {
    final cc = ref.read(conversationControllerProvider.notifier);
    final active = ref.read(conversationControllerProvider);
    if (v == 'mode') setState(() => _desktopMode = !_desktopMode);
    if (v == 'state') _showDesktopState();
    if (v == 'rename' && active.activeId != null) {
      final controller = TextEditingController(text: active.activeTitle);
      final title = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Rename conversation')),
          content: TextField(controller: controller, autofocus: true, maxLength: 80, textCapitalization: TextCapitalization.sentences, onSubmitted: (v) => Navigator.pop(ctx, v)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text(tr('Save')))),
          ],
        ),
      );
      if (title != null && title.trim().isNotEmpty && mounted) {
        final ok = await cc.rename(active.activeId!, title.trim());
        if (mounted && !ok) showStatusSnackBar(context, tr('Could not rename it. Check your connection.'), kind: StatusKind.failed);
      }
    }
    if (v == 'delete' && active.activeId != null && mounted) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Delete conversation?')),
          content: Text(tr('It will be removed from your history.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text(tr('Delete')))),
          ],
        ),
      );
      if (sure == true && mounted) {
        final ok = await cc.delete(active.activeId!);
        if (mounted && !ok) showStatusSnackBar(context, tr('Could not delete it. Check your connection.'), kind: StatusKind.failed);
      }
    }
  }

  /// What NeuroDesk currently knows about the PC (it learns from tasks, and can be refreshed from the PC).
  void _showDesktopState() {
    showModalBottomSheet(context: context, isScrollControlled: true, builder: (ctx) => const DesktopStateSheet());
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(_scroll.position.maxScrollExtent + 120, duration: kAnimMedium, curve: Curves.easeOutCubic);
    });
  }

  /// Assistant message: robot avatar on the left, bubble on the right.
  Widget _assistantRow(Widget child, {Color? borderColor}) {
    final dark = isDark(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const RobotAvatar(size: 38),
          const SizedBox(width: 10),
          Flexible(
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
              decoration: BoxDecoration(
                color: dark ? const Color(0xFF17153B) : Colors.white,
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(6), topRight: Radius.circular(20), bottomLeft: Radius.circular(20), bottomRight: Radius.circular(20)),
                border: Border.all(color: borderColor ?? AppTheme.border),
                boxShadow: dark ? null : [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.07), blurRadius: 14, offset: const Offset(0, 5))],
              ),
              child: child,
            ),
          ),
          const SizedBox(width: 24),
        ],
      ),
    );
  }

  Widget _buildGreeting({required bool showSuggestions}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(
          offset: const Offset(-24, 0),
          child: _assistantRow(Text(
            "Hello! I'm NeuroDesk AI \u{1F44B}\nI can help you control your desktop, manage files, browse the web, and automate tasks.\n\nWhat would you like to do today?",
            style: TextStyle(color: AppTheme.textDark, fontSize: 16, height: 1.45),
          )),
        ),
        if (showSuggestions)
          Padding(
            padding: const EdgeInsets.only(left: 48, bottom: 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final s in _suggestions) _chip(s)],
            ),
          ),
      ],
    );
  }

  static const _suggestions = ['Open VS Code', 'Open Chrome', 'Take a screenshot', 'Show system info', 'Find a file'];

  Widget _chip(String label) {
    return PressScale(
      child: GestureDetector(
        onTap: () {
          if (label == 'Find a file') {
            _inputController.text = 'Find my file ';
            _inputController.selection = TextSelection.collapsed(offset: _inputController.text.length);
            return;
          }
          _handleSubmitted(label);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(20), border: Border.all(color: AppTheme.primaryBlue.withValues(alpha: 0.4))),
          child: Text(tr(label), style: TextStyle(color: accentOf(context), fontSize: 13, fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }

  Widget _buildUserMessage(ChatMessage msg) {
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14, left: 56),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        decoration: BoxDecoration(
          gradient: AppTheme.brandGradient,
          borderRadius: const BorderRadius.only(topLeft: Radius.circular(20), topRight: Radius.circular(20), bottomLeft: Radius.circular(20), bottomRight: Radius.circular(6)),
          boxShadow: [BoxShadow(color: AppTheme.primaryBlue.withValues(alpha: 0.3), blurRadius: 12, offset: const Offset(0, 5))],
        ),
        child: Text(tr(msg.text), style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4)),
      ),
    );
  }

  Widget _buildSystemMessage(ChatMessage msg, {bool isLoading = false}) {
    return _assistantRow(
      isLoading
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              TypingDots(color: AppTheme.primaryBlue, size: 6),
              const SizedBox(width: 10),
              Flexible(child: Text(tr('Thinking...'), style: TextStyle(color: AppTheme.textLight, fontStyle: FontStyle.italic))),
            ])
          : ChatMarkdown(tr(msg.text), color: AppTheme.textDark, copyLabel: tr('Copy'), copiedLabel: tr('Copied')),
    );
  }

  /// What people usually do next after a task like this one (filled into the message box, not sent).
  static List<String> followUpsFor(String? command) => ChatScreenFollowUps.forCommand(command);

  Widget _followUps(ChatMessage msg) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Anything else for this task? Keep going here, or start a new chat.'), style: TextStyle(fontSize: 13, color: AppTheme.textLight)),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in followUpsFor(msg.command))
            ActionChip(
              visualDensity: VisualDensity.compact,
              label: Text(f.trim(), style: const TextStyle(fontSize: 12.5)),
              onPressed: () {
                _inputController.text = f;
                _inputController.selection = TextSelection.collapsed(offset: f.length);
              },
            ),
          ActionChip(
            visualDensity: VisualDensity.compact,
            avatar: const Icon(Icons.add, size: 16),
            label: Text(tr('New chat'), style: TextStyle(fontSize: 12.5)),
            onPressed: () => ref.read(conversationControllerProvider.notifier).startNew(),
          ),
        ]),
      ]),
    );
  }

  Widget _buildTaskMessage(ChatMessage msg, {bool isLast = false}) {
    final status = msg.taskStatus ?? 'Pending';
    final running = const {'Running', 'Pending', 'Queued', 'Sending'}.contains(status);
    final failed = const {'Failed', 'Cancelled', 'Denied'}.contains(status);
    final done = status == 'Completed';
    final color = done
        ? AppTheme.successGreen
        : failed
            ? Colors.red
            : running
                ? accentOf(context)
                : status == 'Permission Required' || status == 'Confirm Required'
                    ? Colors.deepOrange
                    : accentOf(context);
    final label = {
      'Running': 'Running on your PC...',
      'Pending': 'Waiting for your PC...',
      'Queued': 'Queued: your PC is offline',
      'Sending': 'Sending...',
      'Completed': 'Task completed!',
      'Failed': 'Task failed',
      'Cancelled': 'Task cancelled',
      'Denied': 'Blocked by your permission settings',
      'Permission Required': 'Needs your approval',
      'Confirm Required': 'Needs your confirmation',
      'Choose': 'Choose one',
    }[status];

    final id = msg.commandId;
    final canOpen = id != null && (running || done || failed);

    return _assistantRow(
      borderColor: (failed || status == 'Permission Required') ? color.withValues(alpha: 0.5) : null,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(msg.text), style: TextStyle(color: AppTheme.textDark, fontSize: 16, height: 1.45)),
          if (label != null) ...[
            const SizedBox(height: 10),
            Row(children: [
              SizedBox(
                width: 22,
                height: 22,
                child: AnimatedSwitcher(
                  duration: kAnimFast,
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                  child: running
                      ? Padding(key: const ValueKey('r'), padding: const EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2.4, color: color))
                      : done
                          ? Icon(Icons.check_circle, key: const ValueKey('d'), color: color, size: 22)
                          : failed
                              ? Icon(Icons.cancel, key: const ValueKey('f'), color: color, size: 22)
                              : Icon(Icons.shield_outlined, key: const ValueKey('p'), color: color, size: 22),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(child: Text(tr(label), style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w600))),
            ]),
          ],
          if (msg.taskOutput != null && msg.taskOutput!.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (msg.taskOutput!.startsWith('__confirm_id:'))
              _buildConfirmButtons(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__clarify:'))
              _buildClarificationOptions(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__choices:'))
              _buildChoices(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__permission:'))
              _buildPermissionButtons(msg.taskOutput!)
            else if (msg.taskOutput!.contains('__file_id:'))
              _buildFileDownloadChip(msg.taskOutput!)
            else if (_looksLikeMarkdown(msg.taskOutput!))
              // summaries with numbered sources and links (email), formatted rather than shown as raw text
              ChatMarkdown(msg.taskOutput!, color: AppTheme.textDark, copyLabel: tr('Copy'), copiedLabel: tr('Copied'))
            else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppTheme.fill, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.border)),
                child: Text(
                  // FILE:/ZIP: lines are for NeuroDesk itself, not for people
                  msg.taskOutput!.split('\n').where((l) => !l.startsWith('FILE:') && !l.startsWith('ZIP:')).join('\n').trim(),
                  style: TextStyle(color: AppTheme.textDark, fontSize: 12.5, fontFamily: 'monospace'),
                ),
              ),
          ],
          if (canOpen) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 32), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => running ? ExecutionScreen(commandId: id, command: msg.command) : TaskResultScreen(commandId: id, command: msg.command),
                )),
                child: Text(tr(running ? 'View progress  ›' : 'View details  ›'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ],
          if (isLast && done) _followUps(msg),
        ],
      ),
    );
  }

  Widget _buildFileDownloadChip(String taskOutput) {
    // Parse __file_id: and __file_name: magic tags
    String fileId = '';
    String fileName = 'file';
    String displayText = '';
    for (final line in taskOutput.split('\n')) {
      if (line.startsWith('__file_id:')) {
        fileId = line.replaceFirst('__file_id:', '').trim();
      } else if (line.startsWith('__file_name:')) {
        fileName = line.replaceFirst('__file_name:', '').trim();
      } else {
        displayText += '${line.trim()}\n';
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (displayText.trim().isNotEmpty)
          Text(displayText.trim(), style: const TextStyle(color: AppTheme.textDark, fontSize: 11)),
        const SizedBox(height: 8),
        _ReceivedFileTile(fileId: fileId, fileName: fileName),
      ],
    );
  }

  /// A pick-one list: the files that matched a search, or the browser's profiles.
  Widget _buildChoices(String taskOutput) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(taskOutput.replaceFirst('__choices:', '')) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final commandId = data['commandId'] as int? ?? 0;
    final items = (data['items'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
    final vm = ref.read(chatViewModelProvider.notifier);
    return Column(
      children: [
        for (final item in items)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: ListTile(
              dense: true,
              key: ValueKey('choice_${item['value']}'),
              leading: Icon(
                item['kind'] == 'search_all'
                    ? Icons.travel_explore
                    : item['kind'] == 'folder'
                    ? Icons.folder_zip_outlined
                    : (item.containsKey('value') && '${item['value']}'.contains('\\') ? Icons.insert_drive_file_outlined : Icons.account_circle_outlined),
                color: AppTheme.primaryBlue,
              ),
              title: Text('${item['label']}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: ('${item['sub'] ?? ''}').isEmpty
                  ? null
                  : Text('${item['sub']}', style: TextStyle(fontSize: 11, color: AppTheme.textLight), maxLines: 3, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () => vm.selectChoice(commandId, item),
            ),
          ),
      ],
    );
  }

  Widget _buildClarificationOptions(String taskOutput) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(taskOutput.replaceFirst('__clarify:', '')) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final commandId = data['commandId'] as int? ?? 0;
    final options = (data['options'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
    final intent = data['intent'] as String? ?? '';
    if (intent.startsWith('selection.')) {
      return SelectionCard(
        kind: intent.substring('selection.'.length),
        options: options,
        onSelect: (option, remember) => ref
            .read(chatViewModelProvider.notifier)
            .selectClarificationOption(commandId, option, remember: remember),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options
          .map((option) => OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.purple,
                  side: const BorderSide(color: Colors.purple),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
                onPressed: () => ref
                    .read(chatViewModelProvider.notifier)
                    .selectClarificationOption(commandId, option),
                child: Text(tr(option), style: const TextStyle(fontSize: 12)),
              ))
          .toList(),
    );
  }

  Widget _buildPermissionButtons(String taskOutput) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(taskOutput.replaceFirst('__permission:', '')) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final requestId = data['requestId'] as int? ?? 0;
    final vm = ref.read(chatViewModelProvider.notifier);

    return PermissionActions(
      onAllowOnce: () => vm.respondToPermission(requestId, 'allow_once'),
      onAlways: () => vm.respondToPermission(requestId, 'always_allow'),
      onSession: () => vm.respondToPermission(requestId, 'allow_session'),
      onDeny: () => vm.respondToPermission(requestId, 'deny'),
    );
  }

  Widget _buildConfirmButtons(String taskOutput) {
    final commandId = int.tryParse(taskOutput.replaceFirst('__confirm_id:', '')) ?? 0;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.cancel_outlined, size: 16),
            label: Text(tr('Cancel'), style: TextStyle(fontSize: 13)),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red,
              side: const BorderSide(color: Colors.red),
            ),
            onPressed: () => ref.read(chatViewModelProvider.notifier).cancelCommand(commandId),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ElevatedButton.icon(
            icon: const Icon(Icons.check_circle_outline, size: 16),
            label: Text(tr('Confirm'), style: TextStyle(fontSize: 13)),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => ref.read(chatViewModelProvider.notifier).confirmCommand(commandId),
          ),
        ),
      ],
    );
  }

  Widget _buildInput(ChatViewModel vm) {
    return ChatInputBar(
      controller: _inputController,
      desktopMode: _desktopMode,
      loading: vm.isLoading,
      onSend: () => _handleSubmitted(_inputController.text),
      onQuick: _handleSubmitted,
    );
  }
}


/// The message field: quick-commands button, one rounded pill, and a mic that becomes "send" once there is text.
class ChatInputBar extends StatefulWidget {
  final TextEditingController controller;
  final bool desktopMode;
  final bool loading;
  final VoidCallback onSend;
  final ValueChanged<String>? onQuick;
  const ChatInputBar({super.key, required this.controller, required this.desktopMode, required this.loading, required this.onSend, this.onQuick});

  @override
  State<ChatInputBar> createState() => ChatInputBarState();
}

class ChatInputBarState extends State<ChatInputBar> {
  final FocusNode _focus = FocusNode();
  final SpeechToText _speech = SpeechToText();
  bool _listening = false;

  static const _quick = <(IconData, String)>[
    (Icons.code, 'Open VS Code'),
    (Icons.public, 'Open Chrome'),
    (Icons.screenshot_monitor, 'Take a screenshot'),
    (Icons.info_outline, 'Show system info'),
    (Icons.lock_outline, 'Lock my PC'),
    (Icons.volume_up_outlined, 'Turn the volume up'),
  ];

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_refresh);
    widget.controller.addListener(_refresh);
  }

  @override
  void dispose() {
    _speech.cancel();
    _focus.removeListener(_refresh);
    widget.controller.removeListener(_refresh);
    _focus.dispose();
    super.dispose();
  }

  Future<void> _toggleVoice() async {
    if (_listening) {
      await _speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }
    bool ok = false;
    try {
      ok = await _speech.initialize(
        onStatus: (s) {
          if ((s == 'done' || s == 'notListening') && mounted) setState(() => _listening = false);
        },
        onError: (_) {
          if (mounted) setState(() => _listening = false);
        },
      );
    } catch (_) {}
    if (!mounted) return;
    if (!ok) {
      showStatusSnackBar(context, tr('Voice input is not available. Allow the microphone for NeuroDesk in your phone settings.'), kind: StatusKind.failed);
      return;
    }
    setState(() => _listening = true);
    await _speech.listen(
      onResult: (r) {
        widget.controller.text = r.recognizedWords;
        widget.controller.selection = TextSelection.collapsed(offset: widget.controller.text.length);
      },
      listenOptions: SpeechListenOptions(partialResults: true, cancelOnError: true),
    );
  }

  void _openQuick() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 44, height: 5, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(3)))),
              const SizedBox(height: 16),
              Text(tr('Quick commands'), style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final q in _quick)
                    ActionChip(
                      avatar: Icon(q.$1, size: 18, color: AppTheme.primaryBlue),
                      label: Text(tr(q.$2)),
                      onPressed: () {
                        Navigator.pop(ctx);
                        widget.onQuick?.call(q.$2);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final focused = _focus.hasFocus;
    final dark = isDark(context);
    final hasText = widget.controller.text.trim().isNotEmpty;
    final canSend = hasText && !widget.loading;
    final accent = AppTheme.primaryBlue;

    return Padding(
      padding: EdgeInsets.fromLTRB(14, 6, 14, 10 + MediaQuery.of(context).padding.bottom * 0.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              decoration: BoxDecoration(
                color: dark ? const Color(0xFF17153B) : Colors.white,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: focused ? accent : AppTheme.border, width: focused ? 1.6 : 1),
                boxShadow: dark ? null : [BoxShadow(color: accent.withValues(alpha: focused ? 0.18 : 0.07), blurRadius: 16, offset: const Offset(0, 5))],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  IconButton(icon: Icon(Icons.add_circle_outline, color: accentOf(context)), tooltip: tr('Quick commands'), onPressed: _openQuick),
                  Expanded(
                    child: TextField(
                      controller: widget.controller,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      textCapitalization: TextCapitalization.sentences,
                      cursorColor: accent,
                      style: TextStyle(color: AppTheme.textDark, fontSize: 16, height: 1.3),
                      // the app theme draws a box around every field; switch that off for one clean pill
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        hintText: _listening ? 'Listening...' : (widget.desktopMode ? 'Type a message...' : 'Ask anything...'),
                        hintStyle: TextStyle(color: AppTheme.textLight, fontSize: 16),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        errorBorder: InputBorder.none,
                        focusedErrorBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
                      ),
                      onSubmitted: (_) {
                        if (canSend) widget.onSend();
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          PressScale(
            child: GestureDetector(
              onTap: widget.loading ? null : (hasText ? widget.onSend : _toggleVoice),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: _listening ? const LinearGradient(colors: [Color(0xFFFB7185), Color(0xFFE11D48)]) : AppTheme.brandGradient,
                  boxShadow: [BoxShadow(color: (_listening ? Colors.red : accent).withValues(alpha: 0.4), blurRadius: 14, offset: const Offset(0, 5))],
                ),
                child: Center(
                  child: AnimatedSwitcher(
                    duration: kAnimFast,
                    transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                    child: widget.loading
                        ? const SizedBox(key: ValueKey('l'), width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.4))
                        : Icon(hasText ? Icons.arrow_upward_rounded : (_listening ? Icons.stop_rounded : Icons.mic_rounded), key: ValueKey('${hasText}_$_listening'), color: Colors.white, size: 26),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}


/// A file the PC sent: tap to open it inside the app (downloads it first the first time).
class _ReceivedFileTile extends ConsumerStatefulWidget {
  final String fileId;
  final String fileName;
  const _ReceivedFileTile({required this.fileId, required this.fileName});

  @override
  ConsumerState<_ReceivedFileTile> createState() => _ReceivedFileTileState();
}

class _ReceivedFileTileState extends ConsumerState<_ReceivedFileTile> {
  bool _busy = false;
  String? _error;

  Future<void> _open() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = await ref.read(chatViewModelProvider.notifier).fetchFile(widget.fileId, widget.fileName);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => FileViewerScreen(path: path, name: widget.fileName)));
    } catch (e) {
      if (mounted) setState(() => _error = e is String ? e : 'Could not open the file.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _busy ? null : _open,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.border)),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: AppTheme.primaryBlue.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                    child: Icon(iconForFile(widget.fileName), color: AppTheme.primaryBlue),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr(widget.fileName), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                        const SizedBox(height: 2),
                        Text(tr(_busy ? 'Downloading...' : 'Tap to open'), style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
                      ],
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: kAnimFast,
                    child: _busy
                        ? const SizedBox(key: ValueKey('busy'), width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.open_in_full, key: ValueKey('idle'), size: 20, color: AppTheme.primaryBlue),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(tr(_error!), style: const TextStyle(color: Colors.red, fontSize: 12))),
      ],
    );
  }
}

/// Suggestions shown under the last finished task: what people usually do next.
class ChatScreenFollowUps {
  static List<String> forCommand(String? command) {
    final c = (command ?? '').toLowerCase();
    if (RegExp(r'vs ?code|visual studio code').hasMatch(c)) return ['Open my project folder in VS Code', 'Install the extension ', 'Open the file '];
    if (c.contains('claude')) return ['Open this project folder in Claude', 'Ask Claude to '];
    if (RegExp(r'chrome|edge|firefox|brave|browser|youtube|gmail|email|profile').hasMatch(c)) return ['Open YouTube on this profile', 'Open my email on this profile', 'Search for '];
    if (RegExp(r'file|folder|zip|pdf|docx?|cv|resume').hasMatch(c)) return ['Send me the folder ', 'Find the file '];
    return ['Show system info', 'Take a screenshot'];
  }
}


/// A choice NeuroDesk needs before it can continue: which browser, browser profile or PC.
/// "Always use this" saves the answer as the default so the question is not asked again.
class SelectionCard extends StatefulWidget {
  const SelectionCard({super.key, required this.kind, required this.options, required this.onSelect});

  final String kind; // browser | profile | device
  final List<String> options;
  final void Function(String option, bool remember) onSelect;

  @override
  State<SelectionCard> createState() => _SelectionCardState();
}

class _SelectionCardState extends State<SelectionCard> {
  bool _remember = false;

  static const _icons = {'browser': Icons.public, 'profile': Icons.person_outline, 'device': Icons.computer};
  static const _titles = {'browser': 'Choose a browser', 'profile': 'Choose a profile', 'device': 'Choose a PC'};

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icon = _icons[widget.kind] ?? Icons.touch_app_outlined;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_titles[widget.kind] ?? 'Choose one',
            style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onSurface)),
        const SizedBox(height: 8),
        for (final option in widget.options)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => widget.onSelect(option, _remember),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(children: [
                    Icon(icon, size: 20, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(child: Text(tr(option), style: const TextStyle(fontSize: 13))),
                    Icon(Icons.chevron_right, size: 18, color: scheme.onSurfaceVariant),
                  ]),
                ),
              ),
            ),
          ),
        Row(children: [
          Switch(value: _remember, onChanged: (v) => setState(() => _remember = v)),
          Expanded(child: Text(tr('Always use this'), style: TextStyle(fontSize: 12))),
        ]),
      ],
    );
  }
}

bool _looksLikeMarkdown(String text) => text.contains('**') || text.contains('](http') || RegExp(r'^\[\d+\] ', multiLine: true).hasMatch(text);
