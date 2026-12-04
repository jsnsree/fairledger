import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/export_service.dart';
import '../domain/money.dart';
import '../l10n/l10n_ext.dart';
import '../state/ledger_providers.dart';
import '../state/settings_provider.dart';
import 'byo_gcp_settings_screen.dart';

/// Confirms sign-out with an explicit warning dialog whenever local changes
/// remain queued in `sync_outbox`.
Future<void> confirmSignOutWithOutboxGuard(
  BuildContext context,
  WidgetRef ref,
  LedgerState state,
) async {
  if (state.pendingOutboxCount > 0) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsynced Changes'),
        content: Text(
          'You have ${state.pendingOutboxCount} unsynced local change(s) '
          'waiting to upload to Google Drive. Sign out anyway?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }

  await ref.read(ledgerProvider.notifier).signOut();
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Signed out')),
    );
  }
}

/// Application settings screen for profile display name, default currency,
/// theme mode, deferred offline migration, and privacy/zero-limit charter.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({
    super.key,
    this.pickBackupJsonForTest,
  });

  final Future<String?> Function()? pickBackupJsonForTest;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _paymentHandleController = TextEditingController();
  bool _nameEdited = false;
  bool _handleEdited = false;
  bool _savingName = false;
  bool _savingHandle = false;
  bool _backupBusy = false;
  String? _nameError;
  String? _handleError;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    final ledger = ref.read(ledgerProvider);
    final initialName = settings.displayName.isNotEmpty
        ? settings.displayName
        : (ledger.currentUser?.displayName ?? '');
    _nameController.text = initialName;
    _paymentHandleController.text = settings.paymentHandle;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _paymentHandleController.dispose();
    super.dispose();
  }

  Future<void> _saveDisplayName() async {
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _nameError = 'Display name cannot be empty');
      return;
    }

    setState(() {
      _nameError = null;
      _savingName = true;
    });

    try {
      final ledger = ref.read(ledgerProvider);
      await ref.read(settingsProvider.notifier).setDisplayName(
            trimmed,
            activeUserId: ledger.activeUserId,
            email: ledger.currentUser?.email,
            avatarUrl: ledger.currentUser?.avatarUrl,
          );
      await ref.read(ledgerProvider.notifier).refresh();
      if (mounted) {
        setState(() => _savingName = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Display name saved')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _savingName = false;
          _nameError = e is FormatException ? e.message : e.toString();
        });
      }
    }
  }

  Future<void> _savePaymentHandle() async {
    if (_savingHandle) return;
    setState(() {
      _handleError = null;
      _savingHandle = true;
    });

    try {
      await ref
          .read(settingsProvider.notifier)
          .setPaymentHandle(_paymentHandleController.text);
      if (!mounted) return;
      final saved = ref.read(settingsProvider).paymentHandle;
      _paymentHandleController.text = saved;
      setState(() => _savingHandle = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved.isEmpty ? 'Payment handle cleared' : 'Payment handle saved',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingHandle = false;
        _handleError = e is FormatException ? e.message : e.toString();
      });
    }
  }

  Future<void> _exportAllCsv() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      await ref.read(ledgerProvider.notifier).exportAllCsv();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Exported all expenses to CSV')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('CSV export failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  Future<void> _exportFullBackupJson() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      await ref.read(ledgerProvider.notifier).exportFullBackupJson();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Exported full JSON backup')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Backup export failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  Future<void> _restoreBackupJson() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final notifier = ref.read(ledgerProvider.notifier);
      final jsonStr = await (widget.pickBackupJsonForTest != null
          ? widget.pickBackupJsonForTest!()
          : notifier.pickJsonBackupFile());
      if (!mounted || jsonStr == null || jsonStr.trim().isEmpty) {
        return;
      }

      final BackupPreview preview;
      try {
        preview = notifier.previewBackupRestore(jsonStr);
      } catch (e) {
        if (!mounted) return;
        final msg = e is FormatException ? e.message : e.toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Invalid backup file: $msg')),
        );
        return;
      }

      final replaceExisting = await showDialog<bool>(
        context: context,
        builder: (_) => _RestoreBackupDialog(preview: preview),
      );
      if (replaceExisting == null || !mounted) return;

      final result = await notifier.restoreBackupJson(
        jsonStr,
        replaceExisting: replaceExisting,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Restored ${result.groupsApplied} groups, '
            '${result.expensesApplied} expenses, '
            '${result.settlementsApplied} settlements.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restore failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SettingsState>(settingsProvider, (prev, next) {
      if (!_nameEdited &&
          _nameController.text.isEmpty &&
          next.displayName.isNotEmpty) {
        _nameController.text = next.displayName;
      }
      if (!_handleEdited &&
          _paymentHandleController.text.isEmpty &&
          next.paymentHandle.isNotEmpty) {
        _paymentHandleController.text = next.paymentHandle;
      }
    });

    final settings = ref.watch(settingsProvider);
    final ledger = ref.watch(ledgerProvider);
    final selectedCurrency =
        CurrencySpec.supported.containsKey(settings.defaultCurrency)
            ? settings.defaultCurrency
            : 'USD';

    final l10n = context.l10n;
    final isByoActive =
        settings.syncBackendType == SyncBackendType.gcpFirestore;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Profile',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _nameController,
                    onChanged: (_) {
                      _nameEdited = true;
                      if (_nameError != null) {
                        setState(() => _nameError = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: 'Display Name',
                      hintText: 'How friends see your name',
                      border: const OutlineInputBorder(),
                      errorText: _nameError,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _savingName ? null : _saveDisplayName,
                    icon: const Icon(Icons.check),
                    label: Text(_savingName ? 'Saving...' : 'Save Name'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Preferences',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: selectedCurrency,
                    decoration: const InputDecoration(
                      labelText: 'Default Currency',
                      border: OutlineInputBorder(),
                    ),
                    items: CurrencySpec.supported.values
                        .map(
                          (spec) => DropdownMenuItem(
                            value: spec.code,
                            child: Text(
                              '${spec.code} (${spec.symbol})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) async {
                      if (v == null) return;
                      await ref
                          .read(settingsProvider.notifier)
                          .setDefaultCurrency(
                            v,
                            activeUserId: ledger.activeUserId,
                          );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Default currency set to $v'),
                          ),
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Theme',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto),
                        label: Text('System'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined),
                        label: Text('Light'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        label: Text('Dark'),
                      ),
                    ],
                      selected: {settings.themeMode},
                    onSelectionChanged: (sel) {
                      ref
                          .read(settingsProvider.notifier)
                          .setThemeMode(sel.first);
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.languageTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    value: settings.localeCode,
                    decoration: InputDecoration(
                      labelText: l10n.languageTitle,
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(
                          l10n.languageSystem,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem<String?>(
                        value: 'en',
                        child: Text(
                          l10n.languageEnglish,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem<String?>(
                        value: 'ar',
                        child: Text(
                          l10n.languageArabic,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      ref.read(settingsProvider.notifier).setLocaleCode(value);
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.cloud_sync_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.cloudBackendSectionTitle,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isByoActive
                        ? '${l10n.backendByoGcpTitle} (${settings.byoGcpConfig?.projectId ?? ''})'
                        : l10n.backendDriveTitle,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const ByoGcpSettingsScreen(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.tune),
                        label: Text(l10n.configureByoGcp),
                      ),
                      if (isByoActive)
                        OutlinedButton.icon(
                          onPressed: () => ref
                              .read(settingsProvider.notifier)
                              .revertToGoogleDriveBackend(),
                          icon: const Icon(Icons.restore),
                          label: Text(l10n.revertToGoogleDrive),
                        ),
                    ],
                  ),
                  const Divider(height: 24),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.backgroundSyncTitle),
                    subtitle: Text(l10n.backgroundSyncSubtitle),
                    value: settings.backgroundSyncEnabled,
                    onChanged: (value) => ref
                        .read(settingsProvider.notifier)
                        .setBackgroundSyncEnabled(value),
                  ),
                ],
              ),
            ),
          ),
          if (ledger.hasUnmergedLocalData) ...[
            const SizedBox(height: 12),
            Card(
              color: Theme.of(context).colorScheme.tertiaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Unmerged Offline Records',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onTertiaryContainer,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${ledger.unmergedLocalCounts.groupCount} groups, '
                      '${ledger.unmergedLocalCounts.expenseCount} expenses, '
                      '${ledger.unmergedLocalCounts.settlementCount} settlements '
                      'created offline have not been merged into ${ledger.currentUser?.email ?? 'your account'}.',
                      style: TextStyle(
                        color: Theme.of(context)
                            .colorScheme
                            .onTertiaryContainer,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () => ref
                          .read(ledgerProvider.notifier)
                          .confirmLocalMigration(),
                      icon: const Icon(Icons.merge_type),
                      label: const Text('Merge Now'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (ledger.currentUser != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Google Account',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(child: Icon(Icons.person)),
                      title: Text(ledger.currentUser!.displayName),
                      subtitle: Text(
                        '${ledger.currentUser!.email} • ${ledger.pendingOutboxCount} pending upload(s)',
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () =>
                          confirmSignOutWithOutboxGuard(context, ref, ledger),
                      icon: const Icon(Icons.logout),
                      label: const Text('Sign Out'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.import_export_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Export & Backup',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Your data belongs to you — export anytime with zero limits.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _backupBusy ? null : _exportAllCsv,
                    icon: const Icon(Icons.table_chart_outlined),
                    label: const Text('Export All Expenses (CSV)'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _backupBusy ? null : _exportFullBackupJson,
                    icon: const Icon(Icons.backup_outlined),
                    label: const Text('Export Full JSON Backup'),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: _backupBusy ? null : _restoreBackupJson,
                    icon: const Icon(Icons.restore),
                    label: const Text('Restore JSON Backup'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.verified_user_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Privacy & Zero-Limit Promise',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'FairLedger v0.1.0+1\n\n'
                    'Your ledgers, receipts, and balances stay on your device in local SQLite and sync directly to your own Google Drive using least-privilege drive.file access. '
                    'There are no central developer servers, no ads, no tracking, and zero daily expense or group limits — 100% free forever.',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.widgets_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Home Screen Widget',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Hide amounts on home screen widget'),
                    subtitle: const Text(
                      'Mask exact balances on lock screen and home widgets',
                    ),
                    value: settings.hideWidgetAmounts,
                    onChanged: (value) => ref
                        .read(settingsProvider.notifier)
                        .setHideWidgetAmounts(value),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.notifications_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Local Reminders',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Recurring bill reminders'),
                    subtitle: const Text(
                      'On-device alerts for due recurring expenses',
                    ),
                    value: settings.recurringRemindersEnabled,
                    onChanged: (value) => ref
                        .read(settingsProvider.notifier)
                        .setRecurringRemindersEnabled(value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Unsettled balance digest'),
                    subtitle: const Text(
                      'Periodic local summary when you have unsettled balances',
                    ),
                    value: settings.balanceDigestEnabled,
                    onChanged: (value) => ref
                        .read(settingsProvider.notifier)
                        .setBalanceDigestEnabled(value),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Digest cadence',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final days in const [3, 7, 14, 30])
                        ChoiceChip(
                          label: Text('$days days'),
                          selected: settings.balanceDigestCadenceDays == days,
                          onSelected: (_) => ref
                              .read(settingsProvider.notifier)
                              .setBalanceDigestCadenceDays(days),
                        ),
                    ],
                  ),
                  if (ledger.lastReminderSyncStatus?.permissionGranted ==
                      false) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Notification permission is currently disabled on this device. Reminders will activate once permission is granted in system settings.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.payments_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Payment Handle (UPI)',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _paymentHandleController,
                    onChanged: (_) {
                      _handleEdited = true;
                      if (_handleError != null) {
                        setState(() => _handleError = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: 'Payment handle / UPI ID (optional)',
                      hintText: 'name@bank',
                      border: const OutlineInputBorder(),
                      errorText: _handleError,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _savingHandle ? null : _savePaymentHandle,
                    icon: const Icon(Icons.check),
                    label: Text(_savingHandle ? 'Saving...' : 'Save Handle'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RestoreBackupDialog extends StatefulWidget {
  const _RestoreBackupDialog({required this.preview});

  final BackupPreview preview;

  @override
  State<_RestoreBackupDialog> createState() => _RestoreBackupDialogState();
}

class _RestoreBackupDialogState extends State<_RestoreBackupDialog> {
  bool _replaceExisting = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    return AlertDialog(
      title: const Text('Restore JSON Backup?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Backup contains ${p.groupCount} groups, '
              '${p.expenseCount} expenses, '
              '${p.settlementCount} settlements, '
              '${p.recurringRuleCount} recurring rules.',
            ),
            const SizedBox(height: 16),
            Text(
              'Restore Mode',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('Merge'),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('Clean Replace'),
                ),
              ],
              selected: {_replaceExisting},
              onSelectionChanged: (sel) {
                setState(() => _replaceExisting = sel.first);
              },
            ),
            const SizedBox(height: 10),
            Text(
              _replaceExisting
                  ? 'Replaces all existing local groups, expenses, settlements, and recurring rules with this backup.'
                  : 'Keeps existing records and applies newer entries using LWW timestamps.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: _replaceExisting
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(context).pop(_replaceExisting),
          child: Text(_replaceExisting ? 'Replace & Restore' : 'Merge & Restore'),
        ),
      ],
    );
  }
}
