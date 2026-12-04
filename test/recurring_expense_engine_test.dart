import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/ledger_coordinator.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/recurring_expense_engine.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/domain/debt_simplifier.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

class _RemoteFile {
  _RemoteFile({
    required this.fileId,
    required this.authorKey,
    required this.revisionId,
    required this.bytes,
    this.compactionEpoch = 0,
  });

  final String fileId;
  final String authorKey;
  String revisionId;
  Uint8List bytes;
  int compactionEpoch;

  String get md5Checksum => md5.convert(bytes).toString();
}

class _SharedRemoteBackend {
  int _revSeq = 0;
  int _fileSeq = 0;

  final Map<String, String> folderByGroupId = {};
  final Map<String, ExpenseGroup> groupMetadataByFolder = {};
  final Map<String, Map<String, _RemoteFile>> filesByFolder = {};
  final Map<String, Uint8List> receiptsByFileId = {};

  String nextRev() => 'rev-${++_revSeq}';
  String nextFileId(String authorKey) => 'file-${++_fileSeq}-$authorKey';
}

class _SharedFakeSyncRepository implements SyncRepository {
  _SharedFakeSyncRepository({
    required _SharedRemoteBackend backend,
    AppUser? user,
  })  : _backend = backend,
        _user = user;

  final _SharedRemoteBackend _backend;
  AppUser? _user;

  @override
  Future<AppUser?> signIn() async => _user;

  @override
  Future<AppUser?> currentUser() async => _user;

  @override
  Future<void> signOut() async {
    _user = null;
  }

  @override
  Future<String> ensureGroupContainer(ExpenseGroup group) async {
    final folderId =
        (group.driveFolderId != null && group.driveFolderId!.isNotEmpty)
            ? group.driveFolderId!
            : _backend.folderByGroupId.putIfAbsent(
                group.id,
                () => 'folder-${group.id}',
              );
    _backend.folderByGroupId[group.id] = folderId;
    _backend.groupMetadataByFolder[folderId] =
        group.copyWith(driveFolderId: folderId);
    _backend.filesByFolder.putIfAbsent(folderId, () => {});
    return folderId;
  }

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) async {
    final normalized = memberEmail.trim().toLowerCase();
    final authorKey = GoogleDriveSyncRepository.memberKeyFor(normalized);
    final folder = _backend.filesByFolder.putIfAbsent(remoteContainerId, () => {});
    for (final existing in folder.values) {
      if (existing.authorKey == authorKey) {
        return existing.fileId;
      }
    }
    final fileId = _backend.nextFileId(authorKey);
    final payloadBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': normalized,
          'compactionEpoch': 0,
          'operations': const <Map<String, dynamic>>[],
        }),
      ),
    );
    folder[fileId] = _RemoteFile(
      fileId: fileId,
      authorKey: authorKey,
      revisionId: _backend.nextRev(),
      bytes: payloadBytes,
    );
    return fileId;
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    final group = _backend.groupMetadataByFolder[remoteContainerId];
    return GoogleDriveSyncRepository.buildInviteUri(
      driveFolderId: remoteContainerId,
      groupId: group?.id,
      groupName: group?.name,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async =>
      _backend.filesByFolder.keys.toList();

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    final file = _backend.filesByFolder[remoteContainerId]?[fileId];
    if (file == null) return null;
    return RemoteMemberLog(
      fileId: file.fileId,
      rawBytes: Uint8List.fromList(file.bytes),
      headRevisionId: file.revisionId,
      md5Checksum: file.md5Checksum,
      compactionEpoch: file.compactionEpoch,
    );
  }

  @override
  Future<RemoteCursorState> writeMemberLog({
    required String remoteContainerId,
    required String fileId,
    required Uint8List rawBytes,
    String? expectedRevisionId,
    int compactionEpoch = 0,
  }) async {
    final folder = _backend.filesByFolder.putIfAbsent(remoteContainerId, () => {});
    final existing = folder[fileId];
    if (expectedRevisionId != null &&
        existing != null &&
        existing.revisionId != expectedRevisionId) {
      throw RemoteRevisionConflictException(
        fileId,
        'Expected $expectedRevisionId but found ${existing.revisionId}',
      );
    }
    final nextRev = _backend.nextRev();
    final updated = _RemoteFile(
      fileId: fileId,
      authorKey: existing?.authorKey ?? fileId,
      revisionId: nextRev,
      bytes: Uint8List.fromList(rawBytes),
      compactionEpoch: compactionEpoch,
    );
    folder[fileId] = updated;
    return RemoteCursorState(
      fileId: updated.fileId,
      authorKey: updated.authorKey,
      headRevisionId: updated.revisionId,
      md5Checksum: updated.md5Checksum,
      compactionEpoch: updated.compactionEpoch,
    );
  }

  @override
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  }) async {
    if (operations.isEmpty) return;
    final fileId = await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: operations.first.groupId,
      memberEmail: authorId,
    );

    final existing = await readMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: fileId,
    );
    final mergedById = <String, SyncOperation>{};
    var epoch = existing?.compactionEpoch ?? 0;
    if (existing != null && existing.rawBytes.isNotEmpty) {
      final decoded =
          jsonDecode(utf8.decode(existing.rawBytes)) as Map<String, dynamic>;
      epoch = (decoded['compactionEpoch'] as int?) ?? epoch;
      final rawOps = decoded['operations'] as List<dynamic>? ?? const [];
      for (final raw in rawOps) {
        final op = SyncOperation.fromJson(raw as Map<String, dynamic>);
        mergedById[op.opId] = op;
      }
    }
    for (final op in operations) {
      mergedById[op.opId] = op;
    }
    final sortedOps = mergedById.values.toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    final payloadBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': authorId,
          'compactionEpoch': epoch,
          'operations': sortedOps.map((o) => o.toJson()).toList(),
        }),
      ),
    );
    await writeMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: fileId,
      rawBytes: payloadBytes,
      expectedRevisionId: existing?.headRevisionId,
      compactionEpoch: epoch,
    );
  }

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    final folder = _backend.filesByFolder[remoteContainerId] ?? const {};
    final allOps = <SyncOperation>[];
    final updatedCursors = <RemoteCursorState>[];
    final encryptedLogs = <RemoteEncryptedLog>[];

    for (final file in folder.values) {
      final cursor = knownCursors[file.fileId];
      if (cursor != null &&
          cursor.headRevisionId == file.revisionId &&
          cursor.md5Checksum == file.md5Checksum &&
          cursor.compactionEpoch == file.compactionEpoch) {
        continue;
      }
      final decoded =
          jsonDecode(utf8.decode(file.bytes)) as Map<String, dynamic>;
      if (decoded['encVersion'] == 1) {
        encryptedLogs.add(
          RemoteEncryptedLog(
            fileId: file.fileId,
            authorKey: file.authorKey,
            rawBytes: Uint8List.fromList(file.bytes),
            headRevisionId: file.revisionId,
            md5Checksum: file.md5Checksum,
            compactionEpoch: file.compactionEpoch,
          ),
        );
        continue;
      }
      final rawOps = decoded['operations'] as List<dynamic>? ?? const [];
      final ops = rawOps
          .map((r) => SyncOperation.fromJson(r as Map<String, dynamic>))
          .toList();
      allOps.addAll(ops);
      updatedCursors.add(
        RemoteCursorState(
          fileId: file.fileId,
          authorKey: file.authorKey,
          headRevisionId: file.revisionId,
          md5Checksum: file.md5Checksum,
          compactionEpoch: file.compactionEpoch,
          lastHlc: ops.isNotEmpty ? ops.last.hlcTimestamp : cursor?.lastHlc,
        ),
      );
    }

    allOps.sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    return SyncPullResult(
      operations: allOps,
      updatedCursors: updatedCursors,
      discoveredGroup: _backend.groupMetadataByFolder[remoteContainerId],
      encryptedLogs: encryptedLogs,
    );
  }

  @override
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  }) async {
    final res = await pullOperationsIncremental(
      remoteContainerId: remoteContainerId,
      knownCursors: const {},
    );
    return res.operations;
  }

  @override
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) async {
    final parsed =
        GoogleDriveSyncRepository.parseInvitePayload(invitePayloadOrFolderId);
    return _backend.groupMetadataByFolder[parsed.folderId];
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final fileId = 'receipt-file-$receiptId';
    _backend.receiptsByFileId[fileId] = Uint8List.fromList(jpegBytes);
    return fileId;
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    final bytes = _backend.receiptsByFileId[remoteFileId];
    if (bytes == null) {
      throw StateError('Receipt not found: $remoteFileId');
    }
    return Uint8List.fromList(bytes);
  }
}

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

int _utcMillis(int year, int month, int day, [int hour = 9, int minute = 0]) =>
    DateTime.utc(year, month, day, hour, minute).millisecondsSinceEpoch;

RecurringExpenseTemplate _rentTemplate() => const RecurringExpenseTemplate(
      title: 'Monthly Rent',
      amountMinor: 200000,
      currency: 'USD',
      category: 'Rent',
      splitMode: SplitMode.equal,
      payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 200000)],
      splits: [
        ExpenseSplit(userId: 'alice@example.com', owedMinor: 100000),
        ExpenseSplit(userId: 'bob@example.com', owedMinor: 100000),
      ],
      notes: 'Apartment rent',
    );

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('RecurringExpenseEngine calendar clamping', () {
    test('daysInMonth handles leap years and century rules accurately', () {
      expect(RecurringExpenseEngine.daysInMonth(2024, 2), 29);
      expect(RecurringExpenseEngine.daysInMonth(2025, 2), 28);
      expect(RecurringExpenseEngine.daysInMonth(2000, 2), 29);
      expect(RecurringExpenseEngine.daysInMonth(1900, 2), 28);
      expect(RecurringExpenseEngine.daysInMonth(2025, 4), 30);
      expect(RecurringExpenseEngine.daysInMonth(2025, 12), 31);
      expect(() => RecurringExpenseEngine.daysInMonth(2025, 0), throwsRangeError);
      expect(() => RecurringExpenseEngine.daysInMonth(2025, 13), throwsRangeError);
    });

    test('clamps monthly Jan 31 across non-leap and leap years without drift', () {
      // Non-leap 2025: Jan 31 -> Feb 28 -> Mar 31 -> Apr 30 -> May 31
      final jan2025 = _utcMillis(2025, 1, 31, 10, 30);
      final feb2025 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: jan2025,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(feb2025, _utcMillis(2025, 2, 28, 10, 30));

      final mar2025 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: feb2025,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(mar2025, _utcMillis(2025, 3, 31, 10, 30));

      final apr2025 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: mar2025,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(apr2025, _utcMillis(2025, 4, 30, 10, 30));

      final may2025 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: apr2025,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(may2025, _utcMillis(2025, 5, 31, 10, 30));

      // Leap 2024: Jan 31 -> Feb 29 -> Mar 31 -> Apr 30 -> May 31
      final jan2024 = _utcMillis(2024, 1, 31, 8, 15);
      final feb2024 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: jan2024,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(feb2024, _utcMillis(2024, 2, 29, 8, 15));

      final mar2024 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: feb2024,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(mar2024, _utcMillis(2024, 3, 31, 8, 15));

      final apr2024 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: mar2024,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(apr2024, _utcMillis(2024, 4, 30, 8, 15));

      final may2024 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: apr2024,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(may2024, _utcMillis(2024, 5, 31, 8, 15));

      // Year rollover Dec 31 -> Jan 31
      final dec2024 = _utcMillis(2024, 12, 31, 8, 15);
      final janRoll = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: dec2024,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 31,
      );
      expect(janRoll, _utcMillis(2025, 1, 31, 8, 15));
    });

    test('advances weekly, biweekly, and yearly leap-day clamping cleanly', () {
      final start = _utcMillis(2025, 1, 27, 12, 0);
      expect(
        RecurringExpenseEngine.advanceDueMillis(
          currentDueMillis: start,
          frequency: RecurrenceFrequency.weekly,
          anchorDay: 27,
        ),
        _utcMillis(2025, 2, 3, 12, 0),
      );
      expect(
        RecurringExpenseEngine.advanceDueMillis(
          currentDueMillis: start,
          frequency: RecurrenceFrequency.biweekly,
          anchorDay: 27,
        ),
        _utcMillis(2025, 2, 10, 12, 0),
      );

      // Yearly leap day: 2024-02-29 -> 2025-02-28 -> ... -> 2028-02-29
      final leap2024 = _utcMillis(2024, 2, 29, 12, 0);
      final y2025 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: leap2024,
        frequency: RecurrenceFrequency.yearly,
        anchorDay: 29,
      );
      expect(y2025, _utcMillis(2025, 2, 28, 12, 0));
      final y2026 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: y2025,
        frequency: RecurrenceFrequency.yearly,
        anchorDay: 29,
      );
      final y2027 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: y2026,
        frequency: RecurrenceFrequency.yearly,
        anchorDay: 29,
      );
      final y2028 = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: y2027,
        frequency: RecurrenceFrequency.yearly,
        anchorDay: 29,
      );
      expect(y2028, _utcMillis(2028, 2, 29, 12, 0));
    });
  });

  group('Deterministic UUID v5 & multi-device offline catch-up sync', () {
    late Database rawAliceDb;
    late LocalDatabase aliceDb;
    late Database rawBobDb;
    late LocalDatabase bobDb;

    setUp(() async {
      final a = await _openInMemoryDb();
      rawAliceDb = a.rawDb;
      aliceDb = a.localDb;

      final b = await _openInMemoryDb();
      rawBobDb = b.rawDb;
      bobDb = b.localDb;
    });

    tearDown(() async {
      await rawAliceDb.close();
      await rawBobDb.close();
    });

    test('deterministicExpenseId produces stable UUID v5 independent of instance', () {
      const uuidA = Uuid();
      const uuidB = Uuid();

      final id1 = RecurringExpenseEngine.deterministicExpenseId(
        'rule-123',
        0,
        uuid: uuidA,
      );
      final id2 = RecurringExpenseEngine.deterministicExpenseId(
        'rule-123',
        0,
        uuid: uuidB,
      );
      final idNext = RecurringExpenseEngine.deterministicExpenseId(
        'rule-123',
        1,
        uuid: uuidA,
      );
      final idOtherRule = RecurringExpenseEngine.deterministicExpenseId(
        'rule-456',
        0,
        uuid: uuidA,
      );

      expect(id1, id2);
      expect(id1, isNot(idNext));
      expect(id1, isNot(idOtherRule));
      expect(
        id1,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });

    test('two offline devices catching up same overdue rule converge with zero duplicates after syncAll', () async {
      const alice = AppUser(
        id: 'alice@example.com',
        email: 'alice@example.com',
        displayName: 'Alice',
      );
      const bob = AppUser(
        id: 'bob@example.com',
        email: 'bob@example.com',
        displayName: 'Bob',
      );

      final remoteBackend = _SharedRemoteBackend();
      final aliceCoord = LedgerCoordinator(
        localDb: aliceDb,
        syncRepo: _SharedFakeSyncRepository(backend: remoteBackend, user: alice),
      );
      final bobCoord = LedgerCoordinator(
        localDb: bobDb,
        syncRepo: _SharedFakeSyncRepository(backend: remoteBackend, user: bob),
      );

      final group = await aliceCoord.createGroup(
        name: 'Shared Flat',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );

      final jan15 = _utcMillis(2025, 1, 15, 9, 0);
      final rule = await aliceCoord.createRecurringRule(
        groupId: group.id,
        ownerUserId: alice.id,
        frequency: RecurrenceFrequency.monthly,
        template: _rentTemplate(),
        nextDueMillis: jan15,
        createInitialExpense: false,
      );

      // Initial online sync so Bob discovers the group and receives the rule.
      await aliceCoord.syncAll();
      await bobCoord.syncAll();
      await bobDb.upsertRecurringRuleLww(rule);

      // Both Alice and Bob go offline and catch up 2 overdue occurrences (Jan 15 & Feb 15).
      final feb20 = _utcMillis(2025, 2, 20, 12, 0);
      final aliceGenerated = await aliceCoord.generateDueRecurringExpenses(
        nowMillis: feb20,
        activeUserId: alice.id,
        ownerOnly: false,
      );
      final bobGenerated = await bobCoord.generateDueRecurringExpenses(
        nowMillis: feb20,
        activeUserId: bob.id,
        ownerOnly: false,
      );

      expect(aliceGenerated.length, 2);
      expect(bobGenerated.length, 2);
      expect(
        aliceGenerated.map((e) => e.id).toSet(),
        bobGenerated.map((e) => e.id).toSet(),
      );
      expect(
        aliceGenerated.map((e) => e.id).toList(),
        [
          RecurringExpenseEngine.deterministicExpenseId(rule.id, 0),
          RecurringExpenseEngine.deterministicExpenseId(rule.id, 1),
        ],
      );

      // Both devices reconnect and syncAll in sequence + Alice pulls Bob's batch.
      await aliceCoord.syncAll();
      await bobCoord.syncAll();
      await aliceCoord.syncAll();

      final aliceExpenses = await aliceDb.getExpenses(groupId: group.id);
      final bobExpenses = await bobDb.getExpenses(groupId: group.id);

      expect(aliceExpenses.length, 2);
      expect(bobExpenses.length, 2);
      expect(
        aliceExpenses.map((e) => e.id).toSet(),
        bobExpenses.map((e) => e.id).toSet(),
      );

      final aliceBalances = DebtSimplifier.computeNetBalances(
        expenses: aliceExpenses,
        settlements: const [],
      );
      final bobBalances = DebtSimplifier.computeNetBalances(
        expenses: bobExpenses,
        settlements: const [],
      );

      // Exactly 2 * $1,000 owed by Bob to Alice (no double charge).
      expect(aliceBalances['USD']?[alice.id], 200000);
      expect(aliceBalances['USD']?[bob.id], -200000);
      expect(bobBalances, aliceBalances);
    });
  });

  group('LedgerCoordinator recurring lifecycle, catch-up, endMillis, pause, delete', () {
    late Database rawDb;
    late LocalDatabase localDb;
    late LedgerCoordinator coordinator;

    const alice = AppUser(
      id: 'alice@example.com',
      email: 'alice@example.com',
      displayName: 'Alice',
    );

    setUp(() async {
      final opened = await _openInMemoryDb();
      rawDb = opened.rawDb;
      localDb = opened.localDb;
      coordinator = LedgerCoordinator(
        localDb: localDb,
        syncRepo: _SharedFakeSyncRepository(
          backend: _SharedRemoteBackend(),
          user: alice,
        ),
      );
    });

    tearDown(() async {
      await rawDb.close();
    });

    test('createRecurringRule with createInitialExpense records occurrence 0 and schemaVersion 2 op', () async {
      final group = await coordinator.createGroup(
        name: 'Utilities',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, 'bob@example.com'],
      );

      final jan10 = _utcMillis(2025, 1, 10, 8, 0);
      final rule = await coordinator.createRecurringRule(
        groupId: group.id,
        ownerUserId: alice.id,
        frequency: RecurrenceFrequency.monthly,
        template: _rentTemplate(),
        initialDateMillis: jan10,
        createInitialExpense: true,
      );

      expect(rule.occurrenceIndex, 1);
      expect(rule.nextDueMillis, _utcMillis(2025, 2, 10, 8, 0));

      final expenses = await localDb.getExpenses(groupId: group.id);
      expect(expenses.length, 1);
      expect(
        expenses.single.id,
        RecurringExpenseEngine.deterministicExpenseId(rule.id, 0),
      );
      expect(expenses.single.recurringRuleId, rule.id);

      final outbox = await localDb.getPendingOutbox(groupId: group.id);
      final expOps =
          outbox.where((op) => op.type == SyncOpType.upsertExpense).toList();
      expect(expOps.length, 1);
      expect(expOps.single.schemaVersion, 2);
    });

    test('catches up missed multi-period occurrences and auto-pauses past endMillis', () async {
      final group = await coordinator.createGroup(
        name: 'Subscriptions',
        category: GroupCategory.other,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, 'bob@example.com'],
      );

      final jan10 = _utcMillis(2025, 1, 10, 10, 0);
      final mar10 = _utcMillis(2025, 3, 10, 10, 0);

      final rule = await coordinator.createRecurringRule(
        groupId: group.id,
        ownerUserId: alice.id,
        frequency: RecurrenceFrequency.monthly,
        template: _rentTemplate(),
        nextDueMillis: jan10,
        endMillis: mar10,
        createInitialExpense: false,
      );

      // App opens on May 1 -> Jan 10, Feb 10, Mar 10 generated (April skipped > endMillis).
      final may1 = _utcMillis(2025, 5, 1, 12, 0);
      final generated = await coordinator.generateDueRecurringExpenses(
        nowMillis: may1,
        activeUserId: alice.id,
      );

      expect(generated.length, 3);
      expect(
        generated.map((e) => e.expenseDateMillis).toList(),
        [
          _utcMillis(2025, 1, 10, 10, 0),
          _utcMillis(2025, 2, 10, 10, 0),
          _utcMillis(2025, 3, 10, 10, 0),
        ],
      );

      final storedRule = await localDb.getRecurringRuleById(rule.id);
      expect(storedRule, isNotNull);
      expect(storedRule!.occurrenceIndex, 3);
      expect(storedRule.isPaused, isTrue);
      expect(storedRule.nextDueMillis, _utcMillis(2025, 4, 10, 10, 0));

      // Re-running catch-up is idempotent and produces nothing.
      final secondPass = await coordinator.generateDueRecurringExpenses(
        nowMillis: _utcMillis(2025, 6, 1, 12, 0),
        activeUserId: alice.id,
      );
      expect(secondPass, isEmpty);
    });

    test('pause and soft-delete halt future occurrences while preserving historical expenses', () async {
      final group = await coordinator.createGroup(
        name: 'Weekly Lunch',
        category: GroupCategory.friends,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, 'bob@example.com'],
      );

      final week1 = _utcMillis(2025, 1, 6, 12, 0);
      final createdRule = await coordinator.createRecurringRule(
        groupId: group.id,
        ownerUserId: alice.id,
        frequency: RecurrenceFrequency.weekly,
        template: _rentTemplate(),
        nextDueMillis: week1,
        createInitialExpense: false,
      );

      final firstGen = await coordinator.generateDueRecurringExpenses(
        nowMillis: _utcMillis(2025, 1, 7, 12, 0),
        activeUserId: alice.id,
      );
      expect(firstGen.length, 1);

      final activeRule = (await localDb.getRecurringRuleById(createdRule.id))!;
      final pausedRule = await coordinator.setRecurringRulePaused(
        rule: activeRule,
        isPaused: true,
        authorId: alice.id,
      );
      expect(pausedRule.isPaused, isTrue);

      // Advance 4 weeks while paused -> zero new expenses.
      final whilePaused = await coordinator.generateDueRecurringExpenses(
        nowMillis: _utcMillis(2025, 2, 10, 12, 0),
        activeUserId: alice.id,
      );
      expect(whilePaused, isEmpty);
      expect((await localDb.getExpenses(groupId: group.id)).length, 1);

      // Soft-delete the rule -> hidden from active list, historical expense preserved.
      final deletedRule = await coordinator.deleteRecurringRule(
        rule: pausedRule,
        authorId: alice.id,
      );
      expect(deletedRule.isDeleted, isTrue);

      final activeRules = await localDb.getRecurringRules(groupId: group.id);
      expect(activeRules, isEmpty);

      final allRules = await localDb.getRecurringRules(
        groupId: group.id,
        includeDeleted: true,
      );
      expect(allRules.length, 1);
      expect(allRules.single.isDeleted, isTrue);

      // Even if someone forces resume or evaluates later, deleted rule never generates.
      final afterDelete = await coordinator.generateDueRecurringExpenses(
        nowMillis: _utcMillis(2025, 3, 10, 12, 0),
        activeUserId: alice.id,
      );
      expect(afterDelete, isEmpty);

      final preservedExpenses = await localDb.getExpenses(groupId: group.id);
      expect(preservedExpenses.length, 1);
      expect(preservedExpenses.single.isDeleted, isFalse);
      expect(preservedExpenses.single.id, firstGen.single.id);
    });
  });
}
