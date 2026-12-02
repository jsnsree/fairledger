import 'package:fairledger/domain/money.dart';
import 'package:fairledger/domain/split_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Money', () {
    test('parses and formats USD without floating point drift', () {
      final m = Money.parseMajor('19.99', 'USD');
      expect(m.minorUnits, 1999);
      expect(m.format(), r'$19.99');
    });

    test('supports zero-decimal currencies like JPY', () {
      final m = Money.parseMajor('1250', 'JPY');
      expect(m.minorUnits, 1250);
      expect(m.format(), '¥1,250');
    });
  });

  group('SplitCalculator', () {
    test('equal split allocates remainder pennies deterministically', () {
      final splits = SplitCalculator.splitEqual(
        totalMinor: 1000,
        participantIds: ['charlie', 'alice', 'bob'],
      );

      expect(splits.map((s) => s.userId).toList(), ['alice', 'bob', 'charlie']);
      expect(splits.map((s) => s.owedMinor).toList(), [334, 333, 333]);
      expect(splits.fold<int>(0, (sum, s) => sum + s.owedMinor), 1000);
    });

    test('exact split validates exact total match', () {
      final splits = SplitCalculator.splitExact(
        totalMinor: 5000,
        exactMinorByUser: {'alice': 3200, 'bob': 1800},
      );
      expect(splits.fold<int>(0, (sum, s) => sum + s.owedMinor), 5000);

      expect(
        () => SplitCalculator.splitExact(
          totalMinor: 5000,
          exactMinorByUser: {'alice': 3000, 'bob': 1800},
        ),
        throwsArgumentError,
      );
    });

    test('percentage split uses largest remainder to preserve total', () {
      final splits = SplitCalculator.splitPercentage(
        totalMinor: 100,
        percentByUser: {'a': 33.33, 'b': 33.33, 'c': 33.34},
      );
      expect(splits.fold<int>(0, (sum, s) => sum + s.owedMinor), 100);
    });

    test('shares split distributes proportionally', () {
      final splits = SplitCalculator.splitShares(
        totalMinor: 3000,
        sharesByUser: {'alice': 2, 'bob': 1},
      );
      expect(splits.firstWhere((s) => s.userId == 'alice').owedMinor, 2000);
      expect(splits.firstWhere((s) => s.userId == 'bob').owedMinor, 1000);
    });

    test('adjustment split adds item adjustment before equal remainder', () {
      final splits = SplitCalculator.splitAdjustment(
        totalMinor: 2500,
        adjustmentMinorByUser: {'alice': 500, 'bob': 0},
      );
      expect(splits.firstWhere((s) => s.userId == 'alice').owedMinor, 1500);
      expect(splits.firstWhere((s) => s.userId == 'bob').owedMinor, 1000);
    });

    test('rejects NaN and Infinity in splitPercentage', () {
      for (final bad in [
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          () => SplitCalculator.splitPercentage(
            totalMinor: 1000,
            percentByUser: {'alice': bad},
          ),
          throwsArgumentError,
          reason: 'Expected ArgumentError for single-user pct=$bad',
        );
        expect(
          () => SplitCalculator.splitPercentage(
            totalMinor: 1000,
            percentByUser: {'alice': 50.0, 'bob': bad},
          ),
          throwsArgumentError,
          reason: 'Expected ArgumentError for multi-user pct=$bad',
        );
      }
    });

    test('rejects NaN and Infinity in splitShares', () {
      for (final bad in [
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          () => SplitCalculator.splitShares(
            totalMinor: 1000,
            sharesByUser: {'alice': bad},
          ),
          throwsArgumentError,
          reason: 'Expected ArgumentError for single-user shares=$bad',
        );
        expect(
          () => SplitCalculator.splitShares(
            totalMinor: 1000,
            sharesByUser: {'alice': 2.0, 'bob': bad},
          ),
          throwsArgumentError,
          reason: 'Expected ArgumentError for multi-user shares=$bad',
        );
      }

      expect(
        () => SplitCalculator.splitShares(
          totalMinor: 1000,
          sharesByUser: {'alice': 0.0, 'bob': 0.0},
        ),
        throwsArgumentError,
      );
    });

    test('splitAdjustment handles remaining == 0 without throwing', () {
      final splits = SplitCalculator.splitAdjustment(
        totalMinor: 2500,
        adjustmentMinorByUser: {'alice': 1500, 'bob': 1000, 'charlie': 0},
      );

      expect(splits.fold<int>(0, (sum, s) => sum + s.owedMinor), 2500);
      expect(splits.firstWhere((s) => s.userId == 'alice').owedMinor, 1500);
      expect(splits.firstWhere((s) => s.userId == 'bob').owedMinor, 1000);
      expect(splits.firstWhere((s) => s.userId == 'charlie').owedMinor, 0);
    });

    test('splitAdjustment handles signed adjustments and rejects negative owed', () {
      final splits = SplitCalculator.splitAdjustment(
        totalMinor: 2000,
        adjustmentMinorByUser: {'alice': 500, 'bob': -200},
      );
      expect(splits.fold<int>(0, (sum, s) => sum + s.owedMinor), 2000);
      expect(splits.firstWhere((s) => s.userId == 'alice').owedMinor, 1350);
      expect(splits.firstWhere((s) => s.userId == 'bob').owedMinor, 650);

      expect(
        () => SplitCalculator.splitAdjustment(
          totalMinor: 1000,
          adjustmentMinorByUser: {'alice': 900, 'bob': 200},
        ),
        throwsArgumentError,
      );
      expect(
        () => SplitCalculator.splitAdjustment(
          totalMinor: 1000,
          adjustmentMinorByUser: {'alice': 900, 'bob': -500},
        ),
        throwsArgumentError,
      );
    });

    test('splitPercentage and splitEqual reject invalid totals and participants', () {
      expect(
        () => SplitCalculator.splitEqual(totalMinor: 0, participantIds: ['a']),
        throwsArgumentError,
      );
      expect(
        () => SplitCalculator.splitEqual(totalMinor: 100, participantIds: []),
        throwsArgumentError,
      );
      expect(
        () => SplitCalculator.splitPercentage(
          totalMinor: 1000,
          percentByUser: {'a': 60.0, 'b': 30.0},
        ),
        throwsArgumentError,
      );
      expect(
        () => SplitCalculator.splitPercentage(
          totalMinor: 1000,
          percentByUser: {'a': -10.0, 'b': 110.0},
        ),
        throwsArgumentError,
      );
    });
  });
}
