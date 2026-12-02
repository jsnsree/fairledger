import 'models.dart';

/// Deterministic integer-only split calculators guaranteeing:
///   sum(splits.owedMinor) == totalMinor
class SplitCalculator {
  const SplitCalculator._();

  /// Equal split across [participantIds], distributing remainder pennies
  /// deterministically in sorted userId order.
  static List<ExpenseSplit> splitEqual({
    required int totalMinor,
    required List<String> participantIds,
  }) {
    _validatePositiveParticipants(totalMinor, participantIds);
    final sorted = List<String>.from(participantIds)..sort();
    final n = sorted.length;
    final base = totalMinor ~/ n;
    final remainder = totalMinor % n;

    return [
      for (var i = 0; i < n; i++)
        ExpenseSplit(
          userId: sorted[i],
          owedMinor: base + (i < remainder ? 1 : 0),
          shareValue: 1.0,
        ),
    ];
  }

  /// Exact minor-unit amounts per participant; validates exact sum equality.
  static List<ExpenseSplit> splitExact({
    required int totalMinor,
    required Map<String, int> exactMinorByUser,
  }) {
    if (totalMinor <= 0) {
      throw ArgumentError('Total amount must be positive');
    }
    if (exactMinorByUser.isEmpty) {
      throw ArgumentError('At least one participant is required');
    }
    var sum = 0;
    for (final val in exactMinorByUser.values) {
      if (val < 0) {
        throw ArgumentError('Split amount cannot be negative');
      }
      sum += val;
    }
    if (sum != totalMinor) {
      throw ArgumentError(
        'Exact splits sum ($sum) does not equal total ($totalMinor)',
      );
    }
    final sortedIds = exactMinorByUser.keys.toList()..sort();
    return [
      for (final id in sortedIds)
        ExpenseSplit(
          userId: id,
          owedMinor: exactMinorByUser[id]!,
          shareValue: exactMinorByUser[id]!.toDouble(),
        ),
    ];
  }

  /// Percentage split (percentages must sum to 100.0 within 0.01 tolerance).
  static List<ExpenseSplit> splitPercentage({
    required int totalMinor,
    required Map<String, double> percentByUser,
  }) {
    if (totalMinor <= 0) {
      throw ArgumentError('Total amount must be positive');
    }
    if (percentByUser.isEmpty) {
      throw ArgumentError('At least one participant is required');
    }
    var totalPct = 0.0;
    for (final pct in percentByUser.values) {
      if (!pct.isFinite) {
        throw ArgumentError('Percentages must be finite');
      }
      if (pct < 0) {
        throw ArgumentError('Percentages cannot be negative');
      }
      totalPct += pct;
    }
    if ((totalPct - 100.0).abs() > 0.01) {
      throw ArgumentError('Percentages must sum to 100% (got $totalPct%)');
    }
    return _distributeByWeights(
      totalMinor: totalMinor,
      weightsByUser: percentByUser,
    );
  }

  /// Proportional shares split (e.g., Alice: 2 shares, Bob: 1 share).
  static List<ExpenseSplit> splitShares({
    required int totalMinor,
    required Map<String, double> sharesByUser,
  }) {
    if (totalMinor <= 0) {
      throw ArgumentError('Total amount must be positive');
    }
    if (sharesByUser.isEmpty) {
      throw ArgumentError('At least one participant is required');
    }
    var totalShares = 0.0;
    for (final s in sharesByUser.values) {
      if (!s.isFinite) {
        throw ArgumentError('Shares must be finite');
      }
      if (s < 0) {
        throw ArgumentError('Shares cannot be negative');
      }
      totalShares += s;
    }
    if (!totalShares.isFinite || totalShares <= 0) {
      throw ArgumentError('Total shares must be finite and positive');
    }
    return _distributeByWeights(
      totalMinor: totalMinor,
      weightsByUser: sharesByUser,
    );
  }

  /// Adjustment split: each participant has an extra signed adjustment in minor units
  /// (e.g., +500 cents for ordering dessert), and the remaining amount is split equally.
  static List<ExpenseSplit> splitAdjustment({
    required int totalMinor,
    required Map<String, int> adjustmentMinorByUser,
  }) {
    final participantIds = adjustmentMinorByUser.keys.toList()..sort();
    _validatePositiveParticipants(totalMinor, participantIds);
    final adjustmentSum =
        adjustmentMinorByUser.values.fold<int>(0, (a, b) => a + b);
    final remaining = totalMinor - adjustmentSum;
    if (remaining < 0) {
      throw ArgumentError('Adjustments ($adjustmentSum) exceed total ($totalMinor)');
    }

    final equalBaseById = remaining == 0
        ? <String, int>{for (final id in participantIds) id: 0}
        : <String, int>{
            for (final split in splitEqual(
              totalMinor: remaining,
              participantIds: participantIds,
            ))
              split.userId: split.owedMinor,
          };

    final result = <ExpenseSplit>[];
    for (final id in participantIds) {
      final adj = adjustmentMinorByUser[id]!;
      final owed = equalBaseById[id]! + adj;
      if (owed < 0) {
        throw ArgumentError(
          'Resulting owed amount for $id cannot be negative ($owed)',
        );
      }
      result.add(
        ExpenseSplit(
          userId: id,
          owedMinor: owed,
          shareValue: adj.toDouble(),
        ),
      );
    }
    return result;
  }

  /// Largest-remainder (Hamilton) method so weighted splits always sum to [totalMinor].
  static List<ExpenseSplit> _distributeByWeights({
    required int totalMinor,
    required Map<String, double> weightsByUser,
  }) {
    final sortedIds = weightsByUser.keys.toList()..sort();
    final totalWeight =
        weightsByUser.values.fold<double>(0.0, (a, b) => a + b);

    final floors = <String, int>{};
    final remainders = <MapEntry<String, double>>[];
    var allocated = 0;

    for (final id in sortedIds) {
      final exact = totalMinor * (weightsByUser[id]! / totalWeight);
      final floored = exact.floor();
      floors[id] = floored;
      allocated += floored;
      remainders.add(MapEntry(id, exact - floored));
    }

    var leftover = totalMinor - allocated;
    remainders.sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      return cmp != 0 ? cmp : a.key.compareTo(b.key);
    });

    for (var i = 0; i < leftover; i++) {
      final id = remainders[i].key;
      floors[id] = floors[id]! + 1;
    }

    return [
      for (final id in sortedIds)
        ExpenseSplit(
          userId: id,
          owedMinor: floors[id]!,
          shareValue: weightsByUser[id]!,
        ),
    ];
  }

  static void _validatePositiveParticipants(
    int totalMinor,
    List<String> participantIds,
  ) {
    if (totalMinor <= 0) {
      throw ArgumentError('Total amount must be positive');
    }
    if (participantIds.isEmpty) {
      throw ArgumentError('At least one participant is required');
    }
  }
}
