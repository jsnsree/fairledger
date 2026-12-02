import 'package:fairledger/domain/debt_simplifier.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DebtSimplifier', () {
    test('simplifies chained debts into minimal transfers', () {
      final expenses = [
        const Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Dinner',
          amountMinor: 3000,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: 1000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'alice', paidMinor: 3000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 1000),
            ExpenseSplit(userId: 'bob', owedMinor: 1000),
            ExpenseSplit(userId: 'charlie', owedMinor: 1000),
          ],
          updatedBy: 'alice',
          hlcTimestamp: '0000000001000-0000-alice',
        ),
        const Expense(
          id: 'e2',
          groupId: 'g1',
          title: 'Taxi',
          amountMinor: 2000,
          currency: 'USD',
          category: 'Travel',
          expenseDateMillis: 2000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob', paidMinor: 2000)],
          splits: [
            ExpenseSplit(userId: 'bob', owedMinor: 1000),
            ExpenseSplit(userId: 'charlie', owedMinor: 1000),
          ],
          updatedBy: 'bob',
          hlcTimestamp: '0000000002000-0000-bob',
        ),
      ];

      // Net balances: alice = +2000, bob = 0, charlie = -2000
      final transfers = DebtSimplifier.simplify(
        expenses: expenses,
        settlements: const [],
      );

      expect(transfers, [
        const SuggestedTransfer(
          fromUserId: 'charlie',
          toUserId: 'alice',
          amountMinor: 2000,
          currency: 'USD',
        ),
      ]);
    });

    test('reduces remaining balance after partial settlement', () {
      final expenses = [
        const Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Hotel',
          amountMinor: 4000,
          currency: 'USD',
          category: 'Lodging',
          expenseDateMillis: 1000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'alice', paidMinor: 4000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 2000),
            ExpenseSplit(userId: 'bob', owedMinor: 2000),
          ],
          updatedBy: 'alice',
          hlcTimestamp: '0000000001000-0000-alice',
        ),
      ];
      final settlements = [
        const Settlement(
          id: 's1',
          groupId: 'g1',
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 500,
          currency: 'USD',
          settledAtMillis: 2000,
          updatedBy: 'bob',
          hlcTimestamp: '0000000002000-0000-bob',
        ),
      ];

      final transfers = DebtSimplifier.simplify(
        expenses: expenses,
        settlements: settlements,
      );

      expect(transfers, [
        const SuggestedTransfer(
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 1500,
          currency: 'USD',
        ),
      ]);
    });

    test('computeDirectPairwiseBalances preserves unsimplified edges vs simplify', () {
      final expenses = [
        const Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Dinner',
          amountMinor: 3000,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: 1000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'alice', paidMinor: 3000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 1000),
            ExpenseSplit(userId: 'bob', owedMinor: 1000),
            ExpenseSplit(userId: 'charlie', owedMinor: 1000),
          ],
          updatedBy: 'alice',
          hlcTimestamp: '0000000001000-0000-alice',
        ),
        const Expense(
          id: 'e2',
          groupId: 'g1',
          title: 'Taxi',
          amountMinor: 2000,
          currency: 'USD',
          category: 'Travel',
          expenseDateMillis: 2000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob', paidMinor: 2000)],
          splits: [
            ExpenseSplit(userId: 'bob', owedMinor: 1000),
            ExpenseSplit(userId: 'charlie', owedMinor: 1000),
          ],
          updatedBy: 'bob',
          hlcTimestamp: '0000000002000-0000-bob',
        ),
      ];

      final simplified = DebtSimplifier.simplify(
        expenses: expenses,
        settlements: const [],
      );
      final pairwise = DebtSimplifier.computeDirectPairwiseBalances(
        expenses: expenses,
        settlements: const [],
      );

      expect(simplified, [
        const SuggestedTransfer(
          fromUserId: 'charlie',
          toUserId: 'alice',
          amountMinor: 2000,
          currency: 'USD',
        ),
      ]);
      expect(pairwise, [
        const SuggestedTransfer(
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 1000,
          currency: 'USD',
        ),
        const SuggestedTransfer(
          fromUserId: 'charlie',
          toUserId: 'alice',
          amountMinor: 1000,
          currency: 'USD',
        ),
        const SuggestedTransfer(
          fromUserId: 'charlie',
          toUserId: 'bob',
          amountMinor: 1000,
          currency: 'USD',
        ),
      ]);
    });

    test('computeDirectPairwiseBalances nets mutual debts and settlements and ignores deleted records', () {
      final expenses = [
        const Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Hotel',
          amountMinor: 3000,
          currency: 'USD',
          category: 'Lodging',
          expenseDateMillis: 1000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'alice', paidMinor: 3000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 1500),
            ExpenseSplit(userId: 'bob', owedMinor: 1500),
          ],
          updatedBy: 'alice',
          hlcTimestamp: '0000000001000-0000-alice',
        ),
        const Expense(
          id: 'e2',
          groupId: 'g1',
          title: 'Breakfast',
          amountMinor: 1000,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: 2000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob', paidMinor: 1000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 500),
            ExpenseSplit(userId: 'bob', owedMinor: 500),
          ],
          updatedBy: 'bob',
          hlcTimestamp: '0000000002000-0000-bob',
        ),
        const Expense(
          id: 'e3',
          groupId: 'g1',
          title: 'Deleted Item',
          amountMinor: 5000,
          currency: 'USD',
          category: 'Other',
          expenseDateMillis: 2500,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob', paidMinor: 5000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 2500),
            ExpenseSplit(userId: 'bob', owedMinor: 2500),
          ],
          updatedBy: 'bob',
          hlcTimestamp: '0000000002500-0000-bob',
          isDeleted: true,
        ),
        const Expense(
          id: 'e4',
          groupId: 'g1',
          title: 'Euro Coffee',
          amountMinor: 1000,
          currency: 'EUR',
          category: 'Food & Drink',
          expenseDateMillis: 3000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob', paidMinor: 1000)],
          splits: [
            ExpenseSplit(userId: 'alice', owedMinor: 500),
            ExpenseSplit(userId: 'bob', owedMinor: 500),
          ],
          updatedBy: 'bob',
          hlcTimestamp: '0000000003000-0000-bob',
        ),
      ];

      final settlements = [
        const Settlement(
          id: 's1',
          groupId: 'g1',
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 400,
          currency: 'USD',
          settledAtMillis: 3500,
          updatedBy: 'bob',
          hlcTimestamp: '0000000003500-0000-bob',
        ),
        const Settlement(
          id: 's2',
          groupId: 'g1',
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 9999,
          currency: 'USD',
          settledAtMillis: 3600,
          updatedBy: 'bob',
          hlcTimestamp: '0000000003600-0000-bob',
          isDeleted: true,
        ),
      ];

      final pairwise = DebtSimplifier.computeDirectPairwiseBalances(
        expenses: expenses,
        settlements: settlements,
      );

      expect(pairwise, [
        const SuggestedTransfer(
          fromUserId: 'bob',
          toUserId: 'alice',
          amountMinor: 600,
          currency: 'USD',
        ),
        const SuggestedTransfer(
          fromUserId: 'alice',
          toUserId: 'bob',
          amountMinor: 500,
          currency: 'EUR',
        ),
      ]);
    });
  });
}
