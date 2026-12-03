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
