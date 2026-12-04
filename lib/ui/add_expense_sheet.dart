import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../data/recurring_expense_engine.dart';
import '../domain/itemized_split_calculator.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../domain/receipt_ocr_parser.dart';
import '../domain/split_calculator.dart';
import '../state/ledger_providers.dart';
import 'display_name_helper.dart';
import 'itemized_split_sheet.dart';
import 'ocr_review_sheet.dart';
import 'receipt_viewer_screen.dart';
import 'recurring_rules_sheet.dart';
import 'theme.dart';

typedef ReceiptImagePicker = Future<String?> Function(ImageSource source);

enum _ReceiptSourceChoice { attached, camera, gallery }

class AddExpenseSheet extends ConsumerStatefulWidget {
  const AddExpenseSheet({
    super.key,
    required this.group,
    this.expenseToEdit,
    this.pickImagePath,
  });

  final ExpenseGroup group;
  final Expense? expenseToEdit;
  final ReceiptImagePicker? pickImagePath;

  @override
  ConsumerState<AddExpenseSheet> createState() => _AddExpenseSheetState();
}

class _AddExpenseSheetState extends ConsumerState<AddExpenseSheet> {
  final _titleController = TextEditingController();
  final _amountController = TextEditingController();
  final _notesController = TextEditingController();
  final _fxRateController = TextEditingController();
  final Map<String, TextEditingController> _memberControllers = {};
  final Map<String, TextEditingController> _payerControllers = {};

  late final List<String> _allMembers;
  late final Set<String> _includedMembers;
  late String _payerId;
  late String _currency;
  bool _multiplePayers = false;
  SplitMode _splitMode = SplitMode.equal;
  String _category = 'Food & Drink';
  late DateTime _selectedDate;
  String? _validationError;
  bool _submitting = false;

  // FX snapshot state (when _currency != _groupCurrency)
  String? _fxRateDate;
  bool _fxLoading = false;
  bool _fxIsStale = false;
  bool _fxEditingRate = false;
  bool _fxLoadFailed = false;
  bool _fxRateEditedByUser = false;
  int _fxRequestGen = 0;

  // Receipt & on-device OCR state
  String? _receiptLocalId;
  String? _receiptLocalPath;
  int? _receiptSizeBytes;
  String? _existingReceiptDriveFileId;
  bool _receiptRemoved = false;
  bool _receiptBusy = false;
  String? _receiptStatusBanner;

  // Itemized receipt & recurring schedule state
  ItemizedReceiptPayload? _itemizedPayload;
  ItemizedSplitResult? _itemizedResult;
  List<OcrLineItem> _ocrLineItems = const [];
  int? _ocrTaxMinor;
  int? _ocrTipMinor;
  RecurrenceFrequency? _repeatFrequency;
  DateTime? _repeatEndDate;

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

  bool get _isItemizedActive =>
      _itemizedPayload != null && _itemizedResult != null;

  String get _groupCurrency {
    final normalized = widget.group.defaultCurrency.trim().toUpperCase();
    return normalized.isEmpty ? 'USD' : normalized;
  }

  bool get _isForeignCurrency => _currency != _groupCurrency;

  @override
  void initState() {
    super.initState();
    final edit = widget.expenseToEdit;
    final rawCurrency =
        (edit?.currency ?? widget.group.defaultCurrency).trim().toUpperCase();
    _currency = rawCurrency.isEmpty ? 'USD' : rawCurrency;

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

      _receiptLocalId = edit.receiptLocalId;
      _existingReceiptDriveFileId = edit.receiptDriveFileId;
      if (_receiptLocalId != null && _receiptLocalId!.trim().isNotEmpty) {
        Future.microtask(
          () => _resolveExistingReceiptThumbnail(_receiptLocalId!),
        );
      }

      if (edit.itemizedPayload != null) {
        _itemizedPayload = edit.itemizedPayload;
        try {
          _itemizedResult = ItemizedSplitCalculator.calculateFromPayload(
            memberIds: _allMembers,
            payload: edit.itemizedPayload!,
          );
        } catch (_) {
          _itemizedResult = null;
        }
      }

      if (_isForeignCurrency) {
        if (_hasMatchingEditSnapshot(edit, _currency)) {
          _fxRateController.text = Money.formatFxRateMicros(
            edit.fxRateMicros!,
            minFractionDigits: 2,
          );
          _fxRateDate = edit.fxRateDate;
        } else {
          Future.microtask(() {
            if (mounted) _loadFxRate();
          });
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
    _fxRateController.dispose();
    for (final c in _memberControllers.values) {
      c.dispose();
    }
    for (final c in _payerControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool _hasMatchingEditSnapshot(Expense edit, String currencyCode) {
    final rate = edit.fxRateMicros;
    if (rate == null || rate <= 0) return false;
    final base = edit.fxBaseCurrency?.trim().toUpperCase();
    final quote = edit.fxQuoteCurrency?.trim().toUpperCase();
    return (base == null || base == currencyCode) &&
        (quote == null || quote == _groupCurrency);
  }

  String _todayIsoDate() {
    final now = DateTime.now().toUtc();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _resolveExistingReceiptThumbnail(String localId) async {
    try {
      final path = await ref
          .read(ledgerProvider.notifier)
          .receiptService
          .getCachedReceiptPath(localId);
      if (!mounted || path == null) return;
      final file = File(path);
      if (!await file.exists()) return;
      final length = await file.length();
      if (!mounted || length <= 0) return;
      setState(() {
        if (_receiptLocalId == localId && !_receiptRemoved) {
          _receiptLocalPath = path;
          _receiptSizeBytes = length;
        }
      });
    } catch (_) {
      // Non-fatal: ReceiptViewerScreen will fetch from Drive if available.
    }
  }

  void _onCurrencyChanged(String nextRaw) {
    final nextCurrency = nextRaw.trim().toUpperCase();
    if (nextCurrency.isEmpty || nextCurrency == _currency) return;

    setState(() {
      _currency = nextCurrency;
      _itemizedPayload = null;
      _itemizedResult = null;
      _validationError = null;
    });

    if (nextCurrency == _groupCurrency) {
      _fxRequestGen++;
      setState(() {
        _fxLoading = false;
        _fxRateController.clear();
        _fxRateDate = null;
        _fxIsStale = false;
        _fxEditingRate = false;
        _fxLoadFailed = false;
        _fxRateEditedByUser = false;
      });
      return;
    }

    final edit = widget.expenseToEdit;
    if (edit != null &&
        edit.currency.trim().toUpperCase() == nextCurrency &&
        _hasMatchingEditSnapshot(edit, nextCurrency)) {
      _fxRequestGen++;
      setState(() {
        _fxLoading = false;
        _fxRateController.text = Money.formatFxRateMicros(
          edit.fxRateMicros!,
          minFractionDigits: 2,
        );
        _fxRateDate = edit.fxRateDate;
        _fxIsStale = false;
        _fxEditingRate = false;
        _fxLoadFailed = false;
        _fxRateEditedByUser = false;
      });
      return;
    }

    _loadFxRate();
  }

  Future<void> _loadFxRate() async {
    if (!_isForeignCurrency) return;
    final gen = ++_fxRequestGen;
    final from = _currency;
    final to = _groupCurrency;

    setState(() {
      _fxLoading = true;
      _fxLoadFailed = false;
      _fxRateEditedByUser = false;
    });

    try {
      final quote = await ref
          .read(ledgerProvider.notifier)
          .fxRateService
          .getRate(fromCurrency: from, toCurrency: to);
      if (!mounted || gen != _fxRequestGen) return;
      if (quote != null) {
        setState(() {
          _fxLoading = false;
          _fxRateController.text = Money.formatFxRateMicros(
            quote.rateMicros,
            minFractionDigits: 2,
          );
          _fxRateDate = quote.rateDate;
          _fxIsStale = quote.isStale;
          _fxLoadFailed = false;
        });
      } else {
        setState(() {
          _fxLoading = false;
          _fxRateController.clear();
          _fxRateDate = null;
          _fxIsStale = false;
          _fxLoadFailed = true;
          _fxEditingRate = true;
        });
      }
    } catch (_) {
      if (!mounted || gen != _fxRequestGen) return;
      setState(() {
        _fxLoading = false;
        _fxLoadFailed = true;
        _fxEditingRate = true;
      });
    }
  }

  int? _currentFxRateMicros() {
    final raw = _fxRateController.text.trim();
    if (raw.isEmpty) return null;
    try {
      return Money.parseFxRateToMicros(raw);
    } on FormatException {
      return null;
    }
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

  Future<String?> _pickImagePath(ImageSource source) async {
    if (widget.pickImagePath != null) {
      return widget.pickImagePath!(source);
    }
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source);
    return picked?.path;
  }

  Future<_ReceiptSourceChoice?> _chooseReceiptSource({
    required bool allowAttached,
  }) {
    return showModalBottomSheet<_ReceiptSourceChoice>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (allowAttached)
              ListTile(
                leading: const Icon(Icons.receipt_long_outlined),
                title: const Text('Scan Attached Receipt'),
                onTap: () =>
                    Navigator.of(ctx).pop(_ReceiptSourceChoice.attached),
              ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.of(ctx).pop(_ReceiptSourceChoice.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Photo Library'),
              onTap: () => Navigator.of(ctx).pop(_ReceiptSourceChoice.gallery),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _attachReceipt() async {
    if (_receiptBusy || _submitting) return;
    final choice = await _chooseReceiptSource(allowAttached: false);
    if (choice == null || !mounted) return;

    final source = choice == _ReceiptSourceChoice.camera
        ? ImageSource.camera
        : ImageSource.gallery;
    try {
      final path = await _pickImagePath(source);
      if (path == null || path.trim().isEmpty || !mounted) return;

      setState(() {
        _receiptBusy = true;
        _receiptStatusBanner = 'Compressing receipt on device...';
        _validationError = null;
      });

      final stored = await ref
          .read(ledgerProvider.notifier)
          .attachAndCompressReceipt(path);
      if (!mounted) return;
      setState(() {
        _receiptLocalId = stored.receiptLocalId;
        _receiptLocalPath = stored.localPath;
        _receiptSizeBytes = stored.sizeBytes;
        _receiptRemoved = false;
        _receiptBusy = false;
        _receiptStatusBanner = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _receiptBusy = false;
        _receiptStatusBanner = null;
        _validationError = 'Could not attach receipt: $e';
      });
    }
  }

  Future<void> _scanReceipt() async {
    if (_receiptBusy || _submitting) return;
    final hasAttached = _receiptLocalPath != null &&
        _receiptLocalPath!.isNotEmpty &&
        File(_receiptLocalPath!).existsSync();
    final choice = await _chooseReceiptSource(allowAttached: hasAttached);
    if (choice == null || !mounted) return;

    try {
      String? scanPath;
      if (choice == _ReceiptSourceChoice.attached && hasAttached) {
        scanPath = _receiptLocalPath;
      } else {
        final source = choice == _ReceiptSourceChoice.camera
            ? ImageSource.camera
            : ImageSource.gallery;
        final pickedPath = await _pickImagePath(source);
        if (pickedPath == null || pickedPath.trim().isEmpty || !mounted) return;

        setState(() {
          _receiptBusy = true;
          _receiptStatusBanner = 'Scanning receipt on your device...';
          _validationError = null;
        });

        final stored = await ref
            .read(ledgerProvider.notifier)
            .attachAndCompressReceipt(pickedPath);
        if (!mounted) return;
        setState(() {
          _receiptLocalId = stored.receiptLocalId;
          _receiptLocalPath = stored.localPath;
          _receiptSizeBytes = stored.sizeBytes;
          _receiptRemoved = false;
        });
        scanPath = stored.localPath;
      }

      if (scanPath == null || !mounted) return;
      setState(() {
        _receiptBusy = true;
        _receiptStatusBanner = 'Scanning receipt on your device...';
        _validationError = null;
      });

      final draft = await ref
          .read(ledgerProvider.notifier)
          .scanReceiptOnDevice(scanPath, currencyCode: _currency);
      if (!mounted) return;

      setState(() {
        _receiptBusy = false;
        _receiptStatusBanner = null;
      });

      final confirmed = await showModalBottomSheet<OcrReviewResult>(
        context: context,
        isScrollControlled: true,
        builder: (_) => OcrReviewSheet(
          draft: draft,
          currencyCode: _currency,
        ),
      );
      if (!mounted || confirmed == null) return;

      setState(() {
        if (confirmed.title != null && confirmed.title!.isNotEmpty) {
          _titleController.text = confirmed.title!;
        }
        if (confirmed.grandTotalMinor != null &&
            confirmed.grandTotalMinor! > 0) {
          _amountController.text = _formatMoneyInput(
            Money(minorUnits: confirmed.grandTotalMinor!, currency: _currency),
          );
        }
        if (confirmed.receiptDate != null) {
          _selectedDate = confirmed.receiptDate!;
        }
        _ocrLineItems = confirmed.lineItems;
        _ocrTaxMinor = confirmed.taxMinor;
        _ocrTipMinor = confirmed.tipMinor;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _receiptBusy = false;
        _receiptStatusBanner = null;
        _validationError = 'Could not scan receipt: $e';
      });
    }
  }

  void _removeReceipt() {
    setState(() {
      _receiptLocalId = null;
      _receiptLocalPath = null;
      _receiptSizeBytes = null;
      _receiptRemoved = true;
    });
  }

  void _openReceiptViewer() {
    final driveId = _receiptRemoved ? null : _existingReceiptDriveFileId;
    if (_receiptLocalId == null &&
        (driveId == null || driveId.trim().isEmpty)) {
      return;
    }

    final previewTitle = _titleController.text.trim().isEmpty
        ? 'Receipt Preview'
        : _titleController.text.trim();
    final previewExpense = (widget.expenseToEdit ??
            Expense(
              id: 'preview',
              groupId: widget.group.id,
              title: previewTitle,
              amountMinor: 1,
              currency: _currency,
              category: _category,
              expenseDateMillis: _selectedDate.millisecondsSinceEpoch,
              splitMode: _splitMode,
              payers: const [],
              splits: const [],
              updatedBy: '',
              hlcTimestamp: '',
            ))
        .copyWith(
      title: previewTitle,
      receiptLocalId: _receiptLocalId,
      clearReceiptLocalId: _receiptLocalId == null,
      receiptDriveFileId: driveId,
      clearReceiptDriveFileId: driveId == null,
    );

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiptViewerScreen(
          expense: previewExpense,
          initialLocalPath: _receiptLocalPath,
        ),
      ),
    );
  }

  Future<void> _openItemizedSplitSheet() async {
    final result = await showModalBottomSheet<ItemizedSplitResult>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ItemizedSplitSheet(
        group: widget.group,
        currency: _currency,
        memberIds: _allMembers,
        initialPayload: _itemizedPayload,
        initialOcrItems: _itemizedPayload == null ? _ocrLineItems : const [],
        initialTaxMinor: _itemizedPayload == null ? _ocrTaxMinor : null,
        initialTipMinor: _itemizedPayload == null ? _ocrTipMinor : null,
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      _itemizedResult = result;
      _itemizedPayload = result.payload;
      _splitMode = SplitMode.exact;
      _includedMembers
        ..clear()
        ..addAll(result.splits.map((s) => s.userId));
      _amountController.text = _formatMoneyInput(
        Money(minorUnits: result.grandTotalMinor, currency: _currency),
      );
      for (final m in _allMembers) {
        _memberControllers[m]?.text = '';
      }
      for (final split in result.splits) {
        _memberControllers[split.userId]?.text = _formatMoneyInput(
          Money(minorUnits: split.owedMinor, currency: _currency),
        );
      }
      _validationError = null;
    });
  }

  void _clearItemizedSplit() {
    setState(() {
      _itemizedPayload = null;
      _itemizedResult = null;
      _validationError = null;
    });
  }

  Future<void> _pickRepeatEndDate() async {
    final base = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
    );
    final initial =
        _repeatEndDate != null && !_repeatEndDate!.isBefore(base)
            ? _repeatEndDate!
            : base;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: base,
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        _repeatEndDate = DateTime(picked.year, picked.month, picked.day);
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
    if (!_isItemizedActive && _includedMembers.isEmpty) {
      return (
        text: 'Select at least one participant to split this expense.',
        isError: true,
      );
    }

    int? totalMinor;
    if (_isItemizedActive) {
      totalMinor = _itemizedResult!.grandTotalMinor;
    } else {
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

    if (_isItemizedActive) {
      final totalFmt = Money(
        minorUnits: totalMinor,
        currency: _currency,
      ).format();
      return (
        text:
            'Itemized Receipt Applied (${_itemizedPayload!.items.length} items • $totalFmt)',
        isError: false,
      );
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
          text:
              'Remaining $remFormatted split equally among ${participants.length}',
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
      final totalFmt =
          Money(minorUnits: totalMinor, currency: _currency).format();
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

      final int totalMinor;
      final SplitMode effectiveSplitMode;
      final List<ExpenseSplit> splits;
      final ItemizedReceiptPayload? effectiveItemizedPayload;

      if (_isItemizedActive) {
        totalMinor = _itemizedResult!.grandTotalMinor;
        effectiveSplitMode = SplitMode.exact;
        splits = _itemizedResult!.splits;
        effectiveItemizedPayload = _itemizedPayload;
      } else {
        final money = Money.parseMajor(_amountController.text, _currency);
        if (money.minorUnits <= 0) {
          throw const FormatException('Amount must be greater than zero');
        }
        totalMinor = money.minorUnits;
        effectiveSplitMode = _splitMode;
        effectiveItemizedPayload = null;

        final members = _selectedMembers;
        if (members.isEmpty) {
          throw const FormatException('Select at least one participant');
        }

        switch (_splitMode) {
          case SplitMode.equal:
            splits = SplitCalculator.splitEqual(
              totalMinor: totalMinor,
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
              totalMinor: totalMinor,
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
              totalMinor: totalMinor,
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
              totalMinor: totalMinor,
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
              totalMinor: totalMinor,
              adjustmentMinorByUser: adjMap,
            );
            break;
        }
      }

      int? repeatEndMillis;
      if (!_isEditing && _repeatFrequency != null && _repeatEndDate != null) {
        final selectedDay = DateTime(
          _selectedDate.year,
          _selectedDate.month,
          _selectedDate.day,
        );
        if (_repeatEndDate!.isBefore(selectedDay)) {
          throw const FormatException(
            'Repeat end date cannot be before the expense date',
          );
        }
        repeatEndMillis = DateTime.utc(
          _repeatEndDate!.year,
          _repeatEndDate!.month,
          _repeatEndDate!.day,
          23,
          59,
          59,
          999,
        ).millisecondsSinceEpoch;
      }

      String? fxBaseCurrency;
      String? fxQuoteCurrency;
      int? fxRateMicros;
      String? fxRateDate;
      if (_isForeignCurrency) {
        final rawRate = _fxRateController.text.trim();
        if (rawRate.isNotEmpty) {
          fxRateMicros = Money.parseFxRateToMicros(rawRate);
          fxBaseCurrency = _currency;
          fxQuoteCurrency = _groupCurrency;
          fxRateDate = _fxRateDate ?? _todayIsoDate();
          if (_fxRateEditedByUser) {
            try {
              await ref
                  .read(ledgerProvider.notifier)
                  .fxRateService
                  .saveManualRate(
                    fromCurrency: _currency,
                    toCurrency: _groupCurrency,
                    rateMicros: fxRateMicros,
                    rateDate: fxRateDate,
                  );
            } catch (_) {
              // Expense snapshot persists even if local FX cache write fails.
            }
          }
        }
      }

      final payers = _buildPayers(totalMinor);

      if (!mounted) return;
      final notifier = ref.read(ledgerProvider.notifier);
      setState(() => _submitting = true);
      final trimmedNotes = _notesController.text.trim();
      final notesValue = trimmedNotes.isEmpty ? null : trimmedNotes;
      final dateMillis = _selectedDate.toUtc().millisecondsSinceEpoch;

      if (_isEditing) {
        final edit = widget.expenseToEdit!;
        final isRemovingReceipt = _receiptRemoved && _receiptLocalId == null;
        final isReplacingReceipt =
            _receiptLocalId != null && _receiptLocalId != edit.receiptLocalId;

        await notifier.updateExpense(
              edit.copyWith(
                title: title,
                amountMinor: totalMinor,
                currency: _currency,
                category: _category,
                expenseDateMillis: dateMillis,
                splitMode: effectiveSplitMode,
                payers: payers,
                splits: splits,
                notes: notesValue,
                clearNotes: notesValue == null,
                fxBaseCurrency: _isForeignCurrency ? fxBaseCurrency : null,
                fxQuoteCurrency: _isForeignCurrency ? fxQuoteCurrency : null,
                fxRateMicros: _isForeignCurrency ? fxRateMicros : null,
                fxRateDate: _isForeignCurrency ? fxRateDate : null,
                clearFxSnapshot: !_isForeignCurrency || fxRateMicros == null,
                receiptLocalId: isReplacingReceipt ? _receiptLocalId : null,
                clearReceiptLocalId: isRemovingReceipt,
                clearReceiptDriveFileId:
                    isRemovingReceipt || isReplacingReceipt,
                itemizedPayload: effectiveItemizedPayload,
                clearItemizedPayload: effectiveItemizedPayload == null,
              ),
              receiptLocalPath: isRemovingReceipt ? null : _receiptLocalPath,
            );
      } else {
        String? createdRuleId;
        final repeatFrequency = _repeatFrequency;
        if (repeatFrequency != null) {
          final anchorDay = _selectedDate.day.clamp(1, 31);
          final scheduleBaseMillis = DateTime.utc(
            _selectedDate.year,
            _selectedDate.month,
            _selectedDate.day,
            _selectedDate.hour,
            _selectedDate.minute,
          ).millisecondsSinceEpoch;
          final nextDueMillis = RecurringExpenseEngine.advanceDueMillis(
            currentDueMillis: scheduleBaseMillis,
            frequency: repeatFrequency,
            anchorDay: anchorDay,
          );
          final template = RecurringExpenseTemplate(
            title: title,
            amountMinor: totalMinor,
            currency: _currency,
            category: _category,
            splitMode: effectiveSplitMode,
            payers: payers,
            splits: splits,
            notes: notesValue,
            fxBaseCurrency: _isForeignCurrency ? fxBaseCurrency : null,
            fxQuoteCurrency: _isForeignCurrency ? fxQuoteCurrency : null,
            fxRateMicros: _isForeignCurrency ? fxRateMicros : null,
            fxRateDate: _isForeignCurrency ? fxRateDate : null,
            itemizedPayload: effectiveItemizedPayload,
          );
          final rule = await notifier.createRecurringRule(
                groupId: widget.group.id,
                frequency: repeatFrequency,
                template: template,
                anchorDay: anchorDay,
                nextDueMillis: nextDueMillis,
                endMillis: repeatEndMillis,
                createInitialExpense: false,
              );
          createdRuleId = rule.id;
        }

        await notifier.addExpense(
              groupId: widget.group.id,
              title: title,
              amountMinor: totalMinor,
              currency: _currency,
              category: _category,
              splitMode: effectiveSplitMode,
              payers: payers,
              splits: splits,
              expenseDateMillis: dateMillis,
              notes: notesValue,
              fxBaseCurrency: fxBaseCurrency,
              fxQuoteCurrency: fxQuoteCurrency,
              fxRateMicros: fxRateMicros,
              fxRateDate: fxRateDate,
              receiptLocalId: _receiptLocalId,
              receiptLocalPath: _receiptLocalPath,
              itemizedPayload: effectiveItemizedPayload,
              recurringRuleId: createdRuleId,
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

  Widget _buildFxSnapshotCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final rateMicros = _currentFxRateMicros();

    int? amountMinor;
    final rawAmount = _amountController.text.trim();
    if (rawAmount.isNotEmpty) {
      try {
        final parsed = Money.parseMajor(rawAmount, _currency);
        if (parsed.minorUnits > 0) {
          amountMinor = parsed.minorUnits;
        }
      } on FormatException {
        amountMinor = null;
      }
    }

    String? convertedPreview;
    if (amountMinor != null && rateMicros != null) {
      final convertedMinor = Money.convertWithMicros(
        amountMinor: amountMinor,
        fromCurrency: _currency,
        toCurrency: _groupCurrency,
        fxRateMicros: rateMicros,
      );
      convertedPreview = Money(
        minorUnits: convertedMinor,
        currency: _groupCurrency,
      ).format();
    }

    final rawRate = _fxRateController.text.trim();
    final rateInputError =
        rawRate.isNotEmpty && rateMicros == null ? 'Enter a positive rate' : null;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.currency_exchange,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Exchange Rate Snapshot (Free • ECB)',
                    style: textTheme.labelLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh FX rate',
                  visualDensity: VisualDensity.compact,
                  onPressed: _fxLoading ? null : _loadFxRate,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _fxEditingRate = !_fxEditingRate),
                  child: Text(_fxEditingRate ? 'Done' : 'Edit rate'),
                ),
              ],
            ),
            if (_fxLoading) ...[
              const SizedBox(height: 6),
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(
                'Loading daily rate for $_currency → $_groupCurrency...',
                style: textTheme.bodySmall,
              ),
            ] else ...[
              if (rateMicros != null)
                Text(
                  '1 $_currency = ${Money.formatFxRateMicros(rateMicros)} $_groupCurrency'
                  '${_fxRateDate != null ? ' ($_fxRateDate)' : ''}',
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (convertedPreview != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Converted summary: $convertedPreview',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_fxEditingRate) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _fxRateController,
                  onChanged: (_) {
                    setState(() {
                      _fxRateEditedByUser = true;
                      _fxRateDate = _todayIsoDate();
                      _fxIsStale = false;
                    });
                  },
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Custom rate (1 $_currency in $_groupCurrency)',
                    hintText: 'e.g., 1.0850',
                    errorText: rateInputError,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
              if (_fxIsStale && _fxRateDate != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Offline? Enter custom rate or use last cached rate from $_fxRateDate.',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ] else if (_fxLoadFailed || rateMicros == null) ...[
                const SizedBox(height: 6),
                Text(
                  'Offline? Enter custom rate or use last cached rate from ${_fxRateDate ?? 'cache'}.',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildReceiptSection(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasActiveDrive = !_receiptRemoved &&
        _existingReceiptDriveFileId != null &&
        _existingReceiptDriveFileId!.trim().isNotEmpty;
    final hasReceiptAttachment = _receiptLocalId != null || hasActiveDrive;
    final hasLocalImage = _receiptLocalPath != null &&
        _receiptLocalPath!.isNotEmpty &&
        File(_receiptLocalPath!).existsSync();

    String statusLabel;
    if (_receiptSizeBytes != null) {
      final kb = (_receiptSizeBytes! / 1024).ceil();
      statusLabel = 'Compressed ($kb KB • ≤ 500 KB)';
    } else if (hasActiveDrive &&
        _receiptLocalId == widget.expenseToEdit?.receiptLocalId) {
      statusLabel = 'Stored in your Drive';
    } else {
      statusLabel = 'Pending upload — will sync when online';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _receiptBusy || _submitting ? null : _attachReceipt,
              icon: const Icon(Icons.attach_file),
              label: const Text('Attach Receipt'),
            ),
            OutlinedButton.icon(
              onPressed: _receiptBusy || _submitting ? null : _scanReceipt,
              icon: const Icon(Icons.document_scanner_outlined),
              label: const Text('Scan Receipt (On-Device)'),
            ),
          ],
        ),
        if (_receiptStatusBanner != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _receiptStatusBanner!,
                  style: textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
        if (hasReceiptAttachment) ...[
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _openReceiptViewer,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: hasLocalImage
                          ? Image.file(
                              File(_receiptLocalPath!),
                              width: 52,
                              height: 52,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                width: 52,
                                height: 52,
                                color: scheme.surfaceContainerHighest,
                                child: const Icon(Icons.receipt_long),
                              ),
                            )
                          : Container(
                              width: 52,
                              height: 52,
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
                            'Receipt Attached',
                            style: textTheme.titleSmall,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            statusLabel,
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tap to view full-screen',
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: _receiptBusy ? null : _removeReceipt,
                      child: Text(
                        'Remove',
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRepeatSection(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<RecurrenceFrequency?>(
          value: _repeatFrequency,
          decoration: const InputDecoration(
            labelText: 'Repeat',
            prefixIcon: Icon(Icons.repeat),
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem<RecurrenceFrequency?>(
              value: null,
              child: Text('Never'),
            ),
            for (final freq in RecurrenceFrequency.values)
              DropdownMenuItem<RecurrenceFrequency?>(
                value: freq,
                child: Text(RecurringScheduleHelper.frequencyLabel(freq)),
              ),
          ],
          onChanged: (v) {
            setState(() {
              _repeatFrequency = v;
              if (v == null) {
                _repeatEndDate = null;
              }
            });
          },
        ),
        if (_repeatFrequency != null) ...[
          const SizedBox(height: 8),
          Text(
            RecurringScheduleHelper.describeSchedule(
              _repeatFrequency!,
              anchorDay: _selectedDate.day,
            ),
            style: textTheme.bodySmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickRepeatEndDate,
                  icon: const Icon(Icons.event_available_outlined),
                  label: Text(
                    _repeatEndDate != null
                        ? 'End Date: ${DateFormat.yMMMd().format(_repeatEndDate!)}'
                        : 'End Date: Until paused',
                  ),
                ),
              ),
              if (_repeatEndDate != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Clear end date',
                  onPressed: () => setState(() => _repeatEndDate = null),
                  icon: const Icon(Icons.clear),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildItemizedSummaryCard(BuildContext context, LedgerState state) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final payload = _itemizedPayload!;
    final result = _itemizedResult!;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.list_alt_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Itemized Receipt Applied (${payload.items.length} items)',
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Grand Total: ${Money(minorUnits: result.grandTotalMinor, currency: _currency).format()}'
              '${payload.taxMinor > 0 ? ' • Tax ${Money(minorUnits: payload.taxMinor, currency: _currency).format()}' : ''}'
              '${payload.tipMinor > 0 ? ' • Tip ${Money(minorUnits: payload.tipMinor, currency: _currency).format()}' : ''}'
              '${payload.discountMinor > 0 ? ' • Discount -${Money(minorUnits: payload.discountMinor, currency: _currency).format()}' : ''}',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final split in result.splits)
                  Chip(
                    label: Text(
                      '${DisplayNameHelper.resolveFromState(split.userId, state)}: '
                      '${Money(minorUnits: split.owedMinor, currency: _currency).format()}',
                      style: textTheme.labelSmall,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _clearItemizedSplit,
                  child: Text(
                    'Clear Itemized',
                    style: TextStyle(color: scheme.error),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _openItemizedSplitSheet,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit Items'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ledgerProvider);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final categoryItems = _categories.contains(_category)
        ? _categories
        : [..._categories, _category];
    final currencyOptions = CurrencySpec.supported.containsKey(_currency)
        ? CurrencySpec.supported.keys.toList()
        : [_currency, ...CurrencySpec.supported.keys];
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
                    readOnly: _isItemizedActive,
                    onChanged: (_) => setState(() {}),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Amount ($_currency)',
                      helperText: _isItemizedActive
                          ? 'Total set by itemized receipt'
                          : null,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 112,
                  child: DropdownButtonFormField<String>(
                    value: _currency,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Currency',
                      border: OutlineInputBorder(),
                    ),
                    items: currencyOptions
                        .map(
                          (c) => DropdownMenuItem(
                            value: c,
                            child: Text(c),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) _onCurrencyChanged(v);
                    },
                  ),
                ),
              ],
            ),
            if (_isForeignCurrency) ...[
              const SizedBox(height: 10),
              _buildFxSnapshotCard(context),
            ],
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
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
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_today_outlined),
              label: Text(
                'Date: ${DateFormat.yMMMd().format(_selectedDate)}',
              ),
            ),
            if (!_isEditing) ...[
              const SizedBox(height: 10),
              _buildRepeatSection(context),
            ],
            const SizedBox(height: 10),
            _buildReceiptSection(context),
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
            if (_isItemizedActive) ...[
              _buildItemizedSummaryCard(context, state),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Split among (${_selectedMembers.length}/${_allMembers.length})',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _openItemizedSplitSheet,
                    icon: const Icon(Icons.list_alt_outlined, size: 18),
                    label: const Text('Itemize Receipt'),
                  ),
                ],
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
                        : FairLedgerTheme.positiveColorFor(
                            Theme.of(context).brightness,
                          ),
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
