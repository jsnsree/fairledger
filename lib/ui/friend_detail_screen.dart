import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../data/local_database.dart';
import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'display_name_helper.dart';
import 'expense_detail_sheet.dart';
import 'group_detail_screen.dart';
import 'settle_up_sheet.dart';
import 'theme.dart';

/// Net balance between the active user and a friend inside a single [group].
class FriendGroupBreakdown {
  const FriendGroupBreakdown({
    required this.group,
    required this.balancesByCurrency,
  });

  final ExpenseGroup group;

  /// Positive = friend owes you; negative = you owe friend.
  final Map<String, int> balancesByCurrency;
}

/// Shared cross-group + 1-on-1 balance aggregator used by `_FriendsTab` and
/// `FriendDetailScreen`.
class FriendBalanceCalculator {
  const FriendBalanceCalculator._();

  static List<String> collectFriendIds(LedgerState state) {
    final activeNormalized = state.activeUserId.trim().toLowerCase();
    final ids = <String>{};

    void maybeAdd(String rawId) {
      final normalized = rawId.trim().toLowerCase();
      if (normalized.isEmpty ||
          normalized == activeNormalized ||
          normalized == LocalDatabase.localFallbackUserId) {
        return;
      }
      ids.add(normalized);
    }

    for (final group in state.groups) {
      for (final memberId in group.memberIds) {
        maybeAdd(memberId);
      }
    }
    for (final exp in state.expenses) {
      if (exp.isDeleted) continue;
      for (final payer in exp.payers) {
        maybeAdd(payer.userId);
      }
      for (final split in exp.splits) {
        maybeAdd(split.userId);
      }
    }
    for (final s in state.settlements) {
      if (s.isDeleted) continue;
      maybeAdd(s.fromUserId);
      maybeAdd(s.toUserId);
    }

    final sorted = ids.toList()..sort();
    return sorted;
  }

  static List<FriendGroupBreakdown> breakdownsForFriend(
    LedgerState state,
    String friendId,
  ) {
    final activeNormalized = state.activeUserId.trim().toLowerCase();
    final friendNormalized = friendId.trim().toLowerCase();
    final result = <FriendGroupBreakdown>[];

    for (final group in state.groups) {
      final groupExpenses = state.expenses
          .where((e) => e.groupId == group.id && !e.isDeleted)
          .toList();
      final groupSettlements = state.settlements
          .where((s) => s.groupId == group.id && !s.isDeleted)
          .toList();

      final hasFriend = group.memberIds
              .any((m) => m.trim().toLowerCase() == friendNormalized) ||
          groupExpenses.any(
            (e) =>
                e.payers
                    .any((p) => p.userId.trim().toLowerCase() == friendNormalized) ||
                e.splits
                    .any((s) => s.userId.trim().toLowerCase() == friendNormalized),
          ) ||
          groupSettlements.any(
            (s) =>
                s.fromUserId.trim().toLowerCase() == friendNormalized ||
                s.toUserId.trim().toLowerCase() == friendNormalized,
          );

      if (!hasFriend) continue;

      final transfers = group.simplifyDebts
          ? DebtSimplifier.simplify(
              expenses: groupExpenses,
              settlements: groupSettlements,
            )
          : DebtSimplifier.computeDirectPairwiseBalances(
              expenses: groupExpenses,
              settlements: groupSettlements,
            );

      final currencyTotals = <String, int>{};
      for (final t in transfers) {
        final from = t.fromUserId.trim().toLowerCase();
        final to = t.toUserId.trim().toLowerCase();
        if (from == activeNormalized && to == friendNormalized) {
          currencyTotals[t.currency] =
              (currencyTotals[t.currency] ?? 0) - t.amountMinor;
        } else if (to == activeNormalized && from == friendNormalized) {
          currencyTotals[t.currency] =
              (currencyTotals[t.currency] ?? 0) + t.amountMinor;
        }
      }

      currencyTotals.removeWhere((_, value) => value == 0);
      result.add(
        FriendGroupBreakdown(
          group: group,
          balancesByCurrency: currencyTotals,
        ),
      );
    }

    return result;
  }

  static Map<String, int> netTotalsForFriend(
    LedgerState state,
    String friendId,
  ) {
    final totals = <String, int>{};
    for (final breakdown in breakdownsForFriend(state, friendId)) {
      for (final entry in breakdown.balancesByCurrency.entries) {
        totals[entry.key] = (totals[entry.key] ?? 0) + entry.value;
      }
    }
    totals.removeWhere((_, value) => value == 0);
    return totals;
  }
}

/// Detail screen showing cross-group + 1-on-1 balances with a specific friend
/// and quick actions to add a 1-on-1 expense or settle up.
class FriendDetailScreen extends ConsumerWidget {
  const FriendDetailScreen({
    super.key,
    required this.friendId,
  });

  final String friendId;

  ExpenseGroup? _findDirectGroup(LedgerState state) {
    final activeNormalized = state.activeUserId.trim().toLowerCase();
    final friendNormalized = friendId.trim().toLowerCase();
    for (final g in state.groups) {
      if (!g.isDirect) continue;
      final normalizedMembers =
          g.memberIds.map((m) => m.trim().toLowerCase()).toSet();
      if (normalizedMembers.contains(activeNormalized) &&
          normalizedMembers.contains(friendNormalized)) {
        return g;
      }
    }
    return null;
  }

  Future<ExpenseGroup?> _ensureDirectGroup(
    BuildContext context,
    WidgetRef ref,
    LedgerState state,
  ) async {
    final existing = _findDirectGroup(state);
    if (existing != null) return existing;

    final friendlyName = DisplayNameHelper.resolveFromState(friendId, state);
    try {
      return await ref.read(ledgerProvider.notifier).createDirectFriendLedger(
            friendEmail: friendId,
            friendDisplayName: friendlyName,
          );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open 1-on-1 ledger: $e')),
        );
      }
      return null;
    }
  }

  Future<void> _openDirectExpense(
    BuildContext context,
    WidgetRef ref,
    LedgerState state,
  ) async {
    final directGroup = await _ensureDirectGroup(context, ref, state);
    if (directGroup == null || !context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => AddExpenseSheet(group: directGroup),
    );
  }

  Future<void> _openSettleUp(
    BuildContext context,
    WidgetRef ref,
    LedgerState state,
    List<FriendGroupBreakdown> breakdowns,
  ) async {
    // Prefer a group with a non-zero balance, else fall back to 1-on-1 ledger.
    FriendGroupBreakdown? targetBreakdown;
    for (final b in breakdowns) {
      if (b.balancesByCurrency.isNotEmpty) {
        targetBreakdown = b;
        break;
      }
    }

    final ExpenseGroup? targetGroup =
        targetBreakdown?.group ?? await _ensureDirectGroup(context, ref, state);
    if (targetGroup == null || !context.mounted) return;

    String? initialFrom;
    String? initialTo;
    int? initialAmount;
    String? initialCurrency;

    if (targetBreakdown != null &&
        targetBreakdown.balancesByCurrency.isNotEmpty) {
      final firstEntry = targetBreakdown.balancesByCurrency.entries.first;
      initialCurrency = firstEntry.key;
      if (firstEntry.value > 0) {
        initialFrom = friendId;
        initialTo = state.activeUserId;
        initialAmount = firstEntry.value;
      } else {
        initialFrom = state.activeUserId;
        initialTo = friendId;
        initialAmount = -firstEntry.value;
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SettleUpSheet(
        group: targetGroup,
        initialFromUserId: initialFrom,
        initialToUserId: initialTo,
        initialAmountMinor: initialAmount,
        initialCurrency: initialCurrency,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(ledgerProvider);
    final friendlyName = DisplayNameHelper.resolveFromState(friendId, state);
    final breakdowns = FriendBalanceCalculator.breakdownsForFriend(
      state,
      friendId,
    );
    final netTotals = FriendBalanceCalculator.netTotalsForFriend(
      state,
      friendId,
    );
    final directGroup = _findDirectGroup(state);
    final directExpenses = directGroup == null
        ? const <Expense>[]
        : (state.expenses
              .where((e) => e.groupId == directGroup.id && !e.isDeleted)
              .toList()
            ..sort(
              (a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis),
            ));

    return Scaffold(
      appBar: AppBar(
        title: Text(friendlyName),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 22,
                        child: Text(DisplayNameHelper.initialOf(friendlyName)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              friendlyName,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (friendId != friendlyName)
                              Text(
                                friendId,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (netTotals.isEmpty)
                    Text('You and $friendlyName are all settled up.')
                  else
                    for (final entry in netTotals.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          entry.value > 0
                              ? '$friendlyName owes you ${Money(minorUnits: entry.value, currency: entry.key).format()}'
                              : 'You owe $friendlyName ${Money(minorUnits: -entry.value, currency: entry.key).format()}',
                          style:
                              Theme.of(context).textTheme.titleMedium?.copyWith(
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
                      ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () =>
                              _openDirectExpense(context, ref, state),
                          icon: const Icon(Icons.add),
                          label: const Text('Add 1-on-1 Expense'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () =>
                            _openSettleUp(context, ref, state, breakdowns),
                        icon: const Icon(Icons.handshake_outlined),
                        label: const Text('Settle Up'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Balance Breakdown (${breakdowns.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (breakdowns.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Center(
                  child: Text('No shared expenses with this friend yet.'),
                ),
              ),
            )
          else
            for (final item in breakdowns)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    child: Icon(
                      item.group.isDirect ? Icons.person : Icons.group,
                    ),
                  ),
                  title: Text(
                    item.group.isDirect
                        ? '1-on-1 Ledger ($friendlyName)'
                        : item.group.name,
                  ),
                  subtitle: item.balancesByCurrency.isEmpty
                      ? const Text('Settled up')
                      : Text(
                          item.balancesByCurrency.entries
                              .map(
                                (e) => e.value > 0
                                    ? 'Owes you ${Money(minorUnits: e.value, currency: e.key).format()}'
                                    : 'You owe ${Money(minorUnits: -e.value, currency: e.key).format()}',
                              )
                              .join(' • '),
                        ),
                  trailing: item.group.isDirect
                      ? null
                      : const Icon(Icons.chevron_right),
                  onTap: item.group.isDirect
                      ? null
                      : () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  GroupDetailScreen(group: item.group),
                            ),
                          );
                        },
                ),
              ),
          if (directGroup != null) ...[
            const SizedBox(height: 16),
            Text(
              '1-on-1 Expenses (${directExpenses.length})',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (directExpenses.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(
                    child: Text('No 1-on-1 expenses yet.'),
                  ),
                ),
              )
            else
              for (final exp in directExpenses)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: CircleAvatar(
                      child: Text(DisplayNameHelper.initialOf(exp.category)),
                    ),
                    title: Text(exp.title),
                    subtitle: Text(
                      '${DateFormat.yMMMd().format(DateTime.fromMillisecondsSinceEpoch(exp.expenseDateMillis).toLocal())} • Paid by ${exp.payers.map((p) => DisplayNameHelper.resolveFromState(p.userId, state)).join(', ')}',
                    ),
                    trailing: Text(
                      Money(minorUnits: exp.amountMinor, currency: exp.currency)
                          .format(),
                    ),
                    onTap: () {
                      showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => ExpenseDetailSheet(
                          group: directGroup,
                          expense: exp,
                        ),
                      );
                    },
                  ),
                ),
          ],
        ],
      ),
    );
  }
}
