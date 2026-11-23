import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/features/chat/chat_return.dart';
import 'package:neurodesk/features/chat/conversations.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';
import 'package:neurodesk/features/dashboard/views/main_tab.dart';
import 'package:neurodesk/features/tools/services/device_actions.dart' show errorMessageOf;

/// Every request started outside the chat (Tools, Habits, "Run again", Custom Tasks) goes through here, so it
/// lands in a saved conversation and the user sees it run in Chat — never in a separate, throw-away history.
/// Each entry from outside the chat starts its OWN new conversation (it is never joined to the chat that happened to be
/// open). A chat is only ever closed by the user, so it can be continued for as long as they want.

/// Back to the main screen, on the Chat tab.
void _showChat(BuildContext context, {bool comeBack = true}) {
  final container = ProviderScope.containerOf(context, listen: false);
  // after the user answers what the chat asks (browser, profile, file), it brings them back here. Not for YouTube, Gmail, GitHub...: there
  // the user carries on in the chat (play, pause, compose, send), so they stay in it.
  if (comeBack) {
    rememberScreenForChat(context);
  } else {
    container.read(chatReturnProvider.notifier).clear();
  }
  Navigator.of(context).popUntil((r) => r.isFirst);
  container.read(mainTabProvider.notifier).go(MainTab.chat);
}

/// A typed request ("open chrome and search the news"): sent to the PC from the chat, as if typed there.
Future<void> runCommandInChat(BuildContext context, String command) async {
  final container = ProviderScope.containerOf(context, listen: false);
  container.read(conversationControllerProvider.notifier).startNew(forget: false);
  _showChat(context);
  await container.read(chatViewModelProvider.notifier).sendToDesktop(command);
}

/// A structured tool action (compose email, open an app) with the values the user filled in. [prompt] is
/// how it reads in the chat ("Email ali@x.com: Meeting moved"). Returns null once it is running in Chat,
/// or the error to show if it could not be started (the user then stays where they are).
Future<String?> runActionInChat(BuildContext context, {required int deviceId, required String action, required Map<String, String> params, required String prompt}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final convs = container.read(conversationControllerProvider.notifier);
  try {
    convs.startNew(forget: false);
    final conversationId = await convs.ensureActive();
    await apiClient.post('/actions/run', body: {'device_id': deviceId, 'action': action, 'params': params, 'conversation_id': conversationId, 'prompt': prompt});
    if (!context.mounted) return null;
    _showChat(context, comeBack: !(action.startsWith('web_') || action.startsWith('mail_')));
    // the server saved the request and its task card in the chat; show them (progress and approvals follow live)
    await container.read(chatViewModelProvider.notifier).loadConversation(conversationId);
    return null;
  } catch (e) {
    return errorMessageOf(e);
  }
}
