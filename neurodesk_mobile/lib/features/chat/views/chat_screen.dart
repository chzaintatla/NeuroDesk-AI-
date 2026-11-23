import 'dart:async';
import 'package:neurodesk/core/widgets/approval_card.dart';
import 'package:neurodesk/core/permissions/pending_approvals.dart';
import 'dart:convert';
import 'dart:ui' show ImageFilter;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/material.dart';
import 'package:neurodesk/core/widgets/app_sheet.dart';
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
import 'package:neurodesk/features/chat/widgets/in_app_browser.dart';
import 'package:neurodesk/core/urdu_text.dart';
import 'package:neurodesk/features/dashboard/viewmodels/device_viewmodel.dart';
import 'package:neurodesk/features/profile/viewmodels/profile_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/files/pc_files_screen.dart';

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
  // scrolled up away from the latest message: show the "new messages" button
  bool _awayFromEnd = false;
  bool _unseen = false;
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      if (_scroll.position.pixels <= 120) _maybeLoadOlder();
      final away = _scroll.position.maxScrollExtent - _scroll.position.pixels > 160;
      if (away == _awayFromEnd) return;
      setState(() {
        _awayFromEnd = away;
        if (!away) _unseen = false;
      });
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
        final nowPlaying = message == null ? null : mediaTaskOutput(message);
        if (nowPlaying != null && message!['command_id'] is int && payload['conversation_id'] == ref.read(conversationControllerProvider).activeId) {
          ref.read(chatViewModelProvider.notifier).updateTaskStatus(message['command_id'] as int, 'Completed', nowPlaying);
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
    final devices = ref.watch(deviceViewModelProvider).value ?? const [];
    final pcName = devices.isNotEmpty ? devices.first.deviceName : null;
    final firstName = (ref.watch(profileViewModelProvider).value?.name.split(' ').first ?? '').trim();

    ref.listen(chatViewModelProvider, (prev, next) {
      if ((prev?.length ?? 0) == next.length) return;
      // older messages added above the current ones must not drag the view to the bottom
      if (prev != null && prev.isNotEmpty && next.isNotEmpty && identical(prev.last, next.last)) return;
      if (_awayFromEnd && prev != null && prev.isNotEmpty) {
        setState(() => _unseen = true); // reading older messages: offer the button instead of yanking the view
        return;
      }
      (prev == null || prev.isEmpty) ? _jumpToEnd() : _scrollToEnd();
    });

    final anyRunning = messages.any((m) => m.isTask && const {'Running', 'Pending', 'Sending'}.contains(m.taskStatus));
    final hasTop = vm.hasMoreOlder || vm.loadingOlder;
    final showWelcome = messages.isEmpty && !hasTop && !vm.loadingConversation;

    return Scaffold(
      backgroundColor: Colors.transparent,
      key: _scaffoldKey,
      drawer: const ConversationDrawer(),
      body: Stack(
        children: [
          const Positioned.fill(child: NeuroBackground()),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                _header(conv, connected, pcName),
                if (!_desktopMode)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                    child: Text(tr('Chat only: nothing will run on your PC. Use the menu to switch back.'), style: TextStyle(color: Colors.orange.shade800, fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                Expanded(
                  child: vm.loadingConversation
                      ? const Center(child: CircularProgressIndicator())
                      : showWelcome
                          ? _WelcomeView(name: firstName, onSend: _handleSubmitted, onFill: _fill)
                          : Stack(
                              children: [
                                ListView.builder(
                                  controller: _scroll,
                                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                                  itemCount: messages.length + (hasTop ? 1 : 0) + (anyRunning && !vm.isLoading ? 1 : 0),
                                  itemBuilder: (context, index) {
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
                                    if (idx >= messages.length) return const _WorkingRow();
                                    return _messageItem(messages, idx, vm);
                                  },
                                ),
                                Positioned(
                                  bottom: 8,
                                  left: 0,
                                  right: 0,
                                  child: Center(
                                    child: AnimatedScale(
                                      scale: _awayFromEnd ? 1 : 0,
                                      duration: kAnimFast,
                                      curve: Curves.easeOutBack,
                                      child: _JumpButton(unseen: _unseen, onTap: _scrollToEnd),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                ),
                _buildInput(vm),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _fill(String text) {
    _inputController.text = text;
    _inputController.selection = TextSelection.collapsed(offset: text.length);
  }

  /// Glass app bar: menu, robot in a gradient ring, title + live status, "New chat" and ⋮.
  Widget _header(ConversationState conv, bool connected, String? pcName) {
    final dark = isDark(context);
    final title = conv.activeId == null ? 'NeuroDesk Ai' : conv.activeTitle;
    final status = connected ? '${tr('Online')}${pcName != null ? ' · $pcName' : ''}' : tr('Connecting...');
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          height: 64,
          padding: const EdgeInsets.only(left: 4, right: 8),
          decoration: BoxDecoration(
            color: (dark ? const Color(0xFF140B33) : Colors.white).withValues(alpha: 0.85),
            border: Border(bottom: BorderSide(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFEEF2FF))),
          ),
          child: Row(
            children: [
              Builder(
                builder: (ctx) => IconButton(icon: Icon(Icons.menu_rounded, color: AppTheme.textDark), tooltip: tr('Conversations'), onPressed: () => Scaffold.of(ctx).openDrawer()),
              ),
              Container(
                width: 40,
                height: 40,
                padding: const EdgeInsets.all(2),
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF22D3EE)], begin: Alignment.topLeft, end: Alignment.bottomRight)),
                child: const RobotAvatar(size: 36),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSwitcher(
                      duration: kAnimFast,
                      child: Text(tr(title), key: ValueKey(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: dark ? const Color(0xFFF4F4FF) : const Color(0xFF1E1B4B), fontSize: 17, fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(height: 2),
                    Row(children: [
                      _PulseDot(color: connected ? const Color(0xFF10B981) : const Color(0xFF9CA3AF), pulsing: connected),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // #059669 on white keeps AA contrast; #10B981 on the dark bar
                            style: TextStyle(color: connected ? (dark ? const Color(0xFF34D399) : const Color(0xFF059669)) : AppTheme.textLight, fontSize: 12, fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ],
                ),
              ),
              Tooltip(
                message: tr('New chat'),
                triggerMode: TooltipTriggerMode.longPress,
                child: PressScale(
                  child: GestureDetector(
                    onTap: () => ref.read(conversationControllerProvider.notifier).startNew(),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        gradient: _brand,
                        borderRadius: BorderRadius.circular(11),
                        boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 4))],
                      ),
                      child: const Icon(Icons.edit_square, color: Colors.white, size: 18),
                    ),
                  ),
                ),
              ),
              const PendingApprovalsButton(),
              PopupMenuButton<String>(
                tooltip: tr('Options'),
                icon: Icon(Icons.more_vert, color: AppTheme.textDark),
                onSelected: _onMenu,
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'clear', child: Text(tr('Clear chat'))),
                  PopupMenuItem(value: 'history', child: Text(tr('Chat history'))),
                  PopupMenuItem(value: 'settings', child: Text(tr('Settings'))),
                  const PopupMenuDivider(),
                  PopupMenuItem(value: 'mode', child: Text(tr(_desktopMode ? 'Switch to chat only' : 'Run commands on my PC'))),
                  PopupMenuItem(value: 'state', child: Text(tr('What NeuroDesk sees on my PC'))),
                  if (conv.activeId != null) PopupMenuItem(value: 'rename', child: Text(tr('Rename conversation'))),
                  if (conv.activeId != null) PopupMenuItem(value: 'delete', child: Text(tr('Delete conversation'), style: const TextStyle(color: Colors.red))),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One message, grouped with its neighbours from the same side: avatar on the first, time under the last.
  Widget _messageItem(List<ChatMessage> messages, int idx, ChatViewModel vm) {
    final msg = messages[idx];
    final first = idx == 0 || messages[idx - 1].isUser != msg.isUser;
    final last = idx == messages.length - 1 || messages[idx + 1].isUser != msg.isUser;
    final Widget child;
    if (msg.isUser) {
      child = _buildUserMessage(msg, first: first, last: last);
    } else if (msg.isTask) {
      child = _buildTaskMessage(msg, isLast: idx == messages.length - 1, first: first, last: last);
    } else {
      child = _buildSystemMessage(msg, isLoading: idx == messages.length - 1 && vm.isLoading, first: first, last: last);
    }
    final key = msg.isTask ? 't${msg.commandId ?? idx}' : '${msg.isUser ? 'u' : 's'}${msg.timestamp}$idx${msg.text.hashCode}';
    return FadeSlideIn(key: ValueKey(key), offset: const Offset(0, 16), duration: kAnimFast, child: child);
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
    if (v == 'clear') cc.startNew();
    if (v == 'history') _scaffoldKey.currentState?.openDrawer();
    if (v == 'settings') ref.read(mainTabProvider.notifier).go(MainTab.profile);
    if (v == 'mode') setState(() => _desktopMode = !_desktopMode);
    if (v == 'state') _showDesktopState();
    if (v == 'rename' && active.activeId != null) {
      final controller = TextEditingController(text: active.activeTitle);
      final title = await AppSheet.dialog<String>(context, builder: (ctx) => AlertDialog(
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
      final sure = await AppSheet.dialog<bool>(context, builder: (ctx) => AlertDialog(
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
    if (_unseen) setState(() => _unseen = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(_scroll.position.maxScrollExtent + 120, duration: kAnimMedium, curve: Curves.easeOutCubic);
    });
  }

  /// Long-press on a message: copy, retry, delete.
  void _messageMenu(ChatMessage msg) {
    final messages = ref.read(chatViewModelProvider);
    // retrying an answer re-sends the question that produced it
    String? retryText = msg.isUser ? msg.text : msg.command;
    if (retryText == null) {
      final i = messages.indexWhere((m) => identical(m, msg));
      for (var j = i - 1; j >= 0; j--) {
        if (messages[j].isUser) {
          retryText = messages[j].text;
          break;
        }
      }
    }
    final copyText = [msg.text, if (msg.taskOutput != null && !msg.taskOutput!.startsWith('__')) msg.taskOutput!].join('\n\n');
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          Container(width: 40, height: 4, decoration: BoxDecoration(color: AppTheme.border, borderRadius: BorderRadius.circular(2))),
          ListTile(
            leading: const Icon(Icons.copy_rounded),
            title: Text(tr('Copy')),
            onTap: () {
              Clipboard.setData(ClipboardData(text: copyText));
              Navigator.pop(ctx);
              showStatusSnackBar(context, tr('Copied'));
            },
          ),
          if (retryText != null)
            ListTile(
              leading: const Icon(Icons.refresh_rounded),
              title: Text(tr('Retry')),
              onTap: () {
                Navigator.pop(ctx);
                _handleSubmitted(retryText!);
              },
            ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded, color: Colors.red),
            title: Text(tr('Delete'), style: const TextStyle(color: Colors.red)),
            onTap: () {
              Navigator.pop(ctx);
              ref.read(chatViewModelProvider.notifier).removeMessage(msg);
            },
          ),
        ]),
      ),
    );
  }

  /// Time under the last bubble of a group.
  Widget _time(String t, {required bool right}) => Padding(
        padding: EdgeInsets.only(top: 4, left: right ? 0 : 38, right: right ? 4 : 0),
        child: Text(t, style: TextStyle(fontSize: 11, color: isDark(context) ? const Color(0xFF9CA3AF) : const Color(0xFF6B7280))),
      );

  /// Assistant message: small robot beside the first bubble of a group, white glass bubble.
  Widget _assistantRow(Widget child, {required ChatMessage msg, Color? borderColor, bool first = true, bool last = true}) {
    final dark = isDark(context);
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 16 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              first ? const RobotAvatar(size: 30) : const SizedBox(width: 30),
              const SizedBox(width: 8),
              Flexible(
                child: GestureDetector(
                  onLongPress: () => _messageMenu(msg),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                    decoration: BoxDecoration(
                      color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.88),
                      borderRadius: BorderRadius.only(topLeft: Radius.circular(first ? 4 : 18), topRight: const Radius.circular(18), bottomLeft: const Radius.circular(18), bottomRight: const Radius.circular(18)),
                      border: Border.all(color: borderColor ?? (dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF))),
                      boxShadow: dark ? null : [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
                    ),
                    child: child,
                  ),
                ),
              ),
              const SizedBox(width: 40),
            ],
          ),
          if (last) _time(msg.timestamp, right: false),
        ],
      ),
    );
  }

  Widget _buildUserMessage(ChatMessage msg, {bool first = true, bool last = true}) {
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 16 : 8, left: 56),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          GestureDetector(
            onLongPress: () => _messageMenu(msg),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                gradient: _brand,
                borderRadius: BorderRadius.only(topLeft: const Radius.circular(18), topRight: Radius.circular(first ? 4 : 18), bottomLeft: const Radius.circular(18), bottomRight: const Radius.circular(18)),
                boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.25), blurRadius: 12, offset: const Offset(0, 5))],
              ),
              child: Text(tr(msg.text), textDirection: _dirOf(msg.text), style: urduStyle(msg.text, const TextStyle(color: Colors.white, fontSize: 15, height: 1.4))),
            ),
          ),
          if (last) _time(msg.timestamp, right: true),
        ],
      ),
    );
  }

  Widget _buildSystemMessage(ChatMessage msg, {bool isLoading = false, bool first = true, bool last = true}) {
    final dark = isDark(context);
    return _assistantRow(
      msg: msg,
      first: first,
      last: last && !isLoading,
      isLoading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: _GradientDots())
          : ChatMarkdown(tr(msg.text), color: dark ? AppTheme.textDark : const Color(0xFF1F2937), copyLabel: tr('Copy'), copiedLabel: tr('Copied')),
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

  Widget _buildTaskMessage(ChatMessage msg, {bool isLast = false, bool first = true, bool last = true}) {
    final dark = isDark(context);
    final status = msg.taskStatus ?? 'Pending';
    final running = const {'Running', 'Pending', 'Queued', 'Sending'}.contains(status);
    final failed = const {'Failed', 'Cancelled', 'Denied'}.contains(status);
    final done = status == 'Completed';
    final color = done
        ? (dark ? const Color(0xFF34D399) : const Color(0xFF059669))
        : failed
            ? (dark ? const Color(0xFFF87171) : const Color(0xFFDC2626))
            : status == 'Permission Required' || status == 'Confirm Required'
                ? Colors.deepOrange
                : accentOf(context);
    final label = {
      'Running': 'Running on your PC...',
      'Pending': 'Waiting for your PC...',
      'Queued': 'Queued: your PC is offline',
      'Sending': 'Sending...',
      'Completed': 'Done',
      'Failed': 'Task failed',
      'Cancelled': 'Task cancelled',
      'Denied': 'Blocked by your permission settings',
      'Permission Required': 'Needs your approval',
      'Confirm Required': 'Needs your confirmation',
      'Choose': 'Choose one',
    }[status];

    final id = msg.commandId;
    final canOpen = id != null && (running || done || failed);
    final retryText = msg.command;

    return _assistantRow(
      msg: msg,
      first: first,
      last: last,
      borderColor: (failed || status == 'Permission Required') ? color.withValues(alpha: 0.45) : null,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(msg.text), textDirection: _dirOf(msg.text), style: urduStyle(msg.text, TextStyle(color: dark ? AppTheme.textDark : const Color(0xFF1F2937), fontSize: 15, height: 1.45))),
          if (label != null) ...[
            const SizedBox(height: 10),
            // compact result card: icon + result + ✓/✕, Retry when it failed
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
              decoration: BoxDecoration(color: color.withValues(alpha: dark ? 0.16 : 0.08), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withValues(alpha: 0.25))),
              child: Row(children: [
                Icon(_taskIcon(msg.command ?? msg.text), size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(child: Text(tr(label), style: TextStyle(color: color, fontSize: 13.5, fontWeight: FontWeight.w600))),
                if (failed && retryText != null)
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: color, padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(0, 28), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    onPressed: () => _handleSubmitted(retryText),
                    child: Text(tr('Retry'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                SizedBox(
                  width: 22,
                  height: 22,
                  child: AnimatedSwitcher(
                    duration: kAnimFast,
                    transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                    child: running
                        ? Padding(key: const ValueKey('r'), padding: const EdgeInsets.all(3), child: CircularProgressIndicator(strokeWidth: 2.2, color: color))
                        : done
                            ? Icon(Icons.check_circle_rounded, key: const ValueKey('d'), color: color, size: 20)
                            : failed
                                ? Icon(Icons.cancel_rounded, key: const ValueKey('f'), color: color, size: 20)
                                : Icon(Icons.shield_outlined, key: const ValueKey('p'), color: color, size: 20),
                  ),
                ),
              ]),
            ),
          ],
          if (msg.taskOutput != null && msg.taskOutput!.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (msg.taskOutput!.startsWith('__confirm_id:'))
              _buildConfirmButtons(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__clarify:'))
              _buildClarificationOptions(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__formq:'))
              _FormQuestionChips(
                payload: msg.taskOutput!.substring('__formq:'.length),
                onSend: (text) => ref.read(chatViewModelProvider.notifier).sendToDesktop(text),
              )
            else if (msg.taskOutput!.startsWith('__choices:'))
              _buildChoices(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__permission:'))
              _buildPermissionButtons(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__media:'))
              _buildNowPlayingCard(msg.taskOutput!)
            else if (msg.taskOutput!.startsWith('__results:'))
              _buildPictureResults(msg.taskOutput!)
            else if (msg.taskOutput!.contains('__link_results:'))
              _buildLinkResultsCards(msg.taskOutput!)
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
            const SizedBox(height: 4),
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

  // Phase 14: an Urdu-script message reads right-to-left even when the app UI is in English.
  static final _arabicScript = RegExp(r'[؀-ۿݐ-ݿﭐ-﷿ﹰ-﻿]');
  static TextDirection? _dirOf(String s) {
    final letters = s.replaceAll(RegExp(r'[\s\d\p{P}]', unicode: true), '');
    if (letters.isEmpty) return null;
    final rtl = _arabicScript.allMatches(letters).length;
    return rtl * 2 >= letters.length ? TextDirection.rtl : null;
  }

  static IconData _taskIcon(String c) {
    final s = c.toLowerCase();
    if (s.contains('screenshot')) return Icons.screenshot_monitor_rounded;
    if (RegExp(r'chrome|edge|browser|youtube|search').hasMatch(s)) return Icons.public_rounded;
    if (RegExp(r'file|folder|zip|pdf').hasMatch(s)) return Icons.folder_rounded;
    if (RegExp(r'system|cpu|ram|storage').hasMatch(s)) return Icons.memory_rounded;
    if (s.contains('code')) return Icons.code_rounded;
    return Icons.bolt_rounded;
  }


  /// Search results as cards with a picture. Tapping one sends "play number N" (YouTube) or "open number N", the same
  /// chat command as typing it, so it goes through the usual approval and checks.
  Widget _buildPictureResults(String taskOutput) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(taskOutput.substring('__results:'.length).split('\n')[0]) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final items = (data['items'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
    final youtube = data['engine'] == 'youtube';
    final vm = ref.read(chatViewModelProvider.notifier);
    final dark = isDark(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < items.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: (dark ? const Color(0xFF1E1B4B) : Colors.white).withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => vm.sendToDesktop('${youtube ? 'play' : 'open'} number ${i + 1}'),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(alignment: Alignment.bottomRight, children: [
                      Image.network(
                        '${items[i]['thumbnail'] ?? items[i]['image'] ?? ''}',
                        width: 112, height: 63, fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(width: 112, height: 63, color: AppTheme.fill, child: Icon(youtube ? Icons.play_circle_outline_rounded : Icons.image_outlined, color: accentOf(context))),
                      ),
                      if ('${items[i]['duration'] ?? ''}'.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.all(3),
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(4)),
                          child: Text('${items[i]['duration']}', style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600)),
                        ),
                    ]),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${items[i]['title'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppTheme.textDark)),
                      const SizedBox(height: 3),
                      Text([items[i]['channel'], items[i]['domain'], items[i]['price']].where((x) => x != null && '$x'.isNotEmpty).join(' · '),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: AppTheme.textLight)),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }

  /// A small player: what is playing, where it is, and buttons that send the same chat commands as typing them.
  Widget _buildNowPlayingCard(String taskOutput) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(taskOutput.substring('__media:'.length).split('\n')[0]) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final s = (data['state'] as Map?)?.cast<String, dynamic>() ?? const {};
    final playing = s['playing'] == true;
    final time = (s['time'] as num?)?.toInt();
    final duration = (s['duration'] as num?)?.toInt();
    String clock(int sec) => '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';
    final dark = isDark(context);
    final vm = ref.read(chatViewModelProvider.notifier);
    // each button is the chat command it stands for
    final buttons = <(IconData, String, String)>[
      (playing ? Icons.pause_rounded : Icons.play_arrow_rounded, playing ? 'Pause' : 'Play', playing ? 'pause' : 'play'),
      (Icons.replay_10_rounded, '-10s', 'rewind 10 seconds'),
      (Icons.forward_10_rounded, '+10s', 'forward 10 seconds'),
      (s['muted'] == true ? Icons.volume_up_rounded : Icons.volume_off_rounded, s['muted'] == true ? 'Unmute' : 'Mute', s['muted'] == true ? 'unmute' : 'mute'),
      (s['fullscreen'] == true ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, 'Full screen', s['fullscreen'] == true ? 'exit full screen' : 'full screen'),
      if (s['can_skip_ad'] == true) (Icons.skip_next_rounded, 'Skip ad', 'skip ad'),
      (Icons.volume_up_outlined, 'Volume +', 'volume up'),
      (Icons.volume_down_outlined, 'Volume -', 'volume down'),
      (Icons.speed_rounded, '1.5x', 'speed 1.5x'),
      (Icons.slow_motion_video_rounded, '1x', 'normal speed'),
      (Icons.closed_caption_outlined, 'Captions', 'captions'),
      (Icons.crop_16_9_rounded, 'Theatre', 'theatre mode'),
      (Icons.skip_next_outlined, 'Next video', 'next video'),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: (dark ? const Color(0xFF1E1B4B) : Colors.white).withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dark ? const Color(0xFF312E81) : const Color(0xFFE0E7FF)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(playing ? Icons.graphic_eq_rounded : Icons.pause_circle_outline_rounded, size: 18, color: accentOf(context)),
          const SizedBox(width: 6),
          Text(tr(playing ? 'Now playing' : 'Paused'), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accentOf(context))),
          if (s['ad'] == true) ...[const SizedBox(width: 8), Text(tr('Ad'), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.orange))],
          const Spacer(),
          if (s['speed'] is num && (s['speed'] as num) != 1) Text('${s['speed']}x', style: TextStyle(fontSize: 11.5, color: AppTheme.textLight)),
        ]),
        const SizedBox(height: 6),
        Text('${s['title'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: dark ? Colors.white : const Color(0xFF1E1B4B))),
        if ('${s['channel'] ?? ''}'.isNotEmpty) Text('${s['channel']}', style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
        if (time != null && duration != null && duration > 0) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: (time / duration).clamp(0.0, 1.0), minHeight: 4, borderRadius: BorderRadius.circular(2)),
          const SizedBox(height: 4),
          Text('${clock(time)} / ${clock(duration)}', style: TextStyle(fontSize: 11, color: AppTheme.textLight)),
        ],
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final b in buttons)
            ActionChip(
              key: ValueKey('media_${b.$3}'),
              avatar: Icon(b.$1, size: 18),
              label: Text(tr(b.$2), style: const TextStyle(fontSize: 12)),
              onPressed: () => vm.sendCommand(b.$3),
            ),
        ]),
      ]),
    );
  }

  Widget _buildLinkResultsCards(String taskOutput) {
    Map<String, dynamic> data;
    try {
      final jsonStr = taskOutput.split('__link_results:')[1].split('\n')[0].trim();
      data = jsonDecode(jsonStr) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final links = (data['links'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
    final query = data['query'] as String? ?? '';
    final dark = isDark(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 16, color: accentOf(context)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${links.length} ${tr("results for")} "$query"',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: dark ? const Color(0xFFC7D2FE) : const Color(0xFF4338CA)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        for (final item in links)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (dark ? const Color(0xFF1E1B4B) : Colors.white).withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: dark ? const Color(0xFF312E81) : const Color(0xFFE0E7FF)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: Image.network(
                        item['favicon'] ?? '',
                        width: 18,
                        height: 18,
                        errorBuilder: (_, _, _) => Icon(Icons.language_rounded, size: 18, color: accentOf(context)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item['title'] ?? '',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: dark ? Colors.white : const Color(0xFF1E1B4B)),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Text(
                                item['domain'] ?? '',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: dark ? const Color(0xFFA5B4FC) : const Color(0xFF6366F1)),
                              ),
                              if (item['price'] != null) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: dark ? 0.25 : 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${item['price']}',
                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: dark ? Colors.greenAccent : Colors.green.shade800),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if ((item['snippet'] as String?)?.isNotEmpty == true) ...[
                  const SizedBox(height: 6),
                  Text(
                    item['snippet'],
                    style: TextStyle(fontSize: 11.5, color: dark ? const Color(0xFFCBD5E1) : const Color(0xFF475569)),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.desktop_windows_rounded, size: 14),
                        label: Text(tr('Open on PC'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          side: BorderSide(color: accentOf(context)),
                        ),
                        onPressed: () {
                          final url = item['url'] ?? '';
                          if (url.isNotEmpty) {
                            _handleSubmitted('Open "$url" in browser');
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        icon: const Icon(Icons.open_in_browser_rounded, size: 14),
                        label: Text(tr('Open here'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: accentOf(context),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          final url = item['url'] ?? '';
                          if (url.isNotEmpty) {
                            _showInAppView(item['title'] ?? 'Web Page', url);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  void _showInAppView(String title, String url) {
    InAppBrowserSheet.show(context, title: title, url: url, onOpenOnPc: () => _handleSubmitted('Open "$url" in browser'));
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
                onPressed: () async {
                  var choice = option;
                  if (option == kBrowsePcFolder) {  // "which folder?": the PC's folders, then that path is the answer
                    final picked = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const PcFilesScreen(pickFolder: true)));
                    if (picked == null) return;
                    choice = picked;
                  }
                  ref.read(chatViewModelProvider.notifier).selectClarificationOption(commandId, choice);
                },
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
    final pending = ref.watch(pendingApprovalsProvider);
    final busy = pending.inFlight.contains(requestId);
    final item = pending.items.where((i) => i.id == requestId).firstOrNull;
    final critical = item?.critical ?? false; // a critical action is asked about every time
    final error = pending.errors[requestId];
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(pendingApprovalsProvider.notifier).displayed(requestId));

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(error, style: const TextStyle(color: Colors.red, fontSize: 13, fontWeight: FontWeight.w600))),
      PermissionActions(
        busy: busy,
        onAllowOnce: () => vm.respondToPermission(requestId, 'allow_once'),
        onAlways: critical ? null : () => vm.respondToPermission(requestId, 'always_allow'),
        onSession: critical ? null : () => vm.respondToPermission(requestId, 'allow_session'),
        onDeny: () => vm.respondToPermission(requestId, 'deny'),
      ),
    ]);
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

/// Purple → blue, used by the user bubbles, the send/mic button and "New chat".
const _brand = LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)], begin: Alignment.topLeft, end: Alignment.bottomRight);


/// Status dot with a soft pulse ring.
class _PulseDot extends StatefulWidget {
  const _PulseDot({required this.color, required this.pulsing});
  final Color color;
  final bool pulsing;

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_PulseDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final on = widget.pulsing && !MediaQuery.disableAnimationsOf(context);
    if (on && !_c.isAnimating) _c.repeat();
    if (!on) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 14,
      height: 14,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) => Stack(alignment: Alignment.center, children: [
          if (widget.pulsing)
            Container(
              width: 8 + 6 * _c.value,
              height: 8 + 6 * _c.value,
              decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color.withValues(alpha: 0.35 * (1 - _c.value))),
            ),
          Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color)),
        ]),
      ),
    );
  }
}

/// Typing indicator: three bouncing dots painted with the brand gradient.
class _GradientDots extends StatelessWidget {
  const _GradientDots();

  @override
  Widget build(BuildContext context) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF22D3EE)]).createShader(r),
        child: const TypingDots(color: Colors.white, size: 7),
      );
}

/// "NeuroDesk is working…" with a shimmer, while a task runs on the PC.
class _WorkingRow extends StatefulWidget {
  const _WorkingRow();

  @override
  State<_WorkingRow> createState() => _WorkingRowState();
}

class _WorkingRowState extends State<_WorkingRow> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = isDark(context) ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280);
    final shine = isDark(context) ? Colors.white : const Color(0xFF7C3AED);
    return Padding(
      padding: const EdgeInsets.only(left: 38, bottom: 12),
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) => ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            colors: [base, shine, base],
            stops: const [0.3, 0.5, 0.7],
            begin: Alignment(-2 + 4 * _c.value, 0),
            end: Alignment(-1 + 4 * _c.value, 0),
          ).createShader(r),
          child: child,
        ),
        child: Row(children: [
          const Icon(Icons.auto_awesome, size: 15, color: Colors.white),
          const SizedBox(width: 6),
          Text(tr('NeuroDesk is working…'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
        ]),
      ),
    );
  }
}

/// "↓ New messages": shown while scrolled up.
class _JumpButton extends StatelessWidget {
  const _JumpButton({required this.unseen, required this.onTap});
  final bool unseen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => PressScale(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: unseen ? 14 : 10, vertical: 8),
            decoration: BoxDecoration(
              gradient: _brand,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: 0.3), blurRadius: 12, offset: const Offset(0, 4))],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.arrow_downward_rounded, size: 16, color: Colors.white),
              if (unseen) ...[const SizedBox(width: 6), Text(tr('New messages'), style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600))],
            ]),
          ),
        ),
      );
}

/// First open: mascot, greeting, a 2×2 grid of suggestion cards and a row of extra chips, centred vertically.
class _WelcomeView extends StatelessWidget {
  const _WelcomeView({required this.name, required this.onSend, required this.onFill});
  final String name;
  final ValueChanged<String> onSend;
  final ValueChanged<String> onFill;

  static const _cards = <(IconData, Color, String, String)>[
    (Icons.code_rounded, Color(0xFF7C3AED), 'Open VS Code', 'Launch your editor'),
    (Icons.public_rounded, Color(0xFF2563EB), 'Open Chrome', 'Start browsing'),
    (Icons.screenshot_monitor_rounded, Color(0xFF0891B2), 'Take a screenshot', 'Capture your desktop'),
    (Icons.memory_rounded, Color(0xFFDB2777), 'Show system info', 'CPU, RAM, storage'),
  ];
  // chips ending in a space are filled into the box for the user to finish
  static const _chips = ['Find a file ', 'List running apps', 'Lock my PC', 'Turn the volume up', 'Open my downloads folder'];

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final headColor = dark ? const Color(0xFFF4F4FF) : const Color(0xFF1E1B4B);
    var i = 0;
    Widget stagger(Widget w) => FadeSlideIn(delay: Duration(milliseconds: 60 * i++), duration: const Duration(milliseconds: 380), offset: const Offset(0, 16), child: w);

    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight - 32),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                stagger(const _Mascot(size: 96)),
                const SizedBox(height: 16),
                stagger(Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: name.isEmpty ? "Hi, I'm " : "Hi $name, I'm "),
                      WidgetSpan(
                        alignment: PlaceholderAlignment.baseline,
                        baseline: TextBaseline.alphabetic,
                        child: ShaderMask(
                          blendMode: BlendMode.srcIn,
                          shaderCallback: (r) => LinearGradient(colors: dark ? const [Color(0xFFC4B5FD), Color(0xFF67E8F9)] : const [Color(0xFF7C3AED), Color(0xFF2563EB)]).createShader(r),
                          child: const Text('NeuroDesk Ai', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white)),
                        ),
                      ),
                      const TextSpan(text: ' \u{1F44B}'),
                    ]),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: headColor, height: 1.3),
                  ),
                )),
                const SizedBox(height: 8),
                stagger(ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: Text(
                    tr('I can control your desktop, manage files, browse the web and automate tasks.'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, height: 1.45, color: dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280)),
                  ),
                )),
                const SizedBox(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(children: [
                      for (var r = 0; r < 2; r++) ...[
                        if (r == 1) const SizedBox(height: 12),
                        IntrinsicHeight(
                          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Expanded(child: stagger(_SuggestionCard(data: _cards[r * 2], onTap: () => onSend(_cards[r * 2].$3)))),
                            const SizedBox(width: 12),
                            Expanded(child: stagger(_SuggestionCard(data: _cards[r * 2 + 1], onTap: () => onSend(_cards[r * 2 + 1].$3)))),
                          ]),
                        ),
                      ],
                    ]),
                  ),
                ),
                const SizedBox(height: 16),
                stagger(SizedBox(
                  height: 38,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _chips.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, k) {
                      final c = _chips[k];
                      return PressScale(
                        child: GestureDetector(
                          onTap: () => c.endsWith(' ') ? onFill(c == 'Find a file ' ? 'Find my file ' : c) : onSend(c),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(19),
                              border: Border.all(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF)),
                            ),
                            child: Text(tr(c.trim()), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: accentOf(context))),
                          ),
                        ),
                      );
                    },
                  ),
                )),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The answer buttons of a form question. One tap answers a single choice; for a checkbox group several can be ticked,
/// then "Send". "Skip" leaves the field empty. Each answer goes to the chat as the text the form flow already understands.
class _FormQuestionChips extends StatefulWidget {
  const _FormQuestionChips({required this.payload, required this.onSend});
  final String payload;
  final void Function(String text) onSend;

  @override
  State<_FormQuestionChips> createState() => _FormQuestionChipsState();
}

class _FormQuestionChipsState extends State<_FormQuestionChips> {
  final Set<String> _picked = {};
  bool _sent = false;

  void _send(String text) {
    if (_sent) return;
    setState(() => _sent = true);
    widget.onSend(text);
  }

  @override
  Widget build(BuildContext context) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(widget.payload) as Map<String, dynamic>;
    } catch (_) {
      return const SizedBox.shrink();
    }
    final options = (data['options'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
    final multi = data['multi'] == true;
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final o in options)
        FilterChip(
          label: Text(o),
          selected: _picked.contains(o),
          onSelected: _sent
              ? null
              : (on) {
                  if (!multi) return _send(o);
                  setState(() => on ? _picked.add(o) : _picked.remove(o));
                },
        ),
      if (multi && options.isNotEmpty)
        FilledButton(onPressed: _sent || _picked.isEmpty ? null : () => _send(_picked.join(', ')), child: Text(tr('Send'))),
      ActionChip(label: Text(tr('Skip')), onPressed: _sent ? null : () => _send('skip')),
    ]);
  }
}

class _SuggestionCard extends StatefulWidget {
  const _SuggestionCard({required this.data, required this.onTap});
  final (IconData, Color, String, String) data;
  final VoidCallback onTap;

  @override
  State<_SuggestionCard> createState() => _SuggestionCardState();
}

class _SuggestionCardState extends State<_SuggestionCard> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final dark = isDark(context);
    final (icon, tint, title, hint) = widget.data;
    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.97 : 1,
        duration: const Duration(milliseconds: 120),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: tint.withValues(alpha: dark ? 0.25 : 0.12)),
                  child: Icon(icon, size: 20, color: dark ? Color.lerp(tint, Colors.white, 0.45) : tint),
                ),
                const SizedBox(height: 10),
                Text(tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: dark ? const Color(0xFFF4F4FF) : const Color(0xFF1E1B4B))),
                const SizedBox(height: 2),
                Text(tr(hint), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: dark ? const Color(0xFFA3A7C8) : const Color(0xFF6B7280))),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The robot floating gently, with a quick "blink" (a vertical squash of the face) every few seconds.
class _Mascot extends StatefulWidget {
  const _Mascot({required this.size});
  final double size;

  @override
  State<_Mascot> createState() => _MascotState();
}

class _MascotState extends State<_Mascot> with SingleTickerProviderStateMixin {
  late final _blink = AnimationController(vsync: this, duration: const Duration(milliseconds: 180));
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    if (!MediaQuery.disableAnimationsOf(context)) {
      _timer = Timer.periodic(const Duration(milliseconds: 4200), (_) => _blink.forward(from: 0).then((_) => _blink.reverse()));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return Floating(
      distance: 6,
      child: Container(
        width: s,
        height: s,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: const Color(0xFF7C3AED).withValues(alpha: 0.25), blurRadius: 28, offset: const Offset(0, 10))],
        ),
        child: AnimatedBuilder(
          animation: _blink,
          builder: (_, child) => Transform.scale(scaleY: 1 - 0.08 * _blink.value, child: child),
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF22D3EE)], begin: Alignment.topLeft, end: Alignment.bottomRight)),
            child: RobotAvatar(size: s - 6),
          ),
        ),
      ),
    );
  }
}


/// The message field: a floating glass pill with "+" (attach / quick commands), the text box, and a mic that morphs into "send".
/// While listening the mic grows, a live waveform shows in the pill, and sliding the mic left cancels.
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
  double _drag = 0; // how far the mic was slid left while listening
  final List<double> _levels = List.filled(28, 0.08);

  static const _quick = <(IconData, String)>[
    (Icons.code, 'Open VS Code'),
    (Icons.public, 'Open Chrome'),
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
    setState(() {
      _listening = true;
      _drag = 0;
      _levels.fillRange(0, _levels.length, 0.08);
    });
    await _speech.listen(
      onResult: (r) {
        widget.controller.text = r.recognizedWords;
        widget.controller.selection = TextSelection.collapsed(offset: widget.controller.text.length);
      },
      // roughly -2..10 dB: map to a 0..1 bar height
      onSoundLevelChange: (db) {
        if (!mounted) return;
        setState(() {
          _levels.removeAt(0);
          _levels.add(((db + 2) / 12).clamp(0.08, 1.0));
        });
      },
      listenOptions: SpeechListenOptions(partialResults: true, cancelOnError: true),
    );
  }

  Future<void> _cancelVoice() async {
    await _speech.cancel();
    widget.controller.clear();
    if (!mounted) return;
    setState(() {
      _listening = false;
      _drag = 0;
    });
  }

  void _openAttach() {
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
              Row(children: [
                Expanded(child: _attachTile(ctx, Icons.folder_rounded, const Color(0xFF059669), 'Files', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PcFilesScreen())))),
                const SizedBox(width: 10),
                Expanded(child: _attachTile(ctx, Icons.screenshot_monitor_rounded, const Color(0xFF0891B2), 'Screenshot', () => widget.onQuick?.call('Take a screenshot'))),
              ]),
              const SizedBox(height: 18),
              Text(tr('Quick commands'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppTheme.textDark)),
              const SizedBox(height: 10),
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

  Widget _attachTile(BuildContext sheet, IconData icon, Color c, String label, VoidCallback onTap) => Material(
        color: c.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            Navigator.pop(sheet);
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Column(children: [Icon(icon, color: c), const SizedBox(height: 6), Text(tr(label), style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textDark))]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final focused = _focus.hasFocus;
    final dark = isDark(context);
    final hasText = widget.controller.text.trim().isNotEmpty;
    final canSend = hasText && !widget.loading;
    final hintColor = dark ? const Color(0xFF8E92B8) : const Color(0xFF9CA3AF);
    final showWave = _listening && !hasText;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(28),
          boxShadow: [BoxShadow(color: const Color(0xFF6366F1).withValues(alpha: focused ? 0.2 : 0.12), blurRadius: 24, offset: const Offset(0, 8))],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: (dark ? const Color(0xFF1C1745) : Colors.white).withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: focused ? const Color(0xFF7C3AED).withValues(alpha: 0.5) : (dark ? const Color(0xFF2E2B5C) : const Color(0xFFE0E7FF))),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(
                    height: 48,
                    child: IconButton(icon: Icon(Icons.add_rounded, color: accentOf(context), size: 26), tooltip: tr('Attach'), onPressed: _listening ? null : _openAttach),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: kAnimFast,
                      child: showWave
                          ? SizedBox(
                              key: const ValueKey('wave'),
                              height: 48,
                              child: Row(children: [
                                Expanded(child: _Waveform(levels: _levels)),
                                const SizedBox(width: 8),
                                Opacity(
                                  opacity: (1 - (-_drag / 80)).clamp(0.3, 1.0),
                                  child: Text('‹ ${tr('Slide to cancel')}', style: TextStyle(fontSize: 12, color: hintColor)),
                                ),
                              ]),
                            )
                          : TextField(
                              key: const ValueKey('field'),
                              controller: widget.controller,
                              focusNode: _focus,
                              minLines: 1,
                              maxLines: 5,
                              textInputAction: TextInputAction.newline,
                              keyboardType: TextInputType.multiline,
                              textCapitalization: TextCapitalization.sentences,
                              cursorColor: const Color(0xFF7C3AED),
                              style: TextStyle(color: dark ? AppTheme.textDark : const Color(0xFF1F2937), fontSize: 15, height: 1.35),
                              // the app theme draws a box around every field; switch that off for one clean pill
                              decoration: InputDecoration(
                                isDense: true,
                                filled: false,
                                hintText: _listening ? tr('Listening...') : tr('Ask NeuroDesk anything…'),
                                hintMaxLines: 2,
                                hintStyle: TextStyle(color: hintColor, fontSize: 15),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                errorBorder: InputBorder.none,
                                focusedErrorBorder: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
                              ),
                              onSubmitted: (_) {
                                if (canSend) widget.onSend();
                              },
                            ),
                    ),
                  ),
                  // no microphone button: the round button is only there to send (or to show that a reply is coming)
                  if (hasText || widget.loading || _listening) const SizedBox(width: 6),
                  if (hasText || widget.loading || _listening)
                  GestureDetector(
                    onTap: widget.loading ? null : (hasText && !_listening ? widget.onSend : _toggleVoice),
                    onHorizontalDragUpdate: _listening
                        ? (d) {
                            setState(() => _drag = (_drag + d.delta.dx).clamp(-120.0, 0.0));
                            if (_drag <= -80) _cancelVoice();
                          }
                        : null,
                    onHorizontalDragEnd: _listening ? (_) => setState(() => _drag = 0) : null,
                    child: Transform.translate(
                      offset: Offset(_drag * 0.5, 0),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutBack,
                        width: _listening ? 56 : 48,
                        height: _listening ? 56 : 48,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: _listening ? const LinearGradient(colors: [Color(0xFFFB7185), Color(0xFFE11D48)]) : _brand,
                          boxShadow: [BoxShadow(color: (_listening ? const Color(0xFFE11D48) : const Color(0xFF6366F1)).withValues(alpha: 0.45), blurRadius: _listening ? 20 : 14, offset: const Offset(0, 4))],
                        ),
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            transitionBuilder: (c, a) => RotationTransition(turns: Tween(begin: 0.75, end: 1.0).animate(a), child: ScaleTransition(scale: a, child: c)),
                            child: widget.loading
                                ? const SizedBox(key: ValueKey('l'), width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.4))
                                : Icon(
                                    _listening ? Icons.stop_rounded : (hasText ? Icons.send_rounded : Icons.mic_rounded),
                                    key: ValueKey('${hasText}_$_listening'),
                                    color: Colors.white,
                                    size: 24,
                                    semanticLabel: tr(_listening ? 'Stop' : (hasText ? 'Send' : 'Voice input')),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Live microphone level, newest bar on the right.
class _Waveform extends StatelessWidget {
  const _Waveform({required this.levels});
  final List<double> levels;

  @override
  Widget build(BuildContext context) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => _brand.createShader(r),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final l in levels)
              AnimatedContainer(
                duration: const Duration(milliseconds: 90),
                width: 3,
                height: 4 + 26 * l,
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2)),
              ),
          ],
        ),
      );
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
    if (c.contains('summarise your emails')) return ['Summarize again', 'Summarize only unread emails', 'Change the date range: summarize emails from the last 7 days', 'Every day at 8:00 AM summarize the emails from yesterday'];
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
