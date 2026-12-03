import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../data/recurring_expense_engine.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';

/// Formatting helpers for recurring expense schedules (`FEAT-P2-05`).
class RecurringScheduleHelper {
  const RecurringScheduleHelper._();

  static String frequencyLabel(RecurrenceFrequency frequency) {
    switch (frequency) {
      case RecurrenceFrequency.weekly:
        return 'Weekly';
      case RecurrenceFrequency.biweekly:
        return 'Every 2 Weeks';
      case RecurrenceFrequency.monthly:
        return 'Monthly';
      case RecurrenceFrequency.yearly:
        return 'Yearly';
    }
  }

  static String ordinal(int day) {
    final mod100 = day % 100;
    if (mod100 >= 11 && mod100 <= 13) {
      return '${day}th';
    }
    switch (day % 10) {
      case 1:
        return '${day}st';
      case 2:
        return '${day}nd';
      case 3:
        return '${day}rd';
      default:
        return '${day}th';
    }
  }

  static String describeSchedule(
    RecurrenceFrequency frequency, {
    int? anchorDay,
  }) {
    switch (frequency) {
      case RecurrenceFrequency.weekly:
        return 'Repeats Weekly';
      case RecurrenceFrequency.biweekly:
        return 'Repeats Every 2 Weeks';
      case RecurrenceFrequency.monthly:
        if (anchorDay != null) {
          return 'Repeats Monthly on the ${ordinal(anchorDay.clamp(1, 31))}';
        }
        return 'Repeats Monthly';
      case RecurrenceFrequency.yearly:
        return 'Repeats Yearly';
    }
  }

  static String formatUtcCalendarDate(int millis) {
    final utc = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    return DateFormat.yMMMd().format(DateTime(utc.year, utc.month, utc.day));
  }
}

/// Modal bottom sheet displaying and managing recurring schedules for a group.
class RecurringRulesSheet extends ConsumerWidget {
  const RecurringRulesSheet({
    super.key,
    required this.group,
  });

  final ExpenseGroup group;

  Future<void> _togglePaused(
    BuildContext context,
    WidgetRef ref,
    RecurringRule rule,
  ) async {
    final nextPaused = !rule.isPaused;
    try {
      await ref
          .read(ledgerProvider.notifier)
          .setRecurringRulePaused(rule, nextPaused);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              nextPaused
                  ? 'Paused "${rule.template.title}"'
                  : 'Resumed "${rule.template.title}"',
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update schedule: $e')),
        );
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    RecurringRule rule,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Recurring Schedule?'),
        content: Text(
          'Stop "${rule.template.title}"? Future bills will stop; past generated expenses stay intact.',
        ),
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

    try {
      await ref.read(ledgerProvider.notifier).deleteRecurringRule(rule);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Deleted recurring schedule "${rule.template.title}"'),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete schedule: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = ref.watch(groupRecurringRulesProvider(group.id));
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.repeat, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Recurring Schedules',
                          style: textTheme.titleLarge,
                        ),
                        Text(
                          group.name,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (rules.isEmpty)
              Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.event_repeat_outlined,
                      size: 40,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'No recurring schedules in this group.',
                      style: textTheme.titleSmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Choose a Repeat cadence when adding an expense to automate recurring bills.',
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  itemCount: rules.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final rule = rules[index];
                    final formattedAmount = Money(
                      minorUnits: rule.template.amountMinor,
                      currency: rule.template.currency,
                    ).format();
                    final scheduleLabel =
                        RecurringScheduleHelper.describeSchedule(
                      rule.frequency,
                      anchorDay: rule.anchorDay,
                    );
                    final nextDueText =
                        RecurringScheduleHelper.formatUtcCalendarDate(
                      rule.nextDueMillis,
                    );
                    final endText = rule.endMillis != null
                        ? 'Ends ${RecurringScheduleHelper.formatUtcCalendarDate(rule.endMillis!)}'
                        : 'Until paused';

                    return Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        rule.template.title,
                                        style: textTheme.titleMedium,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        scheduleLabel,
                                        style: textTheme.bodySmall?.copyWith(
                                          color: scheme.primary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      formattedAmount,
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (rule.isPaused) ...[
                                      const SizedBox(height: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.tertiaryContainer,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          'Paused',
                                          style: textTheme.labelSmall?.copyWith(
                                            color: scheme.onTertiaryContainer,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Next due: $nextDueText • $endText',
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () =>
                                      _togglePaused(context, ref, rule),
                                  icon: Icon(
                                    rule.isPaused
                                        ? Icons.play_arrow_outlined
                                        : Icons.pause_outlined,
                                    size: 18,
                                  ),
                                  label: Text(
                                    rule.isPaused ? 'Resume' : 'Pause',
                                  ),
                                ),
                                const SizedBox(width: 8),
                                TextButton.icon(
                                  onPressed: () =>
                                      _confirmDelete(context, ref, rule),
                                  icon: Icon(
                                    Icons.delete_outline,
                                    size: 18,
                                    color: scheme.error,
                                  ),
                                  label: Text(
                                    'Delete',
                                    style: TextStyle(color: scheme.error),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
