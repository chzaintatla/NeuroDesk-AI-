import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';

import 'app/router.dart';
import 'app/theme.dart';

void main() {
  usePathUrlStrategy();
  runApp(const ProviderScope(child: NeuroDeskWeb()));
}

class NeuroDeskWeb extends ConsumerWidget {
  const NeuroDeskWeb({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp.router(
        title: 'NeuroDesk Ai',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        routerConfig: ref.watch(routerProvider),
      );
}
