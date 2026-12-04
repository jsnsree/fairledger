import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'analytics_screen.dart';
import 'display_name_helper.dart';
import 'e2ee_key_sheet.dart';
import 'expense_detail_sheet.dart';
import 'recurring_rules_sheet.dart';
import 'settle_up_sheet.dart';

class GroupDetailScreen extends ConsumerStatefulWidget {
  const GroupDetailScreen({
    super.key,
    required this.group,
  });

  final ExpenseGroup group;

  @override
  ConsumerState<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends ConsumerState<GroupDetailScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _selectedCategory = 'All';
  DateRangePreset _datePreset = DateRangePreset.all;
  bool _convertToDefaultCurrency = false;
  bool _isExporting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Converts [expenses] with locked FX snapshots targeting [targetCurrency]
  /// into [targetCurrency], leaving items without a matching snapshot in
  /// their native currency and returning the count of unconvertible items.
  ({List<Expense> expenses, int unconvertibleCount}) _convertExpensesToTarget({
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String targetCurrency,
  }) {
    final normalizedTarget = targetCurrency.trim().toUpperCase();
    var unconvertibleCount = 0;
    final converted = <Expense>[];

    for (final exp in expenses) {
      final expCurrency = exp.currency.trim().toUpperCase();
      if (expCurrency == normalizedTarget) {
        converted.add(exp);
        continue;
      }

      final rateMicros = exp.fxRateMicros;
      final base = exp.fxBaseCurrency?.trim().toUpperCase();
      final quote = exp.fxQuoteCurrency?.trim().toUpperCase();
      final hasMatchingSnapshot = rateMicros != null &&
          rateMicros > 0 &&
          quote == normalizedTarget &&
          (base == null || base == expCurrency);
      if (!hasMatchingSnapshot) {
        unconvertibleCount++;
        converted.add(exp);
        continue;
      }

      final convertedTotal = Money.convertWithMicros(
        amountMinor: exp.amountMinor,
        fromCurrency: expCurrency,
        toCurrency: normalizedTarget,
        fxRateMicros: rateMicros,
      );
      if (convertedTotal <= 0) {
        unconvertibleCount++;
        converted.add(exp);
        continue;
      }

      final convertedPayerAmounts = _convertPartitionedAmounts(
        items: exp.payers
            .map((p) => (userId: p.userId, minor: p.paidMinor))
            .toList(),
        convertedTotal: convertedTotal,
        fromCurrency: expCurrency,
        toCurrency: normalizedTarget,
        fxRateMicros: rateMicros,
      );
      final convertedSplitAmounts = _convertPartitionedAmounts(
        items: exp.splits
            .map((s) => (userId: s.userId, minor: s.owedMinor))
            .toList(),
        convertedTotal: convertedTotal,
        fromCurrency: expCurrency,
        toCurrency: normalizedTarget,
        fxRateMicros: rateMicros,
      );

      converted.add(
        exp.copyWith(
          amountMinor: convertedTotal,
          currency: normalizedTarget,
          payers: [
            for (var i = 0; i < exp.payers.length; i++)
              ExpensePayer(
                userId: exp.payers[i].userId,
                paidMinor: convertedPayerAmounts[i],
              ),
          ],
          splits: [
            for (var i = 0; i < exp.splits.length; i++)
              ExpenseSplit(
                userId: exp.splits[i].userId,
                owedMinor: convertedSplitAmounts[i],
                shareValue: exp.splits[i].shareValue,
              ),
          ],
        ),
      );
    }

    for (final s in settlements) {
      if (s.currency.trim().toUpperCase() != normalizedTarget) {
        unconvertibleCount++;
      }
    }

    return (expenses: converted, unconvertibleCount: unconvertibleCount);
  }

  List<int> _convertPartitionedAmounts({
    required List<({String userId, int minor})> items,
    required int convertedTotal,
    required String fromCurrency,
    required String toCurrency,
    required int fxRateMicros,
  }) {
    if (items.isEmpty) return const [];
    final results = [
      for (final item in items)
        Money.convertWithMicros(
          amountMinor: item.minor,
          fromCurrency: fromCurrency,
          toCurrency: toCurrency,
          fxRateMicros: fxRateMicros,
        ),
    ];

    var diff = convertedTotal - results.fold<int>(0, (sum, v) => sum + v);
    if (diff == 0) return results;

    final indices = List<int>.generate(items.length, (i) => i)
      ..sort((a, b) {
        final cmp = items[b].minor.compareTo(items[a].minor);
        if (cmp != 0) return cmp;
        return items[a].userId.compareTo(items[b].userId);
      });

    var guard = 0;
    while (diff != 0 && guard < items.length * 4) {
      var changed = false;
      for (final idx in indices) {
        if (diff == 0) break;
        if (diff > 0) {
          results[idx] += 1;
          diff -= 1;
          changed = true;
        } else if (results[idx] > 0) {
          results[idx] -= 1;
          diff += 1;
          changed = true;
        }
      }
      if (!changed) break;
      guard++;
    }
    return results;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final liveGroup = state.groups.firstWhere(
      (g) => g.id == widget.group.id,
      orElse: () => widget.group,
    );
    final groupRecurringRules =
        ref.watch(groupRecurringRulesProvider(liveGroup.id));

    final groupExpenses = state.expenses
        .where((e) => e.groupId == liveGroup.id && !e.isDeleted)
        .toList()
      ..sort((a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis));

    final groupSettlements = state.settlements
        .where((s) => s.groupId == liveGroup.id && !s.isDeleted)
        .toList()
      ..sort((a, b) => b.settledAtMillis.compareTo(a.settledAtMillis));

    final defaultCurrency = liveGroup.defaultCurrency.trim().toUpperCase().isEmpty
        ? 'USD'
        : liveGroup.defaultCurrency.trim().toUpperCase();
    final hasForeignCurrency = groupExpenses.any(
          (e) => e.currency.trim().toUpperCase() != defaultCurrency,
        ) ||
        groupSettlements.any(
          (s) => s.currency.trim().toUpperCase() != defaultCurrency,
        );
    final convertEnabled = _convertToDefaultCurrency && hasForeignCurrency;
    final conversionResult = convertEnabled
        ? _convertExpensesToTarget(
            expenses: groupExpenses,
            settlements: groupSettlements,
            targetCurrency: defaultCurrency,
          )
        : (expenses: groupExpenses, unconvertibleCount: 0);

    // Balances always run over all non-deleted expenses/settlements so search
    // or filter chips never mutate underlying debts.
    final transfers = liveGroup.simplifyDebts
        ? DebtSimplifier.simplify(
            expenses: conversionResult.expenses,
            settlements: groupSettlements,
          )
        : DebtSimplifier.computeDirectPairwiseBalances(
            expenses: conversionResult.expenses,
            settlements: groupSettlements,
          );

    final categorySet = <String>{
      for (final exp in groupExpenses)
        exp.category.trim().isEmpty ? 'General' : exp.category.trim(),
    };
    final categories = ['All', ...categorySet.toList()..sort()];
    final effectiveCategory =
        categories.contains(_selectedCategory) ? _selectedCategory : 'All';

    final query = _searchController.text.trim().toLowerCase();
    final filteredExpenses = groupExpenses.where((exp) {
      if (query.isNotEmpty) {
        final inTitle = exp.title.toLowerCase().contains(query);
        final inNotes = exp.notes?.toLowerCase().contains(query) ?? false;
        if (!inTitle && !inNotes) return false;
      }
      if (effectiveCategory != 'All') {
        final expCat =
            exp.category.trim().isEmpty ? 'General' : exp.category.trim();
        if (expCat != effectiveCategory) return false;
      }
      return DateFilterHelper.matchesPreset(exp.expenseDateMillis, _datePreset);
    }).toList();

    final isFiltered = query.isNotEmpty ||
        effectiveCategory != 'All' ||
        _datePreset != DateRangePreset.all;
    final isE2eeEnabled = state.isGroupE2eeEnabledLocal(liveGroup.id);
    final hasMissingKey =
        state.missingEncryptionKeyGroupIds.contains(liveGroup.id);

    return Scaffold(
      appBar: AppBar(
        title: Text(liveGroup.name),
        actions: [
          if (liveGroup.memberIds.length >= 2)
            IconButton(
              tooltip: 'Settle Up',
              icon: const Icon(Icons.handshake_outlined),
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => SettleUpSheet(group: liveGroup),
                );
              },
            ),
          IconButton(
            tooltip: 'Analytics',
            icon: const Icon(Icons.bar_chart),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AnalyticsScreen(group: liveGroup),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Invite Member via Google Drive',
            icon: const Icon(Icons.person_add_outlined),
            onPressed: () => _showInviteDialog(context, liveGroup),
          ),
          IconButton(
            tooltip: 'Group Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _showGroupSettingsDialog(context, liveGroup),
          ),
          PopupMenuButton<String>(
            tooltip: 'Export',
            enabled: !_isExporting,
            icon: _isExporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'e2ee') {
                if (isE2eeEnabled) {
                  _openShareKeySheet(context, liveGroup);
                } else {
                  _confirmAndEnableE2ee(context, liveGroup);
                }
              } else {
                _handleExportSelection(liveGroup, value);
              }
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem<String>(
                value: 'csv',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.table_chart_outlined),
                  title: Text('Export Group CSV'),
                ),
              ),
              const PopupMenuItem<String>(
                value: 'pdf',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.picture_as_pdf_outlined),
                  title: Text('Export Group PDF'),
                ),
              ),
              PopupMenuItem<String>(
                value: 'e2ee',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    isE2eeEnabled
                        ? Icons.qr_code_2
                        : Icons.enhanced_encryption_outlined,
                  ),
                  title: Text(
                    isE2eeEnabled ? 'Show Key QR' : 'Enable E2EE',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => AddExpenseSheet(group: liveGroup),
          );
        },
        icon: const Icon(Icons.add),
        label: const Text('Add Expense'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
        children: [
          if (hasMissingKey) ...[
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.key_off_outlined,
                          color: Theme.of(context).colorScheme.onErrorContainer,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Group Encryption Key Required',
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onErrorContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'This group uses end-to-end encryption. Enter or scan the group key from another member to decrypt synced data.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onErrorContainer,
                          ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: () => _openImportKeySheet(context, liveGroup),
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Enter or Scan Group Encryption Key'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (isE2eeEnabled)
                ActionChip(
                  avatar: const Icon(Icons.verified_user_outlined, size: 18),
                  label: const Text('E2EE Active'),
                  onPressed: () => _openShareKeySheet(context, liveGroup),
                )
              else
                ActionChip(
                  avatar: const Icon(
                    Icons.enhanced_encryption_outlined,
                    size: 18,
                  ),
                  label: const Text('Enable E2EE'),
                  onPressed: () => _confirmAndEnableE2ee(context, liveGroup),
                ),
              if (groupRecurringRules.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.repeat, size: 18),
                  label: Text('Recurring (${groupRecurringRules.length})'),
                  onPressed: () {
                    showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => RecurringRulesSheet(group: liveGroup),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          liveGroup.simplifyDebts
                              ? 'Simplified Settlement Plan'
                              : 'Direct Pairwise Balances',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      Chip(
                        label: Text(
                          liveGroup.simplifyDebts ? 'Simplified' : 'Direct',
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  if (hasForeignCurrency) ...[
                    const SizedBox(height: 8),
                    FilterChip(
                      label: Text('Convert to $defaultCurrency'),
                      selected: _convertToDefaultCurrency,
                      onSelected: (selected) {
                        setState(() => _convertToDefaultCurrency = selected);
                      },
                    ),
                  ],
                  const SizedBox(height: 8),
                  if (transfers.isEmpty)
                    const Text('All settled up in this group!')
                  else
                    for (final t in transfers)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.swap_horiz),
                        title: Text(
                          '${DisplayNameHelper.resolveFromState(t.fromUserId, state)} → ${DisplayNameHelper.resolveFromState(t.toUserId, state)}',
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: () {
                            showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              builder: (_) => SettleUpSheet(
                                group: liveGroup,
                                initialFromUserId: t.fromUserId,
                                initialToUserId: t.toUserId,
                                initialAmountMinor: t.amountMinor,
                                initialCurrency: t.currency,
                              ),
                            );
                          },
                          child: Text(
                            'Settle ${Money(minorUnits: t.amountMinor, currency: t.currency).format()}',
                          ),
                        ),
                      ),
                  if (convertEnabled &&
                      conversionResult.unconvertibleCount > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      '${conversionResult.unconvertibleCount} item(s) without a locked $defaultCurrency FX snapshot remain in native currency.',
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
          const SizedBox(height: 16),
          Text(
            isFiltered
                ? 'Expenses (${filteredExpenses.length} of ${groupExpenses.length})'
                : 'Expenses (${groupExpenses.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (groupExpenses.isNotEmpty) ...[
            TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Search expenses',
                hintText: 'Title or notes',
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
                        onSelected: (_) => setState(() => _datePreset = preset),
                      ),
                    ),
                  if (categories.length > 1) ...[
                    const SizedBox(width: 6),
                    for (final cat in categories)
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
            const SizedBox(height: 8),
          ],
          if (groupExpenses.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text('No expenses yet. Tap Add Expense to begin.'),
                ),
              ),
            )
          else if (filteredExpenses.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text('No expenses match your search or filter.'),
                ),
              ),
            )
          else
            for (final exp in filteredExpenses)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    child: Text(DisplayNameHelper.initialOf(exp.category)),
                  ),
                  title: Text(exp.title),
                  subtitle: Text(
                    'Paid by ${exp.payers.map((p) => DisplayNameHelper.resolveFromState(p.userId, state)).join(', ')} • ${exp.splitMode.name}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (exp.hasReceipt)
                        const Padding(
                          padding: EdgeInsets.only(right: 6),
                          child: Tooltip(
                            message: 'Has receipt',
                            child: Icon(Icons.receipt_long, size: 18),
                          ),
                        ),
                      Text(
                        Money(minorUnits: exp.amountMinor, currency: exp.currency)
                            .format(),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ],
                  ),
                  onTap: () {
                    showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => ExpenseDetailSheet(
                        group: liveGroup,
                        expense: exp,
                      ),
                    );
                  },
                ),
              ),
          const SizedBox(height: 16),
          Text(
            'Settlement History (${groupSettlements.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (groupSettlements.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Center(
                  child: Text('No settlements recorded yet.'),
                ),
              ),
            )
          else
            for (final settlement in groupSettlements)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.handshake_outlined),
                  ),
                  title: Text(
                    '${DisplayNameHelper.resolveFromState(settlement.fromUserId, state)} paid ${DisplayNameHelper.resolveFromState(settlement.toUserId, state)}',
                  ),
                  subtitle: Text(
                    [
                      settlement.method,
                      DateFormat.yMMMd().format(
                        DateTime.fromMillisecondsSinceEpoch(
                          settlement.settledAtMillis,
                        ).toLocal(),
                      ),
                      if (settlement.note != null &&
                          settlement.note!.trim().isNotEmpty)
                        settlement.note!.trim(),
                    ].join(' • '),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: settlement.amountMinor,
                      currency: settlement.currency,
                    ).format(),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  onTap: () => _confirmDeleteSettlement(
                    context,
                    state,
                    settlement,
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Future<void> _showGroupSettingsDialog(
    BuildContext context,
    ExpenseGroup liveGroup,
  ) async {
    final updated = await showDialog<bool>(
      context: context,
      builder: (_) => _GroupSettingsDialog(liveGroup: liveGroup),
    );
    if (updated == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Group updated')),
      );
    }
  }

  Future<void> _confirmDeleteSettlement(
    BuildContext context,
    LedgerState state,
    Settlement settlement,
  ) async {
    final fromName =
        DisplayNameHelper.resolveFromState(settlement.fromUserId, state);
    final toName =
        DisplayNameHelper.resolveFromState(settlement.toUserId, state);
    final amountText = Money(
      minorUnits: settlement.amountMinor,
      currency: settlement.currency,
    ).format();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Settlement?'),
        content: Text(
          'Remove settlement of $amountText from $fromName to $toName?',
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
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    await ref.read(ledgerProvider.notifier).deleteSettlement(settlement);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Settlement deleted')),
      );
    }
  }

  Future<void> _showInviteDialog(
    BuildContext context,
    ExpenseGroup liveGroup,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _InviteMemberDialog(
        liveGroup: liveGroup,
        hostMessenger: ScaffoldMessenger.of(context),
      ),
    );
  }

  Future<void> _openShareKeySheet(
    BuildContext sheetContext,
    ExpenseGroup liveGroup,
  ) async {
    final uri = await ref
        .read(ledgerProvider.notifier)
        .getGroupKeyShareUri(liveGroup.id);
    if (!mounted) return;
    if (uri == null || uri.isEmpty) {
      await _openImportKeySheet(context, liveGroup);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => E2eeKeySheet(
        mode: E2eeKeySheetMode.showShareQr,
        groupId: liveGroup.id,
        groupName: liveGroup.name,
        shareUri: uri,
      ),
    );
  }

  Future<void> _openImportKeySheet(
    BuildContext sheetContext,
    ExpenseGroup liveGroup,
  ) async {
    final imported = await showModalBottomSheet<bool>(
      context: sheetContext,
      isScrollControlled: true,
      builder: (_) => E2eeKeySheet(
        mode: E2eeKeySheetMode.importKey,
        groupId: liveGroup.id,
        groupName: liveGroup.name,
      ),
    );
    if (imported == true &&
        mounted &&
        ref.read(ledgerProvider).currentUser != null) {
      await ref.read(ledgerProvider.notifier).syncNow();
    }
  }

  Future<void> _confirmAndEnableE2ee(
    BuildContext dialogContext,
    ExpenseGroup liveGroup,
  ) async {
    final confirmed = await showDialog<bool>(
      context: dialogContext,
      builder: (ctx) => AlertDialog(
        title: const Text('Enable End-to-End Encryption?'),
        content: const Text(
          'Zero-knowledge encryption: FairLedger has no servers and cannot recover lost group keys.\n\n'
          'Encrypted on your device before Drive upload. Share the QR key directly with group members.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Enable E2EE'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(ledgerProvider.notifier).enableGroupE2ee(liveGroup.id);
    if (!mounted) return;
    await _openShareKeySheet(context, liveGroup);
  }

  Future<void> _handleExportSelection(
    ExpenseGroup liveGroup,
    String choice,
  ) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final notifier = ref.read(ledgerProvider.notifier);
      if (choice == 'csv') {
        await notifier.exportGroupCsv(liveGroup.id);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported ${liveGroup.name} CSV')),
        );
      } else if (choice == 'pdf') {
        await notifier.exportGroupPdf(liveGroup);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported ${liveGroup.name} PDF report')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }
}

class _GroupSettingsDialog extends ConsumerStatefulWidget {
  const _GroupSettingsDialog({required this.liveGroup});

  final ExpenseGroup liveGroup;

  @override
  ConsumerState<_GroupSettingsDialog> createState() =>
      _GroupSettingsDialogState();
}

class _GroupSettingsDialogState extends ConsumerState<_GroupSettingsDialog> {
  late final TextEditingController _nameCtrl;
  late GroupCategory _category;
  late String _currency;
  late bool _simplifyDebts;
  String? _errorText;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.liveGroup.name);
    _category = widget.liveGroup.category;
    _currency = widget.liveGroup.defaultCurrency;
    _simplifyDebts = widget.liveGroup.simplifyDebts;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currencyOptions = CurrencySpec.supported.keys.contains(_currency)
        ? CurrencySpec.supported.keys.toList()
        : [...CurrencySpec.supported.keys, _currency];

    return AlertDialog(
      title: const Text('Group Settings'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameCtrl,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: 'Group Name',
                errorText: _errorText,
              ),
            ),
            const SizedBox(height: 10),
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
              onChanged: _saving
                  ? null
                  : (v) {
                      if (v != null) setState(() => _category = v);
                    },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _currency,
              decoration: const InputDecoration(labelText: 'Currency'),
              items: currencyOptions
                  .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                  .toList(),
              onChanged: _saving
                  ? null
                  : (v) {
                      if (v != null) setState(() => _currency = v);
                    },
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Simplify group debts'),
              subtitle: const Text(
                'Combine indirect debts into fewer transfers',
              ),
              value: _simplifyDebts,
              onChanged: _saving
                  ? null
                  : (val) => setState(() => _simplifyDebts = val),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving
              ? null
              : () async {
                  final trimmed = _nameCtrl.text.trim();
                  if (trimmed.isEmpty) {
                    setState(() {
                      _errorText = 'Group name cannot be empty';
                    });
                    return;
                  }
                  setState(() {
                    _errorText = null;
                    _saving = true;
                  });
                  try {
                    await ref.read(ledgerProvider.notifier).updateGroup(
                          widget.liveGroup.copyWith(
                            name: trimmed,
                            category: _category,
                            defaultCurrency: _currency,
                            simplifyDebts: _simplifyDebts,
                          ),
                        );
                    if (!mounted) return;
                    Navigator.of(context).pop(true);
                  } catch (e) {
                    if (mounted) {
                      setState(() {
                        _saving = false;
                        _errorText = e.toString();
                      });
                    }
                  }
                },
          child: Text(_saving ? 'Saving...' : 'Save'),
        ),
      ],
    );
  }
}

class _InviteMemberDialog extends ConsumerStatefulWidget {
  const _InviteMemberDialog({
    required this.liveGroup,
    required this.hostMessenger,
  });

  final ExpenseGroup liveGroup;
  final ScaffoldMessengerState hostMessenger;

  @override
  ConsumerState<_InviteMemberDialog> createState() =>
      _InviteMemberDialogState();
}

class _InviteMemberDialogState extends ConsumerState<_InviteMemberDialog> {
  final _emailCtrl = TextEditingController();
  String? _errorText;
  String? _inviteLink;
  bool _submitting = false;

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentLink = _inviteLink;
    return AlertDialog(
      title: const Text('Invite Member'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _emailCtrl,
              enabled: currentLink == null && !_submitting,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                labelText: 'Member Google Email',
                hintText: 'friend@gmail.com',
                errorText: _errorText,
              ),
            ),
            if (currentLink != null) ...[
              const SizedBox(height: 12),
              const Text(
                'Share this invite link so they can authorize the Drive folder:',
              ),
              const SizedBox(height: 6),
              SelectableText(
                currentLink,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        if (currentLink != null)
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: currentLink));
              widget.hostMessenger.showSnackBar(
                const SnackBar(content: Text('Invite link copied')),
              );
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy Invite Link'),
          )
        else
          FilledButton(
            onPressed: _submitting
                ? null
                : () async {
                    final normalized = _emailCtrl.text.trim().toLowerCase();
                    if (!DisplayNameHelper.isValidEmail(normalized)) {
                      setState(() {
                        _errorText = 'Enter a valid email address.';
                      });
                      return;
                    }
                    setState(() {
                      _errorText = null;
                      _submitting = true;
                    });
                    try {
                      final link = await ref
                          .read(ledgerProvider.notifier)
                          .inviteMember(
                            group: widget.liveGroup,
                            email: normalized,
                          );
                      if (!mounted) return;
                      if (link.isNotEmpty) {
                        setState(() {
                          _inviteLink = link;
                          _submitting = false;
                        });
                        widget.hostMessenger.showSnackBar(
                          SnackBar(content: Text('Invited $normalized')),
                        );
                      } else {
                        Navigator.of(context).pop();
                        widget.hostMessenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              'Added $normalized locally. Drive invite will sync when online.',
                            ),
                          ),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        setState(() {
                          _submitting = false;
                          _errorText = e.toString();
                        });
                      }
                      widget.hostMessenger.showSnackBar(
                        SnackBar(content: Text('Invite failed: $e')),
                      );
                    }
                  },
            child: Text(_submitting ? 'Inviting...' : 'Invite'),
          ),
      ],
    );
  }
}
