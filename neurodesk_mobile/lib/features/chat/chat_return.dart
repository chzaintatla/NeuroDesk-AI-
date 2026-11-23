import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The app's one navigator, so the chat can take the user back to a screen from anywhere.
final rootNavigatorKey = GlobalKey<NavigatorState>();

/// The way back to the screen that sent the user to the chat. A tool screen (Fill a web form, a Tools group...) starts its request in
/// the chat because the answers happen there: which browser, which profile, which file. Once the user has answered and the chat has
/// nothing more to ask, the chat takes them back to that screen instead of leaving them in the conversation.
class ChatReturn {
  ChatReturn(this.open, {DateTime? armedAt}) : armedAt = armedAt ?? DateTime.now();
  final VoidCallback open;
  final DateTime armedAt;
}

class ChatReturnController extends Notifier<ChatReturn?> {
  /// A way back that was never used (the user went elsewhere) stops counting after this long, so an old one cannot fire later.
  static const validFor = Duration(minutes: 10);

  @override
  ChatReturn? build() => null;

  void arm(VoidCallback open, {DateTime? at}) => state = ChatReturn(open, armedAt: at);

  void clear() => state = null;

  /// Goes back to the screen that sent the user to the chat, once. Returns whether it did.
  bool goBack() {
    final r = state;
    state = null;
    if (r == null || DateTime.now().difference(r.armedAt) > validFor) return false;
    r.open();
    return true;
  }
}

final chatReturnProvider = NotifierProvider<ChatReturnController, ChatReturn?>(ChatReturnController.new);

/// Call before leaving a screen for the chat: remembers the screen (a pushed route, rebuilt from its own builder) as the way back.
/// From the main screen itself there is nothing to go back to, so any earlier way back is dropped.
void rememberScreenForChat(BuildContext context) {
  final controller = ProviderScope.containerOf(context, listen: false).read(chatReturnProvider.notifier);
  final route = ModalRoute.of(context);
  if (route is MaterialPageRoute && !route.isFirst) {
    final builder = route.builder;
    controller.arm(() => rootNavigatorKey.currentState?.push(MaterialPageRoute<void>(builder: builder)));
  } else {
    controller.clear();
  }
}
