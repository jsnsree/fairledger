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

Future<({Database rawDb, LocalDatabase localDb})> _openInMemoryV2Db() async {
  final rawDb = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: LocalDatabase.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await _createV1Schema(db);
        await _createV2Extras(db);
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
}
