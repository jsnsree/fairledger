import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'display_name_helper.dart';
import 'receipt_viewer_screen.dart';

/// Bottom sheet showing full breakdown of an expense with Edit & Delete actions.
class ExpenseDetailSheet extends ConsumerWidget {
  const ExpenseDetailSheet({
    super.key,
    required this.group,
    required this.expense,
  });

  final ExpenseGroup group;
  final Expense expense;

  String _splitModeLabel(SplitMode mode) {
    switch (mode) {
      case SplitMode.equal:
        return 'Split equally';
      case SplitMode.exact:
        return 'Split by exact amounts';
      case SplitMode.percentage:
        return 'Split by percentages';
      case SplitMode.shares:
        return 'Split by shares';
      case SplitMode.adjustment:
        return 'Split with adjustments';
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    Expense target,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Expense?'),
        content: Text(
          'Delete "${target.title}"? This will update balances for all members.',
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

    await ref.read(ledgerProvider.notifier).deleteExpense(target);
    if (context.mounted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted "${target.title}"')),
      );
    }
  }

  void _openEdit(
    BuildContext context,
    ExpenseGroup liveGroup,
    Expense liveExpense,
  ) {
    final navigator = Navigator.of(context);
    navigator.pop();
    showModalBottomSheet<void>(
      context: navigator.context,
      isScrollControlled: true,
      builder: (_) => AddExpenseSheet(
        group: liveGroup,
        expenseToEdit: liveExpense,
      ),
    );
  }

  Widget? _buildFxSnapshotCard(BuildContext context, Expense liveExpense) {
    final rateMicros = liveExpense.fxRateMicros;
    final quoteCurrency = liveExpense.fxQuoteCurrency?.trim().toUpperCase();
    if (rateMicros == null ||
        rateMicros <= 0 ||
        quoteCurrency == null ||
        quoteCurrency.isEmpty) {
      return null;
    }

    final baseCurrency =
        (liveExpense.fxBaseCurrency?.trim().isNotEmpty ?? false)
            ? liveExpense.fxBaseCurrency!.trim().toUpperCase()
            : liveExpense.currency.trim().toUpperCase();
    final convertedMinor = Money.convertWithMicros(
      amountMinor: liveExpense.amountMinor,
      fromCurrency: baseCurrency,
      toCurrency: quoteCurrency,
      fxRateMicros: rateMicros,
    );
    final convertedFormatted = Money(
      minorUnits: convertedMinor,
      currency: quoteCurrency,
    ).format();
    final rateText = Money.formatFxRateMicros(rateMicros);
    final dateSuffix = (liveExpense.fxRateDate != null &&
            liveExpense.fxRateDate!.trim().isNotEmpty)
        ? ' (${liveExpense.fxRateDate!.trim()})'
        : '';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              Icons.currency_exchange,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Converted: $convertedFormatted',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '1 $baseCurrency = $rateText $quoteCurrency$dateSuffix',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecurringNoteCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.repeat, size: 18, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Generated automatically from recurring schedule',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItemizedSummaryCard(
    BuildContext context,
    LedgerState state,
    Expense liveExpense,
    ItemizedReceiptPayload payload,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final extras = <String>[
      if (payload.taxMinor > 0)
        'Tax ${Money(minorUnits: payload.taxMinor, currency: liveExpense.currency).format()}',
      if (payload.tipMinor > 0)
        'Tip ${Money(minorUnits: payload.tipMinor, currency: liveExpense.currency).format()}',
      if (payload.discountMinor > 0)
        'Discount -${Money(minorUnits: payload.discountMinor, currency: liveExpense.currency).format()}',
    ];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.list_alt_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Itemized Receipt (${payload.items.length} items)',
                    style: textTheme.titleSmall,
                  ),
                ),
                Text(
                  payload.splitExtrasProportionally ? 'Proportional' : 'Equal extras',
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (extras.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                extras.join(' • '),
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (payload.items.isNotEmpty) ...[
              const Divider(height: 14),
              for (final item in payload.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${item.name} (${item.assignedMemberIds.map((id) => DisplayNameHelper.resolveFromState(id, state)).join(', ')})',
                          style: textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        Money(
                          minorUnits: item.amountMinor,
                          currency: liveExpense.currency,
                        ).format(),
                        style: textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(ledgerProvider);
    final liveGroup = state.groups.firstWhere(
      (g) => g.id == group.id,
      orElse: () => group,
    );
    final liveExpense = state.expenses.firstWhere(
      (e) => e.id == expense.id,
      orElse: () => expense,
    );

    final formattedTotal = Money(
      minorUnits: liveExpense.amountMinor,
      currency: liveExpense.currency,
    ).format();
    final dateText = DateFormat.yMMMd().format(
      DateTime.fromMillisecondsSinceEpoch(liveExpense.expenseDateMillis)
          .toLocal(),
    );
    final categoryLabel = liveExpense.category.trim().isEmpty
        ? 'General'
        : liveExpense.category.trim();
    final fxCard = _buildFxSnapshotCard(context, liveExpense);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 22,
                    child: Text(DisplayNameHelper.initialOf(categoryLabel)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveExpense.title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$categoryLabel • $dateText • ${_splitModeLabel(liveExpense.splitMode)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  Text(
                    formattedTotal,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ],
              ),
              if (fxCard != null) ...[
                const SizedBox(height: 14),
                fxCard,
              ],
              if (liveExpense.recurringRuleId != null &&
                  liveExpense.recurringRuleId!.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                _buildRecurringNoteCard(context),
              ],
              if (liveExpense.itemizedPayload != null) ...[
                const SizedBox(height: 14),
                _buildItemizedSummaryCard(
                  context,
                  state,
                  liveExpense,
                  liveExpense.itemizedPayload!,
                ),
              ],
              if (liveExpense.hasReceipt) ...[
                const SizedBox(height: 14),
                _ExpenseReceiptCard(expense: liveExpense),
              ],
              if (liveExpense.notes != null &&
                  liveExpense.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.notes_outlined, size: 20),
                        const SizedBox(width: 8),
                        Expanded(child: Text(liveExpense.notes!.trim())),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'Paid by',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final payer in liveExpense.payers)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.payments_outlined, size: 20),
                  title: Text(
                    DisplayNameHelper.resolveFromState(payer.userId, state),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: payer.paidMinor,
                      currency: liveExpense.currency,
                    ).format(),
                  ),
                ),
              const Divider(height: 20),
              Text(
                'Split breakdown',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final split in liveExpense.splits)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person_outline, size: 20),
                  title: Text(
                    DisplayNameHelper.resolveFromState(split.userId, state),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: split.owedMinor,
                      currency: liveExpense.currency,
                    ).format(),
                  ),
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          _confirmDelete(context, ref, liveExpense),
                      icon: Icon(
                        Icons.delete_outline,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      label: Text(
                        'Delete',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () =>
                          _openEdit(context, liveGroup, liveExpense),
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Edit'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExpenseReceiptCard extends ConsumerStatefulWidget {
  const _ExpenseReceiptCard({required this.expense});

  final Expense expense;

  @override
  ConsumerState<_ExpenseReceiptCard> createState() =>
      _ExpenseReceiptCardState();
}

class _ExpenseReceiptCardState extends ConsumerState<_ExpenseReceiptCard> {
  String? _cachedPath;

  @override
  void initState() {
    super.initState();
    _lookupCachedThumbnail();
  }

  @override
  void didUpdateWidget(covariant _ExpenseReceiptCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expense.receiptLocalId != widget.expense.receiptLocalId ||
        oldWidget.expense.receiptDriveFileId !=
            widget.expense.receiptDriveFileId) {
      _cachedPath = null;
      _lookupCachedThumbnail();
    }
  }

  Future<void> _lookupCachedThumbnail() async {
    final service = ref.read(ledgerProvider.notifier).receiptService;
    final candidates = <String?>[
      widget.expense.receiptLocalId,
      widget.expense.receiptDriveFileId,
    ];
    for (final key in candidates) {
      final trimmed = key?.trim();
      if (trimmed == null || trimmed.isEmpty) continue;
      try {
        final path = await service.getCachedReceiptPath(trimmed);
        if (!mounted) return;
        if (path != null) {
          setState(() => _cachedPath = path);
          return;
        }
      } catch (_) {
        // Ignore cache lookup failure; viewer handles Drive download & retry.
      }
    }
  }

  void _openViewer() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiptViewerScreen(
          expense: widget.expense,
          initialLocalPath: _cachedPath,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isSyncedToDrive = widget.expense.receiptDriveFileId != null &&
        widget.expense.receiptDriveFileId!.trim().isNotEmpty;
    final statusText = isSyncedToDrive
        ? 'Stored in your Drive'
        : 'Pending upload — will sync when online';
    final hasLocalThumb =
        _cachedPath != null && File(_cachedPath!).existsSync();

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _openViewer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: hasLocalThumb
                    ? Image.file(
                        File(_cachedPath!),
                        width: 48,
                        height: 48,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 48,
                          height: 48,
                          color: scheme.surfaceContainerHighest,
                          child: const Icon(Icons.receipt_long),
                        ),
                      )
                    : Container(
                        width: 48,
                        height: 48,
                        color: scheme.surfaceContainerHighest,
                        child: const Icon(Icons.receipt_long),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Receipt',
                      style: textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusText,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: _openViewer,
                icon: const Icon(Icons.fullscreen, size: 18),
                label: const Text('View'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
