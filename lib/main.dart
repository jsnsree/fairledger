import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ui/home_shell.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: FairLedgerApp()));
}

class FairLedgerApp extends StatelessWidget {
  const FairLedgerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FairLedger',
      debugShowCheckedModeBanner: false,
      theme: FairLedgerTheme.light(),
      darkTheme: FairLedgerTheme.dark(),
      home: const HomeShell(),
    );
  }
}
