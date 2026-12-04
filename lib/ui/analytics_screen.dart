import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import '../state/settings_provider.dart';
import 'display_name_helper.dart';
import 'theme.dart';

/// Date range filters supported on [AnalyticsScreen].
enum AnalyticsDateRange {
  thisMonth,
  last3Months,
  thisYear,
  allTime,
}

extension AnalyticsDateRangeLabel on AnalyticsDateRange {
  String get label {
    switch (this) {
      case AnalyticsDateRange.thisMonth:
        return 'This Month';
      case AnalyticsDateRange.last3Months:
        return 'Last 3 Months';
      case AnalyticsDateRange.thisYear:
        return 'This Year';
      case AnalyticsDateRange.allTime:
        return 'All Time';
    }
  }

  int get trendMonthCount {
    switch (this) {
      case AnalyticsDateRange.thisMonth:
      case AnalyticsDateRange.last3Months:
        return 6;
      case AnalyticsDateRange.thisYear:
      case AnalyticsDateRange.allTime:
        return 12;
    }
  }
}

/// Aggregated spending total and percentage share for a single category.
class CategorySpending {
  const CategorySpending({
    required this.category,
    required this.amountMinor,
    required this.expenseCount,
    required this.shareFraction,
  });

  final String category;
  final int amountMinor;
  final int expenseCount;
  final double shareFraction;
}

/// Aggregated spending bucket for a single calendar month.
class MonthlySpendingBucket {
  const MonthlySpendingBucket({
    required this.year,
    required this.month,
    required this.label,
    required this.amountMinor,
    required this.expenseCount,
  });

  final int year;
  final int month;
  final String label;
  final int amountMinor;
  final int expenseCount;
}

/// Paid vs. owed spending summary for a single participant.
class MemberSpendingSummary {
  const MemberSpendingSummary({
    required this.userId,
    required this.paidMinor,
    required this.owedMinor,
  });

  final String userId;
  final int paidMinor;
  final int owedMinor;

  int get netMinor => paidMinor - owedMinor;
}

/// Pure, deterministic spending analytics aggregation (`FEAT-P2-06`).
///
/// Always excludes soft-deleted expenses (`isDeleted == true`) and never
/// includes `Settlement` debt repayments in spending totals.
class AnalyticsSummary {
  const AnalyticsSummary({
    required this.currency,
    required this.totalSpendMinor,
    required this.activeUserShareMinor,
    required this.expenseCount,
    required this.unconvertibleCount,
    required this.categories,
    required this.monthlyTrend,
    required this.memberSummaries,
  });

  final String currency;
  final int totalSpendMinor;
  final int activeUserShareMinor;
  final int expenseCount;
  final int unconvertibleCount;
  final List<CategorySpending> categories;
  final List<MonthlySpendingBucket> monthlyTrend;
  final List<MemberSpendingSummary> memberSummaries;

  /// Returns `true` if [timestampMillis] falls inside [range] relative to [now].
  static bool matchesDateRange(
    int timestampMillis,
    AnalyticsDateRange range, {
    DateTime? now,
  }) {
    if (range == AnalyticsDateRange.allTime) return true;
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMillis).toLocal();
    final refNow = (now ?? DateTime.now()).toLocal();

    switch (range) {
      case AnalyticsDateRange.thisMonth:
        return dt.year == refNow.year && dt.month == refNow.month;
      case AnalyticsDateRange.last3Months:
        final startOfWindow = DateTime(refNow.year, refNow.month - 2, 1);
        final endOfCurrentMonth = DateTime(refNow.year, refNow.month + 1, 1);
        return !dt.isBefore(startOfWindow) && dt.isBefore(endOfCurrentMonth);
      case AnalyticsDateRange.thisYear:
        return dt.year == refNow.year;
      case AnalyticsDateRange.allTime:
        return true;
    }
  }

  /// Collects sorted distinct currencies across non-deleted expenses in scope.
  static List<String> availableCurrencies({
    required List<Expense> expenses,
    String? groupId,
  }) {
    final codes = <String>{};
    for (final exp in expenses) {
      if (exp.isDeleted) continue;
      if (groupId != null && exp.groupId != groupId) continue;
      final normalized = exp.currency.trim().toUpperCase();
      if (normalized.isNotEmpty) {
        codes.add(normalized);
      }
    }
    final sorted = codes.toList()..sort();
    return sorted;
  }

  /// Computes category totals, 6–12 month trend buckets, and member summaries.
  static AnalyticsSummary compute({
    required List<Expense> expenses,
    required String activeUserId,
    String? groupId,
    String? targetCurrency,
    bool convertToTargetCurrency = false,
    AnalyticsDateRange dateRange = AnalyticsDateRange.allTime,
    DateTime? now,
  }) {
    final refNow = (now ?? DateTime.now()).toLocal();
    final normalizedActive = activeUserId.trim().toLowerCase();
    final resolvedCurrency =
        (targetCurrency == null || targetCurrency.trim().isEmpty)
            ? 'USD'
            : targetCurrency.trim().toUpperCase();

    var totalSpendMinor = 0;
    var activeUserShareMinor = 0;
    var expenseCount = 0;
    var unconvertibleCount = 0;

    final categoryTotals = <String, int>{};
    final categoryCounts = <String, int>{};
    final monthTotals = <(int, int), int>{};
    final monthCounts = <(int, int), int>{};
    final paidByMember = <String, int>{};
    final owedByMember = <String, int>{};

    for (final exp in expenses) {
      if (exp.isDeleted) continue;
      if (groupId != null && exp.groupId != groupId) continue;
      if (!matchesDateRange(exp.expenseDateMillis, dateRange, now: refNow)) {
        continue;
      }

      final expCurrency = exp.currency.trim().toUpperCase();
      final int effectiveAmount;
      final List<({String userId, int minor})> effectivePayers;
      final List<({String userId, int minor})> effectiveSplits;

      if (expCurrency == resolvedCurrency) {
        effectiveAmount = exp.amountMinor;
        effectivePayers = [
          for (final p in exp.payers)
            (userId: p.userId.trim().toLowerCase(), minor: p.paidMinor),
        ];
        effectiveSplits = [
          for (final s in exp.splits)
            (userId: s.userId.trim().toLowerCase(), minor: s.owedMinor),
        ];
      } else if (convertToTargetCurrency) {
        final rateMicros = exp.fxRateMicros;
        final base = exp.fxBaseCurrency?.trim().toUpperCase();
        final quote = exp.fxQuoteCurrency?.trim().toUpperCase();
        final hasMatchingSnapshot = rateMicros != null &&
            rateMicros > 0 &&
            quote == resolvedCurrency &&
            (base == null || base == expCurrency);
        if (!hasMatchingSnapshot) {
          unconvertibleCount += 1;
          continue;
        }

        final convertedTotal = Money.convertWithMicros(
          amountMinor: exp.amountMinor,
          fromCurrency: expCurrency,
          toCurrency: resolvedCurrency,
          fxRateMicros: rateMicros,
        );
        if (convertedTotal <= 0) {
          unconvertibleCount += 1;
          continue;
        }

        effectiveAmount = convertedTotal;
        final payerInputs = [
          for (final p in exp.payers)
            (userId: p.userId.trim().toLowerCase(), minor: p.paidMinor),
        ];
        final splitInputs = [
          for (final s in exp.splits)
            (userId: s.userId.trim().toLowerCase(), minor: s.owedMinor),
        ];
        final convertedPayers = _convertPartitionedAmounts(
          items: payerInputs,
          convertedTotal: convertedTotal,
          fromCurrency: expCurrency,
          toCurrency: resolvedCurrency,
          fxRateMicros: rateMicros,
        );
        final convertedSplits = _convertPartitionedAmounts(
          items: splitInputs,
          convertedTotal: convertedTotal,
          fromCurrency: expCurrency,
          toCurrency: resolvedCurrency,
          fxRateMicros: rateMicros,
        );
        effectivePayers = [
          for (var i = 0; i < payerInputs.length; i++)
            (userId: payerInputs[i].userId, minor: convertedPayers[i]),
        ];
        effectiveSplits = [
          for (var i = 0; i < splitInputs.length; i++)
            (userId: splitInputs[i].userId, minor: convertedSplits[i]),
        ];
      } else {
        continue;
      }

      totalSpendMinor += effectiveAmount;
      expenseCount += 1;

      final category =
          exp.category.trim().isEmpty ? 'General' : exp.category.trim();
      categoryTotals[category] =
          (categoryTotals[category] ?? 0) + effectiveAmount;
      categoryCounts[category] = (categoryCounts[category] ?? 0) + 1;

      final localDate =
          DateTime.fromMillisecondsSinceEpoch(exp.expenseDateMillis).toLocal();
      final monthKey = (localDate.year, localDate.month);
      monthTotals[monthKey] = (monthTotals[monthKey] ?? 0) + effectiveAmount;
      monthCounts[monthKey] = (monthCounts[monthKey] ?? 0) + 1;

      for (final p in effectivePayers) {
        if (p.userId.isEmpty) continue;
        paidByMember[p.userId] = (paidByMember[p.userId] ?? 0) + p.minor;
      }
      for (final s in effectiveSplits) {
        if (s.userId.isEmpty) continue;
        owedByMember[s.userId] = (owedByMember[s.userId] ?? 0) + s.minor;
        if (s.userId == normalizedActive) {
          activeUserShareMinor += s.minor;
        }
      }
    }

    final categories = categoryTotals.entries.map((entry) {
      final share =
          totalSpendMinor > 0 ? entry.value / totalSpendMinor : 0.0;
      return CategorySpending(
        category: entry.key,
        amountMinor: entry.value,
        expenseCount: categoryCounts[entry.key] ?? 0,
        shareFraction: share,
      );
    }).toList()
      ..sort((a, b) {
        final cmp = b.amountMinor.compareTo(a.amountMinor);
        if (cmp != 0) return cmp;
        return a.category.compareTo(b.category);
      });

    final monthCount = dateRange.trendMonthCount;
    final monthlyTrend = <MonthlySpendingBucket>[];
    for (var i = monthCount - 1; i >= 0; i--) {
      final bucketDate = DateTime(refNow.year, refNow.month - i, 1);
      final key = (bucketDate.year, bucketDate.month);
      monthlyTrend.add(
        MonthlySpendingBucket(
          year: bucketDate.year,
          month: bucketDate.month,
          label: DateFormat.MMM().format(bucketDate),
          amountMinor: monthTotals[key] ?? 0,
          expenseCount: monthCounts[key] ?? 0,
        ),
      );
    }

    final memberIds = <String>{...paidByMember.keys, ...owedByMember.keys};
    final memberSummaries = memberIds
        .map(
          (id) => MemberSpendingSummary(
            userId: id,
            paidMinor: paidByMember[id] ?? 0,
            owedMinor: owedByMember[id] ?? 0,
          ),
        )
        .toList()
      ..sort((a, b) {
        final paidCmp = b.paidMinor.compareTo(a.paidMinor);
        if (paidCmp != 0) return paidCmp;
        final owedCmp = b.owedMinor.compareTo(a.owedMinor);
        if (owedCmp != 0) return owedCmp;
        return a.userId.compareTo(b.userId);
      });

    return AnalyticsSummary(
      currency: resolvedCurrency,
      totalSpendMinor: totalSpendMinor,
      activeUserShareMinor: activeUserShareMinor,
      expenseCount: expenseCount,
      unconvertibleCount: unconvertibleCount,
      categories: categories,
      monthlyTrend: monthlyTrend,
      memberSummaries: memberSummaries,
    );
  }

  static List<int> _convertPartitionedAmounts({
    required List<({String userId, int minor})> items,
    required int convertedTotal,
    required String fromCurrency,
    required String toCurrency,
    required int fxRateMicros,
  }) {
    if (items.isEmpty) return const [];
    final results = [
      for (final item in items)
        Money.convertWithMicros(
          amountMinor: item.minor,
          fromCurrency: fromCurrency,
          toCurrency: toCurrency,
          fxRateMicros: fxRateMicros,
        ),
    ];

    var diff = convertedTotal - results.fold<int>(0, (sum, v) => sum + v);
    if (diff == 0) return results;

    final indices = List<int>.generate(items.length, (i) => i)
      ..sort((a, b) {
        final cmp = items[b].minor.compareTo(items[a].minor);
        if (cmp != 0) return cmp;
        return items[a].userId.compareTo(items[b].userId);
      });

    var guard = 0;
    while (diff != 0 && guard < items.length * 4) {
      var changed = false;
      for (final idx in indices) {
        if (diff == 0) break;
        if (diff > 0) {
          results[idx] += 1;
          diff -= 1;
          changed = true;
        } else if (results[idx] > 0) {
          results[idx] -= 1;
          diff += 1;
          changed = true;
        }
      }
      if (!changed) break;
      guard++;
    }
    return results;
  }
}

/// Interactive spending charts and category analytics screen (`FEAT-P2-06`).
class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({
    super.key,
    this.group,
  });

  final ExpenseGroup? group;

  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  AnalyticsDateRange _dateRange = AnalyticsDateRange.allTime;
  String? _selectedCurrency;
  bool _convertToBaseCurrency = false;
  int? _selectedCategoryIndex;

  static const Map<String, Color> _categoryColors = {
    'Food & Drink': Color(0xFF3F51B5),
    'Groceries': Color(0xFF00897B),
    'Travel': Color(0xFF0288D1),
    'Lodging': Color(0xFF8E24AA),
    'Utilities': Color(0xFFF57C00),
    'Entertainment': Color(0xFFD81B60),
    'General': Color(0xFF546E7A),
  };

  static const List<Color> _fallbackPalette = [
    Color(0xFF3F51B5),
    Color(0xFF00897B),
    Color(0xFF0288D1),
    Color(0xFF8E24AA),
    Color(0xFFF57C00),
    Color(0xFFD81B60),
    Color(0xFF43A047),
    Color(0xFF546E7A),
  ];

  Color _colorForCategory(String category, int index) {
    return _categoryColors[category] ??
        _fallbackPalette[index % _fallbackPalette.length];
  }

  String _formatCompactAxisAmount(double majorValue, CurrencySpec spec) {
    if (majorValue == 0) return '${spec.symbol}0';
    if (majorValue >= 1000) {
      final compact = majorValue / 1000;
      final decimals = compact >= 10 ? 0 : 1;
      return '${spec.symbol}${compact.toStringAsFixed(decimals)}k';
    }
    if (majorValue >= 10) {
      return '${spec.symbol}${majorValue.round()}';
    }
    return '${spec.symbol}${majorValue.toStringAsFixed(spec.minorDigits == 0 ? 0 : 1)}';
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final settings = ref.watch(settingsProvider);

    final liveGroup = widget.group == null
        ? null
        : state.groups.firstWhere(
            (g) => g.id == widget.group!.id,
            orElse: () => widget.group!,
          );

    final rawBaseCurrency =
        (liveGroup?.defaultCurrency ?? settings.defaultCurrency)
            .trim()
            .toUpperCase();
    final baseCurrency = rawBaseCurrency.isEmpty ? 'USD' : rawBaseCurrency;

    final currencies = AnalyticsSummary.availableCurrencies(
      expenses: state.expenses,
      groupId: liveGroup?.id,
    );

    final effectiveSelectedCurrency =
        (_selectedCurrency != null && currencies.contains(_selectedCurrency))
            ? _selectedCurrency!
            : (currencies.contains(baseCurrency)
                ? baseCurrency
                : (currencies.isNotEmpty ? currencies.first : baseCurrency));

    final hasOtherCurrencies = currencies.any((c) => c != baseCurrency);
    final convertEnabled = _convertToBaseCurrency && hasOtherCurrencies;
    final activeCurrency =
        convertEnabled ? baseCurrency : effectiveSelectedCurrency;

    final summary = AnalyticsSummary.compute(
      expenses: state.expenses,
      activeUserId: state.activeUserId,
      groupId: liveGroup?.id,
      targetCurrency: activeCurrency,
      convertToTargetCurrency: convertEnabled,
      dateRange: _dateRange,
    );

    final selectedCatIdx = (_selectedCategoryIndex != null &&
            _selectedCategoryIndex! >= 0 &&
            _selectedCategoryIndex! < summary.categories.length)
        ? _selectedCategoryIndex
        : null;

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          liveGroup != null ? '${liveGroup.name} Analytics' : 'Spending Insights',
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final range in AnalyticsDateRange.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(range.label),
                      selected: _dateRange == range,
                      onSelected: (_) {
                        setState(() {
                          _dateRange = range;
                          _selectedCategoryIndex = null;
                        });
                      },
                    ),
                  ),
              ],
            ),
          ),
          if (currencies.length > 1 || hasOtherCurrencies) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (hasOtherCurrencies)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text('Convert to $baseCurrency'),
                        selected: convertEnabled,
                        onSelected: (selected) {
                          setState(() {
                            _convertToBaseCurrency = selected;
                            _selectedCategoryIndex = null;
                          });
                        },
                      ),
                    ),
                  if (!convertEnabled)
                    for (final code in currencies)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(code),
                          selected: activeCurrency == code,
                          onSelected: (_) {
                            setState(() {
                              _selectedCurrency = code;
                              _selectedCategoryIndex = null;
                            });
                          },
                        ),
                      ),
                ],
              ),
            ),
          ],
          if (convertEnabled && summary.unconvertibleCount > 0) ...[
            const SizedBox(height: 8),
            Text(
              '${summary.unconvertibleCount} expense(s) without a locked $baseCurrency FX snapshot were excluded from converted totals.',
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (summary.expenseCount == 0)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.bar_chart_outlined,
                      size: 48,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No spending data matches the selected filter.',
                      textAlign: TextAlign.center,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Add an expense or adjust the date range or currency filter.',
                      textAlign: TextAlign.center,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            _SummaryHeaderCard(
              summary: summary,
              isGroupScope: liveGroup != null,
            ),
            const SizedBox(height: 12),
            _CategoryDonutCard(
              summary: summary,
              selectedIndex: selectedCatIdx,
              colorForCategory: _colorForCategory,
              onSelectIndex: (idx) {
                setState(() => _selectedCategoryIndex = idx);
              },
            ),
            const SizedBox(height: 12),
            _MonthlyTrendCard(
              summary: summary,
              formatAxisAmount: _formatCompactAxisAmount,
            ),
            const SizedBox(height: 12),
            _MemberSummaryCard(
              summary: summary,
              ledgerState: state,
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryHeaderCard extends StatelessWidget {
  const _SummaryHeaderCard({
    required this.summary,
    required this.isGroupScope,
  });

  final AnalyticsSummary summary;
  final bool isGroupScope;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final totalFormatted = Money(
      minorUnits: summary.totalSpendMinor,
      currency: summary.currency,
    ).format();
    final shareFormatted = Money(
      minorUnits: summary.activeUserShareMinor,
      currency: summary.currency,
    ).format();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Spending Insights (Free)',
              style: textTheme.labelMedium?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Total Spend',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        totalFormatted,
                        style: textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${summary.expenseCount} ${summary.expenseCount == 1 ? 'expense' : 'expenses'}'
                        '${isGroupScope ? ' in group' : ' across groups'}',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'Your Share',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        shareFormatted,
                        style: textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        summary.totalSpendMinor > 0
                            ? '${((summary.activeUserShareMinor / summary.totalSpendMinor) * 100).toStringAsFixed(1)}% of total'
                            : '0.0% of total',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryDonutCard extends StatelessWidget {
  const _CategoryDonutCard({
    required this.summary,
    required this.selectedIndex,
    required this.colorForCategory,
    required this.onSelectIndex,
  });

  final AnalyticsSummary summary;
  final int? selectedIndex;
  final Color Function(String category, int index) colorForCategory;
  final ValueChanged<int?> onSelectIndex;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final selectedCategory =
        selectedIndex != null ? summary.categories[selectedIndex!] : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Category Breakdown',
              style: textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 220,
              child: PieChart(
                PieChartData(
                  sectionsSpace: 2,
                  centerSpaceRadius: 48,
                  pieTouchData: PieTouchData(
                    touchCallback: (event, pieTouchResponse) {
                      if (event is! FlTapDownEvent && event is! FlTapUpEvent) {
                        return;
                      }
                      final touchedIndex =
                          pieTouchResponse?.touchedSection?.touchedSectionIndex;
                      if (touchedIndex == null ||
                          touchedIndex < 0 ||
                          touchedIndex >= summary.categories.length) {
                        if (event is FlTapUpEvent && selectedIndex != null) {
                          onSelectIndex(null);
                        }
                        return;
                      }
                      if (event is FlTapDownEvent &&
                          selectedIndex != touchedIndex) {
                        onSelectIndex(touchedIndex);
                      }
                    },
                  ),
                  sections: [
                    for (var i = 0; i < summary.categories.length; i++)
                      _buildSection(
                        cat: summary.categories[i],
                        index: i,
                        isSelected: selectedIndex == i,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (selectedCategory != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colorForCategory(
                    selectedCategory.category,
                    selectedIndex!,
                  ).withAlpha(30),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colorForCategory(
                      selectedCategory.category,
                      selectedIndex!,
                    ).withAlpha(120),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: colorForCategory(
                          selectedCategory.category,
                          selectedIndex!,
                        ),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        selectedCategory.category,
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${Money(minorUnits: selectedCategory.amountMinor, currency: summary.currency).format()} '
                      '(${(selectedCategory.shareFraction * 100).toStringAsFixed(1)}%)',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              )
            else
              Text(
                'Tap a slice or category below to see exact amount and share.',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 10),
            for (var i = 0; i < summary.categories.length; i++) ...[
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  onSelectIndex(selectedIndex == i ? null : i);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: colorForCategory(
                            summary.categories[i].category,
                            i,
                          ),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          summary.categories[i].category,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: selectedIndex == i
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                      Text(
                        Money(
                          minorUnits: summary.categories[i].amountMinor,
                          currency: summary.currency,
                        ).format(),
                        style: textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 52,
                        child: Text(
                          '${(summary.categories[i].shareFraction * 100).toStringAsFixed(1)}%',
                          textAlign: TextAlign.right,
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  PieChartSectionData _buildSection({
    required CategorySpending cat,
    required int index,
    required bool isSelected,
  }) {
    final pct = cat.shareFraction * 100;
    return PieChartSectionData(
      value: cat.amountMinor.toDouble(),
      color: colorForCategory(cat.category, index),
      radius: isSelected ? 64 : 54,
      title: pct >= 7 ? '${pct.toStringAsFixed(0)}%' : '',
      titleStyle: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.bold,
        fontSize: 12,
      ),
    );
  }
}

class _MonthlyTrendCard extends StatelessWidget {
  const _MonthlyTrendCard({
    required this.summary,
    required this.formatAxisAmount,
  });

  final AnalyticsSummary summary;
  final String Function(double majorValue, CurrencySpec spec) formatAxisAmount;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final spec = CurrencySpec.of(summary.currency);
    final trend = summary.monthlyTrend;

    final maxMinor = trend.fold<int>(
      0,
      (max, b) => b.amountMinor > max ? b.amountMinor : max,
    );
    final rawMaxMajor = maxMinor > 0 ? maxMinor / spec.minorFactor : 10.0;
    final chartMaxY = rawMaxMajor <= 0 ? 10.0 : rawMaxMajor * 1.2;
    final interval = (chartMaxY / 4).clamp(0.25, double.infinity);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Monthly Trend',
                  style: textTheme.titleMedium,
                ),
                Text(
                  'Last ${trend.length} months',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 220,
              child: BarChart(
                BarChartData(
                  minY: 0,
                  maxY: chartMaxY,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: interval,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: colorScheme.outlineVariant.withAlpha(140),
                      strokeWidth: 1,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 56,
                        interval: interval,
                        getTitlesWidget: (value, meta) {
                          if (value < 0) return const SizedBox.shrink();
                          return SideTitleWidget(
                            axisSide: meta.axisSide,
                            space: 6,
                            child: Text(
                              formatAxisAmount(value, spec),
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 11,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx < 0 || idx >= trend.length) {
                            return const SizedBox.shrink();
                          }
                          if (trend.length > 6 && idx.isOdd) {
                            return const SizedBox.shrink();
                          }
                          return SideTitleWidget(
                            axisSide: meta.axisSide,
                            space: 6,
                            child: Text(
                              trend[idx].label,
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 11,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barTouchData: BarTouchData(
                    enabled: true,
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) => colorScheme.inverseSurface,
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        if (groupIndex < 0 || groupIndex >= trend.length) {
                          return null;
                        }
                        final bucket = trend[groupIndex];
                        final amountLabel = Money(
                          minorUnits: bucket.amountMinor,
                          currency: summary.currency,
                        ).format();
                        return BarTooltipItem(
                          '${bucket.label} ${bucket.year}\n$amountLabel',
                          TextStyle(
                            color: colorScheme.onInverseSurface,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        );
                      },
                    ),
                  ),
                  barGroups: [
                    for (var i = 0; i < trend.length; i++)
                      BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: trend[i].amountMinor / spec.minorFactor,
                            width: trend.length > 6 ? 14 : 22,
                            color: colorScheme.primary,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemberSummaryCard extends StatelessWidget {
  const _MemberSummaryCard({
    required this.summary,
    required this.ledgerState,
  });

  final AnalyticsSummary summary;
  final LedgerState ledgerState;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Member Summary',
              style: textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Total paid vs. spending share (excluding settlements)',
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            for (final member in summary.memberSummaries)
              _buildMemberRow(context, member),
          ],
        ),
      ),
    );
  }

  Widget _buildMemberRow(BuildContext context, MemberSpendingSummary member) {
    final displayName =
        DisplayNameHelper.resolveFromState(member.userId, ledgerState);
    final paidLabel = Money(
      minorUnits: member.paidMinor,
      currency: summary.currency,
    ).format();
    final owedLabel = Money(
      minorUnits: member.owedMinor,
      currency: summary.currency,
    ).format();
    final netLabel = member.netMinor == 0
        ? 'Even'
        : Money(
            minorUnits: member.netMinor,
            currency: summary.currency,
          ).format(showSign: true);
    final netColor = member.netMinor > 0
        ? FairLedgerTheme.positiveColorFor(Theme.of(context).brightness)
        : (member.netMinor < 0
            ? FairLedgerTheme.negativeColorFor(Theme.of(context).brightness)
            : Theme.of(context).colorScheme.onSurfaceVariant);

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        child: Text(DisplayNameHelper.initialOf(displayName)),
      ),
      title: Text(displayName),
      subtitle: Text('Paid $paidLabel • Share $owedLabel'),
      trailing: Text(
        netLabel,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: netColor,
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }
}
