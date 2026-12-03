import 'models.dart';

/// Input line item for itemized receipt split calculation.
class ReceiptItemInput {
  const ReceiptItemInput({
    required this.id,
    required this.name,
    required this.amountMinor,
    required this.assignedMemberIds,
  });

  final String id;
  final String name;
  final int amountMinor;
  final List<String> assignedMemberIds;

  ReceiptItemInput copyWith({
    String? id,
    String? name,
    int? amountMinor,
    List<String>? assignedMemberIds,
  }) {
    return ReceiptItemInput(
      id: id ?? this.id,
      name: name ?? this.name,
      amountMinor: amountMinor ?? this.amountMinor,
      assignedMemberIds: assignedMemberIds ?? this.assignedMemberIds,
    );
  }

  /// Converts this input into a serializable [ItemizedReceiptLine].
  ItemizedReceiptLine toReceiptLine() => ItemizedReceiptLine(
        id: id,
        name: name.trim(),
        amountMinor: amountMinor,
        assignedMemberIds: List<String>.unmodifiable(assignedMemberIds),
      );

  /// Creates a [ReceiptItemInput] from a persisted [ItemizedReceiptLine].
  factory ReceiptItemInput.fromReceiptLine(ItemizedReceiptLine line) =>
      ReceiptItemInput(
        id: line.id,
        name: line.name,
        amountMinor: line.amountMinor,
        assignedMemberIds: List<String>.from(line.assignedMemberIds),
      );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ReceiptItemInput) return false;
    if (id != other.id ||
        name != other.name ||
        amountMinor != other.amountMinor ||
        assignedMemberIds.length != other.assignedMemberIds.length) {
      return false;
    }
    for (var i = 0; i < assignedMemberIds.length; i++) {
      if (assignedMemberIds[i] != other.assignedMemberIds[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        amountMinor,
        Object.hashAll(assignedMemberIds),
      );
}

/// Per-member breakdown of line items, tax, tip, discount, and net total.
class MemberItemizedBreakdown {
  const MemberItemizedBreakdown({
    required this.userId,
    required this.itemSubtotalMinor,
    required this.taxMinor,
    required this.tipMinor,
    required this.discountMinor,
    required this.totalMinor,
  });

  final String userId;
  final int itemSubtotalMinor;
  final int taxMinor;
  final int tipMinor;
  final int discountMinor;
  final int totalMinor;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MemberItemizedBreakdown &&
          userId == other.userId &&
          itemSubtotalMinor == other.itemSubtotalMinor &&
          taxMinor == other.taxMinor &&
          tipMinor == other.tipMinor &&
          discountMinor == other.discountMinor &&
          totalMinor == other.totalMinor;

  @override
  int get hashCode => Object.hash(
        userId,
        itemSubtotalMinor,
        taxMinor,
        tipMinor,
        discountMinor,
        totalMinor,
      );
}

/// Compiled output from [ItemizedSplitCalculator.calculate].
class ItemizedSplitResult {
  const ItemizedSplitResult({
    required this.grandTotalMinor,
    required this.itemsSubtotalMinor,
    required this.splits,
    required this.breakdownByMember,
    required this.payload,
  });

  final int grandTotalMinor;
  final int itemsSubtotalMinor;
  final List<ExpenseSplit> splits;
  final Map<String, MemberItemizedBreakdown> breakdownByMember;
  final ItemizedReceiptPayload payload;
}

/// Deterministic integer-only itemized receipt split calculator.
///
/// Guarantees:
/// - Every `split.owedMinor >= 0`
/// - `sum(splits.owedMinor) == grandTotalMinor`
/// - Deterministic tie-breaking by `memberIds` ordering using exact [BigInt]
///   Hamilton (largest-remainder) allocation.
class ItemizedSplitCalculator {
  const ItemizedSplitCalculator._();

  /// Converts a list of [ReceiptItemInput] and extras into an
  /// [ItemizedReceiptPayload] suitable for persistence on [Expense].
  static ItemizedReceiptPayload toPayload({
    required List<ReceiptItemInput> items,
    int taxMinor = 0,
    int tipMinor = 0,
    int discountMinor = 0,
    bool splitExtrasProportionally = true,
  }) {
    return ItemizedReceiptPayload(
      items: List<ItemizedReceiptLine>.unmodifiable(
        items.map((item) => item.toReceiptLine()),
      ),
      taxMinor: taxMinor,
      tipMinor: tipMinor,
      discountMinor: discountMinor,
      splitExtrasProportionally: splitExtrasProportionally,
    );
  }

  /// Extracts [ReceiptItemInput] items from a persisted [ItemizedReceiptPayload].
  static List<ReceiptItemInput> fromPayload(ItemizedReceiptPayload payload) {
    return payload.items
        .map(ReceiptItemInput.fromReceiptLine)
        .toList(growable: false);
  }

  /// Convenience wrapper that compiles splits directly from an
  /// [ItemizedReceiptPayload].
  static ItemizedSplitResult calculateFromPayload({
    required List<String> memberIds,
    required ItemizedReceiptPayload payload,
  }) {
    return calculate(
      memberIds: memberIds,
      items: fromPayload(payload),
      taxMinor: payload.taxMinor,
      tipMinor: payload.tipMinor,
      discountMinor: payload.discountMinor,
      splitExtrasProportionally: payload.splitExtrasProportionally,
    );
  }

  /// Compiles itemized line items, tax, tip, and discount into exact
  /// [ExpenseSplit] rows, per-member breakdowns, and a normalized
  /// [ItemizedReceiptPayload].
  static ItemizedSplitResult calculate({
    required List<String> memberIds,
    required List<ReceiptItemInput> items,
    int taxMinor = 0,
    int tipMinor = 0,
    int discountMinor = 0,
    bool splitExtrasProportionally = true,
  }) {
    final canonicalMembers = _normalizeMembers(memberIds);
    final memberOrderIndex = <String, int>{
      for (var i = 0; i < canonicalMembers.length; i++) canonicalMembers[i]: i,
    };

    if (items.isEmpty) {
      throw ArgumentError('At least one receipt item is required');
    }
    if (taxMinor < 0) {
      throw ArgumentError.value(taxMinor, 'taxMinor', 'Tax cannot be negative');
    }
    if (tipMinor < 0) {
      throw ArgumentError.value(tipMinor, 'tipMinor', 'Tip cannot be negative');
    }
    if (discountMinor < 0) {
      throw ArgumentError.value(
        discountMinor,
        'discountMinor',
        'Discount cannot be negative',
      );
    }

    final normalizedItems = <ReceiptItemInput>[];
    var itemsSubtotalMinor = 0;

    for (final item in items) {
      final trimmedName = item.name.trim();
      if (trimmedName.isEmpty) {
        throw ArgumentError('Item name cannot be empty');
      }
      if (item.amountMinor <= 0) {
        throw ArgumentError.value(
          item.amountMinor,
          'amountMinor',
          'Item "$trimmedName" amount must be positive',
        );
      }
      if (item.assignedMemberIds.isEmpty) {
        throw ArgumentError('Assign "$trimmedName" to at least one person');
      }

      final distinctAssignees = <String>{};
      for (final assigneeId in item.assignedMemberIds) {
        if (!memberOrderIndex.containsKey(assigneeId)) {
          throw ArgumentError(
            'Assigned member "$assigneeId" on "$trimmedName" is not in memberIds',
          );
        }
        distinctAssignees.add(assigneeId);
      }

      final orderedAssignees = distinctAssignees.toList()
        ..sort((a, b) => memberOrderIndex[a]!.compareTo(memberOrderIndex[b]!));

      normalizedItems.add(
        item.copyWith(
          name: trimmedName,
          assignedMemberIds: List<String>.unmodifiable(orderedAssignees),
        ),
      );
      itemsSubtotalMinor += item.amountMinor;
    }

    final grossTotalMinor = itemsSubtotalMinor + taxMinor + tipMinor;
    final grandTotalMinor = grossTotalMinor - discountMinor;
    if (grandTotalMinor <= 0) {
      throw ArgumentError(
        'Grand total ($grandTotalMinor) must be positive after discount',
      );
    }

    // 1. Line items: equal split among distinct assignees in memberIds order.
    final itemSubtotalByMember = <String, int>{
      for (final id in canonicalMembers) id: 0,
    };
    final activeSet = <String>{};

    for (final item in normalizedItems) {
      final assignees = item.assignedMemberIds;
      activeSet.addAll(assignees);
      final itemAlloc = _distributeEqually(
        amountMinor: item.amountMinor,
        orderedIds: assignees,
      );
      for (final entry in itemAlloc.entries) {
        itemSubtotalByMember[entry.key] =
            itemSubtotalByMember[entry.key]! + entry.value;
      }
    }

    final activeParticipants = [
      for (final id in canonicalMembers)
        if (activeSet.contains(id)) id,
    ];
    final positiveSubtotalMembers = [
      for (final id in canonicalMembers)
        if (itemSubtotalByMember[id]! > 0) id,
    ];

    // 2. Tax & Tip: proportional by item subtotal or equal across participants.
    final taxByMember = <String, int>{
      for (final id in canonicalMembers) id: 0,
    };
    final tipByMember = <String, int>{
      for (final id in canonicalMembers) id: 0,
    };

    if (splitExtrasProportionally) {
      final taxAlloc = _distributeProportionally(
        amountMinor: taxMinor,
        orderedIds: positiveSubtotalMembers,
        weightsById: itemSubtotalByMember,
      );
      final tipAlloc = _distributeProportionally(
        amountMinor: tipMinor,
        orderedIds: positiveSubtotalMembers,
        weightsById: itemSubtotalByMember,
      );
      for (final entry in taxAlloc.entries) {
        taxByMember[entry.key] = entry.value;
      }
      for (final entry in tipAlloc.entries) {
        tipByMember[entry.key] = entry.value;
      }
    } else {
      final equalTargets =
          activeParticipants.isNotEmpty ? activeParticipants : canonicalMembers;
      final taxAlloc = _distributeEqually(
        amountMinor: taxMinor,
        orderedIds: equalTargets,
      );
      final tipAlloc = _distributeEqually(
        amountMinor: tipMinor,
        orderedIds: equalTargets,
      );
      for (final entry in taxAlloc.entries) {
        taxByMember[entry.key] = entry.value;
      }
      for (final entry in tipAlloc.entries) {
        tipByMember[entry.key] = entry.value;
      }
    }

    // 3. Discount: allocate with cap-and-spill rebalancing so every owedMinor >= 0.
    final grossByMember = <String, int>{
      for (final id in canonicalMembers)
        id: itemSubtotalByMember[id]! + taxByMember[id]! + tipByMember[id]!,
    };
    final discountByMember = _allocateDiscount(
      discountMinor: discountMinor,
      orderedParticipants: activeParticipants,
      grossByMember: grossByMember,
      itemSubtotalByMember: itemSubtotalByMember,
      splitProportionally: splitExtrasProportionally,
    );

    // 4. Compile breakdowns, splits, and normalized payload.
    final breakdownByMember = <String, MemberItemizedBreakdown>{};
    for (final id in canonicalMembers) {
      final sub = itemSubtotalByMember[id]!;
      final tax = taxByMember[id]!;
      final tip = tipByMember[id]!;
      final discount = discountByMember[id]!;
      final total = sub + tax + tip - discount;
      breakdownByMember[id] = MemberItemizedBreakdown(
        userId: id,
        itemSubtotalMinor: sub,
        taxMinor: tax,
        tipMinor: tip,
        discountMinor: discount,
        totalMinor: total,
      );
    }

    final splits = <ExpenseSplit>[
      for (final id in activeParticipants)
        ExpenseSplit(
          userId: id,
          owedMinor: breakdownByMember[id]!.totalMinor,
          shareValue: breakdownByMember[id]!.totalMinor.toDouble(),
        ),
    ];

    final payload = toPayload(
      items: normalizedItems,
      taxMinor: taxMinor,
      tipMinor: tipMinor,
      discountMinor: discountMinor,
      splitExtrasProportionally: splitExtrasProportionally,
    );

    return ItemizedSplitResult(
      grandTotalMinor: grandTotalMinor,
      itemsSubtotalMinor: itemsSubtotalMinor,
      splits: List<ExpenseSplit>.unmodifiable(splits),
      breakdownByMember:
          Map<String, MemberItemizedBreakdown>.unmodifiable(breakdownByMember),
      payload: payload,
    );
  }

  static List<String> _normalizeMembers(List<String> memberIds) {
    if (memberIds.isEmpty) {
      throw ArgumentError('At least one member is required');
    }
    final seen = <String>{};
    final canonical = <String>[];
    for (final id in memberIds) {
      if (id.trim().isEmpty) {
        throw ArgumentError('Member ID cannot be empty');
      }
      if (seen.add(id)) {
        canonical.add(id);
      }
    }
    return canonical;
  }

  static Map<String, int> _distributeEqually({
    required int amountMinor,
    required List<String> orderedIds,
  }) {
    if (orderedIds.isEmpty) return const {};
    if (amountMinor == 0) {
      return {for (final id in orderedIds) id: 0};
    }
    final n = orderedIds.length;
    final base = amountMinor ~/ n;
    final remainder = amountMinor % n;
    return {
      for (var i = 0; i < n; i++)
        orderedIds[i]: base + (i < remainder ? 1 : 0),
    };
  }

  /// Exact [BigInt] Hamilton (largest-remainder) proportional distribution.
  /// Ties are broken deterministically by [orderedIds] index.
  static Map<String, int> _distributeProportionally({
    required int amountMinor,
    required List<String> orderedIds,
    required Map<String, int> weightsById,
  }) {
    if (orderedIds.isEmpty) return const {};
    if (amountMinor == 0) {
      return {for (final id in orderedIds) id: 0};
    }

    var totalWeight = BigInt.zero;
    for (final id in orderedIds) {
      totalWeight += BigInt.from(weightsById[id] ?? 0);
    }
    if (totalWeight <= BigInt.zero) {
      return _distributeEqually(
        amountMinor: amountMinor,
        orderedIds: orderedIds,
      );
    }

    final bigAmount = BigInt.from(amountMinor);
    final allocated = <String, int>{};
    final remainders = <_HamiltonRemainder>[];
    var allocatedSum = 0;

    for (var i = 0; i < orderedIds.length; i++) {
      final id = orderedIds[i];
      final weight = BigInt.from(weightsById[id] ?? 0);
      final numerator = bigAmount * weight;
      final floored = (numerator ~/ totalWeight).toInt();
      final remainder = numerator % totalWeight;
      allocated[id] = floored;
      allocatedSum += floored;
      remainders.add(_HamiltonRemainder(index: i, userId: id, remainder: remainder));
    }

    final leftover = amountMinor - allocatedSum;
    if (leftover > 0) {
      remainders.sort((a, b) {
        final cmp = b.remainder.compareTo(a.remainder);
        return cmp != 0 ? cmp : a.index.compareTo(b.index);
      });
      for (var i = 0; i < leftover; i++) {
        final id = remainders[i].userId;
        allocated[id] = allocated[id]! + 1;
      }
    }

    return allocated;
  }

  static Map<String, int> _allocateDiscount({
    required int discountMinor,
    required List<String> orderedParticipants,
    required Map<String, int> grossByMember,
    required Map<String, int> itemSubtotalByMember,
    required bool splitProportionally,
  }) {
    final discountByMember = <String, int>{
      for (final id in grossByMember.keys) id: 0,
    };
    if (discountMinor == 0) return discountByMember;

    var remainingDiscount = discountMinor;
    while (remainingDiscount > 0) {
      final eligible = <String>[
        for (final id in orderedParticipants)
          if (grossByMember[id]! - discountByMember[id]! > 0) id,
      ];
      if (eligible.isEmpty) {
        throw StateError('Discount exceeds total gross participant balances');
      }

      final Map<String, int> proposed;
      if (splitProportionally) {
        final hasPositiveSubtotal = eligible.any(
          (id) => itemSubtotalByMember[id]! > 0,
        );
        final weights = <String, int>{
          for (final id in eligible)
            id: hasPositiveSubtotal
                ? itemSubtotalByMember[id]!
                : (grossByMember[id]! - discountByMember[id]!),
        };
        proposed = _distributeProportionally(
          amountMinor: remainingDiscount,
          orderedIds: eligible,
          weightsById: weights,
        );
      } else {
        proposed = _distributeEqually(
          amountMinor: remainingDiscount,
          orderedIds: eligible,
        );
      }

      var appliedThisRound = 0;
      for (final id in eligible) {
        final capacity = grossByMember[id]! - discountByMember[id]!;
        final wanted = proposed[id]!;
        final delta = wanted <= capacity ? wanted : capacity;
        if (delta > 0) {
          discountByMember[id] = discountByMember[id]! + delta;
          appliedThisRound += delta;
        }
      }
      remainingDiscount -= appliedThisRound;
    }

    return discountByMember;
  }
}

class _HamiltonRemainder {
  const _HamiltonRemainder({
    required this.index,
    required this.userId,
    required this.remainder,
  });

  final int index;
  final String userId;
  final BigInt remainder;
}
