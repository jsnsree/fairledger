import 'models.dart';

class SuggestedTransfer {
  const SuggestedTransfer({
    required this.fromUserId,
    required this.toUserId,
    required this.amountMinor,
    required this.currency,
  });

  final String fromUserId;
  final String toUserId;
  final int amountMinor;
  final String currency;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SuggestedTransfer &&
          fromUserId == other.fromUserId &&
          toUserId == other.toUserId &&
          amountMinor == other.amountMinor &&
          currency == other.currency;

  @override
  int get hashCode => Object.hash(fromUserId, toUserId, amountMinor, currency);

  @override
  String toString() =>
      'SuggestedTransfer($fromUserId -> $toUserId, $amountMinor $currency)';
}

/// Computes net balances and simplifies group debts into minimal transfers.
class DebtSimplifier {
  const DebtSimplifier._();

  /// Returns net balance in minor units per userId per currency:
  ///   positive = others owe this user
  ///   negative = this user owes others
  static Map<String, Map<String, int>> computeNetBalances({
    required List<Expense> expenses,
    required List<Settlement> settlements,
  }) {
    final balancesByCurrency = <String, Map<String, int>>{};

    for (final exp in expenses) {
      if (exp.isDeleted) continue;
      final map = balancesByCurrency.putIfAbsent(exp.currency, () => {});
      for (final payer in exp.payers) {
        map[payer.userId] = (map[payer.userId] ?? 0) + payer.paidMinor;
      }
      for (final split in exp.splits) {
        map[split.userId] = (map[split.userId] ?? 0) - split.owedMinor;
      }
    }

    for (final s in settlements) {
      if (s.isDeleted) continue;
      final map = balancesByCurrency.putIfAbsent(s.currency, () => {});
      // Payer of a settlement reduces their debt (balance goes up).
      map[s.fromUserId] = (map[s.fromUserId] ?? 0) + s.amountMinor;
      // Recipient of a settlement reduces what is owed to them (balance goes down).
      map[s.toUserId] = (map[s.toUserId] ?? 0) - s.amountMinor;
    }

    return balancesByCurrency;
  }

  /// Greedy min-cash-flow simplification per currency.
  static List<SuggestedTransfer> simplify({
    required List<Expense> expenses,
    required List<Settlement> settlements,
  }) {
    final byCurrency = computeNetBalances(
      expenses: expenses,
      settlements: settlements,
    );
    final transfers = <SuggestedTransfer>[];

    final currencies = byCurrency.keys.toList()..sort();
    for (final currency in currencies) {
      transfers.addAll(_matchNetBalances(currency, byCurrency[currency]!));
    }

    return transfers;
  }

  /// Computes unsimplified pairwise balances between members without chaining
  /// across third parties (used when `group.simplifyDebts == false`).
  static List<SuggestedTransfer> computeDirectPairwiseBalances({
    required List<Expense> expenses,
    required List<Settlement> settlements,
  }) {
    // pairBalances[currency][(a, b)] where a < b:
    //   > 0 means b owes a (b -> a)
    //   < 0 means a owes b (a -> b)
    final pairBalances = <String, Map<(String, String), int>>{};

    void addPairDelta(
      String currency,
      String fromUserId,
      String toUserId,
      int amountMinor,
    ) {
      if (amountMinor == 0 || fromUserId == toUserId) return;
      final map = pairBalances.putIfAbsent(currency, () => {});
      if (toUserId.compareTo(fromUserId) < 0) {
        final key = (toUserId, fromUserId);
        map[key] = (map[key] ?? 0) + amountMinor;
      } else {
        final key = (fromUserId, toUserId);
        map[key] = (map[key] ?? 0) - amountMinor;
      }
    }

    for (final exp in expenses) {
      if (exp.isDeleted) continue;
      final expNet = <String, int>{};
      for (final payer in exp.payers) {
        expNet[payer.userId] = (expNet[payer.userId] ?? 0) + payer.paidMinor;
      }
      for (final split in exp.splits) {
        expNet[split.userId] = (expNet[split.userId] ?? 0) - split.owedMinor;
      }
      for (final transfer in _matchNetBalances(exp.currency, expNet)) {
        addPairDelta(
          exp.currency,
          transfer.fromUserId,
          transfer.toUserId,
          transfer.amountMinor,
        );
      }
    }

    for (final s in settlements) {
      if (s.isDeleted) continue;
      // Paying `toUserId` reduces `fromUserId`'s debt to `toUserId`.
      addPairDelta(s.currency, s.toUserId, s.fromUserId, s.amountMinor);
    }

    final transfers = <SuggestedTransfer>[];
    final currencies = pairBalances.keys.toList()..sort();
    for (final currency in currencies) {
      final currencyTransfers = <SuggestedTransfer>[];
      for (final entry in pairBalances[currency]!.entries) {
        final amount = entry.value;
        if (amount > 0) {
          currencyTransfers.add(
            SuggestedTransfer(
              fromUserId: entry.key.$2,
              toUserId: entry.key.$1,
              amountMinor: amount,
              currency: currency,
            ),
          );
        } else if (amount < 0) {
          currencyTransfers.add(
            SuggestedTransfer(
              fromUserId: entry.key.$1,
              toUserId: entry.key.$2,
              amountMinor: -amount,
              currency: currency,
            ),
          );
        }
      }
      currencyTransfers.sort((a, b) {
        final amtCmp = b.amountMinor.compareTo(a.amountMinor);
        if (amtCmp != 0) return amtCmp;
        final fromCmp = a.fromUserId.compareTo(b.fromUserId);
        return fromCmp != 0 ? fromCmp : a.toUserId.compareTo(b.toUserId);
      });
      transfers.addAll(currencyTransfers);
    }

    return transfers;
  }

  static List<SuggestedTransfer> _matchNetBalances(
    String currency,
    Map<String, int> netMap,
  ) {
    final transfers = <SuggestedTransfer>[];
    final creditors = <_BalanceNode>[];
    final debtors = <_BalanceNode>[];

    for (final entry in netMap.entries) {
      if (entry.value > 0) {
        creditors.add(_BalanceNode(entry.key, entry.value));
      } else if (entry.value < 0) {
        debtors.add(_BalanceNode(entry.key, -entry.value));
      }
    }

    // Deterministic ordering: largest amounts first, tie-break by userId.
    creditors.sort(_compareNodes);
    debtors.sort(_compareNodes);

    var cIdx = 0;
    var dIdx = 0;
    while (cIdx < creditors.length && dIdx < debtors.length) {
      final creditor = creditors[cIdx];
      final debtor = debtors[dIdx];
      final transfer =
          creditor.amount < debtor.amount ? creditor.amount : debtor.amount;

      if (transfer > 0) {
        transfers.add(
          SuggestedTransfer(
            fromUserId: debtor.userId,
            toUserId: creditor.userId,
            amountMinor: transfer,
            currency: currency,
          ),
        );
      }

      creditor.amount -= transfer;
      debtor.amount -= transfer;

      if (creditor.amount == 0) cIdx++;
      if (debtor.amount == 0) dIdx++;
    }

    return transfers;
  }

  static int _compareNodes(_BalanceNode a, _BalanceNode b) {
    final amtCmp = b.amount.compareTo(a.amount);
    return amtCmp != 0 ? amtCmp : a.userId.compareTo(b.userId);
  }
}

class _BalanceNode {
  _BalanceNode(this.userId, this.amount);

  final String userId;
  int amount;
}
