import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:fairledger/data/export_service.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/recurring_expense_engine.dart';
import 'package:fairledger/domain/debt_simplifier.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<({Database rawDb, LocalDatabase localDb})> _openInMemoryDb() async {
  final rawDb = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: LocalDatabase.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            display_name TEXT NOT NULL,
            avatar_url TEXT,
            default_currency TEXT NOT NULL DEFAULT 'USD'
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            category TEXT NOT NULL,
            default_currency TEXT NOT NULL,
            member_ids_json TEXT NOT NULL,
            created_at_millis INTEGER NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            drive_folder_id TEXT,
            simplify_debts INTEGER NOT NULL DEFAULT 1,
            is_direct INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS expenses (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            title TEXT NOT NULL,
            amount_minor INTEGER NOT NULL,
            currency TEXT NOT NULL,
            category TEXT NOT NULL,
            expense_date_millis INTEGER NOT NULL,
            split_mode TEXT NOT NULL,
            payers_json TEXT NOT NULL,
            splits_json TEXT NOT NULL,
            updated_by TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            notes TEXT,
            receipt_drive_file_id TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            fx_base_currency TEXT,
            fx_quote_currency TEXT,
            fx_rate_micros INTEGER,
            fx_rate_date TEXT,
            receipt_local_id TEXT,
            itemized_json TEXT,
            recurring_rule_id TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS settlements (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            from_user_id TEXT NOT NULL,
            to_user_id TEXT NOT NULL,
            amount_minor INTEGER NOT NULL,
            currency TEXT NOT NULL,
            settled_at_millis INTEGER NOT NULL,
            updated_by TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            method TEXT NOT NULL,
            note TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_outbox (
            op_id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            op_json TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS applied_ops (
            op_id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            applied_at_millis INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_cursors (
            group_id TEXT NOT NULL,
            file_id TEXT NOT NULL,
            author_key TEXT NOT NULL,
            last_revision_id TEXT,
            last_md5 TEXT,
            last_hlc TEXT,
            last_compaction_epoch INTEGER NOT NULL DEFAULT 0,
            last_synced_millis INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (group_id, file_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS app_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS fx_rates (
            base_currency TEXT NOT NULL,
            quote_currency TEXT NOT NULL,
            rate_date TEXT NOT NULL,
            rate_micros INTEGER NOT NULL,
            source TEXT NOT NULL,
            fetched_at_millis INTEGER NOT NULL,
            PRIMARY KEY (base_currency, quote_currency, rate_date)
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS receipt_upload_queue (
            receipt_id TEXT PRIMARY KEY,
            expense_id TEXT NOT NULL,
            group_id TEXT NOT NULL,
            local_path TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending',
            retry_count INTEGER NOT NULL DEFAULT 0,
            drive_file_id TEXT,
            created_at_millis INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS recurring_rules (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            owner_user_id TEXT NOT NULL,
            frequency TEXT NOT NULL,
            anchor_day INTEGER NOT NULL,
            next_due_millis INTEGER NOT NULL,
            end_millis INTEGER,
            occurrence_index INTEGER NOT NULL DEFAULT 0,
            template_json TEXT NOT NULL,
            is_paused INTEGER NOT NULL DEFAULT 0,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            hlc_timestamp TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS group_keys (
            group_id TEXT PRIMARY KEY,
            key_id TEXT NOT NULL,
            is_e2ee_enabled INTEGER NOT NULL DEFAULT 0,
            created_at_millis INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS reminder_prefs (
            id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 0,
            cadence_days INTEGER NOT NULL DEFAULT 7,
            last_notified_millis INTEGER
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_adapter_config (
            id TEXT PRIMARY KEY,
            backend_type TEXT NOT NULL DEFAULT 'google_drive',
            config_json TEXT,
            updated_at_millis INTEGER NOT NULL
          )
        ''');
      },
    ),
  );
  return (rawDb: rawDb, localDb: LocalDatabase(database: rawDb));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const alice = AppUser(
    id: 'alice@example.com',
    email: 'alice@example.com',
    displayName: 'Alice',
    defaultCurrency: 'USD',
  );
  const bob = AppUser(
    id: 'bob@example.com',
    email: 'bob@example.com',
    displayName: 'Bob',
    defaultCurrency: 'EUR',
  );
  const carol = AppUser(
    id: 'carol@example.com',
    email: 'carol@example.com',
    displayName: 'Carol',
    defaultCurrency: 'JPY',
  );

  final usersById = <String, AppUser>{
    alice.id: alice,
    bob.id: bob,
    carol.id: carol,
  };

  group('ExportService RFC-4180 CSV & formula injection protection', () {
    test('formats integer minor units accurately for 0, 2, and 3 decimal currencies', () {
      expect(ExportService.formatMinorDecimal(1999, 'USD'), '19.99');
      expect(ExportService.formatMinorDecimal(1500, 'JPY'), '1500');
      expect(ExportService.formatMinorDecimal(1234, 'KWD'), '1.234');
      expect(ExportService.formatMinorDecimal(0, 'KWD'), '0.000');
      expect(ExportService.formatMinorDecimal(-2505, 'USD'), '-25.05');
      expect(ExportService.formatMinorWithCurrencyCode(-1234, 'KWD'), '-KWD 1.234');
    });

    test('neutralizes formula-injection prefixes in sanitizeCsvCell and CSV rows', () {
      expect(ExportService.sanitizeCsvCell('=SUM(A1)'), "'=SUM(A1)");
      expect(ExportService.sanitizeCsvCell("+cmd|'/C calc'!A0"), "'+cmd|'/C calc'!A0");
      expect(ExportService.sanitizeCsvCell('-1+1'), "'-1+1");
      expect(ExportService.sanitizeCsvCell('@evil'), "'@evil");
      expect(ExportService.sanitizeCsvCell('\tleading'), "'\tleading");
      expect(ExportService.sanitizeCsvCell('\rleading'), "'\rleading");
      expect(ExportService.sanitizeCsvCell('Safe text'), 'Safe text');
      expect(ExportService.sanitizeCsvCell(''), '');

      final service = ExportService();
      const group = ExpenseGroup(
        id: 'g-csv',
        name: '+cmd|calc',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: ['alice@example.com', 'bob@example.com'],
        createdAtMillis: 1700000000000,
        hlcTimestamp: '1700000000000-0000-alice@example.com',
      );
      const otherGroup = ExpenseGroup(
        id: 'g-other',
        name: 'Other',
        category: GroupCategory.other,
        defaultCurrency: 'USD',
        memberIds: ['alice@example.com', 'bob@example.com'],
        createdAtMillis: 1700000000000,
        hlcTimestamp: '1700000000000-0000-alice@example.com',
      );

      final expenses = [
        Expense(
          id: 'e-usd',
          groupId: 'g-csv',
          title: '=SUM(A1:A2)',
          amountMinor: 1999,
          currency: 'USD',
          category: '-1+1',
          expenseDateMillis: DateTime.utc(2025, 2, 10).millisecondsSinceEpoch,
          splitMode: SplitMode.exact,
          payers: const [
            ExpensePayer(userId: 'alice@example.com', paidMinor: 1000),
            ExpensePayer(userId: 'bob@example.com', paidMinor: 999),
          ],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 1500),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 499),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '1700000000100-0000-alice@example.com',
          notes: '@evil\nLine 2, "quoted"',
        ),
        Expense(
          id: 'e-jpy',
          groupId: 'g-csv',
          title: 'Tokyo Ramen',
          amountMinor: 1500,
          currency: 'JPY',
          category: 'Food',
          expenseDateMillis: DateTime.utc(2025, 2, 9).millisecondsSinceEpoch,
          splitMode: SplitMode.equal,
          payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 1500)],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 750),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 750),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '1700000000090-0000-alice@example.com',
          isDeleted: true,
        ),
        Expense(
          id: 'e-kwd',
          groupId: 'g-csv',
          title: 'Kuwait Coffee',
          amountMinor: 1234,
          currency: 'KWD',
          category: 'Cafe',
          expenseDateMillis: DateTime.utc(2025, 2, 8).millisecondsSinceEpoch,
          splitMode: SplitMode.equal,
          payers: const [ExpensePayer(userId: 'bob@example.com', paidMinor: 1234)],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 617),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 617),
          ],
          updatedBy: 'bob@example.com',
          hlcTimestamp: '1700000000080-0000-bob@example.com',
        ),
        Expense(
          id: 'e-filtered-out',
          groupId: 'g-other',
          title: 'Should Be Excluded',
          amountMinor: 500,
          currency: 'USD',
          category: 'Other',
          expenseDateMillis: DateTime.utc(2025, 2, 11).millisecondsSinceEpoch,
          splitMode: SplitMode.equal,
          payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 500)],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 250),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 250),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '1700000000110-0000-alice@example.com',
        ),
      ];

      final settlements = [
        Settlement(
          id: 's-1',
          groupId: 'g-csv',
          fromUserId: 'bob@example.com',
          toUserId: 'alice@example.com',
          amountMinor: 500,
          currency: 'USD',
          settledAtMillis: DateTime.utc(2025, 2, 7).millisecondsSinceEpoch,
          updatedBy: 'bob@example.com',
          hlcTimestamp: '1700000000070-0000-bob@example.com',
          method: 'Bank Transfer',
          note: '=HYPERLINK("http://bad")',
        ),
      ];

      final csv = service.generateCsv(
        groups: const [group, otherGroup],
        expenses: expenses,
        settlements: settlements,
        usersById: usersById,
        activeUserId: alice.id,
        filterGroupId: 'g-csv',
      );

      final parsed = const CsvToListConverter().convert(csv);
      expect(parsed.length, 5); // header + 3 expenses + 1 settlement
      expect(
        parsed.first,
        const [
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
        ],
      );

      // Row 1: USD multi-payer expense with formula payloads & multi-line quoted note.
      final usdRow = parsed[1];
      expect(usdRow[0], '2025-02-10');
      expect(usdRow[1], "'+cmd|calc");
      expect(usdRow[2], "'=SUM(A1:A2)");
      expect(usdRow[3], "'-1+1");
      expect(usdRow[4], 'USD');
      expect(csv.contains(',19.99,'), isTrue);
      expect(usdRow[6], 'Alice (10.00); Bob (9.99)');
      expect(csv.contains(',15.00,'), isTrue);
      expect(usdRow[8], "'-5.00");
      expect(usdRow[9], 'exact');
      expect(usdRow[10], "'@evil\nLine 2, \"quoted\"");
      expect(usdRow[11], 'Expense');
      expect(usdRow[12].toString(), 'false');

      // Row 2: JPY 0-decimal expense (deleted).
      final jpyRow = parsed[2];
      expect(jpyRow[4], 'JPY');
      expect(jpyRow[5].toString(), '1500');
      expect(jpyRow[7].toString(), '750');
      expect(jpyRow[12].toString(), 'true');

      // Row 3: KWD 3-decimal expense.
      final kwdRow = parsed[3];
      expect(kwdRow[4], 'KWD');
      expect(csv.contains(',1.234,'), isTrue);
      expect(csv.contains(',0.617,'), isTrue);
      expect(kwdRow[8], "'-0.617");

      // Row 4: Settlement row with neutralized formula note.
      final stlRow = parsed[4];
      expect(stlRow[0], '2025-02-07');
      expect(stlRow[2], 'Settlement: Bob -> Alice');
      expect(stlRow[8], "'-5.00");
      expect(stlRow[10], "'=HYPERLINK(\"http://bad\")");
      expect(stlRow[11], 'Settlement');

      expect(csv.contains('Should Be Excluded'), isFalse);
    });
  });

  group('ExportService multi-page PDF generation', () {
    test('generates valid %PDF- bytes for empty and 60-expense multi-page reports', () async {
      final service = ExportService();
      const group = ExpenseGroup(
        id: 'g-pdf',
        name: 'Eurotrip 2025',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: ['alice@example.com', 'bob@example.com', 'carol@example.com'],
        createdAtMillis: 1700000000000,
        hlcTimestamp: '1700000000000-0000-alice@example.com',
        simplifyDebts: true,
      );

      final emptyPdf = await service.generateGroupPdf(
        group: group,
        expenses: const [],
        settlements: const [],
        usersById: usersById,
        generatedAt: DateTime.utc(2025, 3, 1, 12, 0),
      );
      expect(emptyPdf.length, greaterThan(200));
      expect(ascii.decode(emptyPdf.sublist(0, 5)), '%PDF-');

      final manyExpenses = List<Expense>.generate(60, (i) {
        final day = (i % 28) + 1;
        final month = (i ~/ 28) + 1;
        return Expense(
          id: 'exp-pdf-$i',
          groupId: group.id,
          title: 'Expense Item #$i — Museum & Transit',
          amountMinor: 3000 + i * 15,
          currency: 'USD',
          category: 'Travel',
          expenseDateMillis: DateTime.utc(2025, month, day).millisecondsSinceEpoch,
          splitMode: SplitMode.equal,
          payers: [
            ExpensePayer(
              userId: i.isEven ? alice.id : bob.id,
              paidMinor: 3000 + i * 15,
            ),
          ],
          splits: [
            ExpenseSplit(userId: alice.id, owedMinor: 1000 + i * 5),
            ExpenseSplit(userId: bob.id, owedMinor: 1000 + i * 5),
            ExpenseSplit(userId: carol.id, owedMinor: 1000 + i * 5),
          ],
          updatedBy: alice.id,
          hlcTimestamp: '1700000000${i.toString().padLeft(3, '0')}-0000-alice@example.com',
        );
      });

      final multiPagePdf = await service.generateGroupPdf(
        group: group.copyWith(simplifyDebts: false),
        expenses: manyExpenses,
        settlements: [
          Settlement(
            id: 'stl-pdf-1',
            groupId: group.id,
            fromUserId: carol.id,
            toUserId: alice.id,
            amountMinor: 5000,
            currency: 'USD',
            settledAtMillis: DateTime.utc(2025, 2, 15).millisecondsSinceEpoch,
            updatedBy: carol.id,
            hlcTimestamp: '1700000090000-0000-carol@example.com',
          ),
        ],
        usersById: usersById,
        generatedAt: DateTime.utc(2025, 3, 1, 12, 0),
        pageFormat: PdfPageFormat.a4,
      );

      expect(multiPagePdf.length, greaterThan(2000));
      expect(ascii.decode(multiPagePdf.sublist(0, 5)), '%PDF-');

      final rawPdfText = latin1.decode(multiPagePdf, allowInvalid: true);
      final pageMatches =
          RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(rawPdfText).length;
      expect(pageMatches, greaterThan(1));
    });
  });

  group('ExportService lossless JSON backup & restore round-trip', () {
    late Database rawDb;
    late LocalDatabase targetDb;

    setUp(() async {
      final opened = await _openInMemoryDb();
      rawDb = opened.rawDb;
      targetDb = opened.localDb;
    });

    tearDown(() async {
      await rawDb.close();
    });

    test('round-trips users, groups, FX/itemized expenses, settlements, recurring rules, and balances losslessly', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_backup_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      String? sharedPath;
      String? sharedMime;
      final exportService = ExportService(
        exportDirectoryProvider: () async => tempDir,
        fileSharer: (path, mime, {subject, text}) async {
          sharedPath = path;
          sharedMime = mime;
        },
      );

      const users = [alice, bob, carol];
      const groups = [
        ExpenseGroup(
          id: 'g-trip',
          name: 'Tokyo Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com', 'carol@example.com'],
          createdAtMillis: 1700000000000,
          hlcTimestamp: '1700000000000-0000-alice@example.com',
          driveFolderId: 'drive-trip-1',
          simplifyDebts: true,
        ),
        ExpenseGroup(
          id: 'direct_alice@example.com__bob@example.com',
          name: 'Bob',
          category: GroupCategory.friends,
          defaultCurrency: 'EUR',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1700000001000,
          hlcTimestamp: '1700000001000-0000-alice@example.com',
          simplifyDebts: false,
          isDirect: true,
        ),
      ];

      const itemizedPayload = ItemizedReceiptPayload(
        items: [
          ItemizedReceiptLine(
            id: 'line-1',
            name: 'Ramen',
            amountMinor: 2000,
            assignedMemberIds: ['alice@example.com', 'bob@example.com'],
          ),
          ItemizedReceiptLine(
            id: 'line-2',
            name: 'Matcha',
            amountMinor: 500,
            assignedMemberIds: ['carol@example.com'],
          ),
        ],
        taxMinor: 250,
        tipMinor: 500,
        discountMinor: 150,
        splitExtrasProportionally: true,
      );

      const expenses = [
        Expense(
          id: 'exp-fx-itemized',
          groupId: 'g-trip',
          title: 'Dinner + FX',
          amountMinor: 3100,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: 1700001000000,
          splitMode: SplitMode.exact,
          payers: [
            ExpensePayer(userId: 'alice@example.com', paidMinor: 2100),
            ExpensePayer(userId: 'bob@example.com', paidMinor: 1000),
          ],
          splits: [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 1240, shareValue: 1240.0),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 1240, shareValue: 1240.0),
            ExpenseSplit(userId: 'carol@example.com', owedMinor: 620, shareValue: 620.0),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '1700001000000-0001-alice@example.com',
          notes: 'Converted from JPY',
          fxBaseCurrency: 'JPY',
          fxQuoteCurrency: 'USD',
          fxRateMicros: 6700,
          fxRateDate: '2025-02-01',
          itemizedPayload: itemizedPayload,
          recurringRuleId: 'rule-1',
        ),
        Expense(
          id: 'exp-deleted',
          groupId: 'g-trip',
          title: 'Cancelled Hotel',
          amountMinor: 12000,
          currency: 'USD',
          category: 'Lodging',
          expenseDateMillis: 1700002000000,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 12000)],
          splits: [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 6000),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 6000),
          ],
          updatedBy: 'bob@example.com',
          hlcTimestamp: '1700002000000-0000-bob@example.com',
          isDeleted: true,
        ),
      ];

      const settlements = [
        Settlement(
          id: 'stl-1',
          groupId: 'g-trip',
          fromUserId: 'carol@example.com',
          toUserId: 'alice@example.com',
          amountMinor: 300,
          currency: 'USD',
          settledAtMillis: 1700003000000,
          updatedBy: 'carol@example.com',
          hlcTimestamp: '1700003000000-0000-carol@example.com',
          method: 'Cash',
          note: 'Partial',
        ),
      ];

      const recurringRules = [
        RecurringRule(
          id: 'rule-1',
          groupId: 'g-trip',
          ownerUserId: 'alice@example.com',
          frequency: RecurrenceFrequency.monthly,
          anchorDay: 15,
          nextDueMillis: 1700010000000,
          endMillis: 1710000000000,
          occurrenceIndex: 2,
          template: RecurringExpenseTemplate(
            title: 'Monthly Rail Pass',
            amountMinor: 3000,
            currency: 'USD',
            category: 'Travel',
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 3000)],
            splits: [
              ExpenseSplit(userId: 'alice@example.com', owedMinor: 1500),
              ExpenseSplit(userId: 'bob@example.com', owedMinor: 1500),
            ],
            fxBaseCurrency: 'EUR',
            fxQuoteCurrency: 'USD',
            fxRateMicros: 1085000,
            fxRateDate: '2025-02-01',
          ),
          isPaused: false,
          isDeleted: false,
          hlcTimestamp: '1700004000000-0000-alice@example.com',
        ),
      ];

      final summary = await exportService.exportFullBackup(
        users: users,
        groups: groups,
        expenses: expenses,
        settlements: settlements,
        recurringRules: recurringRules,
        exportedAtMillis: 1700005000000,
        share: true,
      );

      expect(sharedPath, isNotNull);
      expect(File(sharedPath!).existsSync(), isTrue);
      expect(sharedMime, 'application/json');
      expect(summary.preview.backupVersion, ExportService.currentBackupVersion);
      expect(summary.preview.app, ExportService.backupAppId);
      expect(summary.preview.userCount, 3);
      expect(summary.preview.groupCount, 2);
      expect(summary.preview.expenseCount, 2);
      expect(summary.preview.settlementCount, 1);
      expect(summary.preview.recurringRuleCount, 1);

      final restoreService = ExportService(localDb: targetDb);
      final preview = restoreService.parseAndValidateBackup(summary.jsonContent);
      expect(preview.userCount, 3);
      expect(preview.groupCount, 2);
      expect(preview.expenseCount, 2);
      expect(preview.settlementCount, 1);
      expect(preview.recurringRuleCount, 1);

      final restoreResult = await restoreService.restoreFromBackupJson(
        summary.jsonContent,
        replaceExisting: true,
      );
      expect(restoreResult.usersApplied, 3);
      expect(restoreResult.groupsApplied, 2);
      expect(restoreResult.expensesApplied, 2);
      expect(restoreResult.settlementsApplied, 1);
      expect(restoreResult.recurringRulesApplied, 1);
      expect(restoreResult.replaceExisting, isTrue);

      final restoredUsers = await targetDb.getUsers();
      final restoredGroups = await targetDb.getGroups();
      final restoredExpenses = await targetDb.getExpenses();
      final restoredSettlements = await targetDb.getSettlements();
      final restoredRules = await targetDb.getRecurringRules(includeDeleted: true);

      expect(restoredUsers.map((u) => u.id).toSet(), const {'alice@example.com', 'bob@example.com', 'carol@example.com'});
      expect(restoredGroups.length, 2);
      final restoredDirect = restoredGroups.firstWhere((g) => g.isDirect);
      expect(restoredDirect.simplifyDebts, isFalse);

      expect(restoredExpenses.length, 2);
      final restoredFxExp =
          restoredExpenses.firstWhere((e) => e.id == 'exp-fx-itemized');
      expect(restoredFxExp.fxBaseCurrency, 'JPY');
      expect(restoredFxExp.fxQuoteCurrency, 'USD');
      expect(restoredFxExp.fxRateMicros, 6700);
      expect(restoredFxExp.fxRateDate, '2025-02-01');
      expect(restoredFxExp.recurringRuleId, 'rule-1');
      expect(restoredFxExp.itemizedPayload, isNotNull);
      expect(restoredFxExp.itemizedPayload!.items.length, 2);
      expect(restoredFxExp.itemizedPayload!.taxMinor, 250);
      expect(restoredFxExp.itemizedPayload!.tipMinor, 500);
      expect(restoredFxExp.itemizedPayload!.discountMinor, 150);

      final restoredDeletedExp =
          restoredExpenses.firstWhere((e) => e.id == 'exp-deleted');
      expect(restoredDeletedExp.isDeleted, isTrue);

      expect(restoredSettlements.single.amountMinor, 300);
      expect(restoredSettlements.single.note, 'Partial');

      expect(restoredRules.single.id, 'rule-1');
      expect(restoredRules.single.occurrenceIndex, 2);
      expect(restoredRules.single.endMillis, 1710000000000);
      expect(restoredRules.single.template.fxRateMicros, 1085000);

      final sourceBalances = DebtSimplifier.computeNetBalances(
        expenses: expenses,
        settlements: settlements,
      );
      final restoredBalances = DebtSimplifier.computeNetBalances(
        expenses: restoredExpenses,
        settlements: restoredSettlements,
      );
      expect(restoredBalances, sourceBalances);
    });

    test('LWW merge mode preserves newer local records when backup is stale', () async {
      await targetDb.upsertUser(alice);
      await targetDb.upsertGroupLww(
        const ExpenseGroup(
          id: 'g-lww',
          name: 'Local Newer Name',
          category: GroupCategory.home,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000009000-0000-alice@example.com',
        ),
      );

      final restoreService = ExportService(localDb: targetDb);
      final staleBackupJson = restoreService.generateFullBackupJson(
        users: const [alice, bob],
        groups: const [
          ExpenseGroup(
            id: 'g-lww',
            name: 'Backup Stale Name',
            category: GroupCategory.home,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0000000005000-0000-bob@example.com',
          ),
        ],
        expenses: const [],
        settlements: const [],
        exportedAtMillis: 1700000000000,
      );

      final result = await restoreService.restoreFromBackupJson(
        staleBackupJson,
        replaceExisting: false,
      );
      expect(result.groupsApplied, 0);
      expect((await targetDb.getGroupById('g-lww'))?.name, 'Local Newer Name');
    });

    test('rejects corrupted or invariant-violating backups cleanly without modifying DB', () async {
      await targetDb.upsertUser(alice);
      await targetDb.upsertGroupLww(
        const ExpenseGroup(
          id: 'g-existing',
          name: 'Untouched Group',
          category: GroupCategory.other,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000001000-0000-alice@example.com',
        ),
      );

      final restoreService = ExportService(localDb: targetDb);

      String makeValidBackupJson({
        List<Map<String, dynamic>>? expenses,
        List<Map<String, dynamic>>? settlements,
        List<Map<String, dynamic>>? recurringRules,
      }) {
        return jsonEncode({
          'backupVersion': 1,
          'app': 'FairLedger',
          'exportedAtMillis': 1700000000000,
          'users': [alice.toJson(), bob.toJson()],
          'groups': const <Map<String, dynamic>>[],
          'expenses': expenses ?? const <Map<String, dynamic>>[],
          'settlements': settlements ?? const <Map<String, dynamic>>[],
          'recurringRules': recurringRules ?? const <Map<String, dynamic>>[],
        });
      }

      // 1. Malformed JSON
      await expectLater(
        () => restoreService.restoreFromBackupJson('{not valid json'),
        throwsFormatException,
      );

      // 2. Wrong app identifier / unsupported version
      await expectLater(
        () => restoreService.restoreFromBackupJson(
          jsonEncode({
            'backupVersion': 99,
            'app': 'FairLedger',
            'exportedAtMillis': 1700000000000,
            'users': const [],
            'groups': const [],
            'expenses': const [],
            'settlements': const [],
          }),
        ),
        throwsFormatException,
      );

      // 3. Mismatched expense splits sum
      final badSplitExpense = const Expense(
        id: 'e-bad-split',
        groupId: 'g-existing',
        title: 'Bad Split',
        amountMinor: 1000,
        currency: 'USD',
        category: 'General',
        expenseDateMillis: 1000,
        splitMode: SplitMode.exact,
        payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 1000)],
        splits: [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 400),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 400),
        ],
        updatedBy: 'alice@example.com',
        hlcTimestamp: '0000000002000-0000-alice@example.com',
      ).toJson();

      await expectLater(
        () => restoreService.restoreFromBackupJson(
          makeValidBackupJson(expenses: [badSplitExpense]),
          replaceExisting: true,
        ),
        throwsFormatException,
      );

      // 4. Mismatched expense payers sum
      final badPayerExpense = const Expense(
        id: 'e-bad-payer',
        groupId: 'g-existing',
        title: 'Bad Payer',
        amountMinor: 1000,
        currency: 'USD',
        category: 'General',
        expenseDateMillis: 1000,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 900)],
        splits: [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 500),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 500),
        ],
        updatedBy: 'alice@example.com',
        hlcTimestamp: '0000000002000-0000-alice@example.com',
      ).toJson();

      await expectLater(
        () => restoreService.restoreFromBackupJson(
          makeValidBackupJson(expenses: [badPayerExpense]),
          replaceExisting: true,
        ),
        throwsFormatException,
      );

      // 5. Self-settlement rejected
      final selfSettlement = const Settlement(
        id: 's-self',
        groupId: 'g-existing',
        fromUserId: 'alice@example.com',
        toUserId: 'alice@example.com',
        amountMinor: 500,
        currency: 'USD',
        settledAtMillis: 1000,
        updatedBy: 'alice@example.com',
        hlcTimestamp: '0000000002000-0000-alice@example.com',
      ).toJson();

      await expectLater(
        () => restoreService.restoreFromBackupJson(
          makeValidBackupJson(settlements: [selfSettlement]),
          replaceExisting: true,
        ),
        throwsFormatException,
      );

      // 6. Recurring rule with mismatched template splits rejected
      final badRule = const RecurringRule(
        id: 'r-bad',
        groupId: 'g-existing',
        ownerUserId: 'alice@example.com',
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 1,
        nextDueMillis: 1000,
        template: RecurringExpenseTemplate(
          title: 'Bad Rule',
          amountMinor: 1000,
          currency: 'USD',
          category: 'General',
          splitMode: SplitMode.exact,
          payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 1000)],
          splits: [ExpenseSplit(userId: 'alice@example.com', owedMinor: 700)],
        ),
        hlcTimestamp: '0000000002000-0000-alice@example.com',
      ).toJson();

      await expectLater(
        () => restoreService.restoreFromBackupJson(
          makeValidBackupJson(recurringRules: [badRule]),
          replaceExisting: true,
        ),
        throwsFormatException,
      );

      // Verify existing DB was completely untouched despite replaceExisting: true!
      final groupsAfter = await targetDb.getGroups();
      expect(groupsAfter.length, 1);
      expect(groupsAfter.single.id, 'g-existing');
      expect(groupsAfter.single.name, 'Untouched Group');
      expect(await targetDb.getExpenses(), isEmpty);
      expect(await targetDb.getSettlements(), isEmpty);
      expect(await targetDb.getRecurringRules(includeDeleted: true), isEmpty);
    });
  });
}
