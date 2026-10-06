import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The tabs of the bottom navigation bar, in order.
enum MainTab { home, chat, tools, history, profile }

/// Which tab is showing. Any screen can switch tabs with `ref.read(mainTabProvider.notifier).go(MainTab.chat)`.
class MainTabController extends Notifier<int> {
  @override
  int build() => 0;

  void go(MainTab tab) => state = tab.index;
  void goIndex(int i) => state = i;
}

final mainTabProvider = NotifierProvider<MainTabController, int>(MainTabController.new);
