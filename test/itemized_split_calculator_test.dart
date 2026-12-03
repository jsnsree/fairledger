import 'dart:math';

import 'package:fairledger/domain/itemized_split_calculator.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/domain/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ItemizedSplitCalculator', () {
    test('matches exact FEAT-P2-04 proportional tax and tip specification', () {
      final result = ItemizedSplitCalculator.calculate(
        memberIds: const ['alice', 'bob'],
        items: const [
          ReceiptItemInput(
            id: 'item-a',
            name: 'Item A',
            amountMinor: 2000,
            assignedMemberIds: ['alice'],
          ),
          ReceiptItemInput(
            id: 'item-b',
            name: 'Item B',
            amountMinor: 1000,
            assignedMemberIds: ['bob'],
          ),
        ],
        taxMinor: 300,
        tipMinor: 600,
        splitExtrasProportionally: true,
      );

      expect(result.itemsSubtotalMinor, 3000);
      expect(result.grandTotalMinor, 3900);
      expect(result.splits.length, 2);
      expect(result.splits[0].userId, 'alice');
      expect(result.splits[0].owedMinor, 2600);
      expect(result.splits[1].userId, 'bob');
      expect(result.splits[1].owedMinor, 1300);

      final aliceBreakdown = result.breakdownByMember['alice']!;
      expect(
        aliceBreakdown,
        const MemberItemizedBreakdown(
          userId: 'alice',
          itemSubtotalMinor: 2000,
          taxMinor: 200,
          tipMinor: 400,
          discountMinor: 0,
          totalMinor: 2600,
        ),
      );

      final bobBreakdown = result.breakdownByMember['bob']!;
      expect(
        bobBreakdown,
        const MemberItemizedBreakdown(
          userId: 'bob',
          itemSubtotalMinor: 1000,
          taxMinor: 100,
          tipMinor: 200,
          discountMinor: 0,
          totalMinor: 1300,
        ),
      );
    });

    test('splits shared items equally and deduplicates assignees and members', () {
      final result = ItemizedSplitCalculator.calculate(
        memberIds: const ['alice', 'bob', 'carol', 'alice'],
        items: const [
          ReceiptItemInput(
            id: 'shared-pizza',
            name: '  Shared Pizza  ',
            amountMinor: 1000,
            assignedMemberIds: ['carol', 'alice', 'carol', 'bob', 'alice'],
          ),
        ],
      );

      expect(result.itemsSubtotalMinor, 1000);
      expect(result.grandTotalMinor, 1000);
      expect(result.payload.items.single.name, 'Shared Pizza');
      expect(
        result.payload.items.single.assignedMemberIds,
        const ['alice', 'bob', 'carol'],
      );

      final owedByUser = {
        for (final s in result.splits) s.userId: s.owedMinor,
      };
      expect(owedByUser, const {'alice': 334, 'bob': 333, 'carol': 333});
      expect(
        result.splits.fold<int>(0, (sum, s) => sum + s.owedMinor),
        1000,
      );
    });

    test('switches cleanly between proportional and equal tax/tip allocation', () {
      const members = ['alice', 'bob', 'carol'];
      const items = [
        ReceiptItemInput(
          id: 'i1',
          name: 'Steak',
          amountMinor: 3000,
          assignedMemberIds: ['alice'],
        ),
        ReceiptItemInput(
          id: 'i2',
          name: 'Salad',
          amountMinor: 1000,
          assignedMemberIds: ['bob'],
        ),
      ];

      final proportional = ItemizedSplitCalculator.calculate(
        memberIds: members,
        items: items,
        taxMinor: 400,
        tipMinor: 800,
        splitExtrasProportionally: true,
      );

      expect(proportional.splits.map((s) => s.userId).toList(), const ['alice', 'bob']);
      expect(proportional.breakdownByMember['alice']!.taxMinor, 300);
      expect(proportional.breakdownByMember['alice']!.tipMinor, 600);
      expect(proportional.breakdownByMember['alice']!.totalMinor, 3900);
      expect(proportional.breakdownByMember['bob']!.taxMinor, 100);
      expect(proportional.breakdownByMember['bob']!.tipMinor, 200);
      expect(proportional.breakdownByMember['bob']!.totalMinor, 1300);
      expect(proportional.breakdownByMember['carol']!.totalMinor, 0);

      final equal = ItemizedSplitCalculator.calculate(
        memberIds: members,
        items: items,
        taxMinor: 400,
        tipMinor: 800,
        splitExtrasProportionally: false,
      );

      expect(equal.breakdownByMember['alice']!.taxMinor, 200);
      expect(equal.breakdownByMember['alice']!.tipMinor, 400);
      expect(equal.breakdownByMember['alice']!.totalMinor, 3600);
      expect(equal.breakdownByMember['bob']!.taxMinor, 200);
      expect(equal.breakdownByMember['bob']!.tipMinor, 400);
      expect(equal.breakdownByMember['bob']!.totalMinor, 1600);
      expect(equal.breakdownByMember['carol']!.totalMinor, 0);
    });

    test('uses BigInt Hamilton tie-breaking deterministically by memberIds order', () {
      // Equal weights (1000 each) and 1 minor unit tax/tip -> first member wins tie.
      final result = ItemizedSplitCalculator.calculate(
        memberIds: const ['bob', 'alice'],
        items: const [
          ReceiptItemInput(
            id: 'i1',
            name: 'Tea',
            amountMinor: 1000,
            assignedMemberIds: ['bob'],
          ),
          ReceiptItemInput(
            id: 'i2',
            name: 'Coffee',
            amountMinor: 1000,
            assignedMemberIds: ['alice'],
          ),
        ],
        taxMinor: 1,
        tipMinor: 1,
        splitExtrasProportionally: true,
      );

      expect(result.breakdownByMember['bob']!.taxMinor, 1);
      expect(result.breakdownByMember['bob']!.tipMinor, 1);
      expect(result.breakdownByMember['alice']!.taxMinor, 0);
      expect(result.breakdownByMember['alice']!.tipMinor, 0);
      expect(result.splits.fold<int>(0, (s, x) => s + x.owedMinor), 2002);
    });

    test('allocates discounts proportionally and caps-and-spills extreme equal discounts', () {
      // Proportional discount: 3:1 weights on 4000 subtotal with 400 discount.
      final propResult = ItemizedSplitCalculator.calculate(
        memberIds: const ['alice', 'bob'],
        items: const [
          ReceiptItemInput(
            id: 'i1',
            name: 'Entree',
            amountMinor: 3000,
            assignedMemberIds: ['alice'],
          ),
          ReceiptItemInput(
            id: 'i2',
            name: 'Drink',
            amountMinor: 1000,
            assignedMemberIds: ['bob'],
          ),
        ],
        discountMinor: 400,
        splitExtrasProportionally: true,
      );
      expect(propResult.grandTotalMinor, 3600);
      expect(propResult.breakdownByMember['alice']!.discountMinor, 300);
      expect(propResult.breakdownByMember['alice']!.totalMinor, 2700);
      expect(propResult.breakdownByMember['bob']!.discountMinor, 100);
      expect(propResult.breakdownByMember['bob']!.totalMinor, 900);

      // Extreme cap-and-spill across 3 members with equal extras/discounts:
      // Alice gross=50, Bob gross=200, Carol gross=1000, discount=900.
      // Round 1 proposes 300 each -> Alice capped at 50, Bob capped at 200,
      // remaining 650 spills onto Carol.
      final spillResult = ItemizedSplitCalculator.calculate(
        memberIds: const ['alice', 'bob', 'carol'],
        items: const [
          ReceiptItemInput(
            id: 'i1',
            name: 'Mint',
            amountMinor: 50,
            assignedMemberIds: ['alice'],
          ),
          ReceiptItemInput(
            id: 'i2',
            name: 'Fries',
            amountMinor: 200,
            assignedMemberIds: ['bob'],
          ),
          ReceiptItemInput(
            id: 'i3',
            name: 'Platter',
            amountMinor: 1000,
            assignedMemberIds: ['carol'],
          ),
        ],
        discountMinor: 900,
        splitExtrasProportionally: false,
      );

      expect(spillResult.grandTotalMinor, 350);
      expect(
        spillResult.splits.every((s) => s.owedMinor >= 0),
        isTrue,
      );
      expect(
        spillResult.splits.fold<int>(0, (sum, s) => sum + s.owedMinor),
        350,
      );
      expect(spillResult.breakdownByMember['alice']!.discountMinor, 50);
      expect(spillResult.breakdownByMember['alice']!.totalMinor, 0);
      expect(spillResult.breakdownByMember['bob']!.discountMinor, 200);
      expect(spillResult.breakdownByMember['bob']!.totalMinor, 0);
      expect(spillResult.breakdownByMember['carol']!.discountMinor, 650);
      expect(spillResult.breakdownByMember['carol']!.totalMinor, 350);
    });

    test('throws ArgumentError on invalid inputs', () {
      const validItem = ReceiptItemInput(
        id: 'i1',
        name: 'Burger',
        amountMinor: 1000,
        assignedMemberIds: ['alice'],
      );

      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const [],
          items: const [validItem],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice', '   '],
          items: const [validItem],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [
            ReceiptItemInput(
              id: 'i1',
              name: 'Unassigned',
              amountMinor: 500,
              assignedMemberIds: [],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [
            ReceiptItemInput(
              id: 'i1',
              name: '   ',
              amountMinor: 500,
              assignedMemberIds: ['alice'],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [
            ReceiptItemInput(
              id: 'i1',
              name: 'Zero',
              amountMinor: 0,
              assignedMemberIds: ['alice'],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [
            ReceiptItemInput(
              id: 'i1',
              name: 'Negative',
              amountMinor: -50,
              assignedMemberIds: ['alice'],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [
            ReceiptItemInput(
              id: 'i1',
              name: 'Mystery',
              amountMinor: 500,
              assignedMemberIds: ['unknown'],
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [validItem],
          taxMinor: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [validItem],
          tipMinor: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [validItem],
          discountMinor: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [validItem],
          discountMinor: 1000,
        ),
        throwsArgumentError,
      );
      expect(
        () => ItemizedSplitCalculator.calculate(
          memberIds: const ['alice'],
          items: const [validItem],
          discountMinor: 1500,
        ),
        throwsArgumentError,
      );
    });

    test('property check: 100 seeded scenarios preserve non-negative exact totals', () {
      final rng = Random(42);
      const currenciesByDigits = ['JPY', 'USD', 'KWD'];

      for (var scenario = 0; scenario < 100; scenario++) {
        final currency = currenciesByDigits[scenario % currenciesByDigits.length];
        final spec = CurrencySpec.of(currency);
        final scale = spec.minorDigits == 0 ? 1 : (spec.minorDigits == 2 ? 10 : 100);

        final memberCount = 1 + rng.nextInt(6);
        final memberIds = List<String>.generate(
          memberCount,
          (i) => 'user_$i',
        );

        final itemCount = 1 + rng.nextInt(10);
        final items = <ReceiptItemInput>[];
        var subtotal = 0;

        for (var j = 0; j < itemCount; j++) {
          final amountMinor = (1 + rng.nextInt(500)) * scale + rng.nextInt(17);
          subtotal += amountMinor;

          final shuffled = List<String>.from(memberIds)..shuffle(rng);
          final assigneeCount = 1 + rng.nextInt(memberCount);
          final assignees = shuffled.take(assigneeCount).toList();

          items.add(
            ReceiptItemInput(
              id: 's${scenario}_i$j',
              name: 'Item $j',
              amountMinor: amountMinor,
              assignedMemberIds: assignees,
            ),
          );
        }

        final taxMinor = rng.nextInt(300 * scale + 1);
        final tipMinor = rng.nextInt(300 * scale + 1);
        final gross = subtotal + taxMinor + tipMinor;

        // Mix 0 discounts, moderate discounts, and extreme near-total discounts.
        final int discountMinor;
        if (scenario % 5 == 0) {
          discountMinor = 0;
        } else if (scenario % 7 == 0 && gross > 1) {
          discountMinor = gross - 1;
        } else {
          discountMinor = gross > 1 ? rng.nextInt(gross) : 0;
        }

        final splitExtrasProportionally = rng.nextBool();

        final result = ItemizedSplitCalculator.calculate(
          memberIds: memberIds,
          items: items,
          taxMinor: taxMinor,
          tipMinor: tipMinor,
          discountMinor: discountMinor,
          splitExtrasProportionally: splitExtrasProportionally,
        );

        final expectedGrandTotal = gross - discountMinor;
        expect(
          result.itemsSubtotalMinor,
          subtotal,
          reason: 'Scenario $scenario ($currency) subtotal mismatch',
        );
        expect(
          result.grandTotalMinor,
          expectedGrandTotal,
          reason: 'Scenario $scenario ($currency) grand total mismatch',
        );
        expect(
          result.splits.every((s) => s.owedMinor >= 0),
          isTrue,
          reason: 'Scenario $scenario ($currency) produced negative split',
        );
        expect(
          result.breakdownByMember.values.every((b) => b.totalMinor >= 0),
          isTrue,
          reason: 'Scenario $scenario ($currency) produced negative breakdown',
        );
        expect(
          result.splits.fold<int>(0, (sum, s) => sum + s.owedMinor),
          result.grandTotalMinor,
          reason: 'Scenario $scenario ($currency) penny conservation failed',
        );
      }
    });

    test('round-trips toPayload -> JSON -> calculateFromPayload identically', () {
      const members = ['alice', 'bob', 'carol'];
      const items = [
        ReceiptItemInput(
          id: 'r1',
          name: 'Appetizer',
          amountMinor: 1250,
          assignedMemberIds: ['alice', 'bob'],
        ),
        ReceiptItemInput(
          id: 'r2',
          name: 'Main',
          amountMinor: 2400,
          assignedMemberIds: ['carol'],
        ),
      ];

      final direct = ItemizedSplitCalculator.calculate(
        memberIds: members,
        items: items,
        taxMinor: 365,
        tipMinor: 540,
        discountMinor: 200,
        splitExtrasProportionally: true,
      );

      final payload = ItemizedSplitCalculator.toPayload(
        items: items,
        taxMinor: 365,
        tipMinor: 540,
        discountMinor: 200,
        splitExtrasProportionally: true,
      );
      final decodedPayload = ItemizedReceiptPayload.fromJson(payload.toJson());
      final fromPayload = ItemizedSplitCalculator.calculateFromPayload(
        memberIds: members,
        payload: decodedPayload,
      );

      expect(fromPayload.grandTotalMinor, direct.grandTotalMinor);
      expect(fromPayload.itemsSubtotalMinor, direct.itemsSubtotalMinor);
      expect(fromPayload.splits.length, direct.splits.length);
      for (var i = 0; i < direct.splits.length; i++) {
        expect(fromPayload.splits[i].userId, direct.splits[i].userId);
        expect(fromPayload.splits[i].owedMinor, direct.splits[i].owedMinor);
      }
      expect(fromPayload.breakdownByMember, direct.breakdownByMember);
    });
  });
}
