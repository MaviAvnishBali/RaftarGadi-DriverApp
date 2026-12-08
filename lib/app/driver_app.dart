import 'package:driver_app/app/router/app_router.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:localization/localization.dart';
import 'package:shared_widgets/shared_widgets.dart';

class RaftarDriverApp extends ConsumerWidget {
  const RaftarDriverApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      title: 'Raftar Driver',
      debugShowCheckedModeBanner: false,
      theme: RaftarTheme.light,
      darkTheme: RaftarTheme.dark,
      routerConfig: ref.watch(appRouterProvider),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => RaftarBrightness(
        child: ForceUpdateGate(
          appId: 'driver',
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    );
  }
}
