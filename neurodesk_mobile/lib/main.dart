import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:neurodesk/core/app_colors.dart';
import 'package:neurodesk/features/chat/chat_return.dart';
import 'package:neurodesk/core/theme.dart';
import 'package:neurodesk/core/i18n.dart' as i18n;
import 'package:neurodesk/core/i18n.dart' show languageProvider, LanguageSync, isRtl, localeOf;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:neurodesk/core/notifications/notification_service.dart';
import 'package:neurodesk/features/auth/views/splash_screen.dart';
import 'package:neurodesk/core/app_lock.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  // Portrait only: the app is designed for upright phones and never rotates to landscape.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // Edge to edge: each screen's own background shows behind the status and navigation bars.
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  await NotificationService.instance.init();
  runApp(const ProviderScope(child: NeuroDeskApp()));
}

class NeuroDeskApp extends ConsumerWidget {
  const NeuroDeskApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final language = ref.watch(languageProvider);
    final accent = ref.watch(accentProvider);
    AccentColor.index = accent; // read by the brand colours when they paint
    i18n.lang = language; // before anything below builds, so every screen reads its words in this language
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: 'NeuroDesk Ai',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: mode, // follows the phone unless the user picked one in Profile
      themeAnimationDuration: const Duration(milliseconds: 300),
      debugShowCheckedModeBanner: false,
      locale: localeOf(language),
      supportedLocales: const [Locale('en', 'GB'), Locale('en', 'US'), Locale('en'), Locale('ur'), Locale('ar'), Locale('hi'), Locale('es', 'ES'), Locale('es', 'MX'), Locale('fr'), Locale('de'), Locale('tr'), Locale('zh', 'CN'), Locale('ja'), Locale('ko'), Locale('pt', 'BR'), Locale('ru'), Locale('id'), Locale('bn')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      // Urdu and Arabic read right to left, so the layout mirrors for them
      builder: (context, child) => Directionality(
        textDirection: isRtl(language) ? TextDirection.rtl : TextDirection.ltr,
        // Transparent system bars whose icons follow the theme (screens with their own look, like the splash, override it).
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.overlayFor(Theme.of(context).brightness),
          child: LanguageSync(language: '$language|$accent', child: ThemeSync(child: AppLock(child: child ?? const SizedBox.shrink()))),
        ),
      ),
      home: const SplashScreen(),
    );
  }
}
