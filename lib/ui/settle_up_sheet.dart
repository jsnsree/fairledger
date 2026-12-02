import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'display_name_helper.dart';

/// Flexible bottom sheet for recording a full or partial settlement between
/// two group members.
class SettleUpSheet extends ConsumerStatefulWidget {
  const SettleUpSheet({
    super.key,
    required this.group,
    this.initialFromUserId,
    this.initialToUserId,
    this.initialAmountMinor,
    this.initialCurrency,
  });

  final ExpenseGroup group;
  final String? initialFromUserId;
  final String? initialToUserId;
  final int? initialAmountMinor;
  final String? initialCurrency;

  @override
  ConsumerState<SettleUpSheet> createState() => _SettleUpSheetState();
}

class _SettleUpSheetState extends ConsumerState<SettleUpSheet> {
  static const List<String> _methods = ['Cash', 'UPI', 'Bank', 'Other'];

  late final TextEditingController _amountController;
  final TextEditingController _noteController = TextEditingController();

  late String _fromUserId;
  late String _toUserId;
  late String _currency;
  String _method = 'Cash';
  late DateTime _selectedDate;
  String? _validationError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final members = widget.group.memberIds;
    _currency = (widget.initialCurrency ?? widget.group.defaultCurrency)
        .toUpperCase();

    if (members.isNotEmpty) {
      _fromUserId = widget.initialFromUserId != null &&
              members.contains(widget.initialFromUserId)
          ? widget.initialFromUserId!
          : members.first;
      _toUserId = widget.initialToUserId != null &&
              members.contains(widget.initialToUserId) &&
              widget.initialToUserId != _fromUserId
          ? widget.initialToUserId!
          : members.firstWhere(
              (m) => m != _fromUserId,
              orElse: () => members.first,
            );
    } else {
      _fromUserId = '';
      _toUserId = '';
    }

    final initialMinor = widget.initialAmountMinor;
    _amountController = TextEditingController(
      text: initialMinor != null && initialMinor > 0
          ? _formatMinorForInput(initialMinor, _currency)
          : '',
    );
    _selectedDate = DateTime.now();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  String _formatMinorForInput(int minorUnits, String currency) {
    final spec = CurrencySpec.of(currency);
    final whole = minorUnits ~/ spec.minorFactor;
    if (spec.minorDigits == 0) return '$whole';
    final frac =
        (minorUnits % spec.minorFactor).toString().padLeft(spec.minorDigits, '0');
    return '$whole.$frac';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDate = DateTime(picked.year, picked.month, picked.day, 12);
      });
    }
  }

  Future<void> _submit() async {
    setState(() => _validationError = null);

    if (widget.group.memberIds.length < 2) {
      setState(() {
        _validationError = 'Add at least two members before recording a settlement.';
      });
      return;
    }
    if (_fromUserId == _toUserId) {
      setState(() {
        _validationError = 'Payer and recipient must be different people.';
      });
      return;
    }

    try {
      final money = Money.parseMajor(_amountController.text, _currency);
      if (money.minorUnits <= 0) {
        throw const FormatException('Amount must be greater than zero');
      }

      setState(() => _submitting = true);
      final noteText = _noteController.text.trim();
      await ref.read(ledgerProvider.notifier).settleUp(
            groupId: widget.group.id,
            fromUserId: _fromUserId,
            toUserId: _toUserId,
            amountMinor: money.minorUnits,
            currency: _currency,
            settledAtMillis: _selectedDate.toUtc().millisecondsSinceEpoch,
            method: _method,
            note: noteText.isEmpty ? null : noteText,
          );

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _validationError = e is FormatException
              ? e.message
              : e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final members = widget.group.memberIds;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Record Settlement',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            if (members.length < 2)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Add at least 2 members to this group to record a settlement.',
                  ),
                ),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _fromUserId,
                      decoration: const InputDecoration(
                        labelText: 'Paid by',
                        border: OutlineInputBorder(),
                      ),
                      items: members
                          .map(
                            (m) => DropdownMenuItem(
                              value: m,
                              child: Text(
                                DisplayNameHelper.resolveFromState(m, state),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _fromUserId = v);
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Swap payer and recipient',
                    icon: const Icon(Icons.swap_horiz),
                    onPressed: () {
                      setState(() {
                        final tmp = _fromUserId;
                        _fromUserId = _toUserId;
                        _toUserId = tmp;
                      });
                    },
                  ),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _toUserId,
                      decoration: const InputDecoration(
                        labelText: 'Paid to',
                        border: OutlineInputBorder(),
                      ),
                      items: members
                          .map(
                            (m) => DropdownMenuItem(
                              value: m,
                              child: Text(
                                DisplayNameHelper.resolveFromState(m, state),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _toUserId = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _amountController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Amount ($_currency)',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _method,
                      decoration: const InputDecoration(
                        labelText: 'Method',
                        border: OutlineInputBorder(),
                      ),
                      items: _methods
                          .map(
                            (m) => DropdownMenuItem(value: m, child: Text(m)),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _method = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text(
                  'Date: ${DateFormat.yMMMd().format(_selectedDate)}',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noteController,
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(
                  labelText: 'Note (optional)',
                  hintText: 'e.g., Paid via bank transfer',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            if (_validationError != null) ...[
              const SizedBox(height: 10),
              Text(
                _validationError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed:
                  (_submitting || members.length < 2) ? null : _submit,
              icon: const Icon(Icons.check),
              label: Text(_submitting ? 'Saving...' : 'Save Settlement'),
            ),
          ],
        ),
      ),
    );
  }
}
