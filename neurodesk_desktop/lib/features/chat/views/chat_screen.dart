import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../core/animations.dart';
import '../../../core/responsive_layout.dart';
import '../../../core/network/websocket_service.dart';
import '../viewmodels/chat_viewmodel.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final TextEditingController _inputController = TextEditingController();
  StreamSubscription<Map<String, dynamic>>? _wsSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _wsSub = ref.read(desktopWsServiceProvider).messages.listen(_handleWsMessage);
    });
  }

  void _handleWsMessage(Map<String, dynamic> msg) {
    // Backend messages are wrapped in {message_id, type, task_id, timestamp,
    // payload}; fall back to the older flat {event, ...} shape too.
    final type = msg['type'] as String? ?? msg['event'] as String? ?? '';
    final payload = (msg['payload'] as Map?)?.cast<String, dynamic>() ?? msg;

    if (type == 'task.result' || type == 'command_result') {
      final status = payload['status'] as String? ?? 'unknown';
      final output = payload['output'] as String? ?? '';
      final displayStatus = status == 'completed'
          ? 'Completed'
          : status == 'failed'
              ? 'Failed'
              : status == 'cancelled'
                  ? 'Cancelled'
                  : status;
      ref.read(chatViewModelProvider.notifier).updateLastTaskStatus(displayStatus, output);
    } else if (type == 'clarification') {
      final commandId = payload['command_id'] as int?;
      final intent = payload['intent'] as String? ?? '';
      final options = (payload['options'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
      if (commandId != null) {
        ref.read(chatViewModelProvider.notifier).showClarificationPrompt(commandId, intent, options);
      }
    }
    // permission.request isn't handled here: the desktop app is the control
    // center, not where the user approves/denies — that prompt goes to the
    // mobile app. See app/api/commands.py send_command() / dispatch_service.py.
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _inputController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final responsive = ResponsiveLayout(
      screenWidth: MediaQuery.of(context).size.width,
      screenHeight: MediaQuery.of(context).size.height,
    );

    final messages = ref.watch(chatViewModelProvider);
    final vm = ref.read(chatViewModelProvider.notifier);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        children: [
          // Chat History Sidebar (Visible on larger screens)
          if (responsive.screenWidth > 1000)
            Container(
              width: 300,
              decoration: const BoxDecoration(
                color: AppTheme.backgroundWhite,
                border: Border(right: BorderSide(color: AppTheme.borderGrey)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: OutlinedButton.icon(
                      onPressed: () {},
                      icon: const Icon(Icons.add, color: AppTheme.primaryBlue),
                      label: const Text('New Chat', style: TextStyle(color: AppTheme.primaryBlue)),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppTheme.borderGrey),
                        alignment: Alignment.centerLeft,
                      ),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                    child: Text('Today', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.textLight)),
                  ),
                  _historyItem('Open Chrome', '10:34 AM', true),
                  _historyItem('Find project report', '10:32 AM', false),
                  _historyItem('Email to supervisor', '10:21 AM', false),

                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                    child: Text('Yesterday', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.textLight)),
                  ),
                  _historyItem('System information', '10:30 AM', false),
                  _historyItem('Install Python', '10:21 AM', false),
                ],
              ),
            ),

          // Main Chat Area
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    padding: EdgeInsets.all(responsive.paddingMargin30),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final msg = messages[index];
                      if (msg.isUser) {
                        return FadeSlideIn(key: ValueKey('u$index'), offset: const Offset(36, 0), duration: kAnimFast * 1.5, child: Padding(
                          padding: const EdgeInsets.only(bottom: 20),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: AppTheme.secondaryBlue,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  const Text('You', style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
                                  const SizedBox(height: 4),
                                  Text(msg.text, style: const TextStyle(color: AppTheme.textDark)),
                                  const SizedBox(height: 4),
                                  Text(msg.timestamp, style: const TextStyle(fontSize: 10, color: AppTheme.textLight)),
                                ],
                              ),
                            ),
                          ),
                        ));
                      } else {
                        return FadeSlideIn(key: ValueKey('a$index'), offset: const Offset(-36, 0), duration: kAnimFast * 1.5, child: Padding(
                          padding: const EdgeInsets.only(bottom: 20),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Image.asset('assets/images/applogo.png', width: 30, height: 30, errorBuilder: (c, e, s) => const Icon(Icons.memory, color: AppTheme.primaryBlue, size: 30)),
                                const SizedBox(width: 12),
                                Flexible(
                                 child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 560),
                                  child: Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: AppTheme.backgroundWhite,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: AppTheme.borderGrey),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text('NeuroDesk AI', style: TextStyle(fontSize: 12, color: AppTheme.textLight)),
                                      const SizedBox(height: 8),
                                      Text(msg.text, style: const TextStyle(color: AppTheme.textDark)),
                                      const SizedBox(height: 16),
                                      if (msg.isTask && msg.taskStatus == 'Clarify')
                                        _buildClarificationOptions(msg.taskOutput ?? '')
                                      else if (msg.isTask)
                                        Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: AppTheme.backgroundWhite,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: AppTheme.borderGrey),
                                          ),
                                          child: Row(
                                            children: [
                                              const Icon(Icons.terminal, color: AppTheme.primaryBlue),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    const Text('PowerShell Execution', style: TextStyle(fontWeight: FontWeight.bold)),
                                                    Text(msg.taskOutput != null && msg.taskOutput!.isNotEmpty
                                                        ? msg.taskOutput!
                                                        : 'Running automation sequence...',
                                                        style: const TextStyle(fontSize: 12, color: AppTheme.textLight),
                                                        maxLines: 2,
                                                        overflow: TextOverflow.ellipsis),
                                                  ],
                                                ),
                                              ),
                                              Column(
                                                crossAxisAlignment: CrossAxisAlignment.end,
                                                children: [
                                                  Row(
                                                    children: [
                                                      AnimatedStatusIcon(kind: statusKindOf(msg.taskStatus), size: 18),
                                                      const SizedBox(width: 4),
                                                      Text(msg.taskStatus ?? 'Pending',
                                                           style: TextStyle(color: msg.taskStatus == 'Failed' ? Colors.red : AppTheme.successGreen, fontSize: 10)),
                                                    ],
                                                  ),
                                                  Text(msg.timestamp, style: const TextStyle(fontSize: 10, color: AppTheme.textLight)),
                                                ],
                                              )
                                            ],
                                          ),
                                        )
                                    ],
                                  ),
                                 ),
                                ),
                                ),
                              ],
                            ),
                          ),
                        ));
                      }
                    },
                  ),
                ),
                // Chat Input box
                Container(
                  padding: const EdgeInsets.all(20),
                  color: AppTheme.backgroundWhite,
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _inputController,
                          decoration: InputDecoration(
                            hintText: 'Type your command (e.g. "Empty recycle bin")...',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: const BorderSide(color: AppTheme.borderGrey),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: const BorderSide(color: AppTheme.borderGrey),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                          ),
                          onSubmitted: (value) {
                            if (value.isNotEmpty && !vm.isLoading) {
                              _inputController.clear();
                              vm.sendCommand(value);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        icon: const Icon(Icons.mic, color: AppTheme.textLight),
                        onPressed: () {},
                      ),
                      Container(
                        decoration: const BoxDecoration(
                          color: AppTheme.primaryBlue,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: vm.isLoading
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: AppTheme.backgroundWhite, strokeWidth: 2))
                            : const Icon(Icons.send, color: AppTheme.backgroundWhite, size: 18),
                          onPressed: vm.isLoading ? null : () {
                            if (_inputController.text.isNotEmpty) {
                              final text = _inputController.text;
                              _inputController.clear();
                              vm.sendCommand(text);
                            }
                          },
                        ),
                      )
                    ],
                  ),
                )
              ],
            ),
          )
        ],
      ),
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

  Widget _historyItem(String title, String time, bool isSelected) {
    return Container(
      color: isSelected ? AppTheme.secondaryBlue : Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(title, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal, color: AppTheme.textDark, fontSize: 14)),
          Text(time, style: const TextStyle(fontSize: 10, color: AppTheme.textLight)),
        ],
      ),
    );
  }
}
