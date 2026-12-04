import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../domain/payment_link_builder.dart';
import '../state/ledger_providers.dart';
import '../state/settings_provider.dart';
import 'display_name_helper.dart';

/// Flexible bottom sheet for recording a full or partial settlement between
/// two group members, with optional UPI deep-link launch and shareable summary.
class SettleUpSheet extends ConsumerStatefulWidget {
  const SettleUpSheet({
    super.key,
    required this.group,
    this.initialFromUserId,
    this.initialToUserId,
    this.initialAmountMinor,
    this.initialCurrency,
    this.launchPaymentUri,
    this.shareSettlementText,
  });

  final ExpenseGroup group;
  final String? initialFromUserId;
  final String? initialToUserId;
  final int? initialAmountMinor;
  final String? initialCurrency;
  final Future<bool> Function(Uri uri)? launchPaymentUri;
  final Future<void> Function(String text)? shareSettlementText;

  @override
  ConsumerState<SettleUpSheet> createState() => _SettleUpSheetState();
}

class _SettleUpSheetState extends ConsumerState<SettleUpSheet> {
  static const List<String> _methods = ['Cash', 'UPI', 'Bank', 'Other'];

  late final TextEditingController _amountController;
  final TextEditingController _noteController = TextEditingController();
  final TextEditingController _upiVpaController = TextEditingController();

  late String _fromUserId;
  late String _toUserId;
  late String _currency;
  String _method = 'Cash';
  late DateTime _selectedDate;
  String? _validationError;
  String? _upiError;
  bool _submitting = false;
  bool _launchingPayment = false;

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

    final activeUserId = ref.read(ledgerProvider).activeUserId;
    final savedHandle = ref.read(settingsProvider).paymentHandle.trim();
    if (_toUserId == activeUserId &&
        savedHandle.isNotEmpty &&
        PaymentLinkBuilder.isValidUpiVpa(savedHandle)) {
      _upiVpaController.text = savedHandle;
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _noteController.dispose();
    _upiVpaController.dispose();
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

  Money? _validateSettlementInputs() {
    setState(() {
      _validationError = null;
      _upiError = null;
    });

    if (widget.group.memberIds.length < 2) {
      setState(() {
        _validationError =
            'Add at least two members before recording a settlement.';
      });
      return null;
    }
    if (_fromUserId == _toUserId) {
      setState(() {
        _validationError = 'Payer and recipient must be different people.';
      });
      return null;
    }

    try {
      final money = Money.parseMajor(_amountController.text, _currency);
      if (money.minorUnits <= 0) {
        throw const FormatException('Amount must be greater than zero');
      }
      return money;
    } catch (e) {
      setState(() {
        _validationError = e is FormatException ? e.message : e.toString();
      });
      return null;
    }
  }

  Future<void> _persistSettlement({
    required int amountMinor,
    required String method,
  }) async {
    setState(() => _submitting = true);
    try {
      final noteText = _noteController.text.trim();
      await ref.read(ledgerProvider.notifier).settleUp(
            groupId: widget.group.id,
            fromUserId: _fromUserId,
            toUserId: _toUserId,
            amountMinor: amountMinor,
            currency: _currency,
            settledAtMillis: _selectedDate.toUtc().millisecondsSinceEpoch,
            method: method,
            note: noteText.isEmpty ? null : noteText,
          );

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _validationError = e is FormatException ? e.message : e.toString();
        });
      }
    }
  }

  Future<void> _submit() async {
    final money = _validateSettlementInputs();
    if (money == null) return;
    await _persistSettlement(amountMinor: money.minorUnits, method: _method);
  }

  Future<void> _payViaUpi() async {
    if (_launchingPayment || _submitting) return;
    final money = _validateSettlementInputs();
    if (money == null) return;

    final vpa = _upiVpaController.text.trim();
    if (!PaymentLinkBuilder.isValidUpiVpa(vpa)) {
      setState(() {
        _upiError = 'Enter a valid UPI ID (e.g., name@bank).';
      });
      return;
    }

    final state = ref.read(ledgerProvider);
    final recipientName = DisplayNameHelper.resolveFromState(_toUserId, state);
    final uri = PaymentLinkBuilder.buildUpiUri(
      vpa: vpa,
      recipientName: recipientName,
      amountMinor: money.minorUnits,
      currency: _currency,
      transactionNote: 'FairLedger: ${widget.group.name}',
    );

    setState(() => _launchingPayment = true);
    bool launched = false;
    try {
      final launcher = widget.launchPaymentUri ??
          (u) => launchUrl(u, mode: LaunchMode.externalApplication);
      launched = await launcher(uri);
    } catch (_) {
      launched = false;
    }

    if (!mounted) return;
    setState(() => _launchingPayment = false);

    if (!launched) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No UPI app found')),
      );
      return;
    }

    // Explicit confirm guard: never auto-save a Settlement after launching UPI.
    setState(() => _method = 'UPI');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm UPI Payment'),
        content: const Text(
          'Did your payment complete? Tap Confirm to record this settlement in FairLedger.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Mark as Paid in FairLedger'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await _persistSettlement(amountMinor: money.minorUnits, method: 'UPI');
    }
  }

  Future<void> _shareSummary() async {
    final money = _validateSettlementInputs();
    if (money == null) return;

    final state = ref.read(ledgerProvider);
    final recipientName = DisplayNameHelper.resolveFromState(_toUserId, state);
    final summary = PaymentLinkBuilder.buildSettlementShareSummary(
      groupName: widget.group.name,
      amountMinor: money.minorUnits,
      currency: _currency,
      recipientName: recipientName,
      methodLabel: _method,
    );

    try {
      final sharer = widget.shareSettlementText ??
          (text) async {
            await Share.share(text);
          };
      await sharer(summary);
    } catch (e) {
      if (mounted) {
        setState(() => _validationError = e.toString());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final members = widget.group.memberIds;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final isInr = _currency == 'INR';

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
              const SizedBox(height: 12),
              Card(
                color: Theme.of(context).colorScheme.surfaceContainerLowest,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (isInr) ...[
                        TextField(
                          controller: _upiVpaController,
                          onChanged: (_) {
                            if (_upiError != null) {
                              setState(() => _upiError = null);
                            }
                          },
                          decoration: InputDecoration(
                            labelText: 'Recipient UPI ID (optional)',
                            hintText: 'name@bank',
                            border: const OutlineInputBorder(),
                            errorText: _upiError,
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (isInr)
                            FilledButton.tonalIcon(
                              onPressed: (_submitting || _launchingPayment)
                                  ? null
                                  : _payViaUpi,
                              icon: const Icon(Icons.payments_outlined),
                              label: Text(
                                _launchingPayment
                                    ? 'Opening UPI...'
                                    : 'Pay via UPI',
                              ),
                            ),
                          OutlinedButton.icon(
                            onPressed: _submitting ? null : _shareSummary,
                            icon: const Icon(Icons.share_outlined),
                            label: const Text('Share Summary'),
                          ),
                        ],
                      ),
                    ],
                  ),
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
