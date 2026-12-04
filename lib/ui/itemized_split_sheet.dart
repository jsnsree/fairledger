import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/itemized_split_calculator.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../domain/receipt_ocr_parser.dart';
import '../state/ledger_providers.dart';
import 'display_name_helper.dart';
import 'theme.dart';

class _ItemEntry {
  _ItemEntry({
    required this.id,
    String initialName = '',
    String initialAmount = '',
    Set<String>? assignedMemberIds,
  })  : nameController = TextEditingController(text: initialName),
        amountController = TextEditingController(text: initialAmount),
        assignedMemberIds = assignedMemberIds ?? <String>{};

  final String id;
  final TextEditingController nameController;
  final TextEditingController amountController;
  final Set<String> assignedMemberIds;

  void dispose() {
    nameController.dispose();
    amountController.dispose();
  }
}

/// Modal sheet for building or editing an itemized receipt split with
/// per-item member assignment and proportional/equal tax, tip, and discount.
class ItemizedSplitSheet extends ConsumerStatefulWidget {
  const ItemizedSplitSheet({
    super.key,
    required this.group,
    required this.currency,
    required this.memberIds,
    this.initialPayload,
    this.initialOcrItems = const [],
    this.initialTaxMinor,
    this.initialTipMinor,
  });

  final ExpenseGroup group;
  final String currency;
  final List<String> memberIds;
  final ItemizedReceiptPayload? initialPayload;
  final List<OcrLineItem> initialOcrItems;
  final int? initialTaxMinor;
  final int? initialTipMinor;

  @override
  ConsumerState<ItemizedSplitSheet> createState() => _ItemizedSplitSheetState();
}

class _ItemizedSplitSheetState extends ConsumerState<ItemizedSplitSheet> {
  final _taxController = TextEditingController();
  final _tipController = TextEditingController();
  final _discountController = TextEditingController();

  late final List<String> _memberIds;
  final List<_ItemEntry> _items = [];
  bool _splitExtrasProportionally = true;
  bool _submittedAttempted = false;
  int _itemSeq = 0;

  static const List<int> _tipPercents = [10, 15, 18, 20];

  @override
  void initState() {
    super.initState();
    final sourceMembers =
        widget.memberIds.isNotEmpty ? widget.memberIds : widget.group.memberIds;
    final seen = <String>{};
    _memberIds = [
      for (final m in sourceMembers)
        if (m.trim().isNotEmpty && seen.add(m)) m,
    ];

    final payload = widget.initialPayload;
    if (payload != null) {
      _splitExtrasProportionally = payload.splitExtrasProportionally;
      if (payload.taxMinor > 0) {
        _taxController.text =
            _formatMajorForInput(payload.taxMinor, widget.currency);
      }
      if (payload.tipMinor > 0) {
        _tipController.text =
            _formatMajorForInput(payload.tipMinor, widget.currency);
      }
      if (payload.discountMinor > 0) {
        _discountController.text =
            _formatMajorForInput(payload.discountMinor, widget.currency);
      }
      for (final line in payload.items) {
        _items.add(
          _ItemEntry(
            id: line.id.trim().isEmpty ? _nextItemId() : line.id,
            initialName: line.name,
            initialAmount: line.amountMinor > 0
                ? _formatMajorForInput(line.amountMinor, widget.currency)
                : '',
            assignedMemberIds: {
              for (final id in line.assignedMemberIds)
                if (_memberIds.contains(id)) id,
            },
          ),
        );
      }
    } else if (widget.initialOcrItems.isNotEmpty ||
        widget.initialTaxMinor != null ||
        widget.initialTipMinor != null) {
      if (widget.initialTaxMinor != null && widget.initialTaxMinor! > 0) {
        _taxController.text =
            _formatMajorForInput(widget.initialTaxMinor!, widget.currency);
      }
      if (widget.initialTipMinor != null && widget.initialTipMinor! > 0) {
        _tipController.text =
            _formatMajorForInput(widget.initialTipMinor!, widget.currency);
      }
      for (final ocrItem in widget.initialOcrItems) {
        final displayName = ocrItem.quantity > 1
            ? '${ocrItem.quantity}x ${ocrItem.name.trim()}'
            : ocrItem.name.trim();
        _items.add(
          _ItemEntry(
            id: _nextItemId(),
            initialName: displayName,
            initialAmount: ocrItem.amountMinor > 0
                ? _formatMajorForInput(ocrItem.amountMinor, widget.currency)
                : '',
          ),
        );
      }
    }

    if (_items.isEmpty) {
      _items.add(_ItemEntry(id: _nextItemId()));
    }
  }

  @override
  void dispose() {
    _taxController.dispose();
    _tipController.dispose();
    _discountController.dispose();
    for (final item in _items) {
      item.dispose();
    }
    super.dispose();
  }

  String _nextItemId() => 'item-${++_itemSeq}';

  String _formatMajorForInput(int minorUnits, String currencyCode) {
    final spec = CurrencySpec.of(currencyCode);
    final isNeg = minorUnits < 0;
    final absUnits = minorUnits.abs();
    final whole = absUnits ~/ spec.minorFactor;
    final prefix = isNeg ? '-' : '';
    if (spec.minorDigits == 0) {
      return '$prefix$whole';
    }
    final frac =
        (absUnits % spec.minorFactor).toString().padLeft(spec.minorDigits, '0');
    return '$prefix$whole.$frac';
  }

  void _addItem() {
    setState(() {
      _items.add(_ItemEntry(id: _nextItemId()));
    });
  }

  void _removeItem(int index) {
    if (index < 0 || index >= _items.length) return;
    setState(() {
      final removed = _items.removeAt(index);
      removed.dispose();
    });
  }

  void _assignAllItemsEqually() {
    setState(() {
      for (final item in _items) {
        item.assignedMemberIds
          ..clear()
          ..addAll(_memberIds);
      }
    });
  }

  void _applyTipPercent(int percent, int itemsSubtotalMinor) {
    if (itemsSubtotalMinor <= 0) return;
    final tipMinor = (itemsSubtotalMinor * percent + 50) ~/ 100;
    setState(() {
      _tipController.text = _formatMajorForInput(tipMinor, widget.currency);
    });
  }

  int? _tryParseOptionalNonNegativeMinor(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    try {
      final parsed = Money.parseMajor(trimmed, widget.currency).minorUnits;
      return parsed < 0 ? null : parsed;
    } on FormatException {
      return null;
    }
  }

  ({
    ItemizedSplitResult? result,
    String? error,
    int itemsSubtotalMinor,
    int taxMinor,
    int tipMinor,
    int discountMinor,
    bool hasUnassignedNamedItem,
  }) _evaluatePreview() {
    var runningSubtotal = 0;
    for (final entry in _items) {
      final rawAmount = entry.amountController.text.trim();
      if (rawAmount.isEmpty) continue;
      try {
        final minor = Money.parseMajor(rawAmount, widget.currency).minorUnits;
        if (minor > 0) {
          runningSubtotal += minor;
        }
      } on FormatException {
        // Handled below during full validation.
      }
    }

    final parsedTax = _tryParseOptionalNonNegativeMinor(_taxController.text);
    final parsedTip = _tryParseOptionalNonNegativeMinor(_tipController.text);
    final parsedDiscount =
        _tryParseOptionalNonNegativeMinor(_discountController.text);

    if (_memberIds.isEmpty) {
      return (
        result: null,
        error: 'At least one group member is required.',
        itemsSubtotalMinor: runningSubtotal,
        taxMinor: parsedTax ?? 0,
        tipMinor: parsedTip ?? 0,
        discountMinor: parsedDiscount ?? 0,
        hasUnassignedNamedItem: false,
      );
    }

    if (_items.isEmpty) {
      return (
        result: null,
        error: 'Add at least one line item.',
        itemsSubtotalMinor: 0,
        taxMinor: parsedTax ?? 0,
        tipMinor: parsedTip ?? 0,
        discountMinor: parsedDiscount ?? 0,
        hasUnassignedNamedItem: false,
      );
    }

    final inputs = <ReceiptItemInput>[];
    String? firstError;
    var hasUnassignedNamedItem = false;

    for (var i = 0; i < _items.length; i++) {
      final entry = _items[i];
      final trimmedName = entry.nameController.text.trim();
      final rawAmount = entry.amountController.text.trim();

      if (trimmedName.isEmpty) {
        firstError ??= 'Enter a name for item #${i + 1}.';
        continue;
      }

      int? amountMinor;
      if (rawAmount.isNotEmpty) {
        try {
          final parsed = Money.parseMajor(rawAmount, widget.currency).minorUnits;
          if (parsed > 0) {
            amountMinor = parsed;
          }
        } on FormatException catch (e) {
          firstError ??= 'Invalid amount for "$trimmedName": ${e.message}';
          continue;
        }
      }

      if (amountMinor == null) {
        firstError ??= 'Enter a positive amount for "$trimmedName".';
        continue;
      }

      if (entry.assignedMemberIds.isEmpty) {
        hasUnassignedNamedItem = true;
        firstError ??= "Assign '$trimmedName' to at least one person";
        continue;
      }

      final orderedAssignees = [
        for (final m in _memberIds)
          if (entry.assignedMemberIds.contains(m)) m,
      ];

      inputs.add(
        ReceiptItemInput(
          id: entry.id,
          name: trimmedName,
          amountMinor: amountMinor,
          assignedMemberIds: orderedAssignees,
        ),
      );
    }

    if (parsedTax == null) {
      firstError ??= 'Tax must be a valid non-negative amount.';
    }
    if (parsedTip == null) {
      firstError ??= 'Tip must be a valid non-negative amount.';
    }
    if (parsedDiscount == null) {
      firstError ??= 'Discount must be a valid non-negative amount.';
    }

    if (firstError != null) {
      return (
        result: null,
        error: firstError,
        itemsSubtotalMinor: runningSubtotal,
        taxMinor: parsedTax ?? 0,
        tipMinor: parsedTip ?? 0,
        discountMinor: parsedDiscount ?? 0,
        hasUnassignedNamedItem: hasUnassignedNamedItem,
      );
    }

    try {
      final result = ItemizedSplitCalculator.calculate(
        memberIds: _memberIds,
        items: inputs,
        taxMinor: parsedTax!,
        tipMinor: parsedTip!,
        discountMinor: parsedDiscount!,
        splitExtrasProportionally: _splitExtrasProportionally,
      );
      return (
        result: result,
        error: null,
        itemsSubtotalMinor: result.itemsSubtotalMinor,
        taxMinor: parsedTax,
        tipMinor: parsedTip,
        discountMinor: parsedDiscount,
        hasUnassignedNamedItem: false,
      );
    } on ArgumentError catch (e) {
      return (
        result: null,
        error: e.message?.toString() ?? e.toString(),
        itemsSubtotalMinor: runningSubtotal,
        taxMinor: parsedTax ?? 0,
        tipMinor: parsedTip ?? 0,
        discountMinor: parsedDiscount ?? 0,
        hasUnassignedNamedItem: false,
      );
    } on StateError catch (e) {
      return (
        result: null,
        error: e.message,
        itemsSubtotalMinor: runningSubtotal,
        taxMinor: parsedTax ?? 0,
        tipMinor: parsedTip ?? 0,
        discountMinor: parsedDiscount ?? 0,
        hasUnassignedNamedItem: false,
      );
    }
  }

  void _apply() {
    final preview = _evaluatePreview();
    if (preview.result == null) {
      setState(() => _submittedAttempted = true);
      return;
    }
    Navigator.of(context).pop(preview.result);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final preview = _evaluatePreview();
    final spec = CurrencySpec.of(widget.currency);
    final amountHint =
        spec.minorDigits == 0 ? '0' : '0.${'0' * spec.minorDigits}';

    final showErrorBanner = preview.error != null &&
        (_submittedAttempted || preview.hasUnassignedNamedItem);

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final availableHeight =
        (MediaQuery.sizeOf(context).height - bottomInset) * 0.92;
    final maxHeight = availableHeight < 280 ? 280.0 : availableHeight;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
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
                    Icon(Icons.list_alt_outlined, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Itemized Split',
                            style: textTheme.titleLarge,
                          ),
                          Text(
                            '${widget.group.name} • ${widget.currency}',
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
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Line Items (${_items.length})',
                              style: textTheme.titleSmall,
                            ),
                          ),
                          if (_items.isNotEmpty && _memberIds.isNotEmpty)
                            TextButton.icon(
                              onPressed: _assignAllItemsEqually,
                              icon: const Icon(Icons.group_outlined, size: 18),
                              label: const Text('Split all equally'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      for (var i = 0; i < _items.length; i++)
                        _buildItemCard(
                          context: context,
                          state: state,
                          index: i,
                          entry: _items[i],
                          amountHint: amountHint,
                        ),
                      OutlinedButton.icon(
                        onPressed: _addItem,
                        icon: const Icon(Icons.add),
                        label: const Text('Add Item'),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Tax, Tip & Discount',
                        style: textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _taxController,
                              onChanged: (_) => setState(() {}),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: InputDecoration(
                                labelText: 'Tax (${widget.currency})',
                                hintText: amountHint,
                                border: const OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _tipController,
                              onChanged: (_) => setState(() {}),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: InputDecoration(
                                labelText: 'Tip (${widget.currency})',
                                hintText: amountHint,
                                border: const OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'Quick tip:',
                            style: textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          for (final pct in _tipPercents)
                            ChoiceChip(
                              label: Text('$pct%'),
                              selected: preview.itemsSubtotalMinor > 0 &&
                                  preview.tipMinor ==
                                      (preview.itemsSubtotalMinor * pct + 50) ~/
                                          100 &&
                                  _tipController.text.trim().isNotEmpty,
                              onSelected: preview.itemsSubtotalMinor > 0
                                  ? (_) => _applyTipPercent(
                                        pct,
                                        preview.itemsSubtotalMinor,
                                      )
                                  : null,
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _discountController,
                        onChanged: (_) => setState(() {}),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Discount (${widget.currency}, optional)',
                          hintText: amountHint,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Split tax & tip proportionally'),
                        subtitle: Text(
                          _splitExtrasProportionally
                              ? 'Proportional tax & tip applied based on item subtotals'
                              : 'Tax, tip & discount split equally across participants',
                          style: textTheme.bodySmall,
                        ),
                        value: _splitExtrasProportionally,
                        onChanged: (val) =>
                            setState(() => _splitExtrasProportionally = val),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Container(
                color: scheme.surfaceContainerLow,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showErrorBanner) ...[
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: scheme.errorContainer,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          preview.error!,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (preview.result != null) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Grand Total',
                                style: textTheme.labelLarge,
                              ),
                              Text(
                                'Items ${Money(minorUnits: preview.result!.itemsSubtotalMinor, currency: widget.currency).format()}'
                                '${preview.taxMinor > 0 ? ' + Tax ${Money(minorUnits: preview.taxMinor, currency: widget.currency).format()}' : ''}'
                                '${preview.tipMinor > 0 ? ' + Tip ${Money(minorUnits: preview.tipMinor, currency: widget.currency).format()}' : ''}'
                                '${preview.discountMinor > 0 ? ' - Disc ${Money(minorUnits: preview.discountMinor, currency: widget.currency).format()}' : ''}',
                                style: textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            Money(
                              minorUnits: preview.result!.grandTotalMinor,
                              currency: widget.currency,
                            ).format(),
                            style: textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: FairLedgerTheme.positiveColorFor(
                                Theme.of(context).brightness,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 96),
                        child: SingleChildScrollView(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final split in preview.result!.splits)
                                _buildMemberBreakdownChip(
                                  context: context,
                                  state: state,
                                  breakdown: preview
                                      .result!.breakdownByMember[split.userId]!,
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    FilledButton.icon(
                      onPressed: _apply,
                      icon: const Icon(Icons.check),
                      label: const Text('Apply Itemized Split'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItemCard({
    required BuildContext context,
    required LedgerState state,
    required int index,
    required _ItemEntry entry,
    required String amountHint,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final allAssigned = _memberIds.isNotEmpty &&
        _memberIds.every(entry.assignedMemberIds.contains);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: entry.nameController,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: 'Item #${index + 1}',
                      hintText: 'e.g., Pasta',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: entry.amountController,
                    onChanged: (_) => setState(() {}),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Price (${widget.currency})',
                      hintText: amountHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Remove item',
                  onPressed: () => _removeItem(index),
                  icon: Icon(
                    Icons.delete_outline,
                    color: scheme.error,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                FilterChip(
                  label: const Text('All'),
                  selected: allAssigned,
                  onSelected: _memberIds.isEmpty
                      ? null
                      : (selected) {
                          setState(() {
                            if (selected) {
                              entry.assignedMemberIds.addAll(_memberIds);
                            } else {
                              entry.assignedMemberIds.clear();
                            }
                          });
                        },
                  visualDensity: VisualDensity.compact,
                ),
                for (final memberId in _memberIds)
                  FilterChip(
                    label: Text(
                      DisplayNameHelper.resolveFromState(memberId, state),
                    ),
                    selected: entry.assignedMemberIds.contains(memberId),
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          entry.assignedMemberIds.add(memberId);
                        } else {
                          entry.assignedMemberIds.remove(memberId);
                        }
                      });
                    },
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            if (entry.assignedMemberIds.isEmpty &&
                entry.nameController.text.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                "Assign '${entry.nameController.text.trim()}' to at least one person",
                style: textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMemberBreakdownChip({
    required BuildContext context,
    required LedgerState state,
    required MemberItemizedBreakdown breakdown,
  }) {
    final name = DisplayNameHelper.resolveFromState(breakdown.userId, state);
    final totalFmt = Money(
      minorUnits: breakdown.totalMinor,
      currency: widget.currency,
    ).format();
    final extrasMinor = breakdown.taxMinor + breakdown.tipMinor;
    final subFmt = Money(
      minorUnits: breakdown.itemSubtotalMinor,
      currency: widget.currency,
    ).format();
    final detailParts = <String>[
      if (extrasMinor > 0 || breakdown.discountMinor > 0) subFmt,
      if (extrasMinor > 0)
        '+${Money(minorUnits: extrasMinor, currency: widget.currency).format()}',
      if (breakdown.discountMinor > 0)
        '-${Money(minorUnits: breakdown.discountMinor, currency: widget.currency).format()}',
    ];
    final label = detailParts.isEmpty
        ? '$name: $totalFmt'
        : '$name: $totalFmt (${detailParts.join(' ')})';

    return Chip(
      label: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
      ),
      visualDensity: VisualDensity.compact,
    );
  }
}
