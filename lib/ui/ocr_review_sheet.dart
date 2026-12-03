import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../domain/money.dart';
import '../domain/receipt_ocr_parser.dart';

/// Confirmed OCR fields returned from [OcrReviewSheet] only when the user taps
/// `"Apply to Expense"`.
class OcrReviewResult {
  const OcrReviewResult({
    this.title,
    this.grandTotalMinor,
    this.receiptDate,
    this.lineItems = const [],
    this.taxMinor,
    this.tipMinor,
    this.subtotalMinor,
  });

  final String? title;
  final int? grandTotalMinor;
  final DateTime? receiptDate;
  final List<OcrLineItem> lineItems;
  final int? taxMinor;
  final int? tipMinor;
  final int? subtotalMinor;
}

/// Human-in-the-loop modal sheet for reviewing and editing on-device OCR fields
/// before applying them to [AddExpenseSheet].
class OcrReviewSheet extends StatefulWidget {
  const OcrReviewSheet({
    super.key,
    required this.draft,
    required this.currencyCode,
  });

  final OcrReceiptDraft draft;
  final String currencyCode;

  @override
  State<OcrReviewSheet> createState() => _OcrReviewSheetState();
}

class _OcrReviewSheetState extends State<OcrReviewSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _totalController;
  DateTime? _selectedDate;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(
      text: widget.draft.merchantTitle?.trim() ?? '',
    );
    _totalController = TextEditingController(
      text: widget.draft.grandTotalMinor != null &&
              widget.draft.grandTotalMinor! > 0
          ? _formatMajorForInput(
              widget.draft.grandTotalMinor!,
              widget.currencyCode,
            )
          : '',
    );
    _selectedDate = widget.draft.receiptDate;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _totalController.dispose();
    super.dispose();
  }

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

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDate = DateTime(picked.year, picked.month, picked.day, 12);
      });
    }
  }

  void _apply() {
    setState(() => _validationError = null);

    int? parsedTotalMinor;
    final rawTotal = _totalController.text.trim();
    if (rawTotal.isNotEmpty) {
      try {
        final money = Money.parseMajor(rawTotal, widget.currencyCode);
        if (money.minorUnits <= 0) {
          setState(() {
            _validationError = 'Grand total must be greater than zero.';
          });
          return;
        }
        parsedTotalMinor = money.minorUnits;
      } on FormatException catch (e) {
        setState(() => _validationError = e.message);
        return;
      }
    }

    final trimmedTitle = _titleController.text.trim();
    Navigator.of(context).pop(
      OcrReviewResult(
        title: trimmedTitle.isEmpty ? null : trimmedTitle,
        grandTotalMinor: parsedTotalMinor,
        receiptDate: _selectedDate,
        lineItems: widget.draft.lineItems,
        taxMinor: widget.draft.taxMinor,
        tipMinor: widget.draft.tipMinor,
        subtotalMinor: widget.draft.subtotalMinor,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final draft = widget.draft;
    final confidenceNote = draft.confidenceNote?.trim();
    final hasSummaryExtras = draft.subtotalMinor != null ||
        draft.taxMinor != null ||
        draft.tipMinor != null ||
        draft.lineItems.isNotEmpty;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.document_scanner_outlined,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Review Scanned Receipt',
                      style: textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 20,
                      color: scheme.onPrimaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No data leaves your phone for OCR.',
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (confidenceNote != null && confidenceNote.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 20,
                        color: scheme.onTertiaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          confidenceNote,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onTertiaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Merchant / Title',
                  hintText: 'Enter merchant or description',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _totalController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Grand Total (${widget.currencyCode})',
                  hintText: CurrencySpec.of(widget.currencyCode).minorDigits == 0
                      ? '0'
                      : '0.${'0' * CurrencySpec.of(widget.currencyCode).minorDigits}',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pickDate,
                      icon: const Icon(Icons.calendar_today_outlined),
                      label: Text(
                        _selectedDate != null
                            ? 'Date: ${DateFormat.yMMMd().format(_selectedDate!)}'
                            : 'Date: Not detected (Tap to set)',
                      ),
                    ),
                  ),
                  if (_selectedDate != null) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Clear detected date',
                      onPressed: () => setState(() => _selectedDate = null),
                      icon: const Icon(Icons.clear),
                    ),
                  ],
                ],
              ),
              if (hasSummaryExtras) ...[
                const SizedBox(height: 14),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Detected Details (Read-Only)',
                          style: textTheme.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        if (draft.subtotalMinor != null)
                          _SummaryRow(
                            label: 'Subtotal',
                            value: Money(
                              minorUnits: draft.subtotalMinor!,
                              currency: widget.currencyCode,
                            ).format(),
                          ),
                        if (draft.taxMinor != null)
                          _SummaryRow(
                            label: 'Tax',
                            value: Money(
                              minorUnits: draft.taxMinor!,
                              currency: widget.currencyCode,
                            ).format(),
                          ),
                        if (draft.tipMinor != null)
                          _SummaryRow(
                            label: 'Tip',
                            value: Money(
                              minorUnits: draft.tipMinor!,
                              currency: widget.currencyCode,
                            ).format(),
                          ),
                        if (draft.lineItems.isNotEmpty) ...[
                          if (draft.subtotalMinor != null ||
                              draft.taxMinor != null ||
                              draft.tipMinor != null)
                            const Divider(height: 16),
                          Text(
                            'Line Items (${draft.lineItems.length})',
                            style: textTheme.labelLarge,
                          ),
                          const SizedBox(height: 4),
                          for (final item in draft.lineItems)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.check_circle_outline,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      item.quantity > 1
                                          ? '${item.quantity}x ${item.name}'
                                          : item.name,
                                      style: textTheme.bodySmall,
                                    ),
                                  ),
                                  Text(
                                    Money(
                                      minorUnits: item.amountMinor,
                                      currency: widget.currencyCode,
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
                ),
              ],
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: TextStyle(color: scheme.error),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _apply,
                      icon: const Icon(Icons.check),
                      label: const Text('Apply to Expense'),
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

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          Text(
            value,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
