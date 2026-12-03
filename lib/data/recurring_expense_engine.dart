import 'package:uuid/uuid.dart';

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'local_database.dart';

/// Deterministic UUID v5 namespace for recurring expense occurrences (ADR-007).
const String fairledgerRecurringNamespace =
    'b5e7a6d4-3c2f-4e1a-9b8d-7f6e5d4c3b2a';

/// Supported recurrence cadences for recurring expenses (FEAT-P2-05).
enum RecurrenceFrequency {
  weekly,
  biweekly,
  monthly,
  yearly,
}

/// Template payload serialized in `recurring_rules.template_json`.
class RecurringExpenseTemplate {
  const RecurringExpenseTemplate({
    required this.title,
    required this.amountMinor,
    required this.currency,
    required this.category,
    required this.splitMode,
    required this.payers,
    required this.splits,
    this.notes,
    this.fxBaseCurrency,
    this.fxQuoteCurrency,
    this.fxRateMicros,
    this.fxRateDate,
    this.itemizedPayload,
  });

  final String title;
  final int amountMinor;
  final String currency;
  final String category;
  final SplitMode splitMode;
  final List<ExpensePayer> payers;
  final List<ExpenseSplit> splits;
  final String? notes;
  final String? fxBaseCurrency;
  final String? fxQuoteCurrency;
  final int? fxRateMicros;
  final String? fxRateDate;
  final ItemizedReceiptPayload? itemizedPayload;

  RecurringExpenseTemplate copyWith({
    String? title,
    int? amountMinor,
    String? currency,
    String? category,
    SplitMode? splitMode,
    List<ExpensePayer>? payers,
    List<ExpenseSplit>? splits,
    String? notes,
    bool clearNotes = false,
    String? fxBaseCurrency,
    bool clearFxBaseCurrency = false,
    String? fxQuoteCurrency,
    bool clearFxQuoteCurrency = false,
    int? fxRateMicros,
    bool clearFxRateMicros = false,
    String? fxRateDate,
    bool clearFxRateDate = false,
    bool clearFxSnapshot = false,
    ItemizedReceiptPayload? itemizedPayload,
    bool clearItemizedPayload = false,
  }) {
    return RecurringExpenseTemplate(
      title: title ?? this.title,
      amountMinor: amountMinor ?? this.amountMinor,
      currency: currency ?? this.currency,
      category: category ?? this.category,
      splitMode: splitMode ?? this.splitMode,
      payers: payers ?? this.payers,
      splits: splits ?? this.splits,
      notes: clearNotes ? null : (notes ?? this.notes),
      fxBaseCurrency: (clearFxSnapshot || clearFxBaseCurrency)
          ? null
          : (fxBaseCurrency ?? this.fxBaseCurrency),
      fxQuoteCurrency: (clearFxSnapshot || clearFxQuoteCurrency)
          ? null
          : (fxQuoteCurrency ?? this.fxQuoteCurrency),
      fxRateMicros: (clearFxSnapshot || clearFxRateMicros)
          ? null
          : (fxRateMicros ?? this.fxRateMicros),
      fxRateDate: (clearFxSnapshot || clearFxRateDate)
          ? null
          : (fxRateDate ?? this.fxRateDate),
      itemizedPayload: clearItemizedPayload
          ? null
          : (itemizedPayload ?? this.itemizedPayload),
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        'amountMinor': amountMinor,
        'currency': currency,
        'category': category,
        'splitMode': splitMode.name,
        'payers': payers.map((p) => p.toJson()).toList(),
        'splits': splits.map((s) => s.toJson()).toList(),
        'notes': notes,
        'fxBaseCurrency': fxBaseCurrency,
        'fxQuoteCurrency': fxQuoteCurrency,
        'fxRateMicros': fxRateMicros,
        'fxRateDate': fxRateDate,
        'itemizedPayload': itemizedPayload?.toJson(),
      };

  factory RecurringExpenseTemplate.fromJson(Map<String, dynamic> json) {
    final rawItemized = json['itemizedPayload'];
    ItemizedReceiptPayload? parsedItemized;
    if (rawItemized is Map<String, dynamic>) {
      parsedItemized = ItemizedReceiptPayload.fromJson(rawItemized);
    } else if (rawItemized is Map) {
      parsedItemized = ItemizedReceiptPayload.fromJson(
        Map<String, dynamic>.from(rawItemized),
      );
    }

    return RecurringExpenseTemplate(
      title: json['title'] as String,
      amountMinor: json['amountMinor'] as int,
      currency: json['currency'] as String,
      category: (json['category'] as String?) ?? 'General',
      splitMode: SplitMode.values.byName(json['splitMode'] as String),
      payers: (json['payers'] as List<dynamic>)
          .map(
            (e) => ExpensePayer.fromJson(
              e is Map<String, dynamic> ? e : Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      splits: (json['splits'] as List<dynamic>)
          .map(
            (e) => ExpenseSplit.fromJson(
              e is Map<String, dynamic> ? e : Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      notes: json['notes'] as String?,
      fxBaseCurrency: json['fxBaseCurrency'] as String?,
      fxQuoteCurrency: json['fxQuoteCurrency'] as String?,
      fxRateMicros: json['fxRateMicros'] as int?,
      fxRateDate: json['fxRateDate'] as String?,
      itemizedPayload: parsedItemized,
    );
  }
}

/// Persisted recurring schedule rule (`recurring_rules` SQLite v3 table).
class RecurringRule {
  const RecurringRule({
    required this.id,
    required this.groupId,
    required this.ownerUserId,
    required this.frequency,
    required this.anchorDay,
    required this.nextDueMillis,
    this.endMillis,
    this.occurrenceIndex = 0,
    required this.template,
    this.isPaused = false,
    this.isDeleted = false,
    required this.hlcTimestamp,
  });

  final String id;
  final String groupId;
  final String ownerUserId;
  final RecurrenceFrequency frequency;
  final int anchorDay;
  final int nextDueMillis;
  final int? endMillis;
  final int occurrenceIndex;
  final RecurringExpenseTemplate template;
  final bool isPaused;
  final bool isDeleted;
  final String hlcTimestamp;

  RecurringRule copyWith({
    String? id,
    String? groupId,
    String? ownerUserId,
    RecurrenceFrequency? frequency,
    int? anchorDay,
    int? nextDueMillis,
    int? endMillis,
    bool clearEndMillis = false,
    int? occurrenceIndex,
    RecurringExpenseTemplate? template,
    bool? isPaused,
    bool? isDeleted,
    String? hlcTimestamp,
  }) {
    return RecurringRule(
      id: id ?? this.id,
      groupId: groupId ?? this.groupId,
      ownerUserId: ownerUserId ?? this.ownerUserId,
      frequency: frequency ?? this.frequency,
      anchorDay: anchorDay ?? this.anchorDay,
      nextDueMillis: nextDueMillis ?? this.nextDueMillis,
      endMillis: clearEndMillis ? null : (endMillis ?? this.endMillis),
      occurrenceIndex: occurrenceIndex ?? this.occurrenceIndex,
      template: template ?? this.template,
      isPaused: isPaused ?? this.isPaused,
      isDeleted: isDeleted ?? this.isDeleted,
      hlcTimestamp: hlcTimestamp ?? this.hlcTimestamp,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'groupId': groupId,
        'ownerUserId': ownerUserId,
        'frequency': frequency.name,
        'anchorDay': anchorDay,
        'nextDueMillis': nextDueMillis,
        'endMillis': endMillis,
        'occurrenceIndex': occurrenceIndex,
        'template': template.toJson(),
        'isPaused': isPaused,
        'isDeleted': isDeleted,
        'hlcTimestamp': hlcTimestamp,
      };

  factory RecurringRule.fromJson(Map<String, dynamic> json) {
    final rawTemplate = json['template'];
    final templateMap = rawTemplate is Map<String, dynamic>
        ? rawTemplate
        : Map<String, dynamic>.from(rawTemplate as Map);
    return RecurringRule(
      id: json['id'] as String,
      groupId: json['groupId'] as String,
      ownerUserId: json['ownerUserId'] as String,
      frequency: RecurrenceFrequency.values.byName(json['frequency'] as String),
      anchorDay: json['anchorDay'] as int,
      nextDueMillis: json['nextDueMillis'] as int,
      endMillis: json['endMillis'] as int?,
      occurrenceIndex: (json['occurrenceIndex'] as int?) ?? 0,
      template: RecurringExpenseTemplate.fromJson(templateMap),
      isPaused: (json['isPaused'] as bool?) ?? false,
      isDeleted: (json['isDeleted'] as bool?) ?? false,
      hlcTimestamp: json['hlcTimestamp'] as String,
    );
  }
}

/// Planned single due occurrence derived deterministically from a [RecurringRule].
class RecurringOccurrencePlan {
  const RecurringOccurrencePlan({
    required this.ruleId,
    required this.groupId,
    required this.occurrenceIndex,
    required this.dueMillis,
    required this.expenseId,
    required this.template,
  });

  final String ruleId;
  final String groupId;
  final int occurrenceIndex;
  final int dueMillis;
  final String expenseId;
  final RecurringExpenseTemplate template;

  /// Materializes this scheduled occurrence into a concrete [Expense].
  Expense toExpense({
    required String updatedBy,
    required String hlcTimestamp,
  }) {
    return Expense(
      id: expenseId,
      groupId: groupId,
      title: template.title.trim(),
      amountMinor: template.amountMinor,
      currency: template.currency.toUpperCase(),
      category: template.category,
      expenseDateMillis: dueMillis,
      splitMode: template.splitMode,
      payers: template.payers,
      splits: template.splits,
      updatedBy: updatedBy,
      hlcTimestamp: hlcTimestamp,
      notes: template.notes,
      fxBaseCurrency: template.fxBaseCurrency,
      fxQuoteCurrency: template.fxQuoteCurrency,
      fxRateMicros: template.fxRateMicros,
      fxRateDate: template.fxRateDate,
      itemizedPayload: template.itemizedPayload,
      recurringRuleId: ruleId,
    );
  }
}

/// Result of evaluating due occurrences for a [RecurringRule] up to `nowMillis`.
class RecurringDuePlan {
  const RecurringDuePlan({
    required this.occurrences,
    required this.nextDueMillis,
    required this.nextOccurrenceIndex,
    required this.shouldPause,
  });

  final List<RecurringOccurrencePlan> occurrences;
  final int nextDueMillis;
  final int nextOccurrenceIndex;
  final bool shouldPause;

  bool get hasChanges => occurrences.isNotEmpty || shouldPause;
}

/// Recurring schedule calculator & deterministic occurrence generator (ADR-007).
class RecurringExpenseEngine {
  RecurringExpenseEngine({
    required LocalDatabase localDb,
    Uuid? uuid,
  })  : _localDb = localDb,
        _uuid = uuid ?? const Uuid();

  static const int maxOccurrencesPerEvaluation = 1000;
  static const Uuid _defaultUuid = Uuid();

  final LocalDatabase _localDb;
  final Uuid _uuid;

  /// Exact number of calendar days in [month] (1..12) of [year].
  static int daysInMonth(int year, int month) {
    if (month < 1 || month > 12) {
      throw RangeError.range(month, 1, 12, 'month');
    }
    return DateTime.utc(year, month + 1, 0).day;
  }

  /// Deterministic occurrence expense ID (`UUID v5`) preventing multi-device duplicates.
  static String deterministicExpenseId(
    String ruleId,
    int occurrenceIndex, {
    Uuid? uuid,
  }) {
    return (uuid ?? _defaultUuid).v5(
      fairledgerRecurringNamespace,
      '$ruleId:$occurrenceIndex',
    );
  }

  /// Advances [currentDueMillis] by one [frequency] period using UTC calendar-clamped math.
  static int advanceDueMillis({
    required int currentDueMillis,
    required RecurrenceFrequency frequency,
    required int anchorDay,
  }) {
    final clampedAnchor = anchorDay.clamp(1, 31);
    final utc = DateTime.fromMillisecondsSinceEpoch(
      currentDueMillis,
      isUtc: true,
    );

    switch (frequency) {
      case RecurrenceFrequency.weekly:
        return DateTime.utc(
          utc.year,
          utc.month,
          utc.day + 7,
          utc.hour,
          utc.minute,
          utc.second,
          utc.millisecond,
        ).millisecondsSinceEpoch;
      case RecurrenceFrequency.biweekly:
        return DateTime.utc(
          utc.year,
          utc.month,
          utc.day + 14,
          utc.hour,
          utc.minute,
          utc.second,
          utc.millisecond,
        ).millisecondsSinceEpoch;
      case RecurrenceFrequency.monthly:
        var targetYear = utc.year;
        var targetMonth = utc.month + 1;
        if (targetMonth > 12) {
          targetYear += 1;
          targetMonth = 1;
        }
        final maxDay = daysInMonth(targetYear, targetMonth);
        final targetDay = clampedAnchor > maxDay ? maxDay : clampedAnchor;
        return DateTime.utc(
          targetYear,
          targetMonth,
          targetDay,
          utc.hour,
          utc.minute,
          utc.second,
          utc.millisecond,
        ).millisecondsSinceEpoch;
      case RecurrenceFrequency.yearly:
        final targetYear = utc.year + 1;
        final targetMonth = utc.month;
        final maxDay = daysInMonth(targetYear, targetMonth);
        final targetDay = clampedAnchor > maxDay ? maxDay : clampedAnchor;
        return DateTime.utc(
          targetYear,
          targetMonth,
          targetDay,
          utc.hour,
          utc.minute,
          utc.second,
          utc.millisecond,
        ).millisecondsSinceEpoch;
    }
  }

  /// Pure computation of all due occurrences for [rule] with `dueMillis <= nowMillis`.
  static RecurringDuePlan computeDueOccurrences(
    RecurringRule rule,
    int nowMillis, {
    Uuid? uuid,
    int maxOccurrences = maxOccurrencesPerEvaluation,
  }) {
    if (rule.isDeleted || rule.isPaused) {
      return RecurringDuePlan(
        occurrences: const [],
        nextDueMillis: rule.nextDueMillis,
        nextOccurrenceIndex: rule.occurrenceIndex,
        shouldPause: false,
      );
    }

    final endMillis = rule.endMillis;
    if (endMillis != null && rule.nextDueMillis > endMillis) {
      return RecurringDuePlan(
        occurrences: const [],
        nextDueMillis: rule.nextDueMillis,
        nextOccurrenceIndex: rule.occurrenceIndex,
        shouldPause: true,
      );
    }

    final due = <RecurringOccurrencePlan>[];
    var cursorDue = rule.nextDueMillis;
    var cursorIndex = rule.occurrenceIndex;

    while (cursorDue <= nowMillis && due.length < maxOccurrences) {
      if (endMillis != null && cursorDue > endMillis) {
        break;
      }
      due.add(
        RecurringOccurrencePlan(
          ruleId: rule.id,
          groupId: rule.groupId,
          occurrenceIndex: cursorIndex,
          dueMillis: cursorDue,
          expenseId: deterministicExpenseId(rule.id, cursorIndex, uuid: uuid),
          template: rule.template,
        ),
      );
      cursorIndex += 1;
      cursorDue = advanceDueMillis(
        currentDueMillis: cursorDue,
        frequency: rule.frequency,
        anchorDay: rule.anchorDay,
      );
    }

    final reachedEnd = endMillis != null && cursorDue > endMillis;
    return RecurringDuePlan(
      occurrences: due,
      nextDueMillis: cursorDue,
      nextOccurrenceIndex: cursorIndex,
      shouldPause: reachedEnd,
    );
  }

  /// Evaluates due active rules in SQLite and materializes concrete expenses
  /// transactionally with outbox ops (`schemaVersion: 2`).
  Future<List<Expense>> generateDueExpenses({
    required String activeUserId,
    int? nowMillis,
    bool ownerOnly = true,
    String? authorDisplayName,
    Future<String> Function(String nodeId)? nextHlc,
  }) async {
    final normalizedUser = activeUserId.trim().toLowerCase();
    final effectiveNow = nowMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final dueRules = await _localDb.getDueRecurringRules(
      effectiveNow,
      ownerUserId: ownerOnly ? normalizedUser : null,
    );
    if (dueRules.isEmpty) return const [];

    HlcTimestamp? fallbackClock;
    Future<String> allocateHlc(String nodeId) async {
      if (nextHlc != null) return nextHlc(nodeId);
      fallbackClock ??= await _localDb.getMaxHlcTimestamp();
      fallbackClock = HlcTimestamp.nextLocal(fallbackClock, nodeId);
      return fallbackClock.toString();
    }

    final generated = <Expense>[];
    for (final rule in dueRules) {
      final plan = computeDueOccurrences(rule, effectiveNow, uuid: _uuid);
      if (!plan.hasChanges) continue;

      final occurrenceExpenses = <Expense>[];
      for (final occ in plan.occurrences) {
        final hlc = await allocateHlc(normalizedUser);
        occurrenceExpenses.add(
          occ.toExpense(
            updatedBy: normalizedUser,
            hlcTimestamp: hlc,
          ),
        );
      }

      final updatedRuleHlc = await allocateHlc(normalizedUser);
      final updatedRule = rule.copyWith(
        nextDueMillis: plan.nextDueMillis,
        occurrenceIndex: plan.nextOccurrenceIndex,
        isPaused: rule.isPaused || plan.shouldPause,
        hlcTimestamp: updatedRuleHlc,
      );

      await _localDb.runInTransaction((txn) async {
        // Re-check latest rule inside transaction to avoid double advancement.
        final latestRule = await _localDb.getRecurringRuleById(
          rule.id,
          executor: txn,
        );
        if (latestRule == null ||
            latestRule.isDeleted ||
            latestRule.isPaused ||
            latestRule.nextDueMillis > effectiveNow ||
            latestRule.nextDueMillis != rule.nextDueMillis ||
            latestRule.occurrenceIndex != rule.occurrenceIndex) {
          return;
        }

        for (final exp in occurrenceExpenses) {
          final existing = await _localDb.getExpenseById(
            exp.id,
            executor: txn,
          );
          if (existing == null) {
            final inserted = await _localDb.upsertExpenseLww(
              exp,
              executor: txn,
            );
            if (inserted) {
              final op = SyncOperation(
                schemaVersion: SyncOperation.schemaVersionForExpense(exp),
                opId: _uuid.v4(),
                groupId: exp.groupId,
                authorId: normalizedUser,
                authorDisplayName: authorDisplayName,
                hlcTimestamp: exp.hlcTimestamp,
                type: SyncOpType.upsertExpense,
                payload: exp.toJson(),
              );
              await _localDb.enqueueOutbox(op, executor: txn);
              await _localDb.markOpApplied(
                op.opId,
                op.groupId,
                executor: txn,
              );
              generated.add(exp);
            }
          }
        }

        await _localDb.upsertRecurringRuleLww(updatedRule, executor: txn);
      });
    }

    return generated;
  }
}
