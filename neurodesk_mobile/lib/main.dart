import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart' as i18n;
import 'package:neurodesk/core/i18n.dart' show languageProvider, LanguageSync;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/features/auth/views/splash_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  // Portrait only: the app is designed for upright phones and never rotates to landscape.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await NotificationService.instance.init();
  runApp(const ProviderScope(child: NeuroDeskApp()));
}

class NeuroDeskApp extends ConsumerWidget {
  const NeuroDeskApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final language = ref.watch(languageProvider);
    i18n.lang = language; // before anything below builds, so every screen reads its words in this language
    return MaterialApp(
      title: 'NeuroDesk AI',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: mode, // follows the phone unless the user picked one in Profile
      debugShowCheckedModeBanner: false,
      locale: Locale(language),
      supportedLocales: const [Locale('en'), Locale('ur')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      // the layout stays left-to-right in every language: only the words change, never where things are
      builder: (context, child) => Directionality(
        textDirection: TextDirection.ltr,
        child: LanguageSync(language: language, child: ThemeSync(child: child ?? const SizedBox.shrink())),
      ),
      home: const SplashScreen(),
    );
  }
}
