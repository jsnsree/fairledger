import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../domain/debt_simplifier.dart';
import '../domain/hlc.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import 'local_database.dart';
import 'recurring_expense_engine.dart';

typedef ExportDirectoryProvider = Future<Directory> Function();
typedef ExportFileSharer = Future<void> Function(
  String filePath,
  String mimeType, {
  String? subject,
  String? text,
});
typedef BackupJsonFilePicker = Future<String?> Function();

/// Summary counts returned by pre-restore JSON backup validation (`FEAT-P2-07`).
class BackupPreview {
  const BackupPreview({
    required this.backupVersion,
    required this.exportedAtMillis,
    required this.app,
    required this.userCount,
    required this.groupCount,
    required this.expenseCount,
    required this.settlementCount,
    required this.recurringRuleCount,
  });

  final int backupVersion;
  final int exportedAtMillis;
  final String app;
  final int userCount;
  final int groupCount;
  final int expenseCount;
  final int settlementCount;
  final int recurringRuleCount;
}

/// Output metadata from exporting a full lossless JSON backup.
class BackupSummary {
  const BackupSummary({
    required this.preview,
    required this.jsonContent,
    this.filePath,
  });

  final BackupPreview preview;
  final String jsonContent;
  final String? filePath;
}

/// Counts of records applied during a transactional JSON backup restore.
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.preview,
    required this.usersApplied,
    required this.groupsApplied,
    required this.expensesApplied,
    required this.settlementsApplied,
    required this.recurringRulesApplied,
    required this.replaceExisting,
  });

  final BackupPreview preview;
  final int usersApplied;
  final int groupsApplied;
  final int expensesApplied;
  final int settlementsApplied;
  final int recurringRulesApplied;
  final bool replaceExisting;
}

class _ParsedBackup {
  const _ParsedBackup({
    required this.preview,
    required this.users,
    required this.groups,
    required this.expenses,
    required this.settlements,
    required this.recurringRules,
  });

  final BackupPreview preview;
  final List<AppUser> users;
  final List<ExpenseGroup> groups;
  final List<Expense> expenses;
  final List<Settlement> settlements;
  final List<RecurringRule> recurringRules;
}

/// RFC-4180 CSV, multi-page PDF, and lossless JSON backup/restore service (`FEAT-P2-07`).
class ExportService {
  ExportService({
    LocalDatabase? localDb,
    ExportDirectoryProvider? exportDirectoryProvider,
    ExportFileSharer? fileSharer,
    BackupJsonFilePicker? jsonFilePicker,
  })  : _localDb = localDb,
        _exportDirectoryProvider =
            exportDirectoryProvider ?? getTemporaryDirectory,
        _fileSharer = fileSharer ?? _defaultFileSharer,
        _jsonFilePicker = jsonFilePicker ?? _defaultJsonFilePicker;

  static const int currentBackupVersion = 1;
  static const String backupAppId = 'FairLedger';

  static const List<String> csvHeaders = [
    'Date',
    'Group',
    'Title',
    'Category',
    'Currency',
    'Amount',
    'Paid By',
    'Your Share',
    'Net Impact',
    'Split Mode',
    'Notes',
    'Type',
    'Deleted',
  ];

  final LocalDatabase? _localDb;
  final ExportDirectoryProvider _exportDirectoryProvider;
  final ExportFileSharer _fileSharer;
  final BackupJsonFilePicker _jsonFilePicker;

  static Future<void> _defaultFileSharer(
    String filePath,
    String mimeType, {
    String? subject,
    String? text,
  }) async {
    await Share.shareXFiles(
      [XFile(filePath, mimeType: mimeType)],
      subject: subject,
      text: text,
    );
  }

  static Future<String?> _defaultJsonFilePicker() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }
    final picked = result.files.first;
    if (picked.bytes != null) {
      return utf8.decode(picked.bytes!);
    }
    final filePath = picked.path;
    if (filePath == null || filePath.isEmpty) {
      return null;
    }
    return File(filePath).readAsString();
  }

  /// Neutralizes spreadsheet formula injection (CSV/Excel/Sheets) by prefixing `'`
  /// on any cell starting with `=`, `+`, `-`, `@`, `\t`, or `\r`.
  static String sanitizeCsvCell(String value) {
    if (value.isEmpty) return value;
    final first = value[0];
    if (first == '=' ||
        first == '+' ||
        first == '-' ||
        first == '@' ||
        first == '\t' ||
        first == '\r') {
      return "'$value";
    }
    return value;
  }

  /// Formats integer minor units as an exact decimal string without floats (e.g. `19.99`).
  static String formatMinorDecimal(int minorUnits, String currency) {
    final spec = CurrencySpec.of(currency);
    final isNeg = minorUnits < 0;
    final absUnits = minorUnits.abs();
    final factor = spec.minorFactor;
    final whole = absUnits ~/ factor;
    final frac = absUnits % factor;
    final body = spec.minorDigits == 0
        ? whole.toString()
        : '$whole.${frac.toString().padLeft(spec.minorDigits, '0')}';
    return isNeg ? '-$body' : body;
  }

  /// Formats integer minor units with ISO currency code (ASCII-safe for core PDF fonts).
  static String formatMinorWithCurrencyCode(int minorUnits, String currency) {
    final code = currency.trim().toUpperCase();
    final isNeg = minorUnits < 0;
    final absFormatted = formatMinorDecimal(minorUnits.abs(), code);
    return isNeg ? '-$code $absFormatted' : '$code $absFormatted';
  }

  static String _formatUtcDate(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String _formatUtcDateTime(DateTime dt) {
    final utc = dt.toUtc();
    final y = utc.year.toString().padLeft(4, '0');
    final m = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    final hh = utc.hour.toString().padLeft(2, '0');
    final mm = utc.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm UTC';
  }

  static String _resolveUserLabel(
    String userId,
    Map<String, AppUser> usersById,
  ) {
    final normalized = userId.trim().toLowerCase();
    final direct = usersById[userId] ?? usersById[normalized];
    if (direct != null && direct.displayName.trim().isNotEmpty) {
      return direct.displayName.trim();
    }
    if (normalized == LocalDatabase.localFallbackUserId) {
      return 'You (Local)';
    }
    return userId;
  }

  static String _pdfSafeText(String input) {
    final replaced = input
        .replaceAll('\u2192', '->')
        .replaceAll('\u20B9', 'INR ')
        .replaceAll('\u20AC', 'EUR ')
        .replaceAll('\u2014', '-')
        .replaceAll('\u2013', '-')
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201C', '"')
        .replaceAll('\u201D', '"');
    final buffer = StringBuffer();
    for (final rune in replaced.runes) {
      if (rune == 0x0A) {
        buffer.write('\n');
      } else if (rune >= 0x20 && rune <= 0x7E) {
        buffer.writeCharCode(rune);
      } else if (rune >= 0xA0 && rune <= 0xFF) {
        buffer.writeCharCode(rune);
      } else if (rune == 0x09 || rune == 0x0D) {
        buffer.write(' ');
      } else {
        buffer.write('?');
      }
    }
    return buffer.toString();
  }

  /// Generates RFC-4180 UTF-8 CSV for a single group ([filterGroupId]) or all groups.
  ///
  /// Every cell is neutralized against spreadsheet formula injection via
  /// [sanitizeCsvCell] (prefixing `'` before leading `=`, `+`, `-`, `@`, `\t`, `\r`).
  String generateCsv({
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required Map<String, AppUser> usersById,
    required String activeUserId,
    String? filterGroupId,
  }) {
    final normalizedActive = activeUserId.trim().toLowerCase();
    final groupNames = {
      for (final g in groups) g.id: g.name,
    };

    final entries = <({int timestampMillis, String type, String sortKey, List<String> cells})>[];

    for (final exp in expenses) {
      if (filterGroupId != null && exp.groupId != filterGroupId) continue;

      final paidBy = exp.payers.length == 1
          ? _resolveUserLabel(exp.payers.first.userId, usersById)
          : exp.payers
              .map(
                (p) =>
                    '${_resolveUserLabel(p.userId, usersById)} (${formatMinorDecimal(p.paidMinor, exp.currency)})',
              )
              .join('; ');

      final yourPaid = exp.payers
          .where((p) => p.userId.trim().toLowerCase() == normalizedActive)
          .fold<int>(0, (sum, p) => sum + p.paidMinor);
      final yourShare = exp.splits
          .where((s) => s.userId.trim().toLowerCase() == normalizedActive)
          .fold<int>(0, (sum, s) => sum + s.owedMinor);
      final netImpact = yourPaid - yourShare;

      final row = <String>[
        _formatUtcDate(exp.expenseDateMillis),
        groupNames[exp.groupId] ?? exp.groupId,
        exp.title,
        exp.category,
        exp.currency,
        formatMinorDecimal(exp.amountMinor, exp.currency),
        paidBy,
        formatMinorDecimal(yourShare, exp.currency),
        formatMinorDecimal(netImpact, exp.currency),
        exp.splitMode.name,
        exp.notes ?? '',
        'Expense',
        exp.isDeleted ? 'true' : 'false',
      ].map(sanitizeCsvCell).toList();

      entries.add((
        timestampMillis: exp.expenseDateMillis,
        type: 'Expense',
        sortKey: exp.title,
        cells: row,
      ));
    }

    for (final s in settlements) {
      if (filterGroupId != null && s.groupId != filterGroupId) continue;

      final fromLabel = _resolveUserLabel(s.fromUserId, usersById);
      final toLabel = _resolveUserLabel(s.toUserId, usersById);
      final isFromActive = s.fromUserId.trim().toLowerCase() == normalizedActive;
      final isToActive = s.toUserId.trim().toLowerCase() == normalizedActive;
      final netImpact = isFromActive
          ? s.amountMinor
          : (isToActive ? -s.amountMinor : 0);

      final row = <String>[
        _formatUtcDate(s.settledAtMillis),
        groupNames[s.groupId] ?? s.groupId,
        'Settlement: $fromLabel -> $toLabel',
        'Settlement',
        s.currency,
        formatMinorDecimal(s.amountMinor, s.currency),
        fromLabel,
        formatMinorDecimal(0, s.currency),
        formatMinorDecimal(netImpact, s.currency),
        s.method,
        s.note ?? '',
        'Settlement',
        s.isDeleted ? 'true' : 'false',
      ].map(sanitizeCsvCell).toList();

      entries.add((
        timestampMillis: s.settledAtMillis,
        type: 'Settlement',
        sortKey: fromLabel,
        cells: row,
      ));
    }

    entries.sort((a, b) {
      final tsCmp = b.timestampMillis.compareTo(a.timestampMillis);
      if (tsCmp != 0) return tsCmp;
      final typeCmp = a.type.compareTo(b.type);
      if (typeCmp != 0) return typeCmp;
      return a.sortKey.compareTo(b.sortKey);
    });

    final rows = <List<dynamic>>[
      csvHeaders,
      ...entries.map((e) => e.cells),
    ];
    return const ListToCsvConverter().convert(rows);
  }

  /// Generates a multi-page A4/Letter PDF summary report for [group].
  Future<Uint8List> generateGroupPdf({
    required ExpenseGroup group,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required Map<String, AppUser> usersById,
    DateTime? generatedAt,
    PdfPageFormat pageFormat = PdfPageFormat.a4,
  }) async {
    final activeExpenses = expenses
        .where((e) => e.groupId == group.id && !e.isDeleted)
        .toList()
      ..sort((a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis));
    final activeSettlements = settlements
        .where((s) => s.groupId == group.id && !s.isDeleted)
        .toList()
      ..sort((a, b) => b.settledAtMillis.compareTo(a.settledAtMillis));

    final spendByCurrency = <String, int>{};
    for (final exp in activeExpenses) {
      spendByCurrency[exp.currency] =
          (spendByCurrency[exp.currency] ?? 0) + exp.amountMinor;
    }

    final netBalances = DebtSimplifier.computeNetBalances(
      expenses: activeExpenses,
      settlements: activeSettlements,
    );
    final transfers = group.simplifyDebts
        ? DebtSimplifier.simplify(
            expenses: activeExpenses,
            settlements: activeSettlements,
          )
        : DebtSimplifier.computeDirectPairwiseBalances(
            expenses: activeExpenses,
            settlements: activeSettlements,
          );

    final balanceRows = <List<String>>[];
    final currencies = netBalances.keys.toList()..sort();
    for (final currency in currencies) {
      final map = netBalances[currency]!;
      final memberKeys = {...group.memberIds, ...map.keys}.toList()..sort();
      for (final memberId in memberKeys) {
        final net = map[memberId] ?? 0;
        final status = net > 0
            ? 'Owed to member'
            : (net < 0 ? 'Member owes' : 'Settled');
        balanceRows.add([
          _pdfSafeText(_resolveUserLabel(memberId, usersById)),
          _pdfSafeText(currency),
          _pdfSafeText(formatMinorWithCurrencyCode(net, currency)),
          status,
        ]);
      }
    }

    final transferRows = transfers
        .map(
          (t) => <String>[
            _pdfSafeText(_resolveUserLabel(t.fromUserId, usersById)),
            _pdfSafeText(_resolveUserLabel(t.toUserId, usersById)),
            _pdfSafeText(formatMinorWithCurrencyCode(t.amountMinor, t.currency)),
          ],
        )
        .toList();

    final ledgerEntries = <({int timestampMillis, List<String> row})>[];
    for (final exp in activeExpenses) {
      final paidBy = exp.payers.length == 1
          ? _resolveUserLabel(exp.payers.first.userId, usersById)
          : exp.payers
              .map(
                (p) =>
                    '${_resolveUserLabel(p.userId, usersById)} (${formatMinorDecimal(p.paidMinor, exp.currency)})',
              )
              .join(', ');
      ledgerEntries.add((
        timestampMillis: exp.expenseDateMillis,
        row: [
          _formatUtcDate(exp.expenseDateMillis),
          'Expense',
          _pdfSafeText(exp.title),
          _pdfSafeText(exp.category),
          _pdfSafeText(paidBy),
          _pdfSafeText(formatMinorWithCurrencyCode(exp.amountMinor, exp.currency)),
        ],
      ));
    }
    for (final s in activeSettlements) {
      final fromLabel = _resolveUserLabel(s.fromUserId, usersById);
      final toLabel = _resolveUserLabel(s.toUserId, usersById);
      ledgerEntries.add((
        timestampMillis: s.settledAtMillis,
        row: [
          _formatUtcDate(s.settledAtMillis),
          'Settlement',
          _pdfSafeText('$fromLabel -> $toLabel'),
          _pdfSafeText(s.method),
          _pdfSafeText(fromLabel),
          _pdfSafeText(formatMinorWithCurrencyCode(s.amountMinor, s.currency)),
        ],
      ));
    }
    ledgerEntries.sort((a, b) => b.timestampMillis.compareTo(a.timestampMillis));

    final generatedLabel = _formatUtcDateTime(generatedAt ?? DateTime.now().toUtc());
    final totalSpendSummary = spendByCurrency.isEmpty
        ? 'No non-deleted expenses recorded'
        : (spendByCurrency.entries.toList()
              ..sort((a, b) => a.key.compareTo(b.key)))
            .map((e) => formatMinorWithCurrencyCode(e.value, e.key))
            .join(' | ');

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.all(32),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'FairLedger Group Report',
                  style: pw.TextStyle(
                    fontSize: 12,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.teal700,
                  ),
                ),
                pw.Text(
                  _pdfSafeText(generatedLabel),
                  style: const pw.TextStyle(
                    fontSize: 9,
                    color: PdfColors.grey600,
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 4),
            pw.Divider(color: PdfColors.grey300),
            pw.SizedBox(height: 6),
          ],
        ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Page ${context.pageNumber} of ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
          ),
        ),
        build: (context) => [
          pw.Text(
            _pdfSafeText(group.name),
            style: pw.TextStyle(
              fontSize: 20,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blueGrey900,
            ),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            _pdfSafeText(
              'Category: ${group.category.name}  |  Default Currency: ${group.defaultCurrency}  |  Members: ${group.memberIds.length}  |  Debt Simplification: ${group.simplifyDebts ? 'On' : 'Off'}',
            ),
            style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 6),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: const pw.BoxDecoration(
              color: PdfColors.grey100,
              borderRadius: pw.BorderRadius.all(pw.Radius.circular(4)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Total Group Spend',
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.Text(
                  _pdfSafeText(totalSpendSummary),
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.teal800,
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 16),
          pw.Text(
            'Current Member Balances',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blueGrey800,
            ),
          ),
          pw.SizedBox(height: 6),
          if (balanceRows.isEmpty)
            pw.Text(
              'All members are settled up.',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
            )
          else
            pw.TableHelper.fromTextArray(
              headers: const ['Member', 'Currency', 'Net Balance', 'Status'],
              data: balanceRows,
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
                fontSize: 9,
              ),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.blueGrey800),
              cellStyle: const pw.TextStyle(fontSize: 9),
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
              cellAlignments: const {
                2: pw.Alignment.centerRight,
              },
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 4,
              ),
            ),
          pw.SizedBox(height: 16),
          pw.Text(
            'Settlement Plan',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blueGrey800,
            ),
          ),
          pw.SizedBox(height: 6),
          if (transferRows.isEmpty)
            pw.Text(
              'All settled up - no transfers needed.',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
            )
          else
            pw.TableHelper.fromTextArray(
              headers: const ['From', 'To', 'Amount'],
              data: transferRows,
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
                fontSize: 9,
              ),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.teal700),
              cellStyle: const pw.TextStyle(fontSize: 9),
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
              cellAlignments: const {
                2: pw.Alignment.centerRight,
              },
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 4,
              ),
            ),
          pw.SizedBox(height: 16),
          pw.Text(
            'Itemized Expenses & Settlements',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blueGrey800,
            ),
          ),
          pw.SizedBox(height: 6),
          if (ledgerEntries.isEmpty)
            pw.Text(
              'No non-deleted expenses or settlements recorded.',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
            )
          else
            pw.TableHelper.fromTextArray(
              headers: const [
                'Date',
                'Type',
                'Title',
                'Category',
                'Paid By',
                'Amount',
              ],
              data: ledgerEntries.map((e) => e.row).toList(),
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
                fontSize: 9,
              ),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.blueGrey800),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
              cellAlignments: const {
                5: pw.Alignment.centerRight,
              },
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 5,
                vertical: 4,
              ),
            ),
        ],
      ),
    );

    return doc.save();
  }

  /// Generates a schema-versioned lossless JSON backup snapshot.
  String generateFullBackupJson({
    required List<AppUser> users,
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    List<RecurringRule> recurringRules = const [],
    int? exportedAtMillis,
  }) {
    final timestamp =
        exportedAtMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final payload = <String, dynamic>{
      'backupVersion': currentBackupVersion,
      'app': backupAppId,
      'exportedAtMillis': timestamp,
      'users': users.map((u) => u.toJson()).toList(),
      'groups': groups.map((g) => g.toJson()).toList(),
      'expenses': expenses.map((e) => e.toJson()).toList(),
      'settlements': settlements.map((s) => s.toJson()).toList(),
      'recurringRules': recurringRules.map((r) => r.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Exports a full backup JSON string and optionally writes + shares it via OS share sheet.
  Future<BackupSummary> exportFullBackup({
    required List<AppUser> users,
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    List<RecurringRule> recurringRules = const [],
    int? exportedAtMillis,
    bool share = true,
    String? filename,
  }) async {
    final effectiveTimestamp =
        exportedAtMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final jsonContent = generateFullBackupJson(
      users: users,
      groups: groups,
      expenses: expenses,
      settlements: settlements,
      recurringRules: recurringRules,
      exportedAtMillis: effectiveTimestamp,
    );
    final preview = BackupPreview(
      backupVersion: currentBackupVersion,
      exportedAtMillis: effectiveTimestamp,
      app: backupAppId,
      userCount: users.length,
      groupCount: groups.length,
      expenseCount: expenses.length,
      settlementCount: settlements.length,
      recurringRuleCount: recurringRules.length,
    );

    String? writtenPath;
    if (share) {
      final resolvedFilename = filename ??
          'fairledger_backup_${_formatUtcDate(effectiveTimestamp)}.json';
      writtenPath = await shareFileBytes(
        resolvedFilename,
        Uint8List.fromList(utf8.encode(jsonContent)),
        'application/json',
        subject: 'FairLedger Backup',
      );
    }

    return BackupSummary(
      preview: preview,
      jsonContent: jsonContent,
      filePath: writtenPath,
    );
  }

  /// Parses and strictly validates every invariant in [jsonStr] before any DB mutation.
  BackupPreview parseAndValidateBackup(String jsonStr) {
    return _parseAndValidateBackupInternal(jsonStr).preview;
  }

  _ParsedBackup _parseAndValidateBackupInternal(String jsonStr) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonStr);
    } on FormatException catch (e) {
      throw FormatException('Invalid JSON backup: ${e.message}');
    }

    if (decoded is! Map) {
      throw const FormatException('Backup root must be a JSON object');
    }
    final root = Map<String, dynamic>.from(decoded);

    final app = root['app'];
    if (app != backupAppId) {
      throw FormatException('Unsupported backup app identifier: $app');
    }

    final version = root['backupVersion'];
    if (version is! int || version != currentBackupVersion) {
      throw FormatException('Unsupported backupVersion: $version');
    }

    final exportedAtMillis = root['exportedAtMillis'];
    if (exportedAtMillis is! int || exportedAtMillis < 0) {
      throw FormatException('Invalid exportedAtMillis: $exportedAtMillis');
    }

    List<Map<String, dynamic>> readObjectList(
      String key, {
      bool optional = false,
    }) {
      final raw = root[key];
      if (raw == null && optional) return const [];
      if (raw is! List) {
        throw FormatException('Backup "$key" must be a JSON array');
      }
      return raw.map((item) {
        if (item is Map<String, dynamic>) return item;
        if (item is Map) return Map<String, dynamic>.from(item);
        throw FormatException('Backup "$key" contains non-object item');
      }).toList();
    }

    try {
      final users = readObjectList('users').map((m) {
        final user = AppUser.fromJson(m);
        if (user.id.trim().isEmpty ||
            user.email.trim().isEmpty ||
            user.displayName.trim().isEmpty) {
          throw FormatException('Invalid user record in backup: ${user.id}');
        }
        return user;
      }).toList();

      final groups = readObjectList('groups').map((m) {
        final group = ExpenseGroup.fromJson(m);
        if (group.id.trim().isEmpty || group.name.trim().isEmpty) {
          throw FormatException('Invalid group record in backup: ${group.id}');
        }
        HlcTimestamp.parse(group.hlcTimestamp);
        return group;
      }).toList();

      final expenses = readObjectList('expenses').map((m) {
        final expense = Expense.fromJson(m);
        _validateExpense(expense);
        return expense;
      }).toList();

      final settlements = readObjectList('settlements').map((m) {
        final settlement = Settlement.fromJson(m);
        _validateSettlement(settlement);
        return settlement;
      }).toList();

      final recurringRules =
          readObjectList('recurringRules', optional: true).map((m) {
        final rule = RecurringRule.fromJson(m);
        _validateRecurringRule(rule);
        return rule;
      }).toList();

      final preview = BackupPreview(
        backupVersion: version,
        exportedAtMillis: exportedAtMillis,
        app: app as String,
        userCount: users.length,
        groupCount: groups.length,
        expenseCount: expenses.length,
        settlementCount: settlements.length,
        recurringRuleCount: recurringRules.length,
      );

      return _ParsedBackup(
        preview: preview,
        users: users,
        groups: groups,
        expenses: expenses,
        settlements: settlements,
        recurringRules: recurringRules,
      );
    } on TypeError catch (e) {
      throw FormatException('Malformed backup field: $e');
    } on ArgumentError catch (e) {
      throw FormatException('Invalid backup value: ${e.message}');
    }
  }

  void _validateExpense(Expense expense) {
    if (expense.id.trim().isEmpty ||
        expense.groupId.trim().isEmpty ||
        expense.title.trim().isEmpty ||
        expense.currency.trim().isEmpty ||
        expense.updatedBy.trim().isEmpty) {
      throw FormatException('Invalid expense metadata for ${expense.id}');
    }
    HlcTimestamp.parse(expense.hlcTimestamp);
    if (expense.amountMinor <= 0) {
      throw FormatException(
        'Expense ${expense.id} has non-positive amountMinor: ${expense.amountMinor}',
      );
    }
    if (expense.payers.isEmpty || expense.splits.isEmpty) {
      throw FormatException(
        'Expense ${expense.id} must have at least one payer and split',
      );
    }
    if (expense.payers.any((p) => p.paidMinor < 0) ||
        expense.splits.any((s) => s.owedMinor < 0)) {
      throw FormatException(
        'Expense ${expense.id} contains negative payer or split amounts',
      );
    }
    final paidSum = expense.payers.fold<int>(0, (sum, p) => sum + p.paidMinor);
    final splitSum =
        expense.splits.fold<int>(0, (sum, s) => sum + s.owedMinor);
    if (paidSum != expense.amountMinor || splitSum != expense.amountMinor) {
      throw FormatException(
        'Expense ${expense.id} invariant failed: paid=$paidSum, splits=$splitSum, amount=${expense.amountMinor}',
      );
    }
    if (expense.fxRateMicros != null && expense.fxRateMicros! <= 0) {
      throw FormatException(
        'Expense ${expense.id} has non-positive fxRateMicros: ${expense.fxRateMicros}',
      );
    }
  }

  void _validateSettlement(Settlement settlement) {
    if (settlement.id.trim().isEmpty ||
        settlement.groupId.trim().isEmpty ||
        settlement.fromUserId.trim().isEmpty ||
        settlement.toUserId.trim().isEmpty ||
        settlement.currency.trim().isEmpty ||
        settlement.updatedBy.trim().isEmpty) {
      throw FormatException('Invalid settlement metadata for ${settlement.id}');
    }
    HlcTimestamp.parse(settlement.hlcTimestamp);
    if (settlement.amountMinor <= 0) {
      throw FormatException(
        'Settlement ${settlement.id} has non-positive amountMinor: ${settlement.amountMinor}',
      );
    }
    if (settlement.fromUserId == settlement.toUserId) {
      throw FormatException(
        'Settlement ${settlement.id} cannot have identical fromUserId and toUserId',
      );
    }
  }

  void _validateRecurringRule(RecurringRule rule) {
    if (rule.id.trim().isEmpty ||
        rule.groupId.trim().isEmpty ||
        rule.ownerUserId.trim().isEmpty) {
      throw FormatException('Invalid recurring rule metadata for ${rule.id}');
    }
    HlcTimestamp.parse(rule.hlcTimestamp);
    if (rule.anchorDay < 1 || rule.anchorDay > 31) {
      throw FormatException(
        'Recurring rule ${rule.id} has invalid anchorDay: ${rule.anchorDay}',
      );
    }
    if (rule.occurrenceIndex < 0) {
      throw FormatException(
        'Recurring rule ${rule.id} has negative occurrenceIndex',
      );
    }
    final t = rule.template;
    if (t.title.trim().isEmpty || t.currency.trim().isEmpty) {
      throw FormatException(
        'Recurring rule ${rule.id} template has empty title or currency',
      );
    }
    if (t.amountMinor <= 0 || t.payers.isEmpty || t.splits.isEmpty) {
      throw FormatException(
        'Recurring rule ${rule.id} template has invalid amounts/payers/splits',
      );
    }
    if (t.payers.any((p) => p.paidMinor < 0) ||
        t.splits.any((s) => s.owedMinor < 0)) {
      throw FormatException(
        'Recurring rule ${rule.id} template contains negative amounts',
      );
    }
    final paidSum = t.payers.fold<int>(0, (sum, p) => sum + p.paidMinor);
    final splitSum = t.splits.fold<int>(0, (sum, s) => sum + s.owedMinor);
    if (paidSum != t.amountMinor || splitSum != t.amountMinor) {
      throw FormatException(
        'Recurring rule ${rule.id} template invariant failed',
      );
    }
    if (t.fxRateMicros != null && t.fxRateMicros! <= 0) {
      throw FormatException(
        'Recurring rule ${rule.id} template has non-positive fxRateMicros',
      );
    }
  }

  /// Validates [jsonStr] and atomically LWW-merges (or replaces) into SQLite.
  Future<BackupRestoreResult> restoreFromBackupJson(
    String jsonStr, {
    bool replaceExisting = false,
  }) async {
    final db = _localDb;
    if (db == null) {
      throw StateError('LocalDatabase is required to restore a backup');
    }

    final parsed = _parseAndValidateBackupInternal(jsonStr);
    final counts = await db.importBackupMerge(
      users: parsed.users,
      groups: parsed.groups,
      expenses: parsed.expenses,
      settlements: parsed.settlements,
      recurringRules: parsed.recurringRules,
      replaceExisting: replaceExisting,
    );

    return BackupRestoreResult(
      preview: parsed.preview,
      usersApplied: counts.usersApplied,
      groupsApplied: counts.groupsApplied,
      expensesApplied: counts.expensesApplied,
      settlementsApplied: counts.settlementsApplied,
      recurringRulesApplied: counts.recurringRulesApplied,
      replaceExisting: replaceExisting,
    );
  }

  /// Writes [bytes] to an export file inside the configured directory and returns its path.
  Future<String> writeExportFile(String filename, Uint8List bytes) async {
    final safeName = filename.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    if (safeName.isEmpty) {
      throw ArgumentError.value(filename, 'filename', 'Filename cannot be empty');
    }
    final dir = await _exportDirectoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File(p.join(dir.path, safeName));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// Writes [bytes] to disk and triggers the injectable OS share sheet.
  Future<String> shareFileBytes(
    String filename,
    Uint8List bytes,
    String mimeType, {
    String? subject,
    String? text,
  }) async {
    final filePath = await writeExportFile(filename, bytes);
    await _fileSharer(
      filePath,
      mimeType,
      subject: subject,
      text: text,
    );
    return filePath;
  }

  /// Opens the platform JSON file picker (injectable for headless tests).
  Future<String?> pickJsonBackupFile() => _jsonFilePicker();
}
