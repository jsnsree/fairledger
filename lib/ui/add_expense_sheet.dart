import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';
import '../domain/money.dart';
import '../domain/split_calculator.dart';
import '../state/ledger_providers.dart';
import 'display_name_helper.dart';
import 'theme.dart';

class AddExpenseSheet extends ConsumerStatefulWidget {
  const AddExpenseSheet({
    super.key,
    required this.group,
    this.expenseToEdit,
  });

  final ExpenseGroup group;
  final Expense? expenseToEdit;

  @override
  ConsumerState<AddExpenseSheet> createState() => _AddExpenseSheetState();
}

class _AddExpenseSheetState extends ConsumerState<AddExpenseSheet> {
  final _titleController = TextEditingController();
  final _amountController = TextEditingController();
  final _notesController = TextEditingController();
  final Map<String, TextEditingController> _memberControllers = {};
  final Map<String, TextEditingController> _payerControllers = {};

  late final List<String> _allMembers;
  late final Set<String> _includedMembers;
  late String _payerId;
  bool _multiplePayers = false;
  SplitMode _splitMode = SplitMode.equal;
  String _category = 'Food & Drink';
  late DateTime _selectedDate;
  String? _validationError;
  bool _submitting = false;

  static const _categories = [
    'Food & Drink',
    'Groceries',
    'Travel',
    'Lodging',
    'Utilities',
    'Entertainment',
    'General',
  ];

  bool get _isEditing => widget.expenseToEdit != null;

  String get _currency =>
      widget.expenseToEdit?.currency ?? widget.group.defaultCurrency;

  @override
  void initState() {
    super.initState();
    final edit = widget.expenseToEdit;

    final memberSet = <String>{...widget.group.memberIds};
    if (edit != null) {
      for (final p in edit.payers) {
        memberSet.add(p.userId);
      }
      for (final s in edit.splits) {
        memberSet.add(s.userId);
      }
    }
    _allMembers = memberSet.toList();

    for (final m in _allMembers) {
      _memberControllers[m] = TextEditingController();
      _payerControllers[m] = TextEditingController();
    }

    if (edit != null) {
      _titleController.text = edit.title;
      _amountController.text = _formatMoneyInput(
        Money(minorUnits: edit.amountMinor, currency: edit.currency),
      );
      _notesController.text = edit.notes ?? '';
      _category = edit.category.trim().isEmpty ? 'General' : edit.category;
      _splitMode = edit.splitMode;
      _selectedDate =
          DateTime.fromMillisecondsSinceEpoch(edit.expenseDateMillis).toLocal();
      _includedMembers = edit.splits.map((s) => s.userId).toSet();
      if (_includedMembers.isEmpty) {
        _includedMembers.addAll(_allMembers);
      }

      _multiplePayers = edit.payers.length > 1;
      _payerId = edit.payers.isNotEmpty
          ? edit.payers.first.userId
          : (_allMembers.isNotEmpty ? _allMembers.first : '');
      for (final p in edit.payers) {
        _payerControllers[p.userId]?.text = _formatMoneyInput(
          Money(minorUnits: p.paidMinor, currency: edit.currency),
        );
      }

      final splitByUser = {for (final s in edit.splits) s.userId: s};
      for (final m in _allMembers) {
        final split = splitByUser[m];
        if (split == null) {
          _memberControllers[m]!.text =
              _splitMode == SplitMode.shares ? '1' : '';
          continue;
        }
        switch (_splitMode) {
          case SplitMode.equal:
            _memberControllers[m]!.text = '';
            break;
          case SplitMode.exact:
            final minor = split.shareValue == 0 && split.owedMinor > 0
                ? split.owedMinor
                : split.shareValue.round();
            _memberControllers[m]!.text = _formatMoneyInput(
              Money(minorUnits: minor, currency: edit.currency),
            );
            break;
          case SplitMode.adjustment:
            _memberControllers[m]!.text = _formatMoneyInput(
              Money(minorUnits: split.shareValue.round(), currency: edit.currency),
            );
            break;
          case SplitMode.percentage:
          case SplitMode.shares:
            _memberControllers[m]!.text = _formatWeightInput(split.shareValue);
            break;
        }
      }
    } else {
      _payerId = _allMembers.isNotEmpty ? _allMembers.first : '';
      _includedMembers = _allMembers.toSet();
      _selectedDate = DateTime.now();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    _notesController.dispose();
    for (final c in _memberControllers.values) {
      c.dispose();
    }
    for (final c in _payerControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _formatMoneyInput(Money money) {
    final spec = money.spec;
    final isNeg = money.minorUnits < 0;
    final absUnits = money.minorUnits.abs();
    final whole = absUnits ~/ spec.minorFactor;
    final prefix = isNeg ? '-' : '';
    if (spec.minorDigits == 0) {
      return '$prefix$whole';
    }
    final frac =
        (absUnits % spec.minorFactor).toString().padLeft(spec.minorDigits, '0');
    return '$prefix$whole.$frac';
  }

  String _formatWeightInput(double value) {
    if (value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value.toString();
  }

  List<String> get _selectedMembers =>
      _allMembers.where(_includedMembers.contains).toList();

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

  void _onSplitModeChanged(SplitMode mode) {
    setState(() {
      _splitMode = mode;
      if (mode == SplitMode.shares) {
        for (final m in _selectedMembers) {
          if (_memberControllers[m]!.text.trim().isEmpty) {
            _memberControllers[m]!.text = '1';
          }
        }
      }
    });
  }

  ({String text, bool isError})? _buildLiveStatus() {
    if (_includedMembers.isEmpty) {
      return (
        text: 'Select at least one participant to split this expense.',
        isError: true,
      );
    }

    int? totalMinor;
    final amountText = _amountController.text.trim();
    if (amountText.isNotEmpty) {
      try {
        final parsed = Money.parseMajor(amountText, _currency);
        if (parsed.minorUnits > 0) {
          totalMinor = parsed.minorUnits;
        }
      } on FormatException {
        return (
          text: 'Enter a valid amount in $_currency.',
          isError: true,
        );
      }
    }

    if (totalMinor == null) return null;

    if (_multiplePayers) {
      var paidSum = 0;
      for (final m in _allMembers) {
        final raw = _payerControllers[m]!.text.trim();
        if (raw.isEmpty) continue;
        try {
          final mPaid = Money.parseMajor(raw, _currency).minorUnits;
          if (mPaid < 0) {
            return (text: 'Payer amounts cannot be negative.', isError: true);
          }
          paidSum += mPaid;
        } on FormatException {
          return (text: 'Invalid payer amount: "$raw"', isError: true);
        }
      }
      final diff = totalMinor - paidSum;
      if (diff != 0) {
        final diffFormatted = Money(
          minorUnits: diff.abs(),
          currency: _currency,
        ).format();
        return (
          text: diff > 0
              ? 'Payers remaining: $diffFormatted'
              : 'Payers overpaid by $diffFormatted',
          isError: true,
        );
      }
    }

    final participants = _selectedMembers;
    switch (_splitMode) {
      case SplitMode.equal:
        final perPerson = totalMinor ~/ participants.length;
        final formatted =
            Money(minorUnits: perPerson, currency: _currency).format();
        return (
          text:
              '~$formatted per person across ${participants.length} participant(s)',
          isError: false,
        );
      case SplitMode.exact:
        var sum = 0;
        for (final m in participants) {
          final raw = _memberControllers[m]!.text.trim();
          if (raw.isEmpty) continue;
          try {
            final v = Money.parseMajor(raw, _currency).minorUnits;
            if (v < 0) {
              return (text: 'Exact amounts cannot be negative.', isError: true);
            }
            sum += v;
          } on FormatException {
            return (text: 'Invalid exact amount: "$raw"', isError: true);
          }
        }
        final rem = totalMinor - sum;
        if (rem == 0) {
          return (text: 'Exact splits match total.', isError: false);
        }
        final remFormatted =
            Money(minorUnits: rem.abs(), currency: _currency).format();
        return (
          text: rem > 0
              ? 'Remaining to allocate: $remFormatted'
              : 'Allocated exceeds total by $remFormatted',
          isError: true,
        );
      case SplitMode.percentage:
        var pctSum = 0.0;
        for (final m in participants) {
          final raw = _memberControllers[m]!.text.trim();
          if (raw.isEmpty) continue;
          final parsed = double.tryParse(raw);
          if (parsed == null || !parsed.isFinite || parsed < 0) {
            return (text: 'Invalid percentage: "$raw"', isError: true);
          }
          pctSum += parsed;
        }
        final rem = 100.0 - pctSum;
        if (rem.abs() <= 0.01) {
          return (text: 'Percentages total 100%.', isError: false);
        }
        return (
          text: rem > 0
              ? '${rem.toStringAsFixed(2)}% remaining of 100%'
              : '${(-rem).toStringAsFixed(2)}% over 100%',
          isError: true,
        );
      case SplitMode.shares:
        var totalShares = 0.0;
        for (final m in participants) {
          final raw = _memberControllers[m]!.text.trim();
          final parsed = raw.isEmpty ? 1.0 : double.tryParse(raw);
          if (parsed == null || !parsed.isFinite || parsed < 0) {
            return (text: 'Invalid share weight: "$raw"', isError: true);
          }
          totalShares += parsed;
        }
        if (totalShares <= 0) {
          return (text: 'Total shares must be greater than 0.', isError: true);
        }
        return (
          text: 'Total shares: ${_formatWeightInput(totalShares)}',
          isError: false,
        );
      case SplitMode.adjustment:
        var adjSum = 0;
        for (final m in participants) {
          final raw = _memberControllers[m]!.text.trim();
          if (raw.isEmpty) continue;
          try {
            adjSum += Money.parseMajor(raw, _currency).minorUnits;
          } on FormatException {
            return (text: 'Invalid adjustment: "$raw"', isError: true);
          }
        }
        final rem = totalMinor - adjSum;
        if (rem < 0) {
          final over =
              Money(minorUnits: -rem, currency: _currency).format();
          return (
            text: 'Adjustments exceed total by $over',
            isError: true,
          );
        }
        final remFormatted =
            Money(minorUnits: rem, currency: _currency).format();
        return (
          text: 'Remaining $remFormatted split equally among ${participants.length}',
          isError: false,
        );
    }
  }

  List<ExpensePayer> _buildPayers(int totalMinor) {
    if (!_multiplePayers) {
      return [ExpensePayer(userId: _payerId, paidMinor: totalMinor)];
    }

    final payers = <ExpensePayer>[];
    var paidSum = 0;
    for (final m in _allMembers) {
      final raw = _payerControllers[m]!.text.trim();
      if (raw.isEmpty) continue;
      final minor = Money.parseMajor(raw, _currency).minorUnits;
      if (minor < 0) {
        throw const FormatException('Payer amounts cannot be negative');
      }
      if (minor > 0) {
        payers.add(ExpensePayer(userId: m, paidMinor: minor));
        paidSum += minor;
      }
    }
    if (payers.isEmpty || paidSum != totalMinor) {
      final totalFmt = Money(minorUnits: totalMinor, currency: _currency).format();
      final paidFmt = Money(minorUnits: paidSum, currency: _currency).format();
      throw FormatException('Payers sum ($paidFmt) must equal $totalFmt');
    }
    return payers;
  }

  Future<void> _submit() async {
    setState(() => _validationError = null);
    try {
      final title = _titleController.text.trim();
      if (title.isEmpty) {
        throw const FormatException('Please enter a description');
      }
      final money = Money.parseMajor(_amountController.text, _currency);
      if (money.minorUnits <= 0) {
        throw const FormatException('Amount must be greater than zero');
      }

      final members = _selectedMembers;
      if (members.isEmpty) {
        throw const FormatException('Select at least one participant');
      }

      final payers = _buildPayers(money.minorUnits);
      final List<ExpenseSplit> splits;

      switch (_splitMode) {
        case SplitMode.equal:
          splits = SplitCalculator.splitEqual(
            totalMinor: money.minorUnits,
            participantIds: members,
          );
          break;
        case SplitMode.exact:
          final exactMap = <String, int>{};
          for (final m in members) {
            final text = _memberControllers[m]!.text.trim();
            exactMap[m] = text.isEmpty
                ? 0
                : Money.parseMajor(text, _currency).minorUnits;
          }
          splits = SplitCalculator.splitExact(
            totalMinor: money.minorUnits,
            exactMinorByUser: exactMap,
          );
          break;
        case SplitMode.percentage:
          final pctMap = <String, double>{};
          for (final m in members) {
            final text = _memberControllers[m]!.text.trim();
            pctMap[m] = text.isEmpty ? 0.0 : double.parse(text);
          }
          splits = SplitCalculator.splitPercentage(
            totalMinor: money.minorUnits,
            percentByUser: pctMap,
          );
          break;
        case SplitMode.shares:
          final sharesMap = <String, double>{};
          for (final m in members) {
            final text = _memberControllers[m]!.text.trim();
            sharesMap[m] = text.isEmpty ? 1.0 : double.parse(text);
          }
          splits = SplitCalculator.splitShares(
            totalMinor: money.minorUnits,
            sharesByUser: sharesMap,
          );
          break;
        case SplitMode.adjustment:
          final adjMap = <String, int>{};
          for (final m in members) {
            final text = _memberControllers[m]!.text.trim();
            adjMap[m] = text.isEmpty
                ? 0
                : Money.parseMajor(text, _currency).minorUnits;
          }
          splits = SplitCalculator.splitAdjustment(
            totalMinor: money.minorUnits,
            adjustmentMinorByUser: adjMap,
          );
          break;
      }

      setState(() => _submitting = true);
      final trimmedNotes = _notesController.text.trim();
      final notesValue = trimmedNotes.isEmpty ? null : trimmedNotes;
      final dateMillis = _selectedDate.toUtc().millisecondsSinceEpoch;

      if (_isEditing) {
        await ref.read(ledgerProvider.notifier).updateExpense(
              widget.expenseToEdit!.copyWith(
                title: title,
                amountMinor: money.minorUnits,
                currency: _currency,
                category: _category,
                expenseDateMillis: dateMillis,
                splitMode: _splitMode,
                payers: payers,
                splits: splits,
                notes: notesValue,
                clearNotes: notesValue == null,
              ),
            );
      } else {
        await ref.read(ledgerProvider.notifier).addExpense(
              groupId: widget.group.id,
              title: title,
              amountMinor: money.minorUnits,
              currency: _currency,
              category: _category,
              splitMode: _splitMode,
              payers: payers,
              splits: splits,
              expenseDateMillis: dateMillis,
              notes: notesValue,
            );
      }

      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _validationError =
              e is FormatException ? e.message : e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final categoryItems = _categories.contains(_category)
        ? _categories
        : [..._categories, _category];
    final liveStatus = _buildLiveStatus();

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _isEditing
                  ? 'Edit Expense — ${widget.group.name}'
                  : 'Add Expense — ${widget.group.name}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'e.g., Dinner, Groceries, Taxi',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _amountController,
                    onChanged: (_) => setState(() {}),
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
                    value: _category,
                    decoration: const InputDecoration(
                      labelText: 'Category',
                      border: OutlineInputBorder(),
                    ),
                    items: categoryItems
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _category = v);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_today_outlined),
              label: Text(
                'Date: ${DateFormat.yMMMd().format(_selectedDate)}',
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Multiple people paid'),
              value: _multiplePayers,
              onChanged: (val) => setState(() => _multiplePayers = val),
            ),
            if (!_multiplePayers)
              DropdownButtonFormField<String>(
                value: _payerId,
                decoration: const InputDecoration(
                  labelText: 'Paid by',
                  border: OutlineInputBorder(),
                ),
                items: _allMembers
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(DisplayNameHelper.resolveFromState(m, state)),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _payerId = v);
                },
              )
            else
              for (final member in _allMembers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _payerControllers[member],
                    onChanged: (_) => setState(() {}),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText:
                          '${DisplayNameHelper.resolveFromState(member, state)} paid ($_currency)',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
            const SizedBox(height: 12),
            Text(
              'Split among (${_selectedMembers.length}/${_allMembers.length})',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final member in _allMembers)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(DisplayNameHelper.resolveFromState(member, state)),
                value: _includedMembers.contains(member),
                onChanged: (checked) {
                  setState(() {
                    if (checked == true) {
                      _includedMembers.add(member);
                    } else {
                      _includedMembers.remove(member);
                    }
                  });
                },
              ),
            const SizedBox(height: 8),
            SegmentedButton<SplitMode>(
              segments: const [
                ButtonSegment(value: SplitMode.equal, label: Text('=')),
                ButtonSegment(value: SplitMode.exact, label: Text('Exact')),
                ButtonSegment(value: SplitMode.percentage, label: Text('%')),
                ButtonSegment(value: SplitMode.shares, label: Text('Shares')),
                ButtonSegment(value: SplitMode.adjustment, label: Text('+/-')),
              ],
              selected: {_splitMode},
              onSelectionChanged: (sel) => _onSplitModeChanged(sel.first),
            ),
            if (_splitMode != SplitMode.equal) ...[
              const SizedBox(height: 12),
              for (final member in _selectedMembers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _memberControllers[member],
                    onChanged: (_) => setState(() {}),
                    keyboardType: TextInputType.numberWithOptions(
                      decimal: true,
                      signed: _splitMode == SplitMode.adjustment,
                    ),
                    decoration: InputDecoration(
                      labelText:
                          '${DisplayNameHelper.resolveFromState(member, state)} (${_splitMode.name})',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _notesController,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: 'Notes (optional)',
                hintText: 'Add receipt details or context',
                border: OutlineInputBorder(),
              ),
            ),
            if (liveStatus != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: liveStatus.isError
                      ? Theme.of(context).colorScheme.errorContainer
                      : Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  liveStatus.text,
                  style: TextStyle(
                    color: liveStatus.isError
                        ? Theme.of(context).colorScheme.onErrorContainer
                        : FairLedgerTheme.positiveColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(
                _validationError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _submitting ? null : _submit,
              icon: const Icon(Icons.check),
              label: Text(
                _submitting
                    ? 'Saving...'
                    : (_isEditing ? 'Update Expense' : 'Save Expense'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
