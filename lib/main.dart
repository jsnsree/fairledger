import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/settings_provider.dart';
import 'ui/home_shell.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: FairLedgerApp()));
}

class FairLedgerApp extends ConsumerWidget {
  const FairLedgerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    return MaterialApp(
      title: 'FairLedger',
      debugShowCheckedModeBanner: false,
      theme: FairLedgerTheme.light(),
      darkTheme: FairLedgerTheme.dark(),
      themeMode: settings.themeMode,
      home: const HomeShell(),
    );
  }
}
