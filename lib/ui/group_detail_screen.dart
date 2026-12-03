import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'display_name_helper.dart';
import 'expense_detail_sheet.dart';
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

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final liveGroup = state.groups.firstWhere(
      (g) => g.id == widget.group.id,
      orElse: () => widget.group,
    );

    final groupExpenses = state.expenses
        .where((e) => e.groupId == liveGroup.id && !e.isDeleted)
        .toList()
      ..sort((a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis));

    final groupSettlements = state.settlements
        .where((s) => s.groupId == liveGroup.id && !s.isDeleted)
        .toList()
      ..sort((a, b) => b.settledAtMillis.compareTo(a.settledAtMillis));

    // Balances always run over all non-deleted expenses/settlements so search
    // or filter chips never mutate underlying debts.
    final transfers = liveGroup.simplifyDebts
        ? DebtSimplifier.simplify(
            expenses: groupExpenses,
            settlements: groupSettlements,
          )
        : DebtSimplifier.computeDirectPairwiseBalances(
            expenses: groupExpenses,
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
            tooltip: 'Invite Member via Google Drive',
            icon: const Icon(Icons.person_add_outlined),
            onPressed: () => _showInviteDialog(context, liveGroup),
          ),
          IconButton(
            tooltip: 'Group Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _showGroupSettingsDialog(context, liveGroup),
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
                  trailing: Text(
                    Money(minorUnits: exp.amountMinor, currency: exp.currency)
                        .format(),
                    style: Theme.of(context).textTheme.titleSmall,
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
    final nameCtrl = TextEditingController(text: liveGroup.name);
    var category = liveGroup.category;
    var currency = liveGroup.defaultCurrency;
    var simplifyDebts = liveGroup.simplifyDebts;
    String? errorText;
    var saving = false;

    final currencyOptions = CurrencySpec.supported.keys.contains(currency)
        ? CurrencySpec.supported.keys.toList()
        : [...CurrencySpec.supported.keys, currency];

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Group Settings'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  enabled: !saving,
                  decoration: InputDecoration(
                    labelText: 'Group Name',
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 10),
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
                  onChanged: saving
                      ? null
                      : (v) {
                          if (v != null) setDialogState(() => category = v);
                        },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: currency,
                  decoration: const InputDecoration(labelText: 'Currency'),
                  items: currencyOptions
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: saving
                      ? null
                      : (v) {
                          if (v != null) setDialogState(() => currency = v);
                        },
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Simplify group debts'),
                  subtitle: const Text(
                    'Combine indirect debts into fewer transfers',
                  ),
                  value: simplifyDebts,
                  onChanged: saving
                      ? null
                      : (val) => setDialogState(() => simplifyDebts = val),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final trimmed = nameCtrl.text.trim();
                      if (trimmed.isEmpty) {
                        setDialogState(() {
                          errorText = 'Group name cannot be empty';
                        });
                        return;
                      }
                      setDialogState(() {
                        errorText = null;
                        saving = true;
                      });
                      try {
                        await ref.read(ledgerProvider.notifier).updateGroup(
                              liveGroup.copyWith(
                                name: trimmed,
                                category: category,
                                defaultCurrency: currency,
                                simplifyDebts: simplifyDebts,
                              ),
                            );
                        if (!ctx.mounted) return;
                        Navigator.of(ctx).pop();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Group updated')),
                          );
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() {
                            saving = false;
                            errorText = e.toString();
                          });
                        }
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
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
    final emailCtrl = TextEditingController();
    String? errorText;
    String? inviteLink;
    var submitting = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final currentLink = inviteLink;
          return AlertDialog(
            title: const Text('Invite Member'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: emailCtrl,
                    enabled: currentLink == null && !submitting,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'Member Google Email',
                      hintText: 'friend@gmail.com',
                      errorText: errorText,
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
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close'),
              ),
              if (currentLink != null)
                FilledButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: currentLink));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Invite link copied')),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy Invite Link'),
                )
              else
                FilledButton(
                  onPressed: submitting
                      ? null
                      : () async {
                          final normalized =
                              emailCtrl.text.trim().toLowerCase();
                          if (!DisplayNameHelper.isValidEmail(normalized)) {
                            setDialogState(() {
                              errorText = 'Enter a valid email address.';
                            });
                            return;
                          }
                          setDialogState(() {
                            errorText = null;
                            submitting = true;
                          });
                          try {
                            final link = await ref
                                .read(ledgerProvider.notifier)
                                .inviteMember(
                                  group: liveGroup,
                                  email: normalized,
                                );
                            if (!ctx.mounted) return;
                            if (link.isNotEmpty) {
                              setDialogState(() {
                                inviteLink = link;
                                submitting = false;
                              });
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Invited $normalized'),
                                  ),
                                );
                              }
                            } else {
                              Navigator.of(ctx).pop();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Added $normalized locally. Drive invite will sync when online.',
                                    ),
                                  ),
                                );
                              }
                            }
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() {
                                submitting = false;
                                errorText = e.toString();
                              });
                            }
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Invite failed: $e')),
                              );
                            }
                          }
                        },
                  child: Text(submitting ? 'Inviting...' : 'Invite'),
                ),
            ],
          );
        },
      ),
    );
    emailCtrl.dispose();
  }
}
