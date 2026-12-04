import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/background_sync_worker.dart';
import 'l10n/generated/app_localizations.dart';
import 'state/settings_provider.dart';
import 'ui/home_shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WorkmanagerBackgroundScheduler()
      .initialize(fairledgerBackgroundCallback);
  runApp(const ProviderScope(child: FairLedgerApp()));
}

class FairLedgerApp extends ConsumerWidget {
  const FairLedgerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    return MaterialApp(
      onGenerateTitle: (ctx) =>
          AppLocalizations.of(ctx)?.appTitle ?? 'FairLedger',
      debugShowCheckedModeBanner: false,
      theme: FairLedgerTheme.light(),
      darkTheme: FairLedgerTheme.dark(),
      themeMode: settings.themeMode,
      locale: settings.localeOverride,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const HomeShell(),
    );
  }
}
