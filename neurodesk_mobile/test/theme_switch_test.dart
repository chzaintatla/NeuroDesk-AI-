import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Probe extends StatelessWidget {
  const _Probe();

  // a const widget with a const dynamic colour: it must still repaint when the theme flips
  @override
  Widget build(BuildContext context) => const ColoredBox(key: ValueKey('probe'), color: AppTheme.surface, child: SizedBox(width: 50, height: 50));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('switching theme repaints const widgets that use dynamic colours', (t) async {
    AppTheme.useGoogleFonts = false;
    addTearDown(() => AppTheme.useGoogleFonts = true);
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ref.watch(themeModeProvider),
          builder: (context, child) => ThemeSync(child: child!),
          home: const Scaffold(body: _Probe()),
        ),
      ),
    ));
    await t.pumpAndSettle();
    Color probe() => (t.widget(find.byKey(const ValueKey('probe'))) as ColoredBox).color;

    expect(container.read(themeModeProvider), ThemeMode.system, reason: 'default follows the phone');
    await container.read(themeModeProvider.notifier).set(ThemeMode.light);
    await t.pumpAndSettle();
    expect(AppColors.dark, false);
    expect(probe().toARGB32(), 0xFFFFFFFF);

    await container.read(themeModeProvider.notifier).set(ThemeMode.dark);
    await t.pumpAndSettle();
    expect(AppColors.dark, true);
    expect(probe().toARGB32(), 0xFF17153B);

    await container.read(themeModeProvider.notifier).set(ThemeMode.light);
    await t.pumpAndSettle();
    expect(probe().toARGB32(), 0xFFFFFFFF);

    // the choice is remembered
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme_mode'), 'light');
  });
}
