import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import '../state/settings_provider.dart';
import 'add_expense_sheet.dart';
import '../data/gcp_firestore_sync_repository.dart';
import '../l10n/l10n_ext.dart';
import 'byo_gcp_settings_screen.dart';
import 'analytics_screen.dart';
import 'display_name_helper.dart';
import 'drive_picker_sheet.dart';
import 'e2ee_key_sheet.dart';
import 'friend_detail_screen.dart';
import 'group_detail_screen.dart';
import 'settings_screen.dart';
import 'settle_up_sheet.dart';
import 'theme.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tabIndex = 0;
  StreamSubscription<Uri>? _linkSub;
  StreamSubscription<Uri?>? _widgetClickSub;
  bool _showingMigrationDialog = false;

  @override
  void initState() {
    super.initState();
    _initDeepLinks();
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    _widgetClickSub?.cancel();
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

    try {
      final widgetBridge = ref.read(widgetBridgeServiceProvider);
      widgetBridge.getInitialLaunchUri().then((uri) {
        if (uri != null) {
          _handleIncomingUri(uri);
        }
      }).catchError((_) {});
      _widgetClickSub = widgetBridge.widgetClicked.listen(
        (uri) {
          if (uri != null) {
            _handleIncomingUri(uri);
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Headless widget tests may run without platform widget bridge plugins.
    }
  }

  void _handleIncomingUri(Uri uri) {
    if (uri.scheme != 'fairledger') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      switch (uri.host) {
        case 'join':
          _openJoinSheet(context, initialInviteInput: uri.toString());
          break;
        case 'key':
          _openImportKeySheet(uri);
          break;
        case 'quick-add':
          _openQuickAddFromDeepLink(uri);
          break;
        case 'settle-up':
          _openSettleUpFromDeepLink(uri);
          break;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openImportKeySheet(Uri uri) async {
    final imported = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => E2eeKeySheet(
        mode: E2eeKeySheetMode.importKey,
        groupId: uri.queryParameters['g'],
        initialPayload: uri.toString(),
      ),
    );
    if (imported == true &&
        mounted &&
        ref.read(ledgerProvider).currentUser != null) {
      await ref.read(ledgerProvider.notifier).syncNow();
    }
  }

  Future<ExpenseGroup?> _resolveTargetGroupForDeepLink(
    String? requestedGroupId,
  ) async {
    var visible = ref.read(ledgerProvider).visibleGroups;
    if (visible.isEmpty) {
      try {
        final dbGroups = await ref.read(localDbProvider).getGroups();
        visible = dbGroups.where((g) => !g.isDirect).toList();
      } catch (_) {}
    }
    if (visible.isEmpty) return null;

    final targetId = requestedGroupId?.trim();
    if (targetId != null && targetId.isNotEmpty) {
      for (final g in visible) {
        if (g.id == targetId) return g;
      }
    }
    return visible.first;
  }

  Future<void> _openQuickAddFromDeepLink(Uri uri) async {
    final group = await _resolveTargetGroupForDeepLink(
      uri.queryParameters['groupId'],
    );
    if (!mounted) return;
    if (group == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Create a group first to log an expense.'),
        ),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => AddExpenseSheet(group: group),
    );
  }

  Future<void> _openSettleUpFromDeepLink(Uri uri) async {
    final group = await _resolveTargetGroupForDeepLink(
      uri.queryParameters['groupId'],
    );
    if (!mounted) return;
    if (group == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Create a group first to settle up.'),
        ),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SettleUpSheet(group: group),
    );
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
    final l10n = context.l10n;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.appTitle),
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
            Semantics(
              button: true,
              label: l10n.semanticsSyncNowButton,
              child: IconButton(
                tooltip: 'Sync to Google Drive',
                icon: Badge(
                  isLabelVisible: state.pendingOutboxCount > 0,
                  label: Text('${state.pendingOutboxCount}'),
                  child: const Icon(Icons.cloud_sync_outlined),
                ),
                onPressed: () => ref.read(ledgerProvider.notifier).syncNow(),
              ),
            ),
          Semantics(
            button: true,
            label: l10n.navCharts,
            child: IconButton(
              tooltip: 'Spending Analytics',
              icon: const Icon(Icons.bar_chart),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AnalyticsScreen(),
                  ),
                );
              },
            ),
          ),
          Semantics(
            button: true,
            label: l10n.navSettings,
            child: IconButton(
              tooltip: l10n.navSettings,
              icon: const Icon(Icons.settings_outlined),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                );
              },
            ),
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
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.groups_outlined),
            selectedIcon: const Icon(Icons.groups),
            label: l10n.navGroups,
          ),
          NavigationDestination(
            icon: const Icon(Icons.people_outline),
            selectedIcon: const Icon(Icons.people),
            label: l10n.navFriends,
          ),
          NavigationDestination(
            icon: const Icon(Icons.receipt_long_outlined),
            selectedIcon: const Icon(Icons.receipt_long),
            label: l10n.navActivity,
          ),
          const NavigationDestination(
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
    await showDialog<void>(
      context: context,
      builder: (_) => const _CreateGroupDialog(),
    );
  }

  Future<void> _showAddFriendDialog(BuildContext context) async {
    final addedFriendEmail = await showDialog<String>(
      context: context,
      builder: (_) => const _AddFriendDialog(),
    );
    if (addedFriendEmail != null && context.mounted) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => FriendDetailScreen(friendId: addedFriendEmail),
        ),
      );
    }
  }
}

class _CreateGroupDialog extends ConsumerStatefulWidget {
  const _CreateGroupDialog();

  @override
  ConsumerState<_CreateGroupDialog> createState() => _CreateGroupDialogState();
}

class _CreateGroupDialogState extends ConsumerState<_CreateGroupDialog> {
  final _nameCtrl = TextEditingController();
  final _membersCtrl = TextEditingController();
  late String _currency;
  GroupCategory _category = GroupCategory.trip;
  bool _enableE2ee = false;
  String? _nameError;
  String? _membersError;

  @override
  void initState() {
    super.initState();
    final defaultCurrency = ref.read(settingsProvider).defaultCurrency;
    _currency = CurrencySpec.supported.containsKey(defaultCurrency)
        ? defaultCurrency
        : 'USD';
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _membersCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create Group'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: 'Group Name',
                errorText: _nameError,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _membersCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                labelText: 'Other Member Emails (comma separated)',
                hintText: 'alice@gmail.com, bob@gmail.com',
                errorText: _membersError,
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _currency,
              decoration: const InputDecoration(labelText: 'Currency'),
              items: CurrencySpec.supported.keys
                  .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _currency = v);
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<GroupCategory>(
              value: _category,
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
                if (v != null) setState(() => _category = v);
              },
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('End-to-End Encryption (E2EE)'),
              subtitle: const Text('Encrypt Drive sync files on-device'),
              value: _enableE2ee,
              onChanged: (v) => setState(() => _enableE2ee = v),
            ),
            if (_enableE2ee)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Zero-knowledge encryption: FairLedger has no servers and cannot recover lost group keys.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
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
          onPressed: () async {
            final trimmedName = _nameCtrl.text.trim();
            final rawTokens = _membersCtrl.text
                .split(',')
                .map((s) => s.trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toList();
            final invalidEmails = rawTokens
                .where((e) => !DisplayNameHelper.isValidEmail(e))
                .toList();

            if (trimmedName.isEmpty || invalidEmails.isNotEmpty) {
              setState(() {
                _nameError =
                    trimmedName.isEmpty ? 'Group name cannot be empty' : null;
                _membersError = invalidEmails.isNotEmpty
                    ? 'Invalid email(s): ${invalidEmails.join(', ')}'
                    : null;
              });
              return;
            }

            final uniqueMembers = rawTokens.toSet().toList();
            await ref.read(ledgerProvider.notifier).createGroup(
                  name: trimmedName,
                  category: _category,
                  currency: _currency,
                  memberIds: uniqueMembers,
                  enableE2ee: _enableE2ee,
                );
            if (mounted) Navigator.of(context).pop();
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class _AddFriendDialog extends ConsumerStatefulWidget {
  const _AddFriendDialog();

  @override
  ConsumerState<_AddFriendDialog> createState() => _AddFriendDialogState();
}

class _AddFriendDialogState extends ConsumerState<_AddFriendDialog> {
  final _emailCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final defaultCurrency = ref.read(settingsProvider).defaultCurrency;
    return AlertDialog(
      title: const Text('Add Friend (1-on-1)'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                labelText: 'Friend Google Email',
                hintText: 'friend@gmail.com',
                errorText: _errorText,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _nameCtrl,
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () async {
            final email = _emailCtrl.text.trim().toLowerCase();
            if (!DisplayNameHelper.isValidEmail(email)) {
              setState(() {
                _errorText = 'Enter a valid email address.';
              });
              return;
            }
            try {
              final displayName = _nameCtrl.text.trim();
              await ref.read(ledgerProvider.notifier).createDirectFriendLedger(
                    friendEmail: email,
                    friendDisplayName: displayName.isEmpty ? null : displayName,
                    currency: defaultCurrency,
                  );
              if (!mounted) return;
              Navigator.of(context).pop(email);
            } catch (e) {
              if (mounted) {
                setState(() {
                  _errorText = e.toString();
                });
              }
            }
          },
          child: const Text('Add'),
        ),
      ],
    );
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

class _GroupsTab extends StatefulWidget {
  const _GroupsTab({
    required this.state,
    required this.onJoinGroup,
  });

  final LedgerState state;
  final VoidCallback onJoinGroup;

  @override
  State<_GroupsTab> createState() => _GroupsTabState();
}

class _GroupsTabState extends State<_GroupsTab> {
  final TextEditingController _searchController = TextEditingController();
  bool _hideSettledGroups = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Map<String, int> _activeUserStandingInGroup(String groupId) {
    final state = widget.state;
    final activeNormalized = state.activeUserId.trim().toLowerCase();
    final groupExpenses = state.expenses
        .where((e) => e.groupId == groupId && !e.isDeleted)
        .toList();
    final groupSettlements = state.settlements
        .where((s) => s.groupId == groupId && !s.isDeleted)
        .toList();

    final balances = DebtSimplifier.computeNetBalances(
      expenses: groupExpenses,
      settlements: groupSettlements,
    );

    final result = <String, int>{};
    final currencies = balances.keys.toList()..sort();
    for (final currency in currencies) {
      var net = 0;
      for (final entry in balances[currency]!.entries) {
        if (entry.key.trim().toLowerCase() == activeNormalized) {
          net += entry.value;
        }
      }
      if (net != 0) {
        result[currency] = net;
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final visibleGroups = state.visibleGroups;
    final myBalances = <String, int>{};
    for (final entry in state.netBalancesByCurrency.entries) {
      myBalances[entry.key] = entry.value[state.activeUserId] ?? 0;
    }

    final query = _searchController.text.trim().toLowerCase();
    final groupRows = <({ExpenseGroup group, Map<String, int> standing})>[];
    for (final g in visibleGroups) {
      if (query.isNotEmpty && !g.name.toLowerCase().contains(query)) {
        continue;
      }
      final standing = _activeUserStandingInGroup(g.id);
      if (_hideSettledGroups && standing.isEmpty) {
        continue;
      }
      groupRows.add((group: g, standing: standing));
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        if (state.hasUnmergedLocalData) _UnmergedOfflineBanner(state: state),
        Semantics(
          container: true,
          label: context.l10n.semanticsNetBalance(
            myBalances.isEmpty
                ? context.l10n.settledUpLabel
                : myBalances.entries
                    .map(
                      (e) =>
                          '${e.value >= 0 ? context.l10n.youAreOwedLabel : context.l10n.youOweLabel} ${Money(minorUnits: e.value, currency: e.key).format(showSign: true)}',
                    )
                    .join(', '),
          ),
          child: Card(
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
                        '${Money(minorUnits: entry.value, currency: entry.key).format(showSign: true)} '
                        '(${entry.value >= 0 ? context.l10n.youAreOwedLabel : context.l10n.youOweLabel})',
                        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                              color: entry.value >= 0
                                  ? FairLedgerTheme.positiveColorFor(
                                      Theme.of(context).brightness,
                                    )
                                  : FairLedgerTheme.negativeColorFor(
                                      Theme.of(context).brightness,
                                    ),
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: widget.onJoinGroup,
          icon: const Icon(Icons.link),
          label: const Text('Join Shared Group'),
        ),
        if (visibleGroups.isNotEmpty) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _searchController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Search groups',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                    ),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilterChip(
              label: const Text('Hide settled groups'),
              selected: _hideSettledGroups,
              onSelected: (selected) =>
                  setState(() => _hideSettledGroups = selected),
            ),
          ),
        ],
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
        else if (groupRows.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: Text('No groups match your search or filter.'),
              ),
            ),
          )
        else
          for (final row in groupRows)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: const CircleAvatar(child: Icon(Icons.folder_shared)),
                title: Text(row.group.name),
                subtitle: Text(
                  '${row.group.memberIds.length} members • ${row.group.defaultCurrency}',
                ),
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (row.standing.isEmpty)
                        Flexible(
                          child: Text(
                            'settled up',
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        )
                      else
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              for (final entry in row.standing.entries)
                                Text(
                                  Money(
                                    minorUnits: entry.value,
                                    currency: entry.key,
                                  ).format(showSign: true),
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelMedium
                                      ?.copyWith(
                                        color: entry.value >= 0
                                            ? FairLedgerTheme.positiveColorFor(
                                                Theme.of(context).brightness,
                                              )
                                            : FairLedgerTheme.negativeColorFor(
                                                Theme.of(context).brightness,
                                              ),
                                        fontWeight: FontWeight.bold,
                                      ),
                                ),
                            ],
                          ),
                        ),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                ),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => GroupDetailScreen(group: row.group),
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
                          ? FairLedgerTheme.positiveColorFor(
                              Theme.of(context).brightness,
                            )
                          : FairLedgerTheme.negativeColorFor(
                              Theme.of(context).brightness,
                            ),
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

class _ActivityTab extends StatefulWidget {
  const _ActivityTab({required this.state});

  final LedgerState state;

  @override
  State<_ActivityTab> createState() => _ActivityTabState();
}

class _ActivityTabState extends State<_ActivityTab> {
  final TextEditingController _searchController = TextEditingController();
  String _selectedCategory = 'All';
  DateRangePreset _datePreset = DateRangePreset.all;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final allEntries = <_ActivityEntry>[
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

    if (allEntries.isEmpty) {
      return const Center(
        child: Text('No expense or settlement activity yet.'),
      );
    }

    final groupNames = {for (final g in state.groups) g.id: g.name};
    final expenseCategories = <String>{
      for (final exp in state.expenses)
        exp.category.trim().isEmpty ? 'General' : exp.category.trim(),
    }.toList()
      ..sort();
    final filterOptions = [
      'All',
      if (state.settlements.isNotEmpty) 'Settlements',
      ...expenseCategories,
    ];
    final effectiveCategory =
        filterOptions.contains(_selectedCategory) ? _selectedCategory : 'All';

    final query = _searchController.text.trim().toLowerCase();
    final filtered = allEntries.where((item) {
      if (!DateFilterHelper.matchesPreset(item.timestampMillis, _datePreset)) {
        return false;
      }

      final groupName = groupNames[item.groupId] ?? 'Group';
      if (item.expense != null) {
        final exp = item.expense!;
        final expCat =
            exp.category.trim().isEmpty ? 'General' : exp.category.trim();
        if (effectiveCategory == 'Settlements') return false;
        if (effectiveCategory != 'All' && expCat != effectiveCategory) {
          return false;
        }
        if (query.isNotEmpty) {
          final inTitle = exp.title.toLowerCase().contains(query);
          final inNotes = exp.notes?.toLowerCase().contains(query) ?? false;
          final inGroup = groupName.toLowerCase().contains(query);
          if (!inTitle && !inNotes && !inGroup) return false;
        }
        return true;
      }

      final s = item.settlement!;
      if (effectiveCategory != 'All' && effectiveCategory != 'Settlements') {
        return false;
      }
      if (query.isNotEmpty) {
        final fromName =
            DisplayNameHelper.resolveFromState(s.fromUserId, state);
        final toName = DisplayNameHelper.resolveFromState(s.toUserId, state);
        final inCounterparties =
            '$fromName paid $toName'.toLowerCase().contains(query);
        final inMethod = s.method.toLowerCase().contains(query);
        final inNote = s.note?.toLowerCase().contains(query) ?? false;
        final inGroup = groupName.toLowerCase().contains(query);
        if (!inCounterparties && !inMethod && !inNote && !inGroup) {
          return false;
        }
      }
      return true;
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            children: [
              TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Search activity',
                  hintText: 'Title, notes, or group',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                          },
                        ),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final preset in DateRangePreset.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(DateFilterHelper.label(preset)),
                          selected: _datePreset == preset,
                          onSelected: (_) =>
                              setState(() => _datePreset = preset),
                        ),
                      ),
                    if (filterOptions.length > 1) ...[
                      const SizedBox(width: 6),
                      for (final cat in filterOptions)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FilterChip(
                            label: Text(cat),
                            selected: effectiveCategory == cat,
                            onSelected: (_) =>
                                setState(() => _selectedCategory = cat),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text('No activity matches your search or filter.'),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  itemCount: filtered.length,
                  itemBuilder: (context, idx) {
                    final item = filtered[idx];
                    final groupName = groupNames[item.groupId] ?? 'Group';
                    final dateText = DateFormat.yMMMd().format(
                      DateTime.fromMillisecondsSinceEpoch(item.timestampMillis)
                          .toLocal(),
                    );

                    if (item.expense != null) {
                      final exp = item.expense!;
                      final updater = DisplayNameHelper.resolveFromState(
                        exp.updatedBy,
                        state,
                      );
                      final categoryText = exp.category.trim().isEmpty
                          ? 'General'
                          : exp.category.trim();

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
                            exp.isDeleted
                                ? '${exp.title} (Deleted)'
                                : exp.title,
                            style: exp.isDeleted
                                ? const TextStyle(
                                    decoration: TextDecoration.lineThrough,
                                  )
                                : null,
                          ),
                          subtitle: Text(
                            '$groupName • $categoryText • $dateText • Updated by $updater',
                          ),
                          trailing: Text(
                            Money(
                              minorUnits: exp.amountMinor,
                              currency: exp.currency,
                            ).format(),
                          ),
                        ),
                      );
                    }

                    final s = item.settlement!;
                    final fromName = DisplayNameHelper.resolveFromState(
                      s.fromUserId,
                      state,
                    );
                    final toName = DisplayNameHelper.resolveFromState(
                      s.toUserId,
                      state,
                    );
                    final updater = DisplayNameHelper.resolveFromState(
                      s.updatedBy,
                      state,
                    );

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
                              ? const TextStyle(
                                  decoration: TextDecoration.lineThrough,
                                )
                              : null,
                        ),
                        subtitle: Text(
                          '$groupName • Settlement (${s.method}) • $dateText • Updated by $updater',
                        ),
                        trailing: Text(
                          Money(
                            minorUnits: s.amountMinor,
                            currency: s.currency,
                          ).format(),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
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
    final settings = ref.watch(settingsProvider);
    final l10n = context.l10n;
    final isByoGcp = settings.syncBackendType == SyncBackendType.gcpFirestore;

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
                  isByoGcp
                      ? l10n.backendByoGcpTitle
                      : 'Your Own Google Cloud Storage',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  isByoGcp
                      ? 'Syncing to your BYO-GCP Firestore project "${settings.byoGcpConfig?.projectId ?? ''}".'
                      : 'All expenses, groups, and receipts stay on your device and sync directly to your own Google Drive (drive.file scope). No developer servers or daily limits.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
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
                  ],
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
                            confirmSignOutWithOutboxGuard(context, ref, state),
                        child: const Text('Sign Out'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  state.pendingOutboxCount == 0
                      ? 'All changes backed up (0 pending uploads)'
                      : '${state.pendingOutboxCount} pending change(s) waiting to upload',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (report != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Last synced ${DateFilterHelper.formatRelativeTime(report.syncedAtMillis)} '
                    '(${DateFormat.yMMMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(report.syncedAtMillis).toLocal())}) • '
                    '↑ ${report.uploadedOps} uploaded, ↓ ${report.downloadedOps} downloaded',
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
