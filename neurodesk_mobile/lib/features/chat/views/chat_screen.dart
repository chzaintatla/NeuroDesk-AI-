import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/animations.dart';
import 'package:neurodesk/features/dashboard/viewmodels/notifications_viewmodel.dart';
import 'package:neurodesk/core/network/websocket_service.dart';
import '../viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/core/widgets/permission_actions.dart';
import 'package:neurodesk/features/files/file_viewer_screen.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final TextEditingController _inputController = TextEditingController();
  // false = chat mode, true = desktop execution mode
  bool _desktopMode = true;
  StreamSubscription<String>? _wsSub;

  @override
  void initState() {
    super.initState();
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
          ref.read(chatViewModelProvider.notifier).showClarificationPrompt(commandId, intent, options);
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
    super.dispose();
  }

  void _handleSubmitted(String value) {
    if (value.isEmpty) return;
    final vm = ref.read(chatViewModelProvider.notifier);
    if (vm.isLoading) return;

    if (_desktopMode) {
      vm.sendToDesktop(value);
    } else if (value.toLowerCase().startsWith('/task') || value.toLowerCase().startsWith('/auto')) {
      final prompt = value.replaceFirst(RegExp(r'/task|/auto', caseSensitive: false), '').trim();
      vm.generateAutomation(prompt.isEmpty ? value : prompt);
    } else {
      vm.sendCommand(value);
    }
    _inputController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final messages = ref.watch(chatViewModelProvider);
    final vm = ref.read(chatViewModelProvider.notifier);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: const IconThemeData(color: AppTheme.textDark),
        title: Row(
          children: [
            Image.asset('assets/images/app_logo.png', width: 30, height: 30, errorBuilder: (c, e, s) => const Icon(Icons.psychology, color: AppTheme.primaryBlue, size: 30)),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('NeuroDesk AI', style: TextStyle(color: AppTheme.textDark, fontSize: 16, fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(color: AppTheme.successGreen, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 4),
                    const Text('Online', style: TextStyle(color: AppTheme.successGreen, fontSize: 10)),
                  ],
                ),
              ],
            ),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: Colors.grey.shade200),
        ),
        actions: [
          // Toggle between chat and desktop execution mode
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: () => setState(() => _desktopMode = !_desktopMode),
              icon: Icon(
                _desktopMode ? Icons.desktop_windows : Icons.chat_bubble_outline,
                color: _desktopMode ? AppTheme.successGreen : AppTheme.textLight,
                size: 16,
              ),
              label: Text(
                _desktopMode ? 'Desktop' : 'Chat',
                style: TextStyle(
                  color: _desktopMode ? AppTheme.successGreen : AppTheme.textLight,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Mode banner
          if (_desktopMode)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.successGreen.withOpacity(0.08),
                border: Border(bottom: BorderSide(color: AppTheme.successGreen.withOpacity(0.2))),
              ),
              child: Row(
                children: const [
                  Icon(Icons.desktop_windows, color: AppTheme.successGreen, size: 14),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Desktop Mode: commands are sent to your paired desktop for execution.',
                      style: TextStyle(color: AppTheme.successGreen, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: messages.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final msg = messages[index];
                      if (msg.isUser) {
                        return FadeSlideIn(
                          key: ValueKey('u$index'),
                          offset: const Offset(36, 0),
                          duration: kAnimFast * 1.5,
                          child: _buildUserMessage(msg),
                        );
                      }
                      if (msg.isTask) {
                        return FadeSlideIn(key: ValueKey('t$index'), duration: kAnimFast * 1.5, child: _buildTaskMessage(msg));
                      }
                      return FadeSlideIn(
                        key: ValueKey('s$index'),
                        offset: const Offset(-36, 0),
                        duration: kAnimFast * 1.5,
                        child: _buildSystemMessage(
                          msg,
                          isLoading: index == messages.length - 1 && vm.isLoading,
                        ),
                      );
                    },
                  ),
          ),
          _buildInput(vm),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Image.asset('assets/images/app_logo.png', width: 64, height: 64, errorBuilder: (c, e, s) => const Icon(Icons.psychology, size: 64, color: AppTheme.primaryBlue)),
          const SizedBox(height: 16),
          const Text('NeuroDesk AI', style: TextStyle(color: AppTheme.textDark, fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(
            'Ask me anything or switch to Desktop Mode\nto run commands on your PC.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textLight, fontSize: 13),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              _chip('Open Chrome'),
              _chip('Open VS Code'),
              _chip('Shutdown PC'),
              _chip('System info'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip(String label) {
    return GestureDetector(
      onTap: () {
        _inputController.text = label;
        _handleSubmitted(label);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFF1F3F5),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Text(label, style: const TextStyle(color: AppTheme.textDark, fontSize: 12)),
      ),
    );
  }

  Widget _buildUserMessage(ChatMessage msg) {
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12, left: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: const BoxDecoration(
          color: AppTheme.primaryBlue,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(msg.text, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 4),
            Text(msg.timestamp, style: const TextStyle(color: Colors.white54, fontSize: 10)),
          ],
        ),
      ),
    );
  }

  Widget _buildSystemMessage(ChatMessage msg, {bool isLoading = false}) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12, right: 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFF1F3F5),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomRight: Radius.circular(16),
          ),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLoading)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const TypingDots(color: AppTheme.primaryBlue, size: 6),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text('Thinking...', style: TextStyle(color: AppTheme.textLight, fontStyle: FontStyle.italic)),
                  ),
                ],
              )
            else
              Text(msg.text, style: const TextStyle(color: AppTheme.textDark)),
            const SizedBox(height: 4),
            Text(msg.timestamp, style: TextStyle(color: AppTheme.textLight, fontSize: 10)),
          ],
        ),
      ),
    );
  }

  Widget _buildTaskMessage(ChatMessage msg) {
    final statusColor = msg.taskStatus == 'Completed'
        ? AppTheme.successGreen
        : (msg.taskStatus == 'Failed' || msg.taskStatus == 'Cancelled' || msg.taskStatus == 'Denied')
            ? Colors.red
            : (msg.taskStatus == 'Running' || msg.taskStatus == 'Queued' || msg.taskStatus == 'Sending')
                ? Colors.orange
                : msg.taskStatus == 'Clarify'
                    ? Colors.purple
                    : msg.taskStatus == 'Permission Required'
                        ? Colors.deepOrange
                        : Colors.blue;

    final isActiveTaskState = const {'Completed', 'Failed', 'Cancelled', 'Denied', 'Running', 'Pending', 'Queued', 'Sending'}
            .contains(msg.taskStatus) ||
        msg.taskStatus == null;

    return Align(
      alignment: Alignment.centerLeft,
      child: AnimatedContainer(
        duration: kAnimMedium,
        curve: Curves.easeOut,
        margin: const EdgeInsets.only(bottom: 12, right: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomRight: Radius.circular(16),
          ),
          border: Border.all(color: statusColor.withOpacity(0.4)),
          boxShadow: [
            BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 6, offset: const Offset(0, 2)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isActiveTaskState)
                  AnimatedStatusIcon(kind: statusKindOf(msg.taskStatus), size: 20)
                else
                  Icon(Icons.terminal, color: statusColor, size: 14),
                const SizedBox(width: 6),
                Text('Desktop Task',
                    style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: AnimatedSwitcher(duration: kAnimFast, child: Text(msg.taskStatus ?? 'Pending', key: ValueKey(msg.taskStatus),
                      style: TextStyle(color: statusColor, fontSize: 10, fontWeight: FontWeight.bold))),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(msg.text, style: const TextStyle(color: AppTheme.textDark, fontWeight: FontWeight.w500)),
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
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F3F5),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Text(
                    msg.taskOutput!,
                    style: const TextStyle(color: AppTheme.textDark, fontSize: 11, fontFamily: 'monospace'),
                  ),
                ),
            ],
            const SizedBox(height: 6),
            Text(msg.timestamp, style: TextStyle(color: AppTheme.textLight, fontSize: 10)),
          ],
        ),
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
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: ListTile(
              dense: true,
              key: ValueKey('choice_${item['value']}'),
              leading: Icon(
                item['kind'] == 'search_all'
                    ? Icons.travel_explore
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
                child: Text(option, style: const TextStyle(fontSize: 12)),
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
            label: const Text('Cancel', style: TextStyle(fontSize: 13)),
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
            label: const Text('Confirm', style: TextStyle(fontSize: 13)),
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
    );
  }
}


/// The message field: one rounded pill (no nested boxes), highlights while focused, grows for
/// longer commands, and the send button only lights up when there is something to send.
class ChatInputBar extends StatefulWidget {
  final TextEditingController controller;
  final bool desktopMode;
  final bool loading;
  final VoidCallback onSend;
  const ChatInputBar({required this.controller, required this.desktopMode, required this.loading, required this.onSend});

  @override
  State<ChatInputBar> createState() => ChatInputBarState();
}

class ChatInputBarState extends State<ChatInputBar> {
  final FocusNode _focus = FocusNode();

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
    widget.controller.removeListener(_refresh);
    _focus.removeListener(_refresh);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.desktopMode ? AppTheme.successGreen : AppTheme.primaryBlue;
    final hasText = widget.controller.text.trim().isNotEmpty;
    final canSend = hasText && !widget.loading;
    final focused = _focus.hasFocus;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  decoration: BoxDecoration(
                    color: focused ? Colors.white : const Color(0xFFF4F6F8),
                    borderRadius: BorderRadius.circular(26),
                    border: Border.all(color: focused ? accent : const Color(0xFFE2E8F0), width: focused ? 1.6 : 1),
                    boxShadow: focused ? [BoxShadow(color: accent.withValues(alpha: 0.14), blurRadius: 12, offset: const Offset(0, 2))] : const [],
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: Icon(widget.desktopMode ? Icons.desktop_windows_outlined : Icons.chat_bubble_outline, size: 18, color: accent),
                      ),
                      Expanded(
                        child: TextField(
                          controller: widget.controller,
                          focusNode: _focus,
                          minLines: 1,
                          maxLines: 4,
                          textInputAction: TextInputAction.send,
                          textCapitalization: TextCapitalization.sentences,
                          cursorColor: accent,
                          style: const TextStyle(color: AppTheme.textDark, fontSize: 15, height: 1.3),
                          // The app theme gives every field a white fill and its own borders; switch all
                          // of that off here so this is a single clean pill, not a box inside a box.
                          decoration: InputDecoration(
                            isDense: true,
                            filled: false,
                            hintText: widget.desktopMode ? 'Type a command for your PC...' : 'Ask anything...',
                            hintStyle: const TextStyle(color: Color(0xFF9AA5B1), fontSize: 15),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            errorBorder: InputBorder.none,
                            focusedErrorBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                          ),
                          onSubmitted: (v) {
                            if (canSend) widget.onSend();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              AnimatedScale(
                scale: canSend ? 1 : 0.92,
                duration: const Duration(milliseconds: 160),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: canSend || widget.loading ? accent : const Color(0xFFCBD5E1),
                    boxShadow: canSend ? [BoxShadow(color: accent.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 3))] : const [],
                  ),
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: canSend ? widget.onSend : null,
                      child: Center(
                        child: widget.loading
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.2))
                            : const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 24),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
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
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _busy ? null : _open,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFE2E8F0))),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: AppTheme.primaryBlue.withOpacity(0.1), borderRadius: BorderRadius.circular(10)),
                    child: Icon(iconForFile(widget.fileName), color: AppTheme.primaryBlue),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.fileName, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                        const SizedBox(height: 2),
                        Text(_busy ? 'Downloading...' : 'Tap to open', style: TextStyle(color: AppTheme.textLight, fontSize: 12)),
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
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12))),
      ],
    );
  }
}
