import 'dart:convert';
import 'dart:io';

import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/domain/hlc.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _createV1Schema(Database db) async {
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
      simplify_debts INTEGER NOT NULL DEFAULT 1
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
      is_deleted INTEGER NOT NULL DEFAULT 0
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
}

Future<void> _createV2Extras(Database db) async {
  await db.execute(
    'ALTER TABLE groups ADD COLUMN is_direct INTEGER NOT NULL DEFAULT 0',
  );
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
    CREATE INDEX IF NOT EXISTS idx_expenses_group_date
      ON expenses(group_id, is_deleted, expense_date_millis DESC)
  ''');
  await db.execute('''
    CREATE INDEX IF NOT EXISTS idx_settlements_group_date
      ON settlements(group_id, is_deleted, settled_at_millis DESC)
  ''');
  await db.execute('''
    CREATE INDEX IF NOT EXISTS idx_sync_outbox_group_hlc
      ON sync_outbox(group_id, hlc_timestamp ASC)
  ''');
  await db.execute('''
    CREATE INDEX IF NOT EXISTS idx_applied_ops_group
      ON applied_ops(group_id)
  ''');
}

Future<void> _createV3Extras(Database db) async {
  await db.execute('ALTER TABLE expenses ADD COLUMN fx_base_currency TEXT');
  await db.execute('ALTER TABLE expenses ADD COLUMN fx_quote_currency TEXT');
  await db.execute('ALTER TABLE expenses ADD COLUMN fx_rate_micros INTEGER');
  await db.execute('ALTER TABLE expenses ADD COLUMN fx_rate_date TEXT');
  await db.execute('ALTER TABLE expenses ADD COLUMN receipt_local_id TEXT');
  await db.execute('ALTER TABLE expenses ADD COLUMN itemized_json TEXT');
  await db.execute('ALTER TABLE expenses ADD COLUMN recurring_rule_id TEXT');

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
    CREATE INDEX IF NOT EXISTS idx_recurring_next_due
      ON recurring_rules(is_deleted, is_paused, next_due_millis ASC)
  ''');
}

Future<void> _createV4Extras(Database db) async {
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
}

Future<({Database rawDb, LocalDatabase localDb})> _openInMemoryV2Db() async {
  final rawDb = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: LocalDatabase.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await _createV1Schema(db);
        await _createV2Extras(db);
        await _createV3Extras(db);
        await _createV4Extras(db);
      },
    ),
  );
  return (rawDb: rawDb, localDb: LocalDatabase(database: rawDb));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('SQLite v1 -> v2 migration', () {
    test('upgrades raw v1 database with sample rows and creates v2 schema + indexes', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_v1_v2_');
      final prevPath = await databaseFactory.getDatabasesPath();
      await databaseFactory.setDatabasesPath(tempDir.path);
      addTearDown(() async {
        await databaseFactory.setDatabasesPath(prevPath);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final dbFilePath = p.join(tempDir.path, 'fairledger.db');
      final v1Db = await databaseFactoryFfi.openDatabase(
        dbFilePath,
        options: OpenDatabaseOptions(
          version: 1,
          singleInstance: false,
          onCreate: (db, version) async {
            await _createV1Schema(db);
          },
        ),
      );

      await v1Db.insert('users', {
        'id': 'alice@example.com',
        'email': 'alice@example.com',
        'display_name': 'Alice',
        'avatar_url': null,
        'default_currency': 'USD',
      });
      await v1Db.insert('groups', {
        'id': 'g-v1',
        'name': 'Legacy Trip',
        'category': 'trip',
        'default_currency': 'USD',
        'member_ids_json': jsonEncode(['alice@example.com', 'bob@example.com']),
        'created_at_millis': 1700000000000,
        'hlc_timestamp': '1700000000000-0000-alice@example.com',
        'drive_folder_id': 'folder-v1',
        'simplify_debts': 1,
      });
      await v1Db.insert('expenses', {
        'id': 'e-v1',
        'group_id': 'g-v1',
        'title': 'Train Tickets',
        'amount_minor': 4200,
        'currency': 'USD',
        'category': 'Travel',
        'expense_date_millis': 1700000010000,
        'split_mode': 'equal',
        'payers_json': jsonEncode([
          {'userId': 'alice@example.com', 'paidMinor': 4200},
        ]),
        'splits_json': jsonEncode([
          {'userId': 'alice@example.com', 'owedMinor': 2100, 'shareValue': 1.0},
          {'userId': 'bob@example.com', 'owedMinor': 2100, 'shareValue': 1.0},
        ]),
        'updated_by': 'alice@example.com',
        'hlc_timestamp': '1700000010000-0001-alice@example.com',
        'notes': 'Round trip',
        'receipt_drive_file_id': null,
        'is_deleted': 0,
      });
      await v1Db.insert('settlements', {
        'id': 's-v1',
        'group_id': 'g-v1',
        'from_user_id': 'bob@example.com',
        'to_user_id': 'alice@example.com',
        'amount_minor': 1000,
        'currency': 'USD',
        'settled_at_millis': 1700000020000,
        'updated_by': 'bob@example.com',
        'hlc_timestamp': '1700000020000-0000-bob@example.com',
        'method': 'Cash',
        'note': 'Part payment',
        'is_deleted': 0,
      });
      await v1Db.insert('sync_outbox', {
        'op_id': 'op-v1',
        'group_id': 'g-v1',
        'hlc_timestamp': '1700000020000-0000-bob@example.com',
        'op_json': jsonEncode({
          'opId': 'op-v1',
          'groupId': 'g-v1',
          'authorId': 'bob@example.com',
          'hlcTimestamp': '1700000020000-0000-bob@example.com',
          'type': 'upsertSettlement',
          'payload': {'id': 's-v1'},
        }),
      });
      await v1Db.insert('applied_ops', {
        'op_id': 'op-applied-v1',
        'group_id': 'g-v1',
        'applied_at_millis': 1700000030000,
      });
      await v1Db.close();

      final upgradedLocalDb = LocalDatabase();
      final upgradedDb = await upgradedLocalDb.db;
      addTearDown(() async {
        await upgradedDb.close();
      });

      final groupCols = await upgradedDb.rawQuery('PRAGMA table_info(groups)');
      expect(groupCols.any((c) => c['name'] == 'is_direct'), isTrue);

      final tableRows = await upgradedDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tableRows.map((r) => r['name'] as String).toSet();
      expect(tableNames, containsAll(['sync_cursors', 'app_settings']));

      final indexRows = await upgradedDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final indexNames = indexRows.map((r) => r['name'] as String).toSet();
      expect(
        indexNames,
        containsAll([
          'idx_expenses_group_date',
          'idx_settlements_group_date',
          'idx_sync_outbox_group_hlc',
          'idx_applied_ops_group',
        ]),
      );

      // Verify zero data loss across all v1 tables.
      final users = await upgradedLocalDb.getUsers();
      expect(users.length, 1);
      expect(users.first.displayName, 'Alice');

      final groups = await upgradedLocalDb.getGroups();
      expect(groups.length, 1);
      expect(groups.first.name, 'Legacy Trip');
      expect(groups.first.isDirect, isFalse);

      final expenses = await upgradedLocalDb.getExpenses();
      expect(expenses.length, 1);
      expect(expenses.first.title, 'Train Tickets');
      expect(expenses.first.amountMinor, 4200);
      expect(expenses.first.notes, 'Round trip');

      final settlements = await upgradedLocalDb.getSettlements();
      expect(settlements.length, 1);
      expect(settlements.first.amountMinor, 1000);

      final outbox = await upgradedLocalDb.getPendingOutbox();
      expect(outbox.length, 1);
      expect(outbox.first.opId, 'op-v1');
      expect(outbox.first.schemaVersion, 1);

      expect(await upgradedLocalDb.hasAppliedOp('op-applied-v1'), isTrue);

      // Verify new v2 sync_cursors & app_settings CRUD.
      await upgradedLocalDb.upsertSyncCursor(
        const SyncCursorRecord(
          groupId: 'g-v1',
          fileId: 'file-1',
          authorKey: 'abc123',
          lastRevisionId: 'rev-1',
          lastMd5: 'md5-1',
          lastHlc: '1700000020000-0000-bob@example.com',
          lastCompactionEpoch: 1,
          lastSyncedMillis: 1700000040000,
        ),
      );
      final cursors = await upgradedLocalDb.getSyncCursors('g-v1');
      expect(cursors.length, 1);
      expect(cursors.first.lastRevisionId, 'rev-1');

      await upgradedLocalDb.setSetting('themeMode', 'dark');
      expect(await upgradedLocalDb.getSetting('themeMode'), 'dark');
      await upgradedLocalDb.deleteSetting('themeMode');
      expect(await upgradedLocalDb.getSetting('themeMode'), isNull);
    });
  });

  group('LWW HLC rules and getMaxHlcTimestamp', () {
    late Database rawDb;
    late LocalDatabase db;

    setUp(() async {
      final opened = await _openInMemoryV2Db();
      rawDb = opened.rawDb;
      db = opened.localDb;
    });

    tearDown(() async {
      await rawDb.close();
    });

    test('enforces strict LWW HLC ordering on groups, expenses, and settlements', () async {
      const g1 = ExpenseGroup(
        id: 'g1',
        name: 'Initial Name',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: ['alice', 'bob'],
        createdAtMillis: 1000,
        hlcTimestamp: '0000000005000-0001-alice',
      );
      expect(await db.upsertGroupLww(g1), isTrue);
      // Equal HLC rejected.
      expect(await db.upsertGroupLww(g1.copyWith(name: 'Equal')), isFalse);
      // Older wall HLC rejected.
      expect(
        await db.upsertGroupLww(
          g1.copyWith(
            name: 'Older',
            hlcTimestamp: '0000000004999-0099-bob',
          ),
        ),
        isFalse,
      );
      // Newer logical counter wins.
      expect(
        await db.upsertGroupLww(
          g1.copyWith(
            name: 'Newer Logical',
            hlcTimestamp: '0000000005000-0002-alice',
          ),
        ),
        isTrue,
      );
      // Same wall + logical, higher nodeId tie-breaker wins.
      expect(
        await db.upsertGroupLww(
          g1.copyWith(
            name: 'Tiebreak Node',
            hlcTimestamp: '0000000005000-0002-bob',
          ),
        ),
        isTrue,
      );
      expect((await db.getGroupById('g1'))?.name, 'Tiebreak Node');

      const e1 = Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountMinor: 2000,
        currency: 'USD',
        category: 'Food & Drink',
        expenseDateMillis: 1000,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: 'alice', paidMinor: 2000)],
        splits: [
          ExpenseSplit(userId: 'alice', owedMinor: 1000),
          ExpenseSplit(userId: 'bob', owedMinor: 1000),
        ],
        updatedBy: 'alice',
        hlcTimestamp: '0000000006000-0001-alice',
      );
      expect(await db.upsertExpenseLww(e1), isTrue);
      expect(
        await db.upsertExpenseLww(
          e1.copyWith(
            title: 'Stale Edit',
            hlcTimestamp: '0000000006000-0000-bob',
          ),
        ),
        isFalse,
      );
      expect(
        await db.upsertExpenseLww(
          e1.copyWith(
            title: 'Tombstone',
            isDeleted: true,
            hlcTimestamp: '0000000006001-0000-alice',
          ),
        ),
        isTrue,
      );
      final storedExpense = (await db.getExpenses(groupId: 'g1')).single;
      expect(storedExpense.isDeleted, isTrue);
      expect(storedExpense.title, 'Tombstone');

      const s1 = Settlement(
        id: 's1',
        groupId: 'g1',
        fromUserId: 'bob',
        toUserId: 'alice',
        amountMinor: 1000,
        currency: 'USD',
        settledAtMillis: 2000,
        updatedBy: 'bob',
        hlcTimestamp: '0000000007000-0000-bob',
      );
      expect(await db.upsertSettlementLww(s1), isTrue);
      expect(
        await db.upsertSettlementLww(
          s1.copyWith(
            amountMinor: 500,
            hlcTimestamp: '0000000006999-0005-alice',
          ),
        ),
        isFalse,
      );
      expect(
        await db.upsertSettlementLww(
          s1.copyWith(
            amountMinor: 1200,
            hlcTimestamp: '0000000007000-0001-alice',
          ),
        ),
        isTrue,
      );
      expect((await db.getSettlements(groupId: 'g1')).single.amountMinor, 1200);
    });

    test('getMaxHlcTimestamp returns max across all tables and ignores corrupt rows', () async {
      expect(await db.getMaxHlcTimestamp(), isNull);

      await db.upsertGroupLww(
        const ExpenseGroup(
          id: 'g1',
          name: 'G1',
          category: GroupCategory.other,
          defaultCurrency: 'USD',
          memberIds: ['a'],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000001000-0001-a',
        ),
      );
      await db.enqueueOutbox(
        const SyncOperation(
          opId: 'op1',
          groupId: 'g1',
          authorId: 'a',
          hlcTimestamp: '0000000009000-0003-a',
          type: SyncOpType.upsertGroup,
          payload: {'id': 'g1'},
        ),
      );
      await db.upsertSyncCursor(
        const SyncCursorRecord(
          groupId: 'g1',
          fileId: 'f1',
          authorKey: 'k1',
          lastHlc: '0000000009500-0002-b',
        ),
      );
      // Corrupt timestamp in a cursor row should be ignored gracefully.
      await db.upsertSyncCursor(
        const SyncCursorRecord(
          groupId: 'g1',
          fileId: 'f2',
          authorKey: 'k2',
          lastHlc: 'not-a-valid-hlc',
        ),
      );

      final maxHlc = await db.getMaxHlcTimestamp();
      expect(maxHlc, HlcTimestamp.parse('0000000009500-0002-b'));
    });
  });

  group('Atomic migrateLocalIdentity', () {
    late Database rawDb;
    late LocalDatabase db;

    setUp(() async {
      final opened = await _openInMemoryV2Db();
      rawDb = opened.rawDb;
      db = opened.localDb;
    });

    tearDown(() async {
      await rawDb.close();
    });

    test('rejects empty or local_me target user IDs', () async {
      expect(() => db.migrateLocalIdentity(''), throwsArgumentError);
      expect(() => db.migrateLocalIdentity('local_me'), throwsArgumentError);
    });

    test('consolidates duplicate members/payers/splits, re-keys canonical direct groups, and archives self-settlement collisions', () async {
      const targetEmail = 'alice@example.com';
      const friendEmail = 'bob@example.com';
      final canonicalId = canonicalDirectGroupId(targetEmail, friendEmail);

      await db.upsertUser(
        const AppUser(
          id: LocalDatabase.localFallbackUserId,
          email: LocalDatabase.localFallbackUserId,
          displayName: 'You',
        ),
      );

      // 1. Shared group containing both 'local_me' and 'alice@example.com' (duplicate member consolidation).
      const sharedGroup = ExpenseGroup(
        id: 'shared-g1',
        name: 'Housemates',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: ['local_me', targetEmail, friendEmail],
        createdAtMillis: 1000,
        hlcTimestamp: '0000000001000-0000-local_me',
      );
      await db.upsertGroupLww(sharedGroup);

      // Expense where both 'local_me' and 'alice@example.com' appear in payers and splits.
      const dupExpense = Expense(
        id: 'exp-dup',
        groupId: 'shared-g1',
        title: 'Groceries',
        amountMinor: 3000,
        currency: 'USD',
        category: 'Groceries',
        expenseDateMillis: 1100,
        splitMode: SplitMode.exact,
        payers: [
          ExpensePayer(userId: 'local_me', paidMinor: 1200),
          ExpensePayer(userId: targetEmail, paidMinor: 800),
          ExpensePayer(userId: friendEmail, paidMinor: 1000),
        ],
        splits: [
          ExpenseSplit(userId: 'local_me', owedMinor: 700, shareValue: 700.0),
          ExpenseSplit(userId: targetEmail, owedMinor: 800, shareValue: 800.0),
          ExpenseSplit(userId: friendEmail, owedMinor: 1500, shareValue: 1500.0),
        ],
        updatedBy: 'local_me',
        hlcTimestamp: '0000000001100-0000-local_me',
      );
      await db.upsertExpenseLww(dupExpense);
      await db.enqueueOutbox(
        SyncOperation(
          opId: 'op-dup-exp',
          groupId: 'shared-g1',
          authorId: 'local_me',
          hlcTimestamp: dupExpense.hlcTimestamp,
          type: SyncOpType.upsertExpense,
          payload: dupExpense.toJson(),
        ),
      );

      // Self-settlement collision: 'local_me' paid 'alice@example.com'.
      const selfCollision = Settlement(
        id: 'stl-self',
        groupId: 'shared-g1',
        fromUserId: 'local_me',
        toUserId: targetEmail,
        amountMinor: 500,
        currency: 'USD',
        settledAtMillis: 1200,
        updatedBy: 'local_me',
        hlcTimestamp: '0000000001200-0000-local_me',
        note: 'Offline test',
      );
      await db.upsertSettlementLww(selfCollision);
      await db.enqueueOutbox(
        SyncOperation(
          opId: 'op-self-stl',
          groupId: 'shared-g1',
          authorId: 'local_me',
          hlcTimestamp: selfCollision.hlcTimestamp,
          type: SyncOpType.upsertSettlement,
          payload: selfCollision.toJson(),
        ),
      );

      // 2. Existing canonical direct group (e.g. pulled from Drive) + temp offline direct group.
      final existingCanonical = ExpenseGroup(
        id: canonicalId,
        name: 'Bob',
        category: GroupCategory.friends,
        defaultCurrency: 'USD',
        memberIds: const [targetEmail, friendEmail],
        createdAtMillis: 900,
        hlcTimestamp: '0000000000900-0000-$friendEmail',
        driveFolderId: 'drive-canonical-folder',
        isDirect: true,
      );
      await db.upsertGroupLww(existingCanonical);
      await db.upsertSyncCursor(
        SyncCursorRecord(
          groupId: canonicalId,
          fileId: 'shared-cursor-file',
          authorKey: 'bobkey',
          lastRevisionId: 'rev-canon',
        ),
      );

      const tempDirectId = 'temp-direct-local';
      const tempDirectGroup = ExpenseGroup(
        id: tempDirectId,
        name: 'Bob',
        category: GroupCategory.friends,
        defaultCurrency: 'USD',
        memberIds: ['local_me', friendEmail],
        createdAtMillis: 1500,
        hlcTimestamp: '0000000001500-0000-local_me',
        driveFolderId: 'drive-temp-folder',
        isDirect: true,
      );
      await db.upsertGroupLww(tempDirectGroup);
      await db.enqueueOutbox(
        SyncOperation(
          opId: 'op-temp-direct-group',
          groupId: tempDirectId,
          authorId: 'local_me',
          hlcTimestamp: tempDirectGroup.hlcTimestamp,
          type: SyncOpType.upsertGroup,
          payload: tempDirectGroup.toJson(),
        ),
      );
      await db.upsertSyncCursor(
        const SyncCursorRecord(
          groupId: tempDirectId,
          fileId: 'shared-cursor-file',
          authorKey: 'bobkey',
          lastRevisionId: 'rev-temp',
        ),
      );
      await db.markOpApplied('applied-temp-1', tempDirectId);

      const directExpense = Expense(
        id: 'exp-direct-1',
        groupId: tempDirectId,
        title: 'Coffee',
        amountMinor: 800,
        currency: 'USD',
        category: 'Food & Drink',
        expenseDateMillis: 1600,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: 'local_me', paidMinor: 800)],
        splits: [
          ExpenseSplit(userId: 'local_me', owedMinor: 400),
          ExpenseSplit(userId: friendEmail, owedMinor: 400),
        ],
        updatedBy: 'local_me',
        hlcTimestamp: '0000000001600-0000-local_me',
      );
      await db.upsertExpenseLww(directExpense);
      await db.enqueueOutbox(
        SyncOperation(
          opId: 'op-direct-exp',
          groupId: tempDirectId,
          authorId: 'local_me',
          hlcTimestamp: directExpense.hlcTimestamp,
          type: SyncOpType.upsertExpense,
          payload: directExpense.toJson(),
        ),
      );

      final preCounts = await db.countLocalMeRecords();
      expect(preCounts.hasAny, isTrue);
      expect(preCounts.groupCount, 2);
      expect(preCounts.expenseCount, 2);
      expect(preCounts.settlementCount, 1);

      await db.migrateLocalIdentity(
        targetEmail,
        displayName: 'Alice',
        email: targetEmail,
      );

      // Zero 'local_me' references remain anywhere.
      final postCounts = await db.countLocalMeRecords();
      expect(postCounts.hasAny, isFalse);
      expect(await db.getUserById(LocalDatabase.localFallbackUserId), isNull);
      expect((await db.getUserById(targetEmail))?.displayName, 'Alice');

      // Shared group deduplicated members.
      final migratedShared = await db.getGroupById('shared-g1');
      expect(migratedShared?.memberIds, [targetEmail, friendEmail]);

      // Consolidated payers and splits preserve sum == amountMinor.
      final migratedDupExp =
          (await db.getExpenses(groupId: 'shared-g1')).single;
      expect(migratedDupExp.updatedBy, targetEmail);
      expect(migratedDupExp.payers.length, 2);
      expect(
        migratedDupExp.payers.firstWhere((p) => p.userId == targetEmail).paidMinor,
        2000,
      );
      expect(
        migratedDupExp.payers.fold<int>(0, (s, p) => s + p.paidMinor),
        3000,
      );
      expect(migratedDupExp.splits.length, 2);
      expect(
        migratedDupExp.splits.firstWhere((s) => s.userId == targetEmail).owedMinor,
        1500,
      );
      expect(
        migratedDupExp.splits.firstWhere((s) => s.userId == targetEmail).shareValue,
        1500.0,
      );
      expect(
        migratedDupExp.splits.fold<int>(0, (s, x) => s + x.owedMinor),
        3000,
      );

      // Self-settlement archived safely and excluded from outbox.
      final archivedSettlement =
          (await db.getSettlements(groupId: 'shared-g1')).single;
      expect(archivedSettlement.isDeleted, isTrue);
      expect(archivedSettlement.fromUserId, targetEmail);
      expect(archivedSettlement.toUserId, 'self_merged_stl-self');
      expect(
        archivedSettlement.note,
        contains('[Auto-archived self-settlement during identity merge]'),
      );

      // Temp direct group was deleted and re-homed onto canonical v5 group.
      expect(await db.getGroupById(tempDirectId), isNull);
      final mergedCanon = await db.getGroupById(canonicalId);
      expect(mergedCanon, isNotNull);
      expect(mergedCanon!.driveFolderId, 'drive-canonical-folder');
      expect(mergedCanon.memberIds, [targetEmail, friendEmail]);

      final directExpenses = await db.getExpenses(groupId: canonicalId);
      expect(directExpenses.length, 1);
      expect(directExpenses.single.id, 'exp-direct-1');
      expect(directExpenses.single.updatedBy, targetEmail);

      // Re-homed cursors handled conflict cleanly without duplicate rows.
      final canonCursors = await db.getSyncCursors(canonicalId);
      expect(canonCursors.length, 1);
      expect(await db.getSyncCursors(tempDirectId), isEmpty);

      // applied_ops re-homed to canonicalId.
      final appliedRows = await rawDb.query(
        'applied_ops',
        where: 'op_id = ?',
        whereArgs: ['applied-temp-1'],
      );
      expect(appliedRows.single['group_id'], canonicalId);

      // Outbox contains rewritten ops (none for self-settlement or temp group ID).
      final outbox = await db.getPendingOutbox();
      expect(outbox.any((o) => o.opId == 'op-self-stl'), isFalse);
      expect(outbox.any((o) => o.opId == 'op-temp-direct-group'), isFalse);
      expect(outbox.any((o) => o.groupId == tempDirectId), isFalse);
      expect(
        outbox.any(
          (o) => o.type == SyncOpType.upsertGroup && o.groupId == canonicalId,
        ),
        isTrue,
      );
      final rewrittenDirectExpOp = outbox.firstWhere(
        (o) => o.opId == 'op-direct-exp',
      );
      expect(rewrittenDirectExpOp.groupId, canonicalId);
      expect(rewrittenDirectExpOp.authorId, targetEmail);
      expect(rewrittenDirectExpOp.payload['groupId'], canonicalId);
    });

    test('account switch does not re-merge User A records into User B', () async {
      await db.upsertGroupLww(
        const ExpenseGroup(
          id: 'g-alice',
          name: 'Alice Only',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'carol@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000001000-0000-alice@example.com',
        ),
      );

      final counts = await db.countLocalMeRecords();
      expect(counts.hasAny, isFalse);

      await db.migrateLocalIdentity('bob@example.com', displayName: 'Bob');
      final aliceGroup = await db.getGroupById('g-alice');
      expect(
        aliceGroup?.memberIds,
        ['alice@example.com', 'carol@example.com'],
      );
    });
  });

  group('SQLite v2 -> v3 migration & Phase 2 DAOs', () {
    test('upgrades raw v2 database to v3 without losing data and creates v3 schema', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_v2_v3_');
      final prevPath = await databaseFactory.getDatabasesPath();
      await databaseFactory.setDatabasesPath(tempDir.path);
      addTearDown(() async {
        await databaseFactory.setDatabasesPath(prevPath);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final dbFilePath = p.join(tempDir.path, 'fairledger.db');
      final v2Db = await databaseFactoryFfi.openDatabase(
        dbFilePath,
        options: OpenDatabaseOptions(
          version: 2,
          singleInstance: false,
          onCreate: (db, version) async {
            await _createV1Schema(db);
            await _createV2Extras(db);
          },
        ),
      );

      await v2Db.insert('groups', {
        'id': 'g-v2',
        'name': 'V2 Group',
        'category': 'home',
        'default_currency': 'USD',
        'member_ids_json': jsonEncode(['alice@example.com', 'bob@example.com']),
        'created_at_millis': 1700000000000,
        'hlc_timestamp': '0001700000000000-0000-alice@example.com',
        'drive_folder_id': null,
        'simplify_debts': 1,
        'is_direct': 0,
      });
      await v2Db.insert('expenses', {
        'id': 'e-v2',
        'group_id': 'g-v2',
        'title': 'V2 Rent',
        'amount_minor': 10000,
        'currency': 'USD',
        'category': 'Rent',
        'expense_date_millis': 1700000010000,
        'split_mode': 'equal',
        'payers_json': jsonEncode([
          {'userId': 'alice@example.com', 'paidMinor': 10000},
        ]),
        'splits_json': jsonEncode([
          {'userId': 'alice@example.com', 'owedMinor': 5000, 'shareValue': 1.0},
          {'userId': 'bob@example.com', 'owedMinor': 5000, 'shareValue': 1.0},
        ]),
        'updated_by': 'alice@example.com',
        'hlc_timestamp': '0001700000010000-0001-alice@example.com',
        'notes': 'Legacy v2 note',
        'receipt_drive_file_id': null,
        'is_deleted': 0,
      });
      await v2Db.close();

      final upgradedLocalDb = LocalDatabase();
      final upgradedDb = await upgradedLocalDb.db;
      addTearDown(() async {
        await upgradedDb.close();
      });

      final expenseCols =
          await upgradedDb.rawQuery('PRAGMA table_info(expenses)');
      final colNames = expenseCols.map((c) => c['name'] as String).toSet();
      expect(
        colNames,
        containsAll([
          'fx_base_currency',
          'fx_quote_currency',
          'fx_rate_micros',
          'fx_rate_date',
          'receipt_local_id',
          'itemized_json',
          'recurring_rule_id',
        ]),
      );

      final tableRows = await upgradedDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tableRows.map((r) => r['name'] as String).toSet();
      expect(
        tableNames,
        containsAll(['fx_rates', 'receipt_upload_queue', 'recurring_rules']),
      );

      final indexRows = await upgradedDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final indexNames = indexRows.map((r) => r['name'] as String).toSet();
      expect(indexNames, contains('idx_recurring_next_due'));

      // Existing v2 expense preserved with null Phase 2 fields.
      final loaded = (await upgradedLocalDb.getExpenses(groupId: 'g-v2')).single;
      expect(loaded.title, 'V2 Rent');
      expect(loaded.amountMinor, 10000);
      expect(loaded.fxBaseCurrency, isNull);
      expect(loaded.itemizedPayload, isNull);
      expect(loaded.hasPhase2Fields, isFalse);
    });

    test('v2 -> v3 migration preserves all v2 tables/rows and is idempotent on re-run', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_v2_v3_idem_');
      final prevPath = await databaseFactory.getDatabasesPath();
      await databaseFactory.setDatabasesPath(tempDir.path);
      addTearDown(() async {
        await databaseFactory.setDatabasesPath(prevPath);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final dbFilePath = p.join(tempDir.path, 'fairledger.db');
      final v2Db = await databaseFactoryFfi.openDatabase(
        dbFilePath,
        options: OpenDatabaseOptions(
          version: 2,
          singleInstance: false,
          onCreate: (db, version) async {
            await _createV1Schema(db);
            await _createV2Extras(db);
          },
        ),
      );

      await v2Db.insert('users', {
        'id': 'alice@example.com',
        'email': 'alice@example.com',
        'display_name': 'Alice',
        'avatar_url': null,
        'default_currency': 'USD',
      });
      await v2Db.insert('groups', {
        'id': 'g-v2-direct',
        'name': 'Bob',
        'category': 'friends',
        'default_currency': 'EUR',
        'member_ids_json': jsonEncode(['alice@example.com', 'bob@example.com']),
        'created_at_millis': 1700000000000,
        'hlc_timestamp': '0001700000000000-0000-alice@example.com',
        'drive_folder_id': 'folder-v2',
        'simplify_debts': 1,
        'is_direct': 1,
      });
      await v2Db.insert('expenses', {
        'id': 'e-v2-keep',
        'group_id': 'g-v2-direct',
        'title': 'Museum',
        'amount_minor': 3000,
        'currency': 'EUR',
        'category': 'Entertainment',
        'expense_date_millis': 1700000010000,
        'split_mode': 'equal',
        'payers_json': jsonEncode([
          {'userId': 'alice@example.com', 'paidMinor': 3000},
        ]),
        'splits_json': jsonEncode([
          {'userId': 'alice@example.com', 'owedMinor': 1500, 'shareValue': 1.0},
          {'userId': 'bob@example.com', 'owedMinor': 1500, 'shareValue': 1.0},
        ]),
        'updated_by': 'alice@example.com',
        'hlc_timestamp': '0001700000010000-0001-alice@example.com',
        'notes': 'Skip line',
        'receipt_drive_file_id': 'drive-v2-rcpt',
        'is_deleted': 0,
      });
      await v2Db.insert('settlements', {
        'id': 's-v2-keep',
        'group_id': 'g-v2-direct',
        'from_user_id': 'bob@example.com',
        'to_user_id': 'alice@example.com',
        'amount_minor': 1500,
        'currency': 'EUR',
        'settled_at_millis': 1700000020000,
        'updated_by': 'bob@example.com',
        'hlc_timestamp': '0001700000020000-0000-bob@example.com',
        'method': 'Cash',
        'note': 'Settled in Rome',
        'is_deleted': 0,
      });
      await v2Db.insert('sync_cursors', {
        'group_id': 'g-v2-direct',
        'file_id': 'file-bob',
        'author_key': 'bob_key',
        'last_revision_id': 'rev-2',
        'last_md5': 'md5-2',
        'last_hlc': '0001700000020000-0000-bob@example.com',
        'last_compaction_epoch': 1,
        'last_synced_millis': 1700000030000,
      });
      await v2Db.insert('app_settings', {
        'key': 'defaultCurrency',
        'value': 'EUR',
      });
      await v2Db.insert('sync_outbox', {
        'op_id': 'op-v2-out',
        'group_id': 'g-v2-direct',
        'hlc_timestamp': '0001700000020000-0000-bob@example.com',
        'op_json': jsonEncode({
          'opId': 'op-v2-out',
          'groupId': 'g-v2-direct',
          'authorId': 'bob@example.com',
          'hlcTimestamp': '0001700000020000-0000-bob@example.com',
          'type': 'upsertSettlement',
          'payload': {'id': 's-v2-keep'},
        }),
      });
      await v2Db.insert('applied_ops', {
        'op_id': 'op-v2-applied',
        'group_id': 'g-v2-direct',
        'applied_at_millis': 1700000035000,
      });
      await v2Db.close();

      // First v2 -> v3 upgrade.
      final firstLocalDb = LocalDatabase();
      final firstRaw = await firstLocalDb.db;
      await firstLocalDb.upsertFxRate(
        const FxRateRecord(
          baseCurrency: 'EUR',
          quoteCurrency: 'USD',
          rateDate: '2026-12-03',
          rateMicros: 1085000,
          source: 'frankfurter_ecb',
          fetchedAtMillis: 1733222400000,
        ),
      );
      await firstLocalDb.enqueueReceiptUpload(
        const ReceiptUploadRecord(
          receiptId: 'rcpt-idem',
          expenseId: 'e-v2-keep',
          groupId: 'g-v2-direct',
          localPath: '/tmp/idem.jpg',
          createdAtMillis: 1733222400000,
        ),
      );
      await firstRaw.insert('recurring_rules', {
        'id': 'rule-idem',
        'group_id': 'g-v2-direct',
        'owner_user_id': 'alice@example.com',
        'frequency': 'monthly',
        'anchor_day': 3,
        'next_due_millis': 1735862400000,
        'end_millis': null,
        'occurrence_index': 0,
        'template_json': jsonEncode({'title': 'Monthly Pass'}),
        'is_paused': 0,
        'is_deleted': 0,
        'hlc_timestamp': '0001733222400000-0000-alice@example.com',
      });
      await firstLocalDb.upsertExpenseLww(
        const Expense(
          id: 'e-v3-itemized',
          groupId: 'g-v2-direct',
          title: 'Tapas',
          amountMinor: 2500,
          currency: 'EUR',
          category: 'Food & Drink',
          expenseDateMillis: 1700000040000,
          splitMode: SplitMode.exact,
          payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 2500)],
          splits: [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 1250),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 1250),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '0001700000040000-0001-alice@example.com',
          itemizedPayload: ItemizedReceiptPayload(
            items: [
              ItemizedReceiptLine(
                id: 'line-1',
                name: 'Patatas Bravas',
                amountMinor: 1000,
                assignedMemberIds: ['alice@example.com', 'bob@example.com'],
              ),
              ItemizedReceiptLine(
                id: 'line-2',
                name: 'Sangria',
                amountMinor: 1200,
                assignedMemberIds: [],
              ),
            ],
            taxMinor: 200,
            tipMinor: 200,
            discountMinor: 100,
            splitExtrasProportionally: false,
          ),
        ),
      );

      // Force user_version back to 2 and re-open to verify _upgradeToV3 idempotency.
      await firstRaw.execute('PRAGMA user_version = 2');
      await firstRaw.close();

      final secondLocalDb = LocalDatabase();
      final secondRaw = await secondLocalDb.db;
      addTearDown(() async => secondRaw.close());

      final expenseCols = await secondRaw.rawQuery('PRAGMA table_info(expenses)');
      final colNames = expenseCols.map((c) => c['name'] as String).toSet();
      expect(
        colNames,
        containsAll([
          'fx_base_currency',
          'fx_quote_currency',
          'fx_rate_micros',
          'fx_rate_date',
          'receipt_local_id',
          'itemized_json',
          'recurring_rule_id',
        ]),
      );

      final tables = (await secondRaw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ))
          .map((r) => r['name'] as String)
          .toSet();
      expect(
        tables,
        containsAll(['fx_rates', 'receipt_upload_queue', 'recurring_rules']),
      );

      // All v2 rows intact after re-upgrade.
      expect((await secondLocalDb.getUsers()).single.id, 'alice@example.com');
      final loadedGroup = await secondLocalDb.getGroupById('g-v2-direct');
      expect(loadedGroup?.isDirect, isTrue);
      expect(loadedGroup?.driveFolderId, 'folder-v2');
      expect((await secondLocalDb.getSettlements()).single.note, 'Settled in Rome');
      expect((await secondLocalDb.getSyncCursors('g-v2-direct')).single.lastRevisionId, 'rev-2');
      expect(await secondLocalDb.getSetting('defaultCurrency'), 'EUR');
      expect((await secondLocalDb.getPendingOutbox()).single.opId, 'op-v2-out');
      expect(await secondLocalDb.hasAppliedOp('op-v2-applied'), isTrue);

      // v3 tables and itemized_json <-> itemizedPayload intact after idempotent re-run.
      expect((await secondLocalDb.getFxRate('EUR', 'USD', '2026-12-03'))?.rateMicros, 1085000);
      expect((await secondLocalDb.getReceiptUploadRecord('rcpt-idem'))?.status, 'pending');
      final rules = await secondRaw.query('recurring_rules', where: 'id = ?', whereArgs: ['rule-idem']);
      expect(rules.length, 1);

      final expenses = await secondLocalDb.getExpenses(groupId: 'g-v2-direct');
      final v2Exp = expenses.firstWhere((e) => e.id == 'e-v2-keep');
      expect(v2Exp.receiptDriveFileId, 'drive-v2-rcpt');
      expect(v2Exp.itemizedPayload, isNull);

      final v3Itemized = expenses.firstWhere((e) => e.id == 'e-v3-itemized');
      expect(v3Itemized.itemizedPayload, isNotNull);
      expect(v3Itemized.itemizedPayload!.items.length, 2);
      expect(v3Itemized.itemizedPayload!.items[1].assignedMemberIds, isEmpty);
      expect(v3Itemized.itemizedPayload!.splitExtrasProportionally, isFalse);

      // Clearing itemizedPayload clears itemized_json in SQLite.
      await secondLocalDb.upsertExpenseLww(
        v3Itemized.copyWith(
          clearItemizedPayload: true,
          hlcTimestamp: '0001700000040001-0001-alice@example.com',
        ),
      );
      final cleared = (await secondLocalDb.getExpenses(groupId: 'g-v2-direct'))
          .firstWhere((e) => e.id == 'e-v3-itemized');
      expect(cleared.itemizedPayload, isNull);
    });

    test('round-trips Phase 2 Expense fields, fx_rates, and receipt_upload_queue DAOs', () async {
      final opened = await _openInMemoryV2Db();
      final rawDb = opened.rawDb;
      final db = opened.localDb;
      addTearDown(() async => rawDb.close());

      const itemized = ItemizedReceiptPayload(
        items: [
          ItemizedReceiptLine(
            id: 'item-1',
            name: 'Pizza',
            amountMinor: 1800,
            assignedMemberIds: ['alice@example.com', 'bob@example.com'],
          ),
        ],
        taxMinor: 200,
        tipMinor: 300,
        discountMinor: 100,
        splitExtrasProportionally: true,
      );

      const exp = Expense(
        id: 'exp-p2',
        groupId: 'g-p2',
        title: 'Rome Dinner',
        amountMinor: 2200,
        currency: 'EUR',
        category: 'Food & Drink',
        expenseDateMillis: 1733097600000,
        splitMode: SplitMode.exact,
        payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 2200)],
        splits: [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 1100, shareValue: 1100),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 1100, shareValue: 1100),
        ],
        updatedBy: 'alice@example.com',
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
        fxBaseCurrency: 'EUR',
        fxQuoteCurrency: 'USD',
        fxRateMicros: 1085000,
        fxRateDate: '2026-12-03',
        receiptLocalId: 'rcpt-local-1',
        itemizedPayload: itemized,
        recurringRuleId: 'rule-1',
      );
      expect(exp.hasPhase2Fields, isTrue);
      await db.upsertExpenseLww(exp);

      final loadedExp = (await db.getExpenses(groupId: 'g-p2')).single;
      expect(loadedExp.fxBaseCurrency, 'EUR');
      expect(loadedExp.fxQuoteCurrency, 'USD');
      expect(loadedExp.fxRateMicros, 1085000);
      expect(loadedExp.fxRateDate, '2026-12-03');
      expect(loadedExp.receiptLocalId, 'rcpt-local-1');
      expect(loadedExp.recurringRuleId, 'rule-1');
      expect(loadedExp.itemizedPayload, isNotNull);
      expect(loadedExp.itemizedPayload!.items.single.name, 'Pizza');
      expect(loadedExp.itemizedPayload!.taxMinor, 200);
      expect(loadedExp.itemizedPayload!.tipMinor, 300);
      expect(loadedExp.itemizedPayload!.discountMinor, 100);

      // fx_rates DAO
      await db.upsertFxRates([
        const FxRateRecord(
          baseCurrency: 'eur',
          quoteCurrency: 'usd',
          rateDate: '2026-12-01',
          rateMicros: 1070000,
          source: 'frankfurter_ecb',
          fetchedAtMillis: 1000,
        ),
        const FxRateRecord(
          baseCurrency: 'EUR',
          quoteCurrency: 'USD',
          rateDate: '2026-12-03',
          rateMicros: 1085000,
          source: 'frankfurter_ecb',
          fetchedAtMillis: 2000,
        ),
      ]);
      final exactRate = await db.getFxRate('EUR', 'USD', '2026-12-01');
      expect(exactRate?.rateMicros, 1070000);
      final latestRate = await db.getLatestFxRate('eur', 'usd');
      expect(latestRate?.rateDate, '2026-12-03');
      expect(latestRate?.rateMicros, 1085000);

      // receipt_upload_queue DAO
      await db.enqueueReceiptUpload(
        const ReceiptUploadRecord(
          receiptId: 'rcpt-1',
          expenseId: 'exp-p2',
          groupId: 'g-p2',
          localPath: '/tmp/rcpt-1.jpg',
          createdAtMillis: 100,
        ),
      );
      await db.enqueueReceiptUpload(
        const ReceiptUploadRecord(
          receiptId: 'rcpt-2',
          expenseId: 'exp-other',
          groupId: 'g-other',
          localPath: '/tmp/rcpt-2.jpg',
          createdAtMillis: 200,
        ),
      );
      expect((await db.getPendingReceiptUploads()).length, 2);
      expect((await db.getPendingReceiptUploads(groupId: 'g-p2')).length, 1);

      await db.markReceiptUploadFailed(receiptId: 'rcpt-1', retryCount: 1);
      final failedRec = await db.getReceiptUploadRecord('rcpt-1');
      expect(failedRec?.status, 'failed');
      expect(failedRec?.retryCount, 1);
      expect((await db.getPendingReceiptUploads(groupId: 'g-p2')), isEmpty);

      await db.markReceiptUploaded(
        receiptId: 'rcpt-2',
        driveFileId: 'drive-rcpt-2',
      );
      final uploadedRec = await db.getReceiptUploadRecord('rcpt-2');
      expect(uploadedRec?.status, 'uploaded');
      expect(uploadedRec?.driveFileId, 'drive-rcpt-2');
      expect(await db.getPendingReceiptUploads(), isEmpty);
    });

    test('migrateLocalIdentity rewrites local_me in itemizedPayload, receipt_upload_queue, and recurring_rules', () async {
      final opened = await _openInMemoryV2Db();
      final rawDb = opened.rawDb;
      final db = opened.localDb;
      addTearDown(() async => rawDb.close());

      const targetEmail = 'alice@example.com';
      const friendEmail = 'bob@example.com';
      final canonicalId = canonicalDirectGroupId(targetEmail, friendEmail);

      await db.upsertGroupLww(
        const ExpenseGroup(
          id: 'temp-direct-p2',
          name: 'Bob',
          category: GroupCategory.friends,
          defaultCurrency: 'USD',
          memberIds: ['local_me', friendEmail],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000001000-0000-local_me',
          isDirect: true,
        ),
      );

      await db.upsertExpenseLww(
        const Expense(
          id: 'exp-itemized-local',
          groupId: 'temp-direct-p2',
          title: 'Shared Brunch',
          amountMinor: 2000,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: 1100,
          splitMode: SplitMode.exact,
          payers: [ExpensePayer(userId: 'local_me', paidMinor: 2000)],
          splits: [
            ExpenseSplit(userId: 'local_me', owedMinor: 1000, shareValue: 1000),
            ExpenseSplit(userId: friendEmail, owedMinor: 1000, shareValue: 1000),
          ],
          updatedBy: 'local_me',
          hlcTimestamp: '0000000001100-0000-local_me',
          itemizedPayload: ItemizedReceiptPayload(
            items: [
              ItemizedReceiptLine(
                id: 'i1',
                name: 'Pancakes',
                amountMinor: 2000,
                assignedMemberIds: ['local_me', targetEmail, friendEmail],
              ),
            ],
          ),
        ),
      );

      await db.enqueueReceiptUpload(
        const ReceiptUploadRecord(
          receiptId: 'rcpt-local',
          expenseId: 'exp-itemized-local',
          groupId: 'temp-direct-p2',
          localPath: '/tmp/brunch.jpg',
          createdAtMillis: 1100,
        ),
      );

      await rawDb.insert('recurring_rules', {
        'id': 'rule-local',
        'group_id': 'temp-direct-p2',
        'owner_user_id': 'local_me',
        'frequency': 'monthly',
        'anchor_day': 1,
        'next_due_millis': 2000,
        'end_millis': null,
        'occurrence_index': 0,
        'template_json': jsonEncode({
          'groupId': 'temp-direct-p2',
          'updatedBy': 'local_me',
        }),
        'is_paused': 0,
        'is_deleted': 0,
        'hlc_timestamp': '0000000001200-0000-local_me',
      });

      await db.migrateLocalIdentity(targetEmail, displayName: 'Alice');

      final migratedExp = (await db.getExpenses(groupId: canonicalId)).single;
      expect(
        migratedExp.itemizedPayload!.items.single.assignedMemberIds,
        [targetEmail, friendEmail],
      );

      final migratedReceipt = await db.getReceiptUploadRecord('rcpt-local');
      expect(migratedReceipt?.groupId, canonicalId);

      final ruleRows = await rawDb.query(
        'recurring_rules',
        where: 'id = ?',
        whereArgs: ['rule-local'],
      );
      expect(ruleRows.single['group_id'], canonicalId);
      expect(ruleRows.single['owner_user_id'], targetEmail);
      final ruleTemplate =
          jsonDecode(ruleRows.single['template_json'] as String)
              as Map<String, dynamic>;
      expect(ruleTemplate['groupId'], canonicalId);
      expect(ruleTemplate['updatedBy'], targetEmail);

      final outbox = await db.getPendingOutbox(groupId: canonicalId);
      final expOp = outbox.firstWhere((o) => o.type == SyncOpType.upsertExpense);
      expect(expOp.schemaVersion, 2);
    });
  });

  group('SQLite v3 -> v4 migration & Phase 3 DAOs', () {
    test('v3 -> v4 migration preserves v3 data, creates v4 tables, and is idempotent on re-run', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_v3_v4_');
      final prevPath = await databaseFactory.getDatabasesPath();
      await databaseFactory.setDatabasesPath(tempDir.path);
      addTearDown(() async {
        await databaseFactory.setDatabasesPath(prevPath);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final dbFilePath = p.join(tempDir.path, 'fairledger.db');
      final v3Db = await databaseFactoryFfi.openDatabase(
        dbFilePath,
        options: OpenDatabaseOptions(
          version: 3,
          singleInstance: false,
          onCreate: (db, version) async {
            await _createV1Schema(db);
            await _createV2Extras(db);
            await _createV3Extras(db);
          },
        ),
      );
      await v3Db.insert('groups', {
        'id': 'g-v3',
        'name': 'V3 Group',
        'category': 'trip',
        'default_currency': 'USD',
        'member_ids_json': jsonEncode(['alice@example.com']),
        'created_at_millis': 1700000000000,
        'hlc_timestamp': '0001700000000000-0000-alice@example.com',
        'drive_folder_id': 'drive-v3-folder',
        'simplify_debts': 1,
        'is_direct': 0,
      });
      await v3Db.close();

      final upgradedLocalDb = LocalDatabase();
      final upgradedRaw = await upgradedLocalDb.db;

      final tables = (await upgradedRaw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ))
          .map((r) => r['name'] as String)
          .toSet();
      expect(
        tables,
        containsAll(['group_keys', 'reminder_prefs', 'sync_adapter_config']),
      );
      expect(
        (await upgradedLocalDb.getGroupByDriveFolderId('drive-v3-folder'))?.id,
        'g-v3',
      );
      expect(
        await upgradedLocalDb.getGroupByDriveFolderId('missing-folder'),
        isNull,
      );

      // Verify idempotency on forced re-run.
      await upgradedRaw.execute('PRAGMA user_version = 3');
      await upgradedRaw.close();

      final reopenedLocalDb = LocalDatabase();
      final reopenedRaw = await reopenedLocalDb.db;
      addTearDown(() async => reopenedRaw.close());
      expect((await reopenedLocalDb.getGroupById('g-v3'))?.name, 'V3 Group');
    });

    test('round-trips group_keys, reminder_prefs, sync_adapter_config, and migrateLocalIdentity re-keys group_keys', () async {
      final opened = await _openInMemoryV2Db();
      final rawDb = opened.rawDb;
      final db = opened.localDb;
      addTearDown(() async => rawDb.close());

      await db.upsertGroupKeyMetadata(
        const GroupKeyMetadata(
          groupId: 'g-e2ee',
          keyId: 'kid-1',
          isE2eeEnabled: true,
          createdAtMillis: 1000,
        ),
      );
      final keyMeta = await db.getGroupKeyMetadata('g-e2ee');
      expect(keyMeta?.keyId, 'kid-1');
      expect(keyMeta?.isE2eeEnabled, isTrue);
      expect((await db.getAllGroupKeyMetadata()).length, 1);

      await db.upsertReminderPref(
        const ReminderPrefRecord(
          id: 'balance_digest',
          type: 'balance_digest',
          enabled: true,
          cadenceDays: 7,
          lastNotifiedMillis: 2000,
        ),
      );
      final pref = await db.getReminderPref('balance_digest');
      expect(pref?.enabled, isTrue);
      expect(pref?.cadenceDays, 7);
      expect((await db.getAllReminderPrefs()).length, 1);

      await db.upsertSyncAdapterConfig(
        const SyncAdapterConfigRecord(
          backendType: 'byo_gcp_firestore',
          configJson: '{"projectId":"my-proj"}',
          updatedAtMillis: 3000,
        ),
      );
      final adapterCfg = await db.getSyncAdapterConfig();
      expect(adapterCfg?.backendType, 'byo_gcp_firestore');
      expect(adapterCfg?.configJson, '{"projectId":"my-proj"}');

      // Verify migrateLocalIdentity re-keys group_keys for temp direct groups.
      const alice = 'alice@example.com';
      const bob = 'bob@example.com';
      final canonicalId = canonicalDirectGroupId(alice, bob);
      await db.upsertGroupLww(
        const ExpenseGroup(
          id: 'temp-direct-e2ee',
          name: 'Bob',
          category: GroupCategory.friends,
          defaultCurrency: 'USD',
          memberIds: ['local_me', bob],
          createdAtMillis: 1000,
          hlcTimestamp: '0000000001000-0000-local_me',
          isDirect: true,
        ),
      );
      await db.upsertGroupKeyMetadata(
        const GroupKeyMetadata(
          groupId: 'temp-direct-e2ee',
          keyId: 'kid-direct',
          isE2eeEnabled: true,
          createdAtMillis: 1500,
        ),
      );

      await db.migrateLocalIdentity(alice, displayName: 'Alice');

      expect(await db.getGroupKeyMetadata('temp-direct-e2ee'), isNull);
      final migratedKeyMeta = await db.getGroupKeyMetadata(canonicalId);
      expect(migratedKeyMeta?.keyId, 'kid-direct');
      expect(migratedKeyMeta?.isE2eeEnabled, isTrue);
    });
  });
}
