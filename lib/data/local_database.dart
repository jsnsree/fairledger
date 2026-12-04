import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'recurring_expense_engine.dart';
import 'sync_repository.dart';

/// Deterministic UUID v5 namespace for canonical 1-on-1 direct ledgers (ADR-002).
const String fairledgerDirectNamespace =
    'f47ac10b-58cc-4372-a567-0e02b2c3d479';

/// Computes the deterministic canonical group ID for a 2-member direct ledger.
String canonicalDirectGroupId(String memberA, String memberB) {
  final sorted = [
    memberA.trim().toLowerCase(),
    memberB.trim().toLowerCase(),
  ]..sort();
  return const Uuid().v5(fairledgerDirectNamespace, sorted.join('|'));
}

class SyncCursorRecord {
  const SyncCursorRecord({
    required this.groupId,
    required this.fileId,
    required this.authorKey,
    this.lastRevisionId,
    this.lastMd5,
    this.lastHlc,
    this.lastCompactionEpoch = 0,
    this.lastSyncedMillis = 0,
  });

  final String groupId;
  final String fileId;
  final String authorKey;
  final String? lastRevisionId;
  final String? lastMd5;
  final String? lastHlc;
  final int lastCompactionEpoch;
  final int lastSyncedMillis;

  RemoteCursorState toRemoteCursorState() => RemoteCursorState(
        fileId: fileId,
        authorKey: authorKey,
        headRevisionId: lastRevisionId,
        md5Checksum: lastMd5,
        compactionEpoch: lastCompactionEpoch,
        lastHlc: lastHlc,
      );
}

class FxRateRecord {
  const FxRateRecord({
    required this.baseCurrency,
    required this.quoteCurrency,
    required this.rateDate,
    required this.rateMicros,
    required this.source,
    required this.fetchedAtMillis,
  });

  final String baseCurrency;
  final String quoteCurrency;
  final String rateDate;
  final int rateMicros;
  final String source;
  final int fetchedAtMillis;
}

class ReceiptUploadRecord {
  const ReceiptUploadRecord({
    required this.receiptId,
    required this.expenseId,
    required this.groupId,
    required this.localPath,
    this.status = 'pending',
    this.retryCount = 0,
    this.driveFileId,
    required this.createdAtMillis,
  });

  final String receiptId;
  final String expenseId;
  final String groupId;
  final String localPath;
  final String status;
  final int retryCount;
  final String? driveFileId;
  final int createdAtMillis;
}

class GroupKeyMetadata {
  const GroupKeyMetadata({
    required this.groupId,
    required this.keyId,
    this.isE2eeEnabled = false,
    required this.createdAtMillis,
  });

  final String groupId;
  final String keyId;
  final bool isE2eeEnabled;
  final int createdAtMillis;
}

class ReminderPrefRecord {
  const ReminderPrefRecord({
    required this.id,
    required this.type,
    this.enabled = false,
    this.cadenceDays = 7,
    this.lastNotifiedMillis,
  });

  final String id;
  final String type;
  final bool enabled;
  final int cadenceDays;
  final int? lastNotifiedMillis;
}

class SyncAdapterConfigRecord {
  const SyncAdapterConfigRecord({
    this.id = 'active',
    this.backendType = 'google_drive',
    this.configJson,
    required this.updatedAtMillis,
  });

  final String id;
  final String backendType;
  final String? configJson;
  final int updatedAtMillis;
}

class LocalMeRecordCounts {
  const LocalMeRecordCounts({
    this.groupCount = 0,
    this.expenseCount = 0,
    this.settlementCount = 0,
    this.outboxCount = 0,
  });

  final int groupCount;
  final int expenseCount;
  final int settlementCount;
  final int outboxCount;

  bool get hasAny =>
      groupCount > 0 ||
      expenseCount > 0 ||
      settlementCount > 0 ||
      outboxCount > 0;

  int get total => groupCount + expenseCount + settlementCount + outboxCount;
}

class BackupImportCounts {
  const BackupImportCounts({
    this.usersApplied = 0,
    this.groupsApplied = 0,
    this.expensesApplied = 0,
    this.settlementsApplied = 0,
    this.recurringRulesApplied = 0,
  });

  final int usersApplied;
  final int groupsApplied;
  final int expensesApplied;
  final int settlementsApplied;
  final int recurringRulesApplied;
}

/// Offline-first SQLite persistence layer for FairLedger.
class LocalDatabase {
  LocalDatabase({Database? database, Uuid? uuid})
      : _db = database,
        _uuid = uuid ?? const Uuid();

  static const int schemaVersion = 4;
  static const String localFallbackUserId = 'local_me';

  Database? _db;
  final Uuid _uuid;

  Future<Database> get db async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      p.join(dbPath, 'fairledger.db'),
      version: schemaVersion,
      onCreate: (database, version) async {
        await _createV1Schema(database);
        await _upgradeToV2(database);
        await _upgradeToV3(database);
        await _upgradeToV4(database);
      },
      onUpgrade: (database, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _upgradeToV2(database);
        }
        if (oldVersion < 3) {
          await _upgradeToV3(database);
        }
        if (oldVersion < 4) {
          await _upgradeToV4(database);
        }
      },
    );
    return _db!;
  }

  Future<void> _createV1Schema(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id TEXT PRIMARY KEY,
        email TEXT NOT NULL,
        display_name TEXT NOT NULL,
        avatar_url TEXT,
        default_currency TEXT NOT NULL DEFAULT 'USD'
      )
    ''');

    await database.execute('''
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

    await database.execute('''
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

    await database.execute('''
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

    await database.execute('''
      CREATE TABLE IF NOT EXISTS sync_outbox (
        op_id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL,
        hlc_timestamp TEXT NOT NULL,
        op_json TEXT NOT NULL
      )
    ''');

    await database.execute('''
      CREATE TABLE IF NOT EXISTS applied_ops (
        op_id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL,
        applied_at_millis INTEGER NOT NULL
      )
    ''');
  }

  Future<void> _upgradeToV2(DatabaseExecutor database) async {
    await _addColumnIfMissing(
      database,
      'groups',
      'is_direct',
      'INTEGER NOT NULL DEFAULT 0',
    );

    await database.execute('''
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

    await database.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await database.execute('''
      CREATE INDEX IF NOT EXISTS idx_expenses_group_date
        ON expenses(group_id, is_deleted, expense_date_millis DESC)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS idx_settlements_group_date
        ON settlements(group_id, is_deleted, settled_at_millis DESC)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS idx_sync_outbox_group_hlc
        ON sync_outbox(group_id, hlc_timestamp ASC)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS idx_applied_ops_group
        ON applied_ops(group_id)
    ''');
  }

  Future<void> _upgradeToV3(DatabaseExecutor database) async {
    await _addColumnIfMissing(database, 'expenses', 'fx_base_currency', 'TEXT');
    await _addColumnIfMissing(
      database,
      'expenses',
      'fx_quote_currency',
      'TEXT',
    );
    await _addColumnIfMissing(
      database,
      'expenses',
      'fx_rate_micros',
      'INTEGER',
    );
    await _addColumnIfMissing(database, 'expenses', 'fx_rate_date', 'TEXT');
    await _addColumnIfMissing(database, 'expenses', 'receipt_local_id', 'TEXT');
    await _addColumnIfMissing(database, 'expenses', 'itemized_json', 'TEXT');
    await _addColumnIfMissing(
      database,
      'expenses',
      'recurring_rule_id',
      'TEXT',
    );

    await database.execute('''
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

    await database.execute('''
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

    await database.execute('''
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

    await database.execute('''
      CREATE INDEX IF NOT EXISTS idx_recurring_next_due
        ON recurring_rules(is_deleted, is_paused, next_due_millis ASC)
    ''');
  }

  Future<void> _upgradeToV4(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS group_keys (
        group_id TEXT PRIMARY KEY,
        key_id TEXT NOT NULL,
        is_e2ee_enabled INTEGER NOT NULL DEFAULT 0,
        created_at_millis INTEGER NOT NULL
      )
    ''');

    await database.execute('''
      CREATE TABLE IF NOT EXISTS reminder_prefs (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 0,
        cadence_days INTEGER NOT NULL DEFAULT 7,
        last_notified_millis INTEGER
      )
    ''');

    await database.execute('''
      CREATE TABLE IF NOT EXISTS sync_adapter_config (
        id TEXT PRIMARY KEY,
        backend_type TEXT NOT NULL DEFAULT 'google_drive',
        config_json TEXT,
        updated_at_millis INTEGER NOT NULL
      )
    ''');
  }

  Future<bool> _tableExists(
    DatabaseExecutor database,
    String tableName,
  ) async {
    final rows = await database.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
      [tableName],
    );
    return rows.isNotEmpty;
  }

  Future<void> _addColumnIfMissing(
    DatabaseExecutor database,
    String table,
    String column,
    String definition,
  ) async {
    final columns = await database.rawQuery('PRAGMA table_info($table)');
    final exists = columns.any((row) => row['name'] == column);
    if (!exists) {
      await database.execute(
        'ALTER TABLE $table ADD COLUMN $column $definition',
      );
    }
  }

  Future<DatabaseExecutor> _executor(DatabaseExecutor? executor) async =>
      executor ?? await db;

  Future<T> runInTransaction<T>(
    Future<T> Function(Transaction txn) action,
  ) async {
    final database = await db;
    return database.transaction(action);
  }

  Future<void> upsertUser(
    AppUser user, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'users',
      {
        'id': user.id,
        'email': user.email,
        'display_name': user.displayName,
        'avatar_url': user.avatarUrl,
        'default_currency': user.defaultCurrency,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<AppUser>> getUsers({DatabaseExecutor? executor}) async {
    final exec = await _executor(executor);
    final rows = await exec.query('users', orderBy: 'display_name ASC');
    return rows
        .map(
          (r) => AppUser(
            id: r['id'] as String,
            email: r['email'] as String,
            displayName: r['display_name'] as String,
            avatarUrl: r['avatar_url'] as String?,
            defaultCurrency: r['default_currency'] as String,
          ),
        )
        .toList();
  }

  Future<AppUser?> getUserById(
    String userId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'users',
      where: 'id = ?',
      whereArgs: [userId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return AppUser(
      id: r['id'] as String,
      email: r['email'] as String,
      displayName: r['display_name'] as String,
      avatarUrl: r['avatar_url'] as String?,
      defaultCurrency: r['default_currency'] as String,
    );
  }

  Map<String, Object?> _groupToRow(ExpenseGroup group) => {
        'id': group.id,
        'name': group.name,
        'category': group.category.name,
        'default_currency': group.defaultCurrency,
        'member_ids_json': jsonEncode(group.memberIds),
        'created_at_millis': group.createdAtMillis,
        'hlc_timestamp': group.hlcTimestamp,
        'drive_folder_id': group.driveFolderId,
        'simplify_debts': group.simplifyDebts ? 1 : 0,
        'is_direct': group.isDirect ? 1 : 0,
      };

  ExpenseGroup _rowToGroup(Map<String, Object?> r) => ExpenseGroup(
        id: r['id'] as String,
        name: r['name'] as String,
        category: GroupCategory.values.byName(r['category'] as String),
        defaultCurrency: r['default_currency'] as String,
        memberIds: List<String>.from(
          jsonDecode(r['member_ids_json'] as String) as List<dynamic>,
        ),
        createdAtMillis: r['created_at_millis'] as int,
        hlcTimestamp: r['hlc_timestamp'] as String,
        driveFolderId: r['drive_folder_id'] as String?,
        simplifyDebts: (r['simplify_debts'] as int) == 1,
        isDirect: ((r['is_direct'] as int?) ?? 0) == 1,
      );

  /// Applies group upsert only if incoming HLC is newer than existing record.
  Future<bool> upsertGroupLww(
    ExpenseGroup group, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final existing = await exec.query(
      'groups',
      columns: ['hlc_timestamp'],
      where: 'id = ?',
      whereArgs: [group.id],
    );
    if (existing.isNotEmpty) {
      final currentHlc =
          HlcTimestamp.parse(existing.first['hlc_timestamp'] as String);
      final incomingHlc = HlcTimestamp.parse(group.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }

    await exec.insert(
      'groups',
      _groupToRow(group),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<ExpenseGroup>> getGroups({DatabaseExecutor? executor}) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'groups',
      orderBy: 'created_at_millis DESC',
    );
    return rows.map(_rowToGroup).toList();
  }

  Future<ExpenseGroup?> getGroupById(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'groups',
      where: 'id = ?',
      whereArgs: [groupId],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToGroup(rows.first);
  }

  Future<ExpenseGroup?> getGroupByDriveFolderId(
    String driveFolderId, {
    DatabaseExecutor? executor,
  }) async {
    final trimmed = driveFolderId.trim();
    if (trimmed.isEmpty) return null;
    final exec = await _executor(executor);
    final rows = await exec.query(
      'groups',
      where: 'drive_folder_id = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToGroup(rows.first);
  }

  Map<String, Object?> _expenseToRow(Expense expense) => {
        'id': expense.id,
        'group_id': expense.groupId,
        'title': expense.title,
        'amount_minor': expense.amountMinor,
        'currency': expense.currency,
        'category': expense.category,
        'expense_date_millis': expense.expenseDateMillis,
        'split_mode': expense.splitMode.name,
        'payers_json':
            jsonEncode(expense.payers.map((p) => p.toJson()).toList()),
        'splits_json':
            jsonEncode(expense.splits.map((s) => s.toJson()).toList()),
        'updated_by': expense.updatedBy,
        'hlc_timestamp': expense.hlcTimestamp,
        'notes': expense.notes,
        'receipt_drive_file_id': expense.receiptDriveFileId,
        'is_deleted': expense.isDeleted ? 1 : 0,
        'fx_base_currency': expense.fxBaseCurrency,
        'fx_quote_currency': expense.fxQuoteCurrency,
        'fx_rate_micros': expense.fxRateMicros,
        'fx_rate_date': expense.fxRateDate,
        'receipt_local_id': expense.receiptLocalId,
        'itemized_json': expense.itemizedPayload == null
            ? null
            : jsonEncode(expense.itemizedPayload!.toJson()),
        'recurring_rule_id': expense.recurringRuleId,
      };

  Expense _rowToExpense(Map<String, Object?> r) {
    final payersList = jsonDecode(r['payers_json'] as String) as List<dynamic>;
    final splitsList = jsonDecode(r['splits_json'] as String) as List<dynamic>;
    final rawItemized = r['itemized_json'] as String?;
    ItemizedReceiptPayload? itemizedPayload;
    if (rawItemized != null && rawItemized.isNotEmpty) {
      final decoded = jsonDecode(rawItemized);
      if (decoded is Map<String, dynamic>) {
        itemizedPayload = ItemizedReceiptPayload.fromJson(decoded);
      } else if (decoded is Map) {
        itemizedPayload = ItemizedReceiptPayload.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    }

    return Expense(
      id: r['id'] as String,
      groupId: r['group_id'] as String,
      title: r['title'] as String,
      amountMinor: r['amount_minor'] as int,
      currency: r['currency'] as String,
      category: r['category'] as String,
      expenseDateMillis: r['expense_date_millis'] as int,
      splitMode: SplitMode.values.byName(r['split_mode'] as String),
      payers: payersList
          .map((e) => ExpensePayer.fromJson(e as Map<String, dynamic>))
          .toList(),
      splits: splitsList
          .map((e) => ExpenseSplit.fromJson(e as Map<String, dynamic>))
          .toList(),
      updatedBy: r['updated_by'] as String,
      hlcTimestamp: r['hlc_timestamp'] as String,
      notes: r['notes'] as String?,
      receiptDriveFileId: r['receipt_drive_file_id'] as String?,
      isDeleted: (r['is_deleted'] as int) == 1,
      fxBaseCurrency: r['fx_base_currency'] as String?,
      fxQuoteCurrency: r['fx_quote_currency'] as String?,
      fxRateMicros: r['fx_rate_micros'] as int?,
      fxRateDate: r['fx_rate_date'] as String?,
      receiptLocalId: r['receipt_local_id'] as String?,
      itemizedPayload: itemizedPayload,
      recurringRuleId: r['recurring_rule_id'] as String?,
    );
  }

  Future<bool> upsertExpenseLww(
    Expense expense, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final existing = await exec.query(
      'expenses',
      columns: ['hlc_timestamp'],
      where: 'id = ?',
      whereArgs: [expense.id],
    );
    if (existing.isNotEmpty) {
      final currentHlc =
          HlcTimestamp.parse(existing.first['hlc_timestamp'] as String);
      final incomingHlc = HlcTimestamp.parse(expense.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }

    await exec.insert(
      'expenses',
      _expenseToRow(expense),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<Expense>> getExpenses({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'expenses',
      where: groupId != null ? 'group_id = ?' : null,
      whereArgs: groupId != null ? [groupId] : null,
      orderBy: 'expense_date_millis DESC',
    );
    return rows.map(_rowToExpense).toList();
  }

  Future<Expense?> getExpenseById(
    String expenseId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'expenses',
      where: 'id = ?',
      whereArgs: [expenseId],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToExpense(rows.first);
  }

  Map<String, Object?> _settlementToRow(Settlement settlement) => {
        'id': settlement.id,
        'group_id': settlement.groupId,
        'from_user_id': settlement.fromUserId,
        'to_user_id': settlement.toUserId,
        'amount_minor': settlement.amountMinor,
        'currency': settlement.currency,
        'settled_at_millis': settlement.settledAtMillis,
        'updated_by': settlement.updatedBy,
        'hlc_timestamp': settlement.hlcTimestamp,
        'method': settlement.method,
        'note': settlement.note,
        'is_deleted': settlement.isDeleted ? 1 : 0,
      };

  Settlement _rowToSettlement(Map<String, Object?> r) => Settlement(
        id: r['id'] as String,
        groupId: r['group_id'] as String,
        fromUserId: r['from_user_id'] as String,
        toUserId: r['to_user_id'] as String,
        amountMinor: r['amount_minor'] as int,
        currency: r['currency'] as String,
        settledAtMillis: r['settled_at_millis'] as int,
        updatedBy: r['updated_by'] as String,
        hlcTimestamp: r['hlc_timestamp'] as String,
        method: r['method'] as String,
        note: r['note'] as String?,
        isDeleted: (r['is_deleted'] as int) == 1,
      );

  Future<bool> upsertSettlementLww(
    Settlement settlement, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final existing = await exec.query(
      'settlements',
      columns: ['hlc_timestamp'],
      where: 'id = ?',
      whereArgs: [settlement.id],
    );
    if (existing.isNotEmpty) {
      final currentHlc =
          HlcTimestamp.parse(existing.first['hlc_timestamp'] as String);
      final incomingHlc = HlcTimestamp.parse(settlement.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }

    await exec.insert(
      'settlements',
      _settlementToRow(settlement),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<Settlement>> getSettlements({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'settlements',
      where: groupId != null ? 'group_id = ?' : null,
      whereArgs: groupId != null ? [groupId] : null,
      orderBy: 'settled_at_millis DESC',
    );
    return rows.map(_rowToSettlement).toList();
  }

  Future<void> enqueueOutbox(
    SyncOperation op, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'sync_outbox',
      {
        'op_id': op.opId,
        'group_id': op.groupId,
        'hlc_timestamp': op.hlcTimestamp,
        'op_json': jsonEncode(op.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<SyncOperation>> getPendingOutbox({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'sync_outbox',
      where: groupId != null ? 'group_id = ?' : null,
      whereArgs: groupId != null ? [groupId] : null,
      orderBy: 'hlc_timestamp ASC',
    );
    return rows
        .map(
          (r) => SyncOperation.fromJson(
            jsonDecode(r['op_json'] as String) as Map<String, dynamic>,
          ),
        )
        .toList();
  }

  Future<void> clearOutboxIds(
    List<String> opIds, {
    DatabaseExecutor? executor,
  }) async {
    if (opIds.isEmpty) return;
    final exec = await _executor(executor);
    final placeholders = List.filled(opIds.length, '?').join(',');
    await exec.delete(
      'sync_outbox',
      where: 'op_id IN ($placeholders)',
      whereArgs: opIds,
    );
  }

  Future<bool> hasAppliedOp(
    String opId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'applied_ops',
      columns: ['op_id'],
      where: 'op_id = ?',
      whereArgs: [opId],
    );
    return rows.isNotEmpty;
  }

  Future<void> markOpApplied(
    String opId,
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'applied_ops',
      {
        'op_id': opId,
        'group_id': groupId,
        'applied_at_millis': DateTime.now().toUtc().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> upsertSyncCursor(
    SyncCursorRecord cursor, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'sync_cursors',
      {
        'group_id': cursor.groupId,
        'file_id': cursor.fileId,
        'author_key': cursor.authorKey,
        'last_revision_id': cursor.lastRevisionId,
        'last_md5': cursor.lastMd5,
        'last_hlc': cursor.lastHlc,
        'last_compaction_epoch': cursor.lastCompactionEpoch,
        'last_synced_millis': cursor.lastSyncedMillis,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<SyncCursorRecord>> getSyncCursors(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'sync_cursors',
      where: 'group_id = ?',
      whereArgs: [groupId],
    );
    return rows
        .map(
          (r) => SyncCursorRecord(
            groupId: r['group_id'] as String,
            fileId: r['file_id'] as String,
            authorKey: r['author_key'] as String,
            lastRevisionId: r['last_revision_id'] as String?,
            lastMd5: r['last_md5'] as String?,
            lastHlc: r['last_hlc'] as String?,
            lastCompactionEpoch: (r['last_compaction_epoch'] as int?) ?? 0,
            lastSyncedMillis: (r['last_synced_millis'] as int?) ?? 0,
          ),
        )
        .toList();
  }

  Future<Map<String, RemoteCursorState>> getRemoteCursorMap(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final records = await getSyncCursors(groupId, executor: executor);
    return {
      for (final c in records) c.fileId: c.toRemoteCursorState(),
    };
  }

  Future<void> deleteSyncCursor(
    String groupId,
    String fileId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.delete(
      'sync_cursors',
      where: 'group_id = ? AND file_id = ?',
      whereArgs: [groupId, fileId],
    );
  }

  Future<void> deleteSyncCursorsForGroup(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.delete(
      'sync_cursors',
      where: 'group_id = ?',
      whereArgs: [groupId],
    );
  }

  Future<String?> getSetting(
    String key, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setSetting(
    String key,
    String value, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'app_settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteSetting(
    String key, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.delete(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
    );
  }

  // --- FX Rates DAO (SQLite v3, ADR-005) ---

  Map<String, Object?> _fxRateToRow(FxRateRecord rate) => {
        'base_currency': rate.baseCurrency.trim().toUpperCase(),
        'quote_currency': rate.quoteCurrency.trim().toUpperCase(),
        'rate_date': rate.rateDate.trim(),
        'rate_micros': rate.rateMicros,
        'source': rate.source,
        'fetched_at_millis': rate.fetchedAtMillis,
      };

  FxRateRecord _rowToFxRate(Map<String, Object?> r) => FxRateRecord(
        baseCurrency: r['base_currency'] as String,
        quoteCurrency: r['quote_currency'] as String,
        rateDate: r['rate_date'] as String,
        rateMicros: r['rate_micros'] as int,
        source: r['source'] as String,
        fetchedAtMillis: r['fetched_at_millis'] as int,
      );

  Future<void> upsertFxRate(
    FxRateRecord rate, {
    bool overwriteExisting = true,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'fx_rates',
      _fxRateToRow(rate),
      conflictAlgorithm: overwriteExisting
          ? ConflictAlgorithm.replace
          : ConflictAlgorithm.ignore,
    );
  }

  Future<void> upsertFxRates(
    List<FxRateRecord> rates, {
    bool overwriteExisting = true,
    DatabaseExecutor? executor,
  }) async {
    if (rates.isEmpty) return;
    final exec = await _executor(executor);
    final batch = exec.batch();
    final algorithm = overwriteExisting
        ? ConflictAlgorithm.replace
        : ConflictAlgorithm.ignore;
    for (final rate in rates) {
      batch.insert(
        'fx_rates',
        _fxRateToRow(rate),
        conflictAlgorithm: algorithm,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<FxRateRecord?> getFxRate(
    String baseCurrency,
    String quoteCurrency,
    String rateDate, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'fx_rates',
      where: 'base_currency = ? AND quote_currency = ? AND rate_date = ?',
      whereArgs: [
        baseCurrency.trim().toUpperCase(),
        quoteCurrency.trim().toUpperCase(),
        rateDate.trim(),
      ],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToFxRate(rows.first);
  }

  Future<FxRateRecord?> getLatestFxRate(
    String baseCurrency,
    String quoteCurrency, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'fx_rates',
      where: 'base_currency = ? AND quote_currency = ?',
      whereArgs: [
        baseCurrency.trim().toUpperCase(),
        quoteCurrency.trim().toUpperCase(),
      ],
      orderBy: 'rate_date DESC, fetched_at_millis DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToFxRate(rows.first);
  }

  // --- Receipt Upload Queue DAO (SQLite v3, ADR-006) ---

  Map<String, Object?> _receiptUploadToRow(ReceiptUploadRecord record) => {
        'receipt_id': record.receiptId,
        'expense_id': record.expenseId,
        'group_id': record.groupId,
        'local_path': record.localPath,
        'status': record.status,
        'retry_count': record.retryCount,
        'drive_file_id': record.driveFileId,
        'created_at_millis': record.createdAtMillis,
      };

  ReceiptUploadRecord _rowToReceiptUpload(Map<String, Object?> r) =>
      ReceiptUploadRecord(
        receiptId: r['receipt_id'] as String,
        expenseId: r['expense_id'] as String,
        groupId: r['group_id'] as String,
        localPath: r['local_path'] as String,
        status: r['status'] as String,
        retryCount: (r['retry_count'] as int?) ?? 0,
        driveFileId: r['drive_file_id'] as String?,
        createdAtMillis: r['created_at_millis'] as int,
      );

  Future<void> enqueueReceiptUpload(
    ReceiptUploadRecord record, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'receipt_upload_queue',
      _receiptUploadToRow(record),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<ReceiptUploadRecord>> getPendingReceiptUploads({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'receipt_upload_queue',
      where: groupId != null ? "status = 'pending' AND group_id = ?" : "status = 'pending'",
      whereArgs: groupId != null ? [groupId] : null,
      orderBy: 'created_at_millis ASC',
    );
    return rows.map(_rowToReceiptUpload).toList();
  }

  Future<void> markReceiptUploaded({
    required String receiptId,
    required String driveFileId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.update(
      'receipt_upload_queue',
      {
        'status': 'uploaded',
        'drive_file_id': driveFileId,
      },
      where: 'receipt_id = ?',
      whereArgs: [receiptId],
    );
  }

  Future<void> markReceiptUploadFailed({
    required String receiptId,
    required int retryCount,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.update(
      'receipt_upload_queue',
      {
        'status': 'failed',
        'retry_count': retryCount,
      },
      where: 'receipt_id = ?',
      whereArgs: [receiptId],
    );
  }

  Future<ReceiptUploadRecord?> getReceiptUploadRecord(
    String receiptId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'receipt_upload_queue',
      where: 'receipt_id = ?',
      whereArgs: [receiptId],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToReceiptUpload(rows.first);
  }

  // --- Recurring Rules DAO (SQLite v3, ADR-007) ---

  Map<String, Object?> _recurringRuleToRow(RecurringRule rule) => {
        'id': rule.id,
        'group_id': rule.groupId,
        'owner_user_id': rule.ownerUserId,
        'frequency': rule.frequency.name,
        'anchor_day': rule.anchorDay,
        'next_due_millis': rule.nextDueMillis,
        'end_millis': rule.endMillis,
        'occurrence_index': rule.occurrenceIndex,
        'template_json': jsonEncode(rule.template.toJson()),
        'is_paused': rule.isPaused ? 1 : 0,
        'is_deleted': rule.isDeleted ? 1 : 0,
        'hlc_timestamp': rule.hlcTimestamp,
      };

  RecurringRule _rowToRecurringRule(Map<String, Object?> r) {
    final decodedTemplate =
        jsonDecode(r['template_json'] as String) as Map<String, dynamic>;
    return RecurringRule(
      id: r['id'] as String,
      groupId: r['group_id'] as String,
      ownerUserId: r['owner_user_id'] as String,
      frequency: RecurrenceFrequency.values.byName(r['frequency'] as String),
      anchorDay: r['anchor_day'] as int,
      nextDueMillis: r['next_due_millis'] as int,
      endMillis: r['end_millis'] as int?,
      occurrenceIndex: (r['occurrence_index'] as int?) ?? 0,
      template: RecurringExpenseTemplate.fromJson(decodedTemplate),
      isPaused: ((r['is_paused'] as int?) ?? 0) == 1,
      isDeleted: ((r['is_deleted'] as int?) ?? 0) == 1,
      hlcTimestamp: r['hlc_timestamp'] as String,
    );
  }

  Future<bool> upsertRecurringRuleLww(
    RecurringRule rule, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final existing = await exec.query(
      'recurring_rules',
      columns: ['hlc_timestamp'],
      where: 'id = ?',
      whereArgs: [rule.id],
    );
    if (existing.isNotEmpty) {
      final currentHlc =
          HlcTimestamp.parse(existing.first['hlc_timestamp'] as String);
      final incomingHlc = HlcTimestamp.parse(rule.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }

    await exec.insert(
      'recurring_rules',
      _recurringRuleToRow(rule),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<RecurringRule>> getRecurringRules({
    String? groupId,
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final clauses = <String>[];
    final args = <Object?>[];
    if (groupId != null) {
      clauses.add('group_id = ?');
      args.add(groupId);
    }
    if (!includeDeleted) {
      clauses.add('is_deleted = 0');
    }
    final rows = await exec.query(
      'recurring_rules',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'next_due_millis ASC',
    );
    return rows.map(_rowToRecurringRule).toList();
  }

  Future<RecurringRule?> getRecurringRuleById(
    String id, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'recurring_rules',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToRecurringRule(rows.first);
  }

  Future<List<RecurringRule>> getDueRecurringRules(
    int nowMillis, {
    String? ownerUserId,
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final clauses = <String>[
      'is_deleted = 0',
      'is_paused = 0',
      'next_due_millis <= ?',
    ];
    final args = <Object?>[nowMillis];
    if (ownerUserId != null && ownerUserId.trim().isNotEmpty) {
      clauses.add('owner_user_id = ?');
      args.add(ownerUserId.trim().toLowerCase());
    }
    final rows = await exec.query(
      'recurring_rules',
      where: clauses.join(' AND '),
      whereArgs: args,
      orderBy: 'next_due_millis ASC',
    );
    return rows.map(_rowToRecurringRule).toList();
  }

  // --- Phase 3 DAOs (SQLite v4: group_keys, reminder_prefs, sync_adapter_config) ---

  GroupKeyMetadata _rowToGroupKeyMetadata(Map<String, Object?> r) =>
      GroupKeyMetadata(
        groupId: r['group_id'] as String,
        keyId: r['key_id'] as String,
        isE2eeEnabled: ((r['is_e2ee_enabled'] as int?) ?? 0) == 1,
        createdAtMillis: r['created_at_millis'] as int,
      );

  Future<void> upsertGroupKeyMetadata(
    GroupKeyMetadata metadata, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'group_keys',
      {
        'group_id': metadata.groupId,
        'key_id': metadata.keyId,
        'is_e2ee_enabled': metadata.isE2eeEnabled ? 1 : 0,
        'created_at_millis': metadata.createdAtMillis,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<GroupKeyMetadata?> getGroupKeyMetadata(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'group_keys',
      where: 'group_id = ?',
      whereArgs: [groupId],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToGroupKeyMetadata(rows.first);
  }

  Future<List<GroupKeyMetadata>> getAllGroupKeyMetadata({
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'group_keys',
      orderBy: 'created_at_millis ASC',
    );
    return rows.map(_rowToGroupKeyMetadata).toList();
  }

  ReminderPrefRecord _rowToReminderPref(Map<String, Object?> r) =>
      ReminderPrefRecord(
        id: r['id'] as String,
        type: r['type'] as String,
        enabled: ((r['enabled'] as int?) ?? 0) == 1,
        cadenceDays: (r['cadence_days'] as int?) ?? 7,
        lastNotifiedMillis: r['last_notified_millis'] as int?,
      );

  Future<void> upsertReminderPref(
    ReminderPrefRecord pref, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'reminder_prefs',
      {
        'id': pref.id,
        'type': pref.type,
        'enabled': pref.enabled ? 1 : 0,
        'cadence_days': pref.cadenceDays,
        'last_notified_millis': pref.lastNotifiedMillis,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<ReminderPrefRecord?> getReminderPref(
    String id, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'reminder_prefs',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _rowToReminderPref(rows.first);
  }

  Future<List<ReminderPrefRecord>> getAllReminderPrefs({
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query('reminder_prefs', orderBy: 'id ASC');
    return rows.map(_rowToReminderPref).toList();
  }

  Future<void> upsertSyncAdapterConfig(
    SyncAdapterConfigRecord config, {
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    await exec.insert(
      'sync_adapter_config',
      {
        'id': config.id,
        'backend_type': config.backendType,
        'config_json': config.configJson,
        'updated_at_millis': config.updatedAtMillis,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<SyncAdapterConfigRecord?> getSyncAdapterConfig({
    String id = 'active',
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);
    final rows = await exec.query(
      'sync_adapter_config',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return SyncAdapterConfigRecord(
      id: r['id'] as String,
      backendType: r['backend_type'] as String,
      configJson: r['config_json'] as String?,
      updatedAtMillis: r['updated_at_millis'] as int,
    );
  }

  /// Atomically merges a validated FairLedger JSON backup into SQLite using HLC LWW
  /// (or replaces local ledger state when [replaceExisting] is true).
  Future<BackupImportCounts> importBackupMerge({
    required List<AppUser> users,
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    List<RecurringRule> recurringRules = const [],
    bool replaceExisting = false,
  }) async {
    return runInTransaction((txn) async {
      if (replaceExisting) {
        if (await _tableExists(txn, 'recurring_rules')) {
          await txn.delete('recurring_rules');
        }
        if (await _tableExists(txn, 'receipt_upload_queue')) {
          await txn.delete('receipt_upload_queue');
        }
        if (await _tableExists(txn, 'sync_cursors')) {
          await txn.delete('sync_cursors');
        }
        await txn.delete('sync_outbox');
        await txn.delete('applied_ops');
        await txn.delete('settlements');
        await txn.delete('expenses');
        await txn.delete('groups');
        await txn.delete('users');
      }

      var usersApplied = 0;
      for (final user in users) {
        await upsertUser(user, executor: txn);
        usersApplied += 1;
      }

      var groupsApplied = 0;
      for (final group in groups) {
        if (await upsertGroupLww(group, executor: txn)) {
          groupsApplied += 1;
        }
      }

      var expensesApplied = 0;
      for (final expense in expenses) {
        if (await upsertExpenseLww(expense, executor: txn)) {
          expensesApplied += 1;
        }
      }

      var settlementsApplied = 0;
      for (final settlement in settlements) {
        if (await upsertSettlementLww(settlement, executor: txn)) {
          settlementsApplied += 1;
        }
      }

      var rulesApplied = 0;
      for (final rule in recurringRules) {
        if (await upsertRecurringRuleLww(rule, executor: txn)) {
          rulesApplied += 1;
        }
      }

      return BackupImportCounts(
        usersApplied: usersApplied,
        groupsApplied: groupsApplied,
        expensesApplied: expensesApplied,
        settlementsApplied: settlementsApplied,
        recurringRulesApplied: rulesApplied,
      );
    });
  }

  /// Returns the maximum valid [HlcTimestamp] across persisted tables.
  Future<HlcTimestamp?> getMaxHlcTimestamp({DatabaseExecutor? executor}) async {
    final exec = await _executor(executor);
    final candidates = <String>[];

    final queries = <String>[
      'SELECT DISTINCT hlc_timestamp AS max_hlc FROM groups',
      'SELECT DISTINCT hlc_timestamp AS max_hlc FROM expenses',
      'SELECT DISTINCT hlc_timestamp AS max_hlc FROM settlements',
      'SELECT DISTINCT hlc_timestamp AS max_hlc FROM sync_outbox',
      'SELECT DISTINCT last_hlc AS max_hlc FROM sync_cursors WHERE last_hlc IS NOT NULL',
      if (await _tableExists(exec, 'recurring_rules'))
        'SELECT DISTINCT hlc_timestamp AS max_hlc FROM recurring_rules',
    ];

    for (final sql in queries) {
      final rows = await exec.rawQuery(sql);
      for (final row in rows) {
        final raw = row['max_hlc'] as String?;
        if (raw != null && raw.isNotEmpty) {
          candidates.add(raw);
        }
      }
    }

    HlcTimestamp? maxHlc;
    for (final raw in candidates) {
      try {
        final parsed = HlcTimestamp.parse(raw);
        if (maxHlc == null || parsed.compareTo(maxHlc) > 0) {
          maxHlc = parsed;
        }
      } on FormatException {
        // Ignore corrupt/legacy timestamp strings without blocking startup.
      }
    }
    return maxHlc;
  }

  /// Counts local records referencing `'local_me'` across groups, expenses,
  /// settlements, and pending outbox operations.
  Future<LocalMeRecordCounts> countLocalMeRecords({
    DatabaseExecutor? executor,
  }) async {
    final exec = await _executor(executor);

    final groups = await getGroups(executor: exec);
    final groupCount =
        groups.where((g) => g.memberIds.contains(localFallbackUserId)).length;

    final expenses = await getExpenses(executor: exec);
    final expenseCount = expenses.where((e) {
      final inItemized = e.itemizedPayload != null &&
          e.itemizedPayload!.items.any(
            (item) => item.assignedMemberIds.contains(localFallbackUserId),
          );
      return e.updatedBy == localFallbackUserId ||
          e.payers.any((p) => p.userId == localFallbackUserId) ||
          e.splits.any((s) => s.userId == localFallbackUserId) ||
          inItemized;
    }).length;

    final settlements = await getSettlements(executor: exec);
    final settlementCount = settlements.where((s) {
      return s.fromUserId == localFallbackUserId ||
          s.toUserId == localFallbackUserId ||
          s.updatedBy == localFallbackUserId;
    }).length;

    final outbox = await getPendingOutbox(executor: exec);
    final outboxCount = outbox.where((op) {
      return op.authorId == localFallbackUserId ||
          _jsonContainsToken(op.payload, localFallbackUserId);
    }).length;

    return LocalMeRecordCounts(
      groupCount: groupCount,
      expenseCount: expenseCount,
      settlementCount: settlementCount,
      outboxCount: outboxCount,
    );
  }

  /// Atomically rewrites `'local_me'` references into [newUserId] across all
  /// local SQLite tables following ADR-002 and ADR-003.
  Future<void> migrateLocalIdentity(
    String newUserId, {
    String? displayName,
    String? email,
    String? avatarUrl,
    String? defaultCurrency,
    HlcTimestamp? seedClock,
  }) async {
    final targetUserId = newUserId.trim().toLowerCase();
    if (targetUserId.isEmpty || targetUserId == localFallbackUserId) {
      throw ArgumentError.value(
        newUserId,
        'newUserId',
        'Target user ID must be a valid non-local identity',
      );
    }

    await runInTransaction((txn) async {
      final dbMax = await getMaxHlcTimestamp(executor: txn);
      HlcTimestamp? clock = seedClock;
      if (dbMax != null) {
        clock = HlcTimestamp.mergeRemote(clock, dbMax, targetUserId);
      }

      String bumpHlc() {
        clock = HlcTimestamp.nextLocal(clock, targetUserId);
        return clock.toString();
      }

      // Step 1: Ensure target user exists and remove `'local_me'` user row.
      final existingTargetUser = await getUserById(targetUserId, executor: txn);
      final resolvedEmail = (email ?? existingTargetUser?.email ?? targetUserId)
          .trim()
          .toLowerCase();
      final resolvedDisplayName = (displayName != null &&
              displayName.trim().isNotEmpty)
          ? displayName.trim()
          : (existingTargetUser?.displayName.isNotEmpty == true
              ? existingTargetUser!.displayName
              : resolvedEmail.split('@').first);

      await upsertUser(
        AppUser(
          id: targetUserId,
          email: resolvedEmail,
          displayName: resolvedDisplayName,
          avatarUrl: avatarUrl ?? existingTargetUser?.avatarUrl,
          defaultCurrency:
              defaultCurrency ?? existingTargetUser?.defaultCurrency ?? 'USD',
        ),
        executor: txn,
      );
      await txn.delete(
        'users',
        where: 'id = ?',
        whereArgs: [localFallbackUserId],
      );

      // Step 2: Migrate groups & re-key canonical v5 direct ledgers (ADR-002).
      final rekeyedGroupIds = <String, String>{};
      final rekeyedExpenseIds = <String>{};
      final rekeyedSettlementIds = <String>{};
      final migratedGroups = <String, ExpenseGroup>{};
      final allGroups = await getGroups(executor: txn);
      final groupsById = {for (final g in allGroups) g.id: g};

      for (final group in allGroups) {
        if (!group.memberIds.contains(localFallbackUserId)) continue;

        final updatedMembers = group.memberIds
            .map((m) => m == localFallbackUserId ? targetUserId : m)
            .toSet()
            .toList()
          ..sort();
        final newHlc = bumpHlc();

        String targetGroupId = group.id;
        ExpenseGroup nextGroup = group.copyWith(
          memberIds: updatedMembers,
          hlcTimestamp: newHlc,
        );

        if (group.isDirect && updatedMembers.length == 2) {
          final canonicalId =
              canonicalDirectGroupId(updatedMembers[0], updatedMembers[1]);
          if (canonicalId != group.id) {
            targetGroupId = canonicalId;
            rekeyedGroupIds[group.id] = canonicalId;

            final existingCanonical = groupsById[canonicalId];
            if (existingCanonical != null) {
              nextGroup = _mergeCanonicalDirectGroup(
                existingCanonical: existingCanonical,
                tempGroup: nextGroup,
                updatedMembers: updatedMembers,
                hlcTimestamp: newHlc,
              );
            } else {
              nextGroup = ExpenseGroup(
                id: canonicalId,
                name: nextGroup.name,
                category: nextGroup.category,
                defaultCurrency: nextGroup.defaultCurrency,
                memberIds: updatedMembers,
                createdAtMillis: nextGroup.createdAtMillis,
                hlcTimestamp: newHlc,
                driveFolderId: nextGroup.driveFolderId,
                simplifyDebts: nextGroup.simplifyDebts,
                isDirect: true,
              );
            }

            await txn.delete(
              'groups',
              where: 'id = ?',
              whereArgs: [group.id],
            );
            await txn.insert(
              'groups',
              _groupToRow(nextGroup),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            groupsById.remove(group.id);
            groupsById[canonicalId] = nextGroup;

            // Track child records from tempGroup before re-homing to canonicalId.
            final tempExpenses = await getExpenses(
              groupId: group.id,
              executor: txn,
            );
            rekeyedExpenseIds.addAll(tempExpenses.map((e) => e.id));
            final tempSettlements = await getSettlements(
              groupId: group.id,
              executor: txn,
            );
            rekeyedSettlementIds.addAll(tempSettlements.map((s) => s.id));

            // Re-home child rows to canonicalGroupId.
            await txn.update(
              'expenses',
              {'group_id': canonicalId},
              where: 'group_id = ?',
              whereArgs: [group.id],
            );
            await txn.update(
              'settlements',
              {'group_id': canonicalId},
              where: 'group_id = ?',
              whereArgs: [group.id],
            );
            await txn.update(
              'applied_ops',
              {'group_id': canonicalId},
              where: 'group_id = ?',
              whereArgs: [group.id],
            );
            await txn.rawUpdate(
              'UPDATE OR IGNORE sync_cursors SET group_id = ? WHERE group_id = ?',
              [canonicalId, group.id],
            );
            await txn.delete(
              'sync_cursors',
              where: 'group_id = ?',
              whereArgs: [group.id],
            );
            if (await _tableExists(txn, 'receipt_upload_queue')) {
              await txn.update(
                'receipt_upload_queue',
                {'group_id': canonicalId},
                where: 'group_id = ?',
                whereArgs: [group.id],
              );
            }
            if (await _tableExists(txn, 'recurring_rules')) {
              await txn.update(
                'recurring_rules',
                {'group_id': canonicalId},
                where: 'group_id = ?',
                whereArgs: [group.id],
              );
            }
            if (await _tableExists(txn, 'group_keys')) {
              await txn.rawUpdate(
                'UPDATE OR IGNORE group_keys SET group_id = ? WHERE group_id = ?',
                [canonicalId, group.id],
              );
              await txn.delete(
                'group_keys',
                where: 'group_id = ?',
                whereArgs: [group.id],
              );
            }
          } else {
            await txn.insert(
              'groups',
              _groupToRow(nextGroup),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        } else {
          await txn.insert(
            'groups',
            _groupToRow(nextGroup),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        migratedGroups[targetGroupId] = nextGroup;
      }

      // Step 3: Migrate expenses (aggregating duplicate payers/splits).
      final migratedExpenses = <String, Expense>{};
      final allExpenses = await getExpenses(executor: txn);

      for (final exp in allExpenses) {
        final refsLocalInItemized = exp.itemizedPayload != null &&
            exp.itemizedPayload!.items.any(
              (item) => item.assignedMemberIds.contains(localFallbackUserId),
            );
        final refsLocal = exp.updatedBy == localFallbackUserId ||
            exp.payers.any((p) => p.userId == localFallbackUserId) ||
            exp.splits.any((s) => s.userId == localFallbackUserId) ||
            refsLocalInItemized;
        final wasRekeyed = rekeyedExpenseIds.contains(exp.id);
        if (!refsLocal && !wasRekeyed) continue;

        final payerTotals = <String, int>{};
        final payerOrder = <String>[];
        for (final p in exp.payers) {
          final uid = p.userId == localFallbackUserId ? targetUserId : p.userId;
          if (!payerTotals.containsKey(uid)) payerOrder.add(uid);
          payerTotals[uid] = (payerTotals[uid] ?? 0) + p.paidMinor;
        }
        final newPayers = payerOrder
            .map((uid) => ExpensePayer(userId: uid, paidMinor: payerTotals[uid]!))
            .toList();

        final splitOwed = <String, int>{};
        final splitShare = <String, double>{};
        final splitOrder = <String>[];
        for (final s in exp.splits) {
          final uid = s.userId == localFallbackUserId ? targetUserId : s.userId;
          if (!splitOwed.containsKey(uid)) splitOrder.add(uid);
          splitOwed[uid] = (splitOwed[uid] ?? 0) + s.owedMinor;
          splitShare[uid] = (splitShare[uid] ?? 0.0) + s.shareValue;
        }
        final newSplits = splitOrder
            .map(
              (uid) => ExpenseSplit(
                userId: uid,
                owedMinor: splitOwed[uid]!,
                shareValue: exp.splitMode == SplitMode.equal
                    ? 1.0
                    : splitShare[uid]!,
              ),
            )
            .toList();

        var updatedItemized = exp.itemizedPayload;
        if (updatedItemized != null && refsLocalInItemized) {
          final updatedItems = updatedItemized.items.map((item) {
            if (!item.assignedMemberIds.contains(localFallbackUserId)) {
              return item;
            }
            final rewrittenIds = <String>[];
            final seen = <String>{};
            for (final memberId in item.assignedMemberIds) {
              final mapped =
                  memberId == localFallbackUserId ? targetUserId : memberId;
              if (seen.add(mapped)) {
                rewrittenIds.add(mapped);
              }
            }
            return item.copyWith(assignedMemberIds: rewrittenIds);
          }).toList();
          updatedItemized = updatedItemized.copyWith(items: updatedItems);
        }

        final updatedExpense = exp.copyWith(
          payers: newPayers,
          splits: newSplits,
          updatedBy: exp.updatedBy == localFallbackUserId
              ? targetUserId
              : exp.updatedBy,
          hlcTimestamp: bumpHlc(),
          itemizedPayload: updatedItemized,
        );

        await txn.insert(
          'expenses',
          _expenseToRow(updatedExpense),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        migratedExpenses[updatedExpense.id] = updatedExpense;
      }

      // Step 4: Migrate settlements + handle self-settlement collisions.
      final migratedSettlements = <String, Settlement>{};
      final selfArchivedSettlementIds = <String>{};
      final allSettlements = await getSettlements(executor: txn);

      for (final s in allSettlements) {
        final refsLocal = s.fromUserId == localFallbackUserId ||
            s.toUserId == localFallbackUserId ||
            s.updatedBy == localFallbackUserId;
        final wasRekeyed = rekeyedSettlementIds.contains(s.id);
        if (!refsLocal && !wasRekeyed) continue;

        final newFrom = s.fromUserId == localFallbackUserId
            ? targetUserId
            : s.fromUserId;
        final newTo =
            s.toUserId == localFallbackUserId ? targetUserId : s.toUserId;
        final newUpdatedBy = s.updatedBy == localFallbackUserId
            ? targetUserId
            : s.updatedBy;
        final newHlc = bumpHlc();

        if (newFrom == newTo) {
          const archiveMarker =
              '[Auto-archived self-settlement during identity merge]';
          final existingNote = s.note?.trim();
          final mergedNote = (existingNote == null || existingNote.isEmpty)
              ? archiveMarker
              : (existingNote.contains(archiveMarker)
                  ? existingNote
                  : '$existingNote $archiveMarker');

          final archived = s.copyWith(
            fromUserId: newFrom,
            toUserId: 'self_merged_${s.id}',
            updatedBy: newUpdatedBy,
            hlcTimestamp: newHlc,
            note: mergedNote,
            isDeleted: true,
          );
          await txn.insert(
            'settlements',
            _settlementToRow(archived),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          selfArchivedSettlementIds.add(s.id);
        } else {
          final updatedSettlement = s.copyWith(
            fromUserId: newFrom,
            toUserId: newTo,
            updatedBy: newUpdatedBy,
            hlcTimestamp: newHlc,
          );
          await txn.insert(
            'settlements',
            _settlementToRow(updatedSettlement),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          migratedSettlements[updatedSettlement.id] = updatedSettlement;
        }
      }

      // Step 4b: Migrate recurring_rules referencing 'local_me' or re-keyed groups.
      if (await _tableExists(txn, 'recurring_rules')) {
        final ruleRows = await txn.query('recurring_rules');
        for (final row in ruleRows) {
          final ruleId = row['id'] as String;
          final ownerUserId = row['owner_user_id'] as String;
          final templateRaw = row['template_json'] as String;
          final rawGroupId = row['group_id'] as String;
          final mappedGroupId = rekeyedGroupIds[rawGroupId] ?? rawGroupId;

          Object? decodedTemplate;
          var templateHasLocal = false;
          try {
            decodedTemplate = jsonDecode(templateRaw);
            templateHasLocal =
                _jsonContainsToken(decodedTemplate, localFallbackUserId);
          } on FormatException {
            decodedTemplate = null;
          }

          final needsRuleUpdate = ownerUserId == localFallbackUserId ||
              mappedGroupId != rawGroupId ||
              templateHasLocal;
          if (!needsRuleUpdate) continue;

          String nextTemplateJson = templateRaw;
          if (decodedTemplate != null) {
            final rewritten = _rewriteJsonToken(
              decodedTemplate,
              localFallbackUserId,
              targetUserId,
            );
            if (rewritten is Map) {
              final map = Map<String, dynamic>.from(rewritten);
              if (map.containsKey('groupId')) {
                map['groupId'] = mappedGroupId;
              }
              nextTemplateJson = jsonEncode(map);
            } else {
              nextTemplateJson = jsonEncode(rewritten);
            }
          }

          await txn.update(
            'recurring_rules',
            {
              'group_id': mappedGroupId,
              'owner_user_id': ownerUserId == localFallbackUserId
                  ? targetUserId
                  : ownerUserId,
              'template_json': nextTemplateJson,
              'hlc_timestamp': bumpHlc(),
            },
            where: 'id = ?',
            whereArgs: [ruleId],
          );
        }
      }

      // Step 5: Rewrite sync_outbox entries atomically.
      final outboxCoveredKeys = <String>{};
      final pendingOutbox = await getPendingOutbox(executor: txn);

      for (final op in pendingOutbox) {
        final payloadId = op.payload['id'] as String?;

        // Exclude self-archived settlements from sync_outbox.
        if ((op.type == SyncOpType.upsertSettlement ||
                op.type == SyncOpType.deleteSettlement) &&
            payloadId != null &&
            selfArchivedSettlementIds.contains(payloadId)) {
          await txn.delete(
            'sync_outbox',
            where: 'op_id = ?',
            whereArgs: [op.opId],
          );
          continue;
        }

        // Drop obsolete temp upsertGroup ops referencing re-keyed temp IDs.
        if (op.type == SyncOpType.upsertGroup &&
            rekeyedGroupIds.containsKey(op.groupId)) {
          await txn.delete(
            'sync_outbox',
            where: 'op_id = ?',
            whereArgs: [op.opId],
          );
          continue;
        }

        final mappedGroupId = rekeyedGroupIds[op.groupId] ?? op.groupId;
        final mappedAuthorId = op.authorId == localFallbackUserId
            ? targetUserId
            : op.authorId;
        final needsRewrite = mappedGroupId != op.groupId ||
            mappedAuthorId != op.authorId ||
            _jsonContainsToken(op.payload, localFallbackUserId) ||
            (op.type == SyncOpType.upsertGroup &&
                migratedGroups.containsKey(mappedGroupId)) ||
            ((op.type == SyncOpType.upsertExpense ||
                    op.type == SyncOpType.deleteExpense) &&
                payloadId != null &&
                migratedExpenses.containsKey(payloadId)) ||
            ((op.type == SyncOpType.upsertSettlement ||
                    op.type == SyncOpType.deleteSettlement) &&
                payloadId != null &&
                migratedSettlements.containsKey(payloadId));

        if (!needsRewrite) {
          if (payloadId != null) {
            outboxCoveredKeys.add('${_entityKindFor(op.type)}:$payloadId');
          }
          continue;
        }

        Map<String, dynamic> rewrittenPayload;
        if (op.type == SyncOpType.upsertGroup &&
            migratedGroups.containsKey(mappedGroupId)) {
          rewrittenPayload = migratedGroups[mappedGroupId]!.toJson();
        } else if ((op.type == SyncOpType.upsertExpense ||
                op.type == SyncOpType.deleteExpense) &&
            payloadId != null &&
            migratedExpenses.containsKey(payloadId)) {
          rewrittenPayload = migratedExpenses[payloadId]!.toJson();
        } else if ((op.type == SyncOpType.upsertSettlement ||
                op.type == SyncOpType.deleteSettlement) &&
            payloadId != null &&
            migratedSettlements.containsKey(payloadId)) {
          rewrittenPayload = migratedSettlements[payloadId]!.toJson();
        } else {
          rewrittenPayload = _rewriteJsonToken(
            op.payload,
            localFallbackUserId,
            targetUserId,
          ) as Map<String, dynamic>;
          if (op.type == SyncOpType.upsertGroup) {
            rewrittenPayload['id'] = mappedGroupId;
          } else {
            rewrittenPayload['groupId'] = mappedGroupId;
          }
        }

        final rewrittenHlc =
            (rewrittenPayload['hlcTimestamp'] as String?) ?? bumpHlc();
        final nextSchemaVersion = ((op.type == SyncOpType.upsertExpense ||
                    op.type == SyncOpType.deleteExpense) &&
                payloadId != null &&
                migratedExpenses.containsKey(payloadId))
            ? (op.schemaVersion == 2 ||
                    migratedExpenses[payloadId]!.hasPhase2Fields
                ? 2
                : 1)
            : op.schemaVersion;
        final rewrittenOp = SyncOperation(
          schemaVersion: nextSchemaVersion,
          opId: op.opId,
          groupId: mappedGroupId,
          authorId: mappedAuthorId,
          authorDisplayName: op.authorId == localFallbackUserId
              ? resolvedDisplayName
              : op.authorDisplayName,
          hlcTimestamp: rewrittenHlc,
          type: op.type,
          payload: rewrittenPayload,
        );

        await txn.update(
          'sync_outbox',
          {
            'group_id': rewrittenOp.groupId,
            'hlc_timestamp': rewrittenOp.hlcTimestamp,
            'op_json': jsonEncode(rewrittenOp.toJson()),
          },
          where: 'op_id = ?',
          whereArgs: [op.opId],
        );

        final updatedPayloadId = rewrittenPayload['id'] as String?;
        if (updatedPayloadId != null) {
          outboxCoveredKeys.add(
            '${_entityKindFor(op.type)}:$updatedPayloadId',
          );
        }
      }

      // Step 6: Ensure outbox coverage for all migrated records.
      for (final g in migratedGroups.values) {
        if (!outboxCoveredKeys.contains('group:${g.id}')) {
          await enqueueOutbox(
            SyncOperation(
              opId: _uuid.v4(),
              groupId: g.id,
              authorId: targetUserId,
              authorDisplayName: resolvedDisplayName,
              hlcTimestamp: g.hlcTimestamp,
              type: SyncOpType.upsertGroup,
              payload: g.toJson(),
            ),
            executor: txn,
          );
        }
      }

      for (final e in migratedExpenses.values) {
        if (!outboxCoveredKeys.contains('expense:${e.id}')) {
          await enqueueOutbox(
            SyncOperation(
              schemaVersion: SyncOperation.schemaVersionForExpense(e),
              opId: _uuid.v4(),
              groupId: e.groupId,
              authorId: targetUserId,
              authorDisplayName: resolvedDisplayName,
              hlcTimestamp: e.hlcTimestamp,
              type: e.isDeleted
                  ? SyncOpType.deleteExpense
                  : SyncOpType.upsertExpense,
              payload: e.toJson(),
            ),
            executor: txn,
          );
        }
      }

      for (final s in migratedSettlements.values) {
        if (!outboxCoveredKeys.contains('settlement:${s.id}')) {
          await enqueueOutbox(
            SyncOperation(
              opId: _uuid.v4(),
              groupId: s.groupId,
              authorId: targetUserId,
              authorDisplayName: resolvedDisplayName,
              hlcTimestamp: s.hlcTimestamp,
              type: s.isDeleted
                  ? SyncOpType.deleteSettlement
                  : SyncOpType.upsertSettlement,
              payload: s.toJson(),
            ),
            executor: txn,
          );
        }
      }
    });
  }

  ExpenseGroup _mergeCanonicalDirectGroup({
    required ExpenseGroup existingCanonical,
    required ExpenseGroup tempGroup,
    required List<String> updatedMembers,
    required String hlcTimestamp,
  }) {
    String? chosenFolderId;
    final f1 = existingCanonical.driveFolderId;
    final f2 = tempGroup.driveFolderId;
    if (f1 != null && f1.isNotEmpty && f2 != null && f2.isNotEmpty) {
      if (f1 == f2) {
        chosenFolderId = f1;
      } else if (existingCanonical.createdAtMillis != tempGroup.createdAtMillis) {
        chosenFolderId =
            existingCanonical.createdAtMillis < tempGroup.createdAtMillis
                ? f1
                : f2;
      } else {
        chosenFolderId = f1.compareTo(f2) <= 0 ? f1 : f2;
      }
    } else {
      chosenFolderId = (f1 != null && f1.isNotEmpty) ? f1 : f2;
    }

    final minCreated = existingCanonical.createdAtMillis < tempGroup.createdAtMillis
        ? existingCanonical.createdAtMillis
        : tempGroup.createdAtMillis;

    return ExpenseGroup(
      id: existingCanonical.id,
      name: existingCanonical.name,
      category: existingCanonical.category,
      defaultCurrency: existingCanonical.defaultCurrency,
      memberIds: updatedMembers,
      createdAtMillis: minCreated,
      hlcTimestamp: hlcTimestamp,
      driveFolderId: chosenFolderId,
      simplifyDebts: existingCanonical.simplifyDebts,
      isDirect: true,
    );
  }

  String _entityKindFor(SyncOpType type) {
    switch (type) {
      case SyncOpType.upsertGroup:
        return 'group';
      case SyncOpType.upsertExpense:
      case SyncOpType.deleteExpense:
        return 'expense';
      case SyncOpType.upsertSettlement:
      case SyncOpType.deleteSettlement:
        return 'settlement';
    }
  }

  bool _jsonContainsToken(Object? value, String token) {
    if (value is String) return value == token;
    if (value is List) {
      return value.any((item) => _jsonContainsToken(item, token));
    }
    if (value is Map) {
      return value.values.any((v) => _jsonContainsToken(v, token));
    }
    return false;
  }

  Object? _rewriteJsonToken(Object? value, String from, String to) {
    if (value is String) return value == from ? to : value;
    if (value is List) {
      return value.map((item) => _rewriteJsonToken(item, from, to)).toList();
    }
    if (value is Map) {
      return value.map(
        (key, v) => MapEntry(key.toString(), _rewriteJsonToken(v, from, to)),
      );
    }
    return value;
  }
}
