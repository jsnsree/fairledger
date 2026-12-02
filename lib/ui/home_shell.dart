import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'display_name_helper.dart';
import 'drive_picker_sheet.dart';
import 'friend_detail_screen.dart';
import 'group_detail_screen.dart';
import 'theme.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tabIndex = 0;
  StreamSubscription<Uri>? _linkSub;
  bool _showingMigrationDialog = false;

  @override
  void initState() {
    super.initState();
    _initDeepLinks();
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    super.dispose();
  }

  void _initDeepLinks() {
    try {
      final appLinks = AppLinks();
      appLinks.getInitialLink().then((uri) {
        if (uri != null) {
          _handleIncomingUri(uri);
        }
      }).catchError((_) {});
      _linkSub = appLinks.uriLinkStream.listen(
        _handleIncomingUri,
        onError: (_) {},
      );
    } catch (_) {
      // Headless widget tests may run without platform deep-link plugins.
    }
  }

  void _handleIncomingUri(Uri uri) {
    if (uri.scheme != 'fairledger' || uri.host != 'join') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _openJoinSheet(context, initialInviteInput: uri.toString());
    });
  }

  Future<void> _openJoinSheet(
    BuildContext context, {
    String? initialInviteInput,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => DrivePickerSheet(
        initialInviteInput: initialInviteInput,
      ),
    );
  }

  Future<void> _showMigrationDialog(LocalMigrationPrompt prompt) async {
    if (_showingMigrationDialog || !mounted) return;
    _showingMigrationDialog = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Merge Offline Records?'),
          content: Text(
            'Found offline records created before sign-in (${prompt.groupCount} groups, '
            '${prompt.expenseCount} expenses, ${prompt.settlementCount} settlements, '
            '${prompt.outboxCount} pending ops).\n\n'
            'Merge them into ${prompt.targetUser.email} so they sync to Google Drive?',
          ),
          actions: [
            TextButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                await ref
                    .read(ledgerProvider.notifier)
                    .cancelSignInDuringMigration();
              },
              child: const Text('Cancel Sign-In'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                ref.read(ledgerProvider.notifier).deferLocalMigration();
              },
              child: const Text('Not Now'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                await ref
                    .read(ledgerProvider.notifier)
                    .confirmLocalMigration();
              },
              child: const Text('Merge & Continue'),
            ),
          ],
        ),
      );
    } finally {
      _showingMigrationDialog = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<LedgerState>(ledgerProvider, (prev, next) {
      final prompt = next.pendingLocalMigration;
      if (prompt != null &&
          prev?.pendingLocalMigration == null &&
          !_showingMigrationDialog) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _showMigrationDialog(prompt);
          }
        });
      }
    });

    final state = ref.watch(ledgerProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('FairLedger'),
        actions: [
          if (state.isSyncing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              tooltip: 'Sync to Google Drive',
              icon: Badge(
                isLabelVisible: state.pendingOutboxCount > 0,
                label: Text('${state.pendingOutboxCount}'),
                child: const Icon(Icons.cloud_sync_outlined),
              ),
              onPressed: () => ref.read(ledgerProvider.notifier).syncNow(),
            ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _GroupsTab(
            state: state,
            onJoinGroup: () => _openJoinSheet(context),
          ),
          _FriendsTab(state: state),
          _ActivityTab(state: state),
          _CloudTab(
            state: state,
            onJoinGroup: () => _openJoinSheet(context),
          ),
        ],
      ),
      floatingActionButton: _buildFab(context),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.groups_outlined),
            selectedIcon: Icon(Icons.groups),
            label: 'Groups',
          ),
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people),
            label: 'Friends',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Activity',
          ),
          NavigationDestination(
            icon: Icon(Icons.cloud_done_outlined),
            selectedIcon: Icon(Icons.cloud_done),
            label: 'Google Cloud',
          ),
        ],
      ),
    );
  }

  Widget? _buildFab(BuildContext context) {
    if (_tabIndex == 0) {
      return FloatingActionButton.extended(
        onPressed: () => _showCreateGroupDialog(context),
        icon: const Icon(Icons.group_add),
        label: const Text('New Group'),
      );
    }
    if (_tabIndex == 1) {
      return FloatingActionButton.extended(
        onPressed: () => _showAddFriendDialog(context),
        icon: const Icon(Icons.person_add),
        label: const Text('Add Friend'),
      );
    }
    return null;
  }

  Future<void> _showCreateGroupDialog(BuildContext context) async {
    final nameCtrl = TextEditingController();
    final membersCtrl = TextEditingController();
    var currency = 'USD';
    var category = GroupCategory.trip;
    String? errorText;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Create Group'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: 'Group Name',
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: membersCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Other Member Emails (comma separated)',
                    hintText: 'alice@gmail.com, bob@gmail.com',
                  ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: currency,
                  decoration: const InputDecoration(labelText: 'Currency'),
                  items: CurrencySpec.supported.keys
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => currency = v);
                  },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<GroupCategory>(
                  value: category,
                  decoration: const InputDecoration(labelText: 'Type'),
                  items: GroupCategory.values
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c.name.toUpperCase()),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => category = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final trimmedName = nameCtrl.text.trim();
                if (trimmedName.isEmpty) {
                  setDialogState(() {
                    errorText = 'Group name cannot be empty';
                  });
                  return;
                }
                final members = membersCtrl.text
                    .split(',')
                    .map((s) => s.trim().toLowerCase())
                    .where((s) => s.isNotEmpty)
                    .toList();
                await ref.read(ledgerProvider.notifier).createGroup(
                      name: trimmedName,
                      category: category,
                      currency: currency,
                      memberIds: members,
                    );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    membersCtrl.dispose();
  }

  Future<void> _showAddFriendDialog(BuildContext context) async {
    final emailCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String? errorText;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Friend (1-on-1)'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: 'Friend Google Email',
                    hintText: 'friend@gmail.com',
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Display Name (optional)',
                    hintText: 'Alex',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final email = emailCtrl.text.trim().toLowerCase();
                if (!DisplayNameHelper.isValidEmail(email)) {
                  setDialogState(() {
                    errorText = 'Enter a valid email address.';
                  });
                  return;
                }
                try {
                  final displayName = nameCtrl.text.trim();
                  await ref
                      .read(ledgerProvider.notifier)
                      .createDirectFriendLedger(
                        friendEmail: email,
                        friendDisplayName:
                            displayName.isEmpty ? null : displayName,
                      );
                  if (!ctx.mounted) return;
                  Navigator.of(ctx).pop();
                  if (context.mounted) {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => FriendDetailScreen(friendId: email),
                      ),
                    );
                  }
                } catch (e) {
                  if (ctx.mounted) {
                    setDialogState(() {
                      errorText = e.toString();
                    });
                  }
                }
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
    nameCtrl.dispose();
  }
}

class _UnmergedOfflineBanner extends ConsumerWidget {
  const _UnmergedOfflineBanner({required this.state});

  final LedgerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = state.unmergedLocalCounts;
    return Card(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              Icons.merge_type,
              color: Theme.of(context).colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Unmerged Offline Data (${counts.groupCount} groups, ${counts.expenseCount} expenses)',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              onPressed: () =>
                  ref.read(ledgerProvider.notifier).confirmLocalMigration(),
              child: const Text('Merge Now'),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupsTab extends StatelessWidget {
  const _GroupsTab({
    required this.state,
    required this.onJoinGroup,
  });

  final LedgerState state;
  final VoidCallback onJoinGroup;

  @override
  Widget build(BuildContext context) {
    final visibleGroups = state.visibleGroups;
    final myBalances = <String, int>{};
    for (final entry in state.netBalancesByCurrency.entries) {
      myBalances[entry.key] = entry.value[state.activeUserId] ?? 0;
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        if (state.hasUnmergedLocalData) _UnmergedOfflineBanner(state: state),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Overall Balance (Unlimited & Free)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                if (myBalances.isEmpty)
                  const Text('You are all settled up.')
                else
                  for (final entry in myBalances.entries)
                    Text(
                      Money(minorUnits: entry.value, currency: entry.key)
                          .format(showSign: true),
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            color: entry.value >= 0
                                ? FairLedgerTheme.positiveColor
                                : FairLedgerTheme.negativeColor,
                            fontWeight: FontWeight.bold,
                          ),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: onJoinGroup,
          icon: const Icon(Icons.link),
          label: const Text('Join Shared Group'),
        ),
        const SizedBox(height: 12),
        if (visibleGroups.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: Text(
                  'No groups yet. Create or join one to start splitting!',
                ),
              ),
            ),
          )
        else
          for (final g in visibleGroups)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: const CircleAvatar(child: Icon(Icons.folder_shared)),
                title: Text(g.name),
                subtitle: Text(
                  '${g.memberIds.length} members • ${g.defaultCurrency}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => GroupDetailScreen(group: g),
                    ),
                  );
                },
              ),
            ),
      ],
    );
  }
}

class _FriendsTab extends StatelessWidget {
  const _FriendsTab({required this.state});

  final LedgerState state;

  @override
  Widget build(BuildContext context) {
    final friendIds = FriendBalanceCalculator.collectFriendIds(state);

    if (friendIds.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No friends yet. Tap Add Friend or create a shared group to track 1-on-1 and cross-group balances.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      itemCount: friendIds.length,
      itemBuilder: (context, idx) {
        final friendId = friendIds[idx];
        final friendlyName =
            DisplayNameHelper.resolveFromState(friendId, state);
        final totals =
            FriendBalanceCalculator.netTotalsForFriend(state, friendId);

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: CircleAvatar(
              child: Text(DisplayNameHelper.initialOf(friendlyName)),
            ),
            title: Text(friendlyName),
            subtitle: totals.isEmpty
                ? const Text('Settled up')
                : Text(
                    totals.entries
                        .map(
                          (e) => e.value > 0
                              ? 'Owes you ${Money(minorUnits: e.value, currency: e.key).format()}'
                              : 'You owe ${Money(minorUnits: -e.value, currency: e.key).format()}',
                        )
                        .join(' • '),
                    style: TextStyle(
                      color: totals.values.first >= 0
                          ? FairLedgerTheme.positiveColor
                          : FairLedgerTheme.negativeColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => FriendDetailScreen(friendId: friendId),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _ActivityEntry {
  const _ActivityEntry({
    required this.timestampMillis,
    required this.hlcTimestamp,
    required this.groupId,
    required this.isDeleted,
    this.expense,
    this.settlement,
  });

  final int timestampMillis;
  final String hlcTimestamp;
  final String groupId;
  final bool isDeleted;
  final Expense? expense;
  final Settlement? settlement;
}

class _ActivityTab extends StatelessWidget {
  const _ActivityTab({required this.state});

  final LedgerState state;

  @override
  Widget build(BuildContext context) {
    final entries = <_ActivityEntry>[
      for (final exp in state.expenses)
        _ActivityEntry(
          timestampMillis: exp.expenseDateMillis,
          hlcTimestamp: exp.hlcTimestamp,
          groupId: exp.groupId,
          isDeleted: exp.isDeleted,
          expense: exp,
        ),
      for (final s in state.settlements)
        _ActivityEntry(
          timestampMillis: s.settledAtMillis,
          hlcTimestamp: s.hlcTimestamp,
          groupId: s.groupId,
          isDeleted: s.isDeleted,
          settlement: s,
        ),
    ]..sort((a, b) {
        final tsCmp = b.timestampMillis.compareTo(a.timestampMillis);
        return tsCmp != 0 ? tsCmp : b.hlcTimestamp.compareTo(a.hlcTimestamp);
      });

    if (entries.isEmpty) {
      return const Center(child: Text('No expense or settlement activity yet.'));
    }

    final groupNames = {for (final g in state.groups) g.id: g.name};

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: entries.length,
      itemBuilder: (context, idx) {
        final item = entries[idx];
        final groupName = groupNames[item.groupId] ?? 'Group';
        final dateText = DateFormat.yMMMd().format(
          DateTime.fromMillisecondsSinceEpoch(item.timestampMillis).toLocal(),
        );

        if (item.expense != null) {
          final exp = item.expense!;
          final updater = DisplayNameHelper.resolveFromState(
            exp.updatedBy,
            state,
          );
          final categoryText =
              exp.category.trim().isEmpty ? 'General' : exp.category.trim();

          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: CircleAvatar(
                child: Icon(
                  exp.isDeleted
                      ? Icons.delete_outline
                      : Icons.receipt_long_outlined,
                ),
              ),
              title: Text(
                exp.isDeleted ? '${exp.title} (Deleted)' : exp.title,
                style: exp.isDeleted
                    ? const TextStyle(decoration: TextDecoration.lineThrough)
                    : null,
              ),
              subtitle: Text(
                '$groupName • $categoryText • $dateText • Updated by $updater',
              ),
              trailing: Text(
                Money(minorUnits: exp.amountMinor, currency: exp.currency)
                    .format(),
              ),
            ),
          );
        }

        final s = item.settlement!;
        final fromName =
            DisplayNameHelper.resolveFromState(s.fromUserId, state);
        final toName = DisplayNameHelper.resolveFromState(s.toUserId, state);
        final updater = DisplayNameHelper.resolveFromState(s.updatedBy, state);

        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: CircleAvatar(
              child: Icon(
                s.isDeleted
                    ? Icons.delete_outline
                    : Icons.handshake_outlined,
              ),
            ),
            title: Text(
              s.isDeleted
                  ? '$fromName paid $toName (Deleted)'
                  : '$fromName paid $toName',
              style: s.isDeleted
                  ? const TextStyle(decoration: TextDecoration.lineThrough)
                  : null,
            ),
            subtitle: Text(
              '$groupName • Settlement (${s.method}) • $dateText • Updated by $updater',
            ),
            trailing: Text(
              Money(minorUnits: s.amountMinor, currency: s.currency).format(),
            ),
          ),
        );
      },
    );
  }
}

class _CloudTab extends ConsumerWidget {
  const _CloudTab({
    required this.state,
    required this.onJoinGroup,
  });

  final LedgerState state;
  final VoidCallback onJoinGroup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = state.currentUser;
    final report = state.lastSyncReport;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (state.hasUnmergedLocalData) _UnmergedOfflineBanner(state: state),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your Own Google Cloud Storage',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                const Text(
                  'All expenses, groups, and receipts stay on your device and sync directly to your own Google Drive (drive.file scope). No developer servers or daily limits.',
                ),
                const SizedBox(height: 16),
                if (user == null)
                  FilledButton.icon(
                    onPressed: () =>
                        ref.read(ledgerProvider.notifier).signInWithGoogle(),
                    icon: const Icon(Icons.login),
                    label: const Text('Connect Google Drive'),
                  )
                else ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const CircleAvatar(child: Icon(Icons.person)),
                    title: Text(user.displayName),
                    subtitle: Text(user.email),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: state.isSyncing
                            ? null
                            : () => ref.read(ledgerProvider.notifier).syncNow(),
                        icon: const Icon(Icons.sync),
                        label: const Text('Sync Now'),
                      ),
                      OutlinedButton.icon(
                        onPressed: onJoinGroup,
                        icon: const Icon(Icons.link),
                        label: const Text('Join Shared Group'),
                      ),
                      OutlinedButton(
                        onPressed: () =>
                            ref.read(ledgerProvider.notifier).signOut(),
                        child: const Text('Sign Out'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  'Pending offline changes: ${state.pendingOutboxCount}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (report != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Last synced ${DateFormat.yMMMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(report.syncedAtMillis).toLocal())} '
                    '(↑ ${report.uploadedOps} uploaded, ↓ ${report.downloadedOps} downloaded)',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (state.errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    state.errorMessage!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
