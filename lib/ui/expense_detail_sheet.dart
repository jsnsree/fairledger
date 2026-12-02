import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'display_name_helper.dart';

/// Bottom sheet showing full breakdown of an expense with Edit & Delete actions.
class ExpenseDetailSheet extends ConsumerWidget {
  const ExpenseDetailSheet({
    super.key,
    required this.group,
    required this.expense,
  });

  final ExpenseGroup group;
  final Expense expense;

  String _splitModeLabel(SplitMode mode) {
    switch (mode) {
      case SplitMode.equal:
        return 'Split equally';
      case SplitMode.exact:
        return 'Split by exact amounts';
      case SplitMode.percentage:
        return 'Split by percentages';
      case SplitMode.shares:
        return 'Split by shares';
      case SplitMode.adjustment:
        return 'Split with adjustments';
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    Expense target,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Expense?'),
        content: Text('Delete "${target.title}"? This will update balances for all members.'),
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

    await ref.read(ledgerProvider.notifier).deleteExpense(target);
    if (context.mounted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted "${target.title}"')),
      );
    }
  }

  void _openEdit(
    BuildContext context,
    ExpenseGroup liveGroup,
    Expense liveExpense,
  ) {
    final navigator = Navigator.of(context);
    navigator.pop();
    showModalBottomSheet<void>(
      context: navigator.context,
      isScrollControlled: true,
      builder: (_) => AddExpenseSheet(
        group: liveGroup,
        expenseToEdit: liveExpense,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(ledgerProvider);
    final liveGroup = state.groups.firstWhere(
      (g) => g.id == group.id,
      orElse: () => group,
    );
    final liveExpense = state.expenses.firstWhere(
      (e) => e.id == expense.id,
      orElse: () => expense,
    );

    final formattedTotal = Money(
      minorUnits: liveExpense.amountMinor,
      currency: liveExpense.currency,
    ).format();
    final dateText = DateFormat.yMMMd().format(
      DateTime.fromMillisecondsSinceEpoch(liveExpense.expenseDateMillis)
          .toLocal(),
    );
    final categoryLabel = liveExpense.category.trim().isEmpty
        ? 'General'
        : liveExpense.category.trim();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 22,
                    child: Text(DisplayNameHelper.initialOf(categoryLabel)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveExpense.title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$categoryLabel • $dateText • ${_splitModeLabel(liveExpense.splitMode)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  Text(
                    formattedTotal,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ],
              ),
              if (liveExpense.notes != null &&
                  liveExpense.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.notes_outlined, size: 20),
                        const SizedBox(width: 8),
                        Expanded(child: Text(liveExpense.notes!.trim())),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'Paid by',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final payer in liveExpense.payers)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.payments_outlined, size: 20),
                  title: Text(
                    DisplayNameHelper.resolveFromState(payer.userId, state),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: payer.paidMinor,
                      currency: liveExpense.currency,
                    ).format(),
                  ),
                ),
              const Divider(height: 20),
              Text(
                'Split breakdown',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final split in liveExpense.splits)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person_outline, size: 20),
                  title: Text(
                    DisplayNameHelper.resolveFromState(split.userId, state),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: split.owedMinor,
                      currency: liveExpense.currency,
                    ).format(),
                  ),
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          _confirmDelete(context, ref, liveExpense),
                      icon: Icon(
                        Icons.delete_outline,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      label: Text(
                        'Delete',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () =>
                          _openEdit(context, liveGroup, liveExpense),
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Edit'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
