import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/network/api_client.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/features/chat/views/conversation_drawer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apps_schedules_test.dart' show FakeServer;

void main() {
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('the conversations drawer has a solid background of its own (${mode.name}), not just a shadow over the chat', (tester) async {
      AppTheme.useGoogleFonts = false;
      SharedPreferences.setMockInitialValues({'access_token': 't'});
      final server = FakeServer()..routes['GET /conversations'] = (o) => <Object>[];
      ApiClient().useAdapterForTesting(server);
      final key = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: mode,
          home: Scaffold(key: key, drawer: const ConversationDrawer(), body: const Text('chat')),
        ),
      ));
      key.currentState!.openDrawer();
      await tester.pumpAndSettle();
      final drawer = tester.widget<Drawer>(find.byType(Drawer));
      expect(drawer.backgroundColor, isNotNull);
      expect(drawer.backgroundColor!.a, 1.0, reason: 'a transparent drawer lets the chat show through');
      expect(find.text('Conversations'), findsOneWidget);
    });
  }
}
