import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/gcp_firestore_sync_repository.dart';
import '../l10n/l10n_ext.dart';
import '../state/ledger_providers.dart';
import '../state/settings_provider.dart';

const String fairledgerFirestoreRulesTemplate = '''
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {
    function isSignedIn() {
      return request.auth != null && request.auth.token.email != null;
    }
    function normalizedEmail() {
      return request.auth.token.email.lower();
    }
    function isGroupMember(groupId) {
      return isSignedIn() &&
        exists(/databases/\$(database)/documents/groups/\$(groupId)) &&
        normalizedEmail() in get(/databases/\$(database)/documents/groups/\$(groupId)).data.memberIds;
    }

    match /groups/{groupId} {
      allow create: if isSignedIn() &&
        normalizedEmail() in request.resource.data.memberIds;
      allow read, update: if isSignedIn() &&
        normalizedEmail() in resource.data.memberIds;
      allow delete: if false;

      match /memberLogs/{fileId} {
        allow read, write: if isGroupMember(groupId);
      }
      match /ops/{opId} {
        allow read, write: if isGroupMember(groupId);
      }
    }

    match /receipts/{receiptDocId} {
      allow read, write: if isSignedIn() &&
        resource != null &&
        resource.data.groupId != null &&
        isGroupMember(resource.data.groupId);
      allow create: if isSignedIn() &&
        request.resource.data.groupId != null &&
        isGroupMember(request.resource.data.groupId);
    }
  }
}
''';

/// Advanced Cloud Sync Backend screen enabling optional BYO-GCP Firestore sync
/// or instant revert to zero-setup Google Drive (`FEAT-P3-04`, `UI-603`).
class ByoGcpSettingsScreen extends ConsumerStatefulWidget {
  const ByoGcpSettingsScreen({super.key});

  @override
  ConsumerState<ByoGcpSettingsScreen> createState() =>
      _ByoGcpSettingsScreenState();
}

class _ByoGcpSettingsScreenState extends ConsumerState<ByoGcpSettingsScreen> {
  final TextEditingController _jsonController = TextEditingController();
  final TextEditingController _projectIdController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _appIdController = TextEditingController();
  final TextEditingController _databaseIdController = TextEditingController();

  bool _useDriveForReceipts = false;
  bool _busy = false;
  String? _validationError;
  ByoGcpConnectionTestResult? _testResult;

  @override
  void initState() {
    super.initState();
    final existing = ref.read(settingsProvider).byoGcpConfig;
    _projectIdController.text = existing?.projectId ?? '';
    _apiKeyController.text = existing?.apiKey ?? '';
    _appIdController.text = existing?.appId ?? '';
    _databaseIdController.text =
        existing?.normalizedDatabaseId ?? ByoGcpConfig.defaultDatabaseId;
    _useDriveForReceipts = existing?.useDriveForReceipts ?? false;
  }

  @override
  void dispose() {
    _jsonController.dispose();
    _projectIdController.dispose();
    _apiKeyController.dispose();
    _appIdController.dispose();
    _databaseIdController.dispose();
    super.dispose();
  }

  ByoGcpConfig _draftConfig() {
    return ByoGcpConfig(
      projectId: _projectIdController.text.trim(),
      apiKey: _apiKeyController.text.trim(),
      appId: _appIdController.text.trim(),
      databaseId: _databaseIdController.text.trim().isEmpty
          ? ByoGcpConfig.defaultDatabaseId
          : _databaseIdController.text.trim(),
      useDriveForReceipts: _useDriveForReceipts,
    );
  }

  void _parseJsonConfig() {
    try {
      final parsed = ByoGcpConfig.fromJsonString(_jsonController.text);
      setState(() {
        _projectIdController.text = parsed.projectId;
        _apiKeyController.text = parsed.apiKey;
        _appIdController.text = parsed.appId;
        _databaseIdController.text = parsed.normalizedDatabaseId;
        _useDriveForReceipts = parsed.useDriveForReceipts;
        _validationError = null;
        _testResult = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Loaded GCP config for "${parsed.projectId}".'),
        ),
      );
    } on ByoGcpConfigException catch (e) {
      setState(() => _validationError = e.message);
    }
  }

  Future<void> _testConnection() async {
    final draft = _draftConfig();
    final errors = draft.validationErrors();
    if (errors.isNotEmpty) {
      setState(() {
        _validationError = errors.join(' ');
        _testResult = null;
      });
      return;
    }

    setState(() {
      _busy = true;
      _validationError = null;
    });
    final result =
        await ref.read(ledgerProvider.notifier).testByoGcpConnection(draft);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _testResult = result;
      if (!result.success) {
        _validationError = result.message;
      }
    });
  }

  Future<void> _saveAndActivate() async {
    final draft = _draftConfig();
    final errors = draft.validationErrors();
    if (errors.isNotEmpty) {
      setState(() => _validationError = errors.join(' '));
      return;
    }

    setState(() {
      _busy = true;
      _validationError = null;
    });
    try {
      await ref.read(settingsProvider.notifier).setByoGcpBackend(draft);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Switched sync backend to BYO-GCP project "${draft.projectId}".',
          ),
        ),
      );
    } on ByoGcpConfigException catch (e) {
      if (!mounted) return;
      setState(() => _validationError = e.message);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _revertToDrive() async {
    setState(() {
      _busy = true;
      _validationError = null;
      _testResult = null;
    });
    try {
      await ref.read(settingsProvider.notifier).revertToGoogleDriveBackend();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reverted sync backend to Default: Your Google Drive.'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _showSecurityRulesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.viewFirestoreRules),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: SelectableText(
              fairledgerFirestoreRulesTemplate,
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(
                const ClipboardData(text: fairledgerFirestoreRulesTemplate),
              );
              if (ctx.mounted) {
                Navigator.of(ctx).pop();
              }
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Firestore rules copied.')),
                );
              }
            },
            child: const Text('Copy Rules'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.l10n.cancel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isByoActive =
        settings.syncBackendType == SyncBackendType.gcpFirestore;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.byoGcpTitle),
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
                  Semantics(
                    header: true,
                    child: Text(
                      l10n.cloudBackendSectionTitle,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Chip(
                        avatar: Icon(
                          isByoActive
                              ? Icons.cloud_done_outlined
                              : Icons.add_to_drive_outlined,
                          size: 18,
                        ),
                        label: Text(
                          isByoActive
                              ? l10n.backendByoGcpTitle
                              : l10n.backendDriveTitle,
                        ),
                      ),
                    ],
                  ),
                  if (isByoActive) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _revertToDrive,
                      icon: const Icon(Icons.restore),
                      label: Text(l10n.revertToGoogleDrive),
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
                  Text(
                    l10n.byoGcpJsonImportLabel,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _jsonController,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText:
                          '{"projectId":"my-project","apiKey":"AIza..."}',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _parseJsonConfig,
                        icon: const Icon(Icons.data_object),
                        label: Text(l10n.byoGcpParseJson),
                      ),
                      TextButton.icon(
                        onPressed: _showSecurityRulesDialog,
                        icon: const Icon(Icons.security_outlined),
                        label: Text(l10n.viewFirestoreRules),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  TextField(
                    controller: _projectIdController,
                    decoration: InputDecoration(
                      labelText: l10n.byoGcpProjectId,
                      hintText: 'family-fairledger-sync',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _apiKeyController,
                    decoration: InputDecoration(
                      labelText: l10n.byoGcpApiKey,
                      hintText: 'AIzaSy...',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _appIdController,
                    decoration: InputDecoration(
                      labelText: l10n.byoGcpAppId,
                      hintText: '1:123456:android:abc...',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _databaseIdController,
                    decoration: InputDecoration(
                      labelText: l10n.byoGcpDatabaseId,
                      hintText: '(default)',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.byoGcpDriveReceiptsToggle),
                    value: _useDriveForReceipts,
                    onChanged: (v) => setState(() => _useDriveForReceipts = v),
                  ),
                  if (_validationError != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _validationError!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                  if (_testResult != null && _testResult!.success) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _testResult!.message,
                        style: TextStyle(color: scheme.onPrimaryContainer),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _testConnection,
                        icon: const Icon(Icons.network_check),
                        label: Text(l10n.testConnection),
                      ),
                      FilledButton.icon(
                        onPressed: _busy ? null : _saveAndActivate,
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: Text(l10n.saveActivateByoGcp),
                      ),
                    ],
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
