import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/ledger_coordinator.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/receipt_service.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/domain/debt_simplifier.dart';
import 'package:fairledger/domain/hlc.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/domain/split_calculator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeRemoteFile {
  FakeRemoteFile({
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

class FakeSyncRepository implements SyncRepository {
  FakeSyncRepository({AppUser? user}) : _user = user;

  AppUser? _user;
  int _revSeq = 0;
  int _fileSeq = 0;

  final Map<String, String> folderByGroupId = {};
  final Map<String, ExpenseGroup> groupMetadataByFolder = {};
  final Map<String, Map<String, FakeRemoteFile>> filesByFolder = {};
  final Map<String, Uint8List> receiptBytesByFileId = {};
  final List<String> sharedContainerIds = [];

  int ensureGroupContainerCalls = 0;
  final List<String> ensuredGroupIds = [];
  final Map<String, int> pullIncrementalCallsByContainer = {};
  int legacyPullOperationsCalls = 0;
  int skippedByCursorCount = 0;
  final List<Map<String, RemoteCursorState>> receivedKnownCursors = [];
  final List<({String containerId, String email})> ensuredMemberFiles = [];
  final List<({String containerId, String email})> invitedEmails = [];
  final List<List<SyncOperation>> pushedBatches = [];

  Future<void> Function()? onSyncDelay;
  void Function(String containerId, String fileId, int attempt)?
      onBeforeCasWrite;
  bool forcePermanentCasFailure = false;
  bool failReceiptUpload = false;
  final List<({String containerId, String receiptId, int byteLength})>
      uploadedReceipts = [];
  final List<String> downloadedReceiptFileIds = [];

  void setUser(AppUser? user) {
    _user = user;
  }

  String _nextRev() => 'rev-${++_revSeq}';

  String addRemoteOpsFile({
    required String containerId,
    required String authorEmail,
    required List<SyncOperation> operations,
    int compactionEpoch = 0,
    String? fileId,
  }) {
    final authorKey = GoogleDriveSyncRepository.memberKeyFor(authorEmail);
    final resolvedFileId = fileId ?? 'file-${++_fileSeq}-$authorKey';
    final payloadBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': authorEmail,
          'compactionEpoch': compactionEpoch,
          'operations': operations.map((op) => op.toJson()).toList(),
        }),
      ),
    );
    final folder = filesByFolder.putIfAbsent(containerId, () => {});
    folder[resolvedFileId] = FakeRemoteFile(
      fileId: resolvedFileId,
      authorKey: authorKey,
      revisionId: _nextRev(),
      bytes: payloadBytes,
      compactionEpoch: compactionEpoch,
    );
    return resolvedFileId;
  }

  List<SyncOperation> readOpsFromFile(String containerId, String fileId) {
    final file = filesByFolder[containerId]?[fileId];
    if (file == null || file.bytes.isEmpty) return const [];
    final decoded =
        jsonDecode(utf8.decode(file.bytes)) as Map<String, dynamic>;
    final rawOps = decoded['operations'] as List<dynamic>? ?? const [];
    return rawOps
        .map((r) => SyncOperation.fromJson(r as Map<String, dynamic>))
        .toList();
  }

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
    ensureGroupContainerCalls++;
    ensuredGroupIds.add(group.id);
    if (onSyncDelay != null) {
      await onSyncDelay!();
    }
    final folderId = (group.driveFolderId != null &&
            group.driveFolderId!.isNotEmpty)
        ? group.driveFolderId!
        : folderByGroupId.putIfAbsent(group.id, () => 'folder-${group.id}');
    folderByGroupId[group.id] = folderId;
    groupMetadataByFolder[folderId] = group.copyWith(driveFolderId: folderId);
    filesByFolder.putIfAbsent(folderId, () => {});
    return folderId;
  }

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) async {
    final normalized = memberEmail.trim().toLowerCase();
    ensuredMemberFiles.add((containerId: remoteContainerId, email: normalized));
    final authorKey = GoogleDriveSyncRepository.memberKeyFor(normalized);
    final folder = filesByFolder.putIfAbsent(remoteContainerId, () => {});
    for (final existing in folder.values) {
      if (existing.authorKey == authorKey) {
        return existing.fileId;
      }
    }
    return addRemoteOpsFile(
      containerId: remoteContainerId,
      authorEmail: normalized,
      operations: const [],
    );
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    final normalized = email.trim().toLowerCase();
    invitedEmails.add((containerId: remoteContainerId, email: normalized));
    final group = groupMetadataByFolder[remoteContainerId];
    return GoogleDriveSyncRepository.buildInviteUri(
      driveFolderId: remoteContainerId,
      groupId: group?.id,
      groupName: group?.name,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async =>
      List<String>.from(sharedContainerIds);

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    final file = filesByFolder[remoteContainerId]?[fileId];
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
    final folder = filesByFolder.putIfAbsent(remoteContainerId, () => {});
    final existing = folder[fileId];
    if (forcePermanentCasFailure) {
      throw RemoteRevisionConflictException(fileId, 'Forced CAS conflict');
    }
    if (expectedRevisionId != null &&
        existing != null &&
        existing.revisionId != expectedRevisionId) {
      throw RemoteRevisionConflictException(
        fileId,
        'Expected $expectedRevisionId but found ${existing.revisionId}',
      );
    }

    final nextRev = _nextRev();
    final updated = FakeRemoteFile(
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
    pushedBatches.add(List<SyncOperation>.from(operations));

    final fileId = await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: operations.first.groupId,
      memberEmail: authorId,
    );

    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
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
            'operations': sortedOps.map((op) => op.toJson()).toList(),
          }),
        ),
      );

      onBeforeCasWrite?.call(remoteContainerId, fileId, attempt);

      try {
        await writeMemberLog(
          remoteContainerId: remoteContainerId,
          fileId: fileId,
          rawBytes: payloadBytes,
          expectedRevisionId: existing?.headRevisionId,
          compactionEpoch: epoch,
        );
        return;
      } on RemoteRevisionConflictException {
        if (attempt == maxAttempts - 1) rethrow;
      }
    }
  }

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    pullIncrementalCallsByContainer[remoteContainerId] =
        (pullIncrementalCallsByContainer[remoteContainerId] ?? 0) + 1;
    receivedKnownCursors.add(Map<String, RemoteCursorState>.from(knownCursors));

    if (onSyncDelay != null) {
      await onSyncDelay!();
    }

    final folder = filesByFolder[remoteContainerId] ?? const {};
    final allOps = <SyncOperation>[];
    final updatedCursors = <RemoteCursorState>[];
    final encryptedLogs = <RemoteEncryptedLog>[];

    for (final file in folder.values) {
      final cursor = knownCursors[file.fileId];
      if (cursor != null &&
          cursor.headRevisionId == file.revisionId &&
          cursor.md5Checksum == file.md5Checksum &&
          cursor.compactionEpoch == file.compactionEpoch) {
        skippedByCursorCount++;
        continue;
      }

      if (file.bytes.isNotEmpty) {
        try {
          final decoded = jsonDecode(utf8.decode(file.bytes));
          if (decoded is Map && decoded['encVersion'] == 1) {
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
        } on FormatException {
          // Fall through to readOpsFromFile.
        }
      }

      final ops = readOpsFromFile(remoteContainerId, file.fileId);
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
      discoveredGroup: groupMetadataByFolder[remoteContainerId],
      encryptedLogs: encryptedLogs,
    );
  }

  @override
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  }) async {
    legacyPullOperationsCalls++;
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
    return groupMetadataByFolder[parsed.folderId];
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    if (failReceiptUpload) {
      throw StateError('Simulated Drive receipt upload failure');
    }
    uploadedReceipts.add((
      containerId: remoteContainerId,
      receiptId: receiptId,
      byteLength: jpegBytes.length,
    ));
    final fileId = 'receipt-file-$receiptId';
    receiptBytesByFileId[fileId] = Uint8List.fromList(jpegBytes);
    return fileId;
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    downloadedReceiptFileIds.add(remoteFileId);
    final bytes = receiptBytesByFileId[remoteFileId];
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

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const alice = AppUser(
    id: 'alice@example.com',
    email: 'alice@example.com',
    displayName: 'Alice',
  );

  late Database rawDb;
  late LocalDatabase localDb;
  late FakeSyncRepository fakeSync;
  late LedgerCoordinator coordinator;
  late Directory testReceiptDir;

  setUp(() async {
    testReceiptDir =
        await Directory.systemTemp.createTemp('fairledger_coord_test_');
    final opened = await _openInMemoryDb();
    rawDb = opened.rawDb;
    localDb = opened.localDb;
    fakeSync = FakeSyncRepository(user: alice);
    coordinator = LedgerCoordinator(
      localDb: localDb,
      syncRepo: fakeSync,
      receiptService: ReceiptService(cacheDirectory: testReceiptDir),
    );
  });

  tearDown(() async {
    await rawDb.close();
    if (await testReceiptDir.exists()) {
      await testReceiptDir.delete(recursive: true);
    }
  });

  group('HLC startup seeding', () {
    test('seeds _clock from persisted max HLC on fresh coordinator instance', () async {
      final futureWall =
          DateTime.now().toUtc().millisecondsSinceEpoch + 3600000;
      final persistedHlc = HlcTimestamp(
        wallMillis: futureWall,
        logical: 7,
        nodeId: 'remote@example.com',
      );

      await localDb.upsertGroupLww(
        ExpenseGroup(
          id: 'g-seeded',
          name: 'Seeded Group',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: const ['alice@example.com', 'remote@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: persistedHlc.toString(),
        ),
      );

      // Fresh coordinator simulates app restart (_clock == null, _clockSeeded == false).
      final restartedCoordinator = LedgerCoordinator(
        localDb: localDb,
        syncRepo: fakeSync,
      );

      final created = await restartedCoordinator.recordExpense(
        groupId: 'g-seeded',
        title: 'Post-restart Coffee',
        amountMinor: 500,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [
          ExpensePayer(userId: 'alice@example.com', paidMinor: 500),
        ],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 250),
          ExpenseSplit(userId: 'remote@example.com', owedMinor: 250),
        ],
        authorId: 'alice@example.com',
      );

      final mintedHlc = HlcTimestamp.parse(created.hlcTimestamp);
      expect(mintedHlc.compareTo(persistedHlc) > 0, isTrue);
      expect(mintedHlc.wallMillis, greaterThanOrEqualTo(futureWall));
      expect(mintedHlc.logical, 8);
    });
  });

  group('Single-flight sync mutex & incremental cursors', () {
    test('coalesces concurrent syncAll() calls without duplicate pushes or pulls', () async {
      await coordinator.createGroup(
        name: 'Mutex Trip',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );

      final gate = Completer<void>();
      var delayCount = 0;
      fakeSync.onSyncDelay = () async {
        delayCount++;
        if (delayCount == 1) {
          await gate.future;
        }
      };

      final f1 = coordinator.syncAll();
      final f2 = coordinator.syncAll();
      final f3 = coordinator.syncAll();

      expect(identical(f1, f2), isTrue);
      expect(identical(f1, f3), isTrue);

      gate.complete();
      final reports = await Future.wait([f1, f2, f3]);
      expect(reports[0].uploadedOps, 1);
      expect(reports[1].uploadedOps, 1);
      expect(reports[2].uploadedOps, 1);

      expect(fakeSync.pushedBatches.length, 1);
      expect(
        fakeSync.pullIncrementalCallsByContainer['folder-${(await localDb.getGroups()).single.id}'],
        1,
      );
      expect(fakeSync.legacyPullOperationsCalls, 0);

      // Mutex resets after completion so a later syncAll() runs cleanly.
      fakeSync.onSyncDelay = null;
      final report2 = await coordinator.syncAll();
      expect(report2.uploadedOps, 0);
      expect(report2.downloadedOps, 0);
    });

    test('zero duplicate pullOperationsIncremental when discoverSharedGroupContainers overlaps and skips unchanged cursors', () async {
      final group = await coordinator.createGroup(
        name: 'Cursor Group',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      final folderId = group.driveFolderId!;
      // Also advertise same folder via discoverSharedGroupContainers().
      fakeSync.sharedContainerIds.add(folderId);

      // Bob adds a remote op in his ops file.
      final bobExpense = Expense(
        id: 'e-bob-1',
        groupId: group.id,
        title: 'Milk',
        amountMinor: 400,
        currency: 'USD',
        category: 'Groceries',
        expenseDateMillis: 2000,
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'bob@example.com', paidMinor: 400)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 200),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 200),
        ],
        updatedBy: 'bob@example.com',
        hlcTimestamp: '0001733097600000-0001-bob@example.com',
      );
      final bobOpFileId = fakeSync.addRemoteOpsFile(
        containerId: folderId,
        authorEmail: 'bob@example.com',
        operations: [
          SyncOperation(
            schemaVersion: 2,
            opId: 'op-bob-1',
            groupId: group.id,
            authorId: 'bob@example.com',
            authorDisplayName: 'Bob',
            hlcTimestamp: bobExpense.hlcTimestamp,
            type: SyncOpType.upsertExpense,
            payload: bobExpense.toJson(),
          ),
        ],
      );

      final firstReport = await coordinator.syncAll();
      expect(firstReport.downloadedOps, 1);
      expect(fakeSync.pullIncrementalCallsByContainer[folderId], 1);
      expect(fakeSync.legacyPullOperationsCalls, 0);
      expect((await localDb.getUserById('bob@example.com'))?.displayName, 'Bob');

      // Second sync with zero remote changes skips downloading unchanged files via cursor.
      final secondReport = await coordinator.syncAll();
      expect(secondReport.downloadedOps, 0);
      expect(fakeSync.pullIncrementalCallsByContainer[folderId], 2);
      expect(fakeSync.skippedByCursorCount, greaterThanOrEqualTo(2));
      expect(
        fakeSync.receivedKnownCursors.last.containsKey(bobOpFileId),
        isTrue,
      );
    });
  });

  group('412 CAS retry, offline invites, direct ledgers & local_me isolation', () {
    test('retries 412 CAS conflict in pushOperations and preserves concurrent remote ops', () async {
      final group = await coordinator.createGroup(
        name: 'CAS Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const [],
      );
      final folderId = group.driveFolderId!;
      await coordinator.syncAll(); // clears group creation outbox

      await coordinator.recordExpense(
        groupId: group.id,
        title: 'Local Lunch',
        amountMinor: 1000,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 1000)],
        splits: const [ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000)],
        authorId: alice.id,
      );

      // Inject a concurrent write by another Alice device right before first CAS write.
      var injected = false;
      fakeSync.onBeforeCasWrite = (containerId, fileId, attempt) {
        if (!injected && attempt == 0) {
          injected = true;
          final existingOps = fakeSync.readOpsFromFile(containerId, fileId);
          final concurrentExp = const Expense(
            id: 'e-other-device',
            groupId: 'placeholder',
            title: 'Other Device Snack',
            amountMinor: 600,
            currency: 'USD',
            category: 'Food & Drink',
            expenseDateMillis: 3000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 600)],
            splits: [ExpenseSplit(userId: 'alice@example.com', owedMinor: 600)],
            updatedBy: 'alice@example.com',
            hlcTimestamp: '0001733097700000-0001-alice@example.com',
          ).copyWith(groupId: group.id);
          fakeSync.addRemoteOpsFile(
            containerId: containerId,
            authorEmail: alice.id,
            fileId: fileId,
            operations: [
              ...existingOps,
              SyncOperation(
                schemaVersion: 2,
                opId: 'op-other-device',
                groupId: group.id,
                authorId: alice.id,
                hlcTimestamp: concurrentExp.hlcTimestamp,
                type: SyncOpType.upsertExpense,
                payload: concurrentExp.toJson(),
              ),
            ],
          );
        }
      };

      final report = await coordinator.syncAll();
      expect(report.uploadedOps, 1);
      expect(injected, isTrue);
      expect(await localDb.getPendingOutbox(groupId: group.id), isEmpty);

      // Both the concurrent op and the new local op exist in Alice's remote file.
      final aliceFileId = await fakeSync.ensureMemberOpFile(
        remoteContainerId: folderId,
        groupId: group.id,
        memberEmail: alice.id,
      );
      final remoteOpIds = fakeSync
          .readOpsFromFile(folderId, aliceFileId)
          .map((o) => o.opId)
          .toSet();
      expect(remoteOpIds, contains('op-other-device'));
      expect(remoteOpIds.length, greaterThanOrEqualTo(3));

      // Permanent CAS failure leaves outbox intact so no local data is lost.
      await coordinator.recordExpense(
        groupId: group.id,
        title: 'Retry Later',
        amountMinor: 500,
        currency: 'USD',
        category: 'General',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 500)],
        splits: const [ExpenseSplit(userId: 'alice@example.com', owedMinor: 500)],
        authorId: alice.id,
      );
      fakeSync.onBeforeCasWrite = null;
      fakeSync.forcePermanentCasFailure = true;
      await expectLater(
        coordinator.syncAll(),
        throwsA(isA<RemoteRevisionConflictException>()),
      );
      expect((await localDb.getPendingOutbox(groupId: group.id)).length, 1);
    });

    test('reconciles offline-invited members on syncAll() and enforces direct-ledger canonical owner rule', () async {
      // Simulate offline creation + offline invite (signed out temporarily).
      fakeSync.setUser(null);
      final group = await coordinator.createGroup(
        name: 'Offline Invite Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const [],
      );
      await coordinator.inviteMember(
        group: group,
        email: 'CAROL@EXAMPLE.COM',
        authorId: alice.id,
      );
      expect(fakeSync.invitedEmails, isEmpty);

      // Also create a direct ledger where Bob ('bob@example.com') is memberIds.first
      // vs Charlie ('charlie@example.com') where Alice is memberIds.first.
      // Alice < Charlie -> Alice creates folder; Alice > Aaron -> Alice does NOT create folder.
      final aliceAndAaron = await coordinator.createDirectFriendLedger(
        creatorId: alice.id,
        friendEmail: 'aaron@example.com',
        friendDisplayName: 'Aaron',
      );
      expect(aliceAndAaron.isDirect, isTrue);
      expect(aliceAndAaron.driveFolderId, isNull);

      fakeSync.setUser(alice);
      await coordinator.syncAll();

      // Carol was offline-invited -> reconciled on syncAll().
      expect(
        fakeSync.invitedEmails.any((e) => e.email == 'carol@example.com'),
        isTrue,
      );
      expect(
        fakeSync.ensuredMemberFiles.any((e) => e.email == 'carol@example.com'),
        isTrue,
      );

      // Alice is NOT memberIds.first for (aaron, alice), so ensureGroupContainer was skipped.
      expect(fakeSync.ensuredGroupIds.contains(aliceAndAaron.id), isFalse);
      expect(fakeSync.ensuredGroupIds.contains(group.id), isTrue);
    });

    test('skips unmerged local_me groups and outbox ops during syncAll()', () async {
      // Create offline group & expense as 'local_me'.
      fakeSync.setUser(null);
      final localGroup = await coordinator.createGroup(
        name: 'Offline Personal',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: LocalDatabase.localFallbackUserId,
        memberIds: const ['bob@example.com'],
      );
      await coordinator.recordExpense(
        groupId: localGroup.id,
        title: 'Offline Pizza',
        amountMinor: 1800,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [
          ExpensePayer(userId: LocalDatabase.localFallbackUserId, paidMinor: 1800),
        ],
        splits: const [
          ExpenseSplit(userId: LocalDatabase.localFallbackUserId, owedMinor: 900),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 900),
        ],
        authorId: LocalDatabase.localFallbackUserId,
      );

      // Sign in as Alice without migrating 'local_me', and create one Alice group.
      fakeSync.setUser(alice);
      final aliceGroup = await coordinator.createGroup(
        name: 'Alice Cloud Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const [],
      );

      final report = await coordinator.syncAll();
      expect(report.uploadedOps, 1);
      expect(fakeSync.ensuredGroupIds, [aliceGroup.id]);
      expect(fakeSync.ensuredGroupIds.contains(localGroup.id), isFalse);

      // 'local_me' outbox remains untouched locally until migrated.
      final localOutbox = await localDb.getPendingOutbox(groupId: localGroup.id);
      expect(localOutbox.length, 2);
      expect(
        fakeSync.pushedBatches.expand((b) => b).any(
              (op) => op.authorId == LocalDatabase.localFallbackUserId,
            ),
        isFalse,
      );
    });
  });

  group('Tombstones & malformed remote op rejection', () {
    test('deleteExpense and deleteSettlement emit tombstones and converge via LWW', () async {
      final group = await coordinator.createGroup(
        name: 'Tombstone Group',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      final folderId = group.driveFolderId!;

      final exp = await coordinator.recordExpense(
        groupId: group.id,
        title: 'Water Bill',
        amountMinor: 2000,
        currency: 'USD',
        category: 'Utilities',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 2000)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
        ],
        authorId: alice.id,
      );
      final stl = await coordinator.recordSettlement(
        groupId: group.id,
        fromUserId: 'bob@example.com',
        toUserId: 'alice@example.com',
        amountMinor: 1000,
        currency: 'USD',
        authorId: alice.id,
      );
      await coordinator.syncAll();

      // Remote Bob soft-deletes exp with a newer HLC, and Alice soft-deletes stl locally.
      final futureHlc = HlcTimestamp(
        wallMillis: DateTime.now().toUtc().millisecondsSinceEpoch + 60000,
        logical: 1,
        nodeId: 'bob@example.com',
      ).toString();
      final deletedRemoteExp = exp.copyWith(
        isDeleted: true,
        updatedBy: 'bob@example.com',
        hlcTimestamp: futureHlc,
      );
      fakeSync.addRemoteOpsFile(
        containerId: folderId,
        authorEmail: 'bob@example.com',
        operations: [
          SyncOperation(
            schemaVersion: 2,
            opId: 'op-bob-del-exp',
            groupId: group.id,
            authorId: 'bob@example.com',
            hlcTimestamp: futureHlc,
            type: SyncOpType.deleteExpense,
            payload: deletedRemoteExp.toJson(),
          ),
        ],
      );

      final deletedLocalStl = await coordinator.deleteSettlement(
        settlement: stl,
        authorId: alice.id,
      );
      expect(deletedLocalStl.isDeleted, isTrue);

      final outbox = await localDb.getPendingOutbox(groupId: group.id);
      expect(outbox.single.type, SyncOpType.deleteSettlement);

      final report = await coordinator.syncAll();
      expect(report.uploadedOps, 1);
      expect(report.downloadedOps, 1);

      final storedExp = (await localDb.getExpenses(groupId: group.id)).single;
      final storedStl = (await localDb.getSettlements(groupId: group.id)).single;
      expect(storedExp.isDeleted, isTrue);
      expect(storedStl.isDeleted, isTrue);
    });

    test('rejects all malformed remote operations without corrupting SQLite', () async {
      final group = await coordinator.createGroup(
        name: 'Validation Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      final folderId = group.driveFolderId!;
      await coordinator.syncAll();

      const validHlc = '0001733097600000-0001-bob@example.com';
      final validExp = Expense(
        id: 'valid-template',
        groupId: group.id,
        title: 'Dinner',
        amountMinor: 2000,
        currency: 'USD',
        category: 'Food & Drink',
        expenseDateMillis: 1000,
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'bob@example.com', paidMinor: 2000)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
        ],
        updatedBy: 'bob@example.com',
        hlcTimestamp: validHlc,
      );
      final validStl = Settlement(
        id: 'valid-stl',
        groupId: group.id,
        fromUserId: 'bob@example.com',
        toUserId: 'alice@example.com',
        amountMinor: 1000,
        currency: 'USD',
        settledAtMillis: 1000,
        updatedBy: 'bob@example.com',
        hlcTimestamp: validHlc,
      );

      final badOps = <SyncOperation>[
        // 1. Unknown schemaVersion
        SyncOperation(
          schemaVersion: 99,
          opId: 'bad-schema',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertExpense,
          payload: validExp.copyWith(id: 'e-bad-schema').toJson(),
        ),
        // 2. Invalid HLC timestamp
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-hlc',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: 'invalid-hlc',
          type: SyncOpType.upsertExpense,
          payload: validExp.copyWith(id: 'e-bad-hlc').toJson(),
        ),
        // 3. Mismatched groupId
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-group-mismatch',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertExpense,
          payload: validExp
              .copyWith(id: 'e-bad-group', groupId: 'other-group')
              .toJson(),
        ),
        // 4. Non-positive amountMinor
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-amount',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertExpense,
          payload: validExp.copyWith(id: 'e-bad-amt', amountMinor: 0).toJson(),
        ),
        // 5. sum(payers) != amountMinor
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-payers-sum',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertExpense,
          payload: validExp.copyWith(
            id: 'e-bad-payers',
            payers: const [
              ExpensePayer(userId: 'bob@example.com', paidMinor: 1500),
            ],
          ).toJson(),
        ),
        // 6. sum(splits) != amountMinor
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-splits-sum',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertExpense,
          payload: validExp.copyWith(
            id: 'e-bad-splits',
            splits: const [
              ExpenseSplit(userId: 'alice@example.com', owedMinor: 900),
              ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
            ],
          ).toJson(),
        ),
        // 7. Settlement fromUserId == toUserId
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-self-settlement',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.upsertSettlement,
          payload: validStl
              .copyWith(
                id: 's-bad-self',
                fromUserId: 'bob@example.com',
                toUserId: 'bob@example.com',
              )
              .toJson(),
        ),
        // 8. deleteExpense with isDeleted == false
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-delete-expense',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.deleteExpense,
          payload: validExp
              .copyWith(id: 'e-bad-del', isDeleted: false)
              .toJson(),
        ),
        // 9. deleteSettlement with isDeleted == false
        SyncOperation(
          schemaVersion: 2,
          opId: 'bad-delete-settlement',
          groupId: group.id,
          authorId: 'bob@example.com',
          hlcTimestamp: validHlc,
          type: SyncOpType.deleteSettlement,
          payload: validStl
              .copyWith(id: 's-bad-del', isDeleted: false)
              .toJson(),
        ),
      ];

      fakeSync.addRemoteOpsFile(
        containerId: folderId,
        authorEmail: 'bob@example.com',
        operations: badOps,
      );

      final report = await coordinator.syncAll();
      expect(report.downloadedOps, 0);
      expect(await localDb.getExpenses(groupId: group.id), isEmpty);
      expect(await localDb.getSettlements(groupId: group.id), isEmpty);
      for (final op in badOps) {
        expect(await localDb.hasAppliedOp(op.opId), isFalse);
      }
    });
  });

  group('Phase 1 MVP offline airplane-mode soak', () {
    test(
      'creates >25 groups (26) and >60 expenses (65) offline without limits, conserves balances, and migrates + syncs cleanly',
      () async {
        fakeSync.setUser(null);

        const currencies = ['USD', 'EUR', 'GBP', 'INR', 'JPY'];
        final createdGroups = <ExpenseGroup>[];

        for (var g = 0; g < 26; g++) {
          final group = await coordinator.createGroup(
            name: 'Soak Group ${g + 1}',
            category: GroupCategory.values[g % GroupCategory.values.length],
            currency: currencies[g % currencies.length],
            creatorId: LocalDatabase.localFallbackUserId,
            memberIds: const ['bob@example.com', 'charlie@example.com'],
          );
          expect(group.driveFolderId, isNull);
          createdGroups.add(group);
        }

        for (var i = 0; i < 65; i++) {
          final targetGroup = createdGroups[i % createdGroups.length];
          final amountMinor = 1000 + (i * 37);
          final splits = SplitCalculator.splitEqual(
            totalMinor: amountMinor,
            participantIds: const [
              LocalDatabase.localFallbackUserId,
              'bob@example.com',
              'charlie@example.com',
            ],
          );

          await coordinator.recordExpense(
            groupId: targetGroup.id,
            title: 'Offline Expense ${i + 1}',
            amountMinor: amountMinor,
            currency: targetGroup.defaultCurrency,
            category: 'General',
            splitMode: SplitMode.equal,
            payers: [
              ExpensePayer(
                userId: LocalDatabase.localFallbackUserId,
                paidMinor: amountMinor,
              ),
            ],
            splits: splits,
            authorId: LocalDatabase.localFallbackUserId,
          );
        }

        final storedGroups = await localDb.getGroups();
        final storedExpenses = await localDb.getExpenses();
        final pendingOutbox = await localDb.getPendingOutbox();

        expect(storedGroups.length, 26);
        expect(storedExpenses.length, 65);
        expect(pendingOutbox.length, 91); // 26 groups + 65 expenses

        // Balance conservation across all currencies.
        final preNetBalances = DebtSimplifier.computeNetBalances(
          expenses: storedExpenses,
          settlements: const [],
        );
        expect(preNetBalances.keys.toSet(), currencies.toSet());
        for (final entry in preNetBalances.entries) {
          final zeroSum = entry.value.values.fold<int>(0, (sum, v) => sum + v);
          expect(
            zeroSum,
            0,
            reason: 'Net balance sum must be 0 for ${entry.key}',
          );
        }

        // Sign in without migrating first: 'local_me' isolation blocks upload.
        fakeSync.setUser(alice);
        final deferredReport = await coordinator.syncAll();
        expect(deferredReport.uploadedOps, 0);
        expect((await localDb.getPendingOutbox()).length, 91);
        expect(fakeSync.ensuredGroupIds, isEmpty);

        // Migrate 'local_me' -> alice, then sync all 91 ops cleanly.
        await coordinator.migrateLocalIdentity(alice);
        expect((await localDb.countLocalMeRecords()).hasAny, isFalse);

        final syncReport = await coordinator.syncAll();
        expect(syncReport.uploadedOps, 91);
        expect(await localDb.getPendingOutbox(), isEmpty);
        expect(fakeSync.ensuredGroupIds.length, 26);

        final postGroups = await localDb.getGroups();
        final postExpenses = await localDb.getExpenses();
        expect(postGroups.length, 26);
        expect(postExpenses.length, 65);
        expect(
          postGroups.every((g) => g.driveFolderId != null && g.driveFolderId!.isNotEmpty),
          isTrue,
        );

        final postNetBalances = DebtSimplifier.computeNetBalances(
          expenses: postExpenses,
          settlements: const [],
        );
        for (final currency in currencies) {
          expect(
            postNetBalances[currency]![alice.id],
            preNetBalances[currency]![LocalDatabase.localFallbackUserId],
          );
          expect(
            postNetBalances[currency]!['bob@example.com'],
            preNetBalances[currency]!['bob@example.com'],
          );
          expect(
            postNetBalances[currency]!['charlie@example.com'],
            preNetBalances[currency]!['charlie@example.com'],
          );
        }
      },
    );
  });

  group('Phase 2 SyncOperation schemaVersion 1 & 2 codec', () {
    test('emits schemaVersion 1 for Phase 1 expenses and schemaVersion 2 for Phase 2 expenses', () async {
      final group = await coordinator.createGroup(
        name: 'Euro Trip',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      await coordinator.syncAll();

      final v1Exp = await coordinator.recordExpense(
        groupId: group.id,
        title: 'Water',
        amountMinor: 200,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 200)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 100),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 100),
        ],
        authorId: alice.id,
      );

      final v2Exp = await coordinator.recordExpense(
        groupId: group.id,
        title: 'Museum',
        amountMinor: 2000,
        currency: 'EUR',
        category: 'Entertainment',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 2000)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
        ],
        authorId: alice.id,
        fxBaseCurrency: 'eur',
        fxQuoteCurrency: 'usd',
        fxRateMicros: 1085000,
        fxRateDate: '2026-12-03',
        receiptLocalId: 'rcpt-museum',
        itemizedPayload: const ItemizedReceiptPayload(
          items: [
            ItemizedReceiptLine(
              id: 'ticket-1',
              name: 'Entry',
              amountMinor: 2000,
              assignedMemberIds: ['alice@example.com', 'bob@example.com'],
            ),
          ],
        ),
        recurringRuleId: 'rule-museum',
      );

      final outbox = await localDb.getPendingOutbox(groupId: group.id);
      expect(outbox.length, 2);
      final op1 = outbox.firstWhere((o) => o.payload['id'] == v1Exp.id);
      final op2 = outbox.firstWhere((o) => o.payload['id'] == v2Exp.id);
      expect(op1.schemaVersion, 1);
      expect(op2.schemaVersion, 2);
      expect(v2Exp.fxBaseCurrency, 'EUR');
      expect(v2Exp.fxQuoteCurrency, 'USD');

      // Remote pulls both legacy schemaVersion: 1 (omitting Phase 2 keys) and
      // schemaVersion: 2 ops cleanly, while rejecting invalid fxRateMicros <= 0.
      const legacyHlc = '0001733097600000-0001-bob@example.com';
      const v2Hlc = '0001733097600000-0002-bob@example.com';
      const badFxHlc = '0001733097600000-0003-bob@example.com';
      fakeSync.addRemoteOpsFile(
        containerId: group.driveFolderId!,
        authorEmail: 'bob@example.com',
        operations: [
          SyncOperation(
            schemaVersion: 1,
            opId: 'op-remote-v1',
            groupId: group.id,
            authorId: 'bob@example.com',
            hlcTimestamp: legacyHlc,
            type: SyncOpType.upsertExpense,
            payload: {
              'id': 'exp-remote-v1',
              'groupId': group.id,
              'title': 'Legacy Espresso',
              'amountMinor': 400,
              'currency': 'USD',
              'category': 'Food & Drink',
              'expenseDateMillis': 1000,
              'splitMode': 'equal',
              'payers': [
                {'userId': 'bob@example.com', 'paidMinor': 400},
              ],
              'splits': [
                {'userId': 'alice@example.com', 'owedMinor': 200},
                {'userId': 'bob@example.com', 'owedMinor': 200},
              ],
              'updatedBy': 'bob@example.com',
              'hlcTimestamp': legacyHlc,
              'isDeleted': false,
            },
          ),
          SyncOperation(
            schemaVersion: 2,
            opId: 'op-remote-v2',
            groupId: group.id,
            authorId: 'bob@example.com',
            hlcTimestamp: v2Hlc,
            type: SyncOpType.upsertExpense,
            payload: const Expense(
              id: 'exp-remote-v2',
              groupId: 'placeholder',
              title: 'Gelato',
              amountMinor: 1000,
              currency: 'EUR',
              category: 'Food & Drink',
              expenseDateMillis: 2000,
              splitMode: SplitMode.equal,
              payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 1000)],
              splits: [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 500),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 500),
              ],
              updatedBy: 'bob@example.com',
              hlcTimestamp: v2Hlc,
              fxBaseCurrency: 'EUR',
              fxQuoteCurrency: 'USD',
              fxRateMicros: 1085000,
              fxRateDate: '2026-12-03',
              receiptLocalId: 'rcpt-gelato',
            ).copyWith(groupId: group.id).toJson(),
          ),
          SyncOperation(
            schemaVersion: 2,
            opId: 'op-bad-fx',
            groupId: group.id,
            authorId: 'bob@example.com',
            hlcTimestamp: badFxHlc,
            type: SyncOpType.upsertExpense,
            payload: const Expense(
              id: 'exp-bad-fx',
              groupId: 'placeholder',
              title: 'Bad FX',
              amountMinor: 1000,
              currency: 'EUR',
              category: 'Food & Drink',
              expenseDateMillis: 3000,
              splitMode: SplitMode.equal,
              payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 1000)],
              splits: [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
              ],
              updatedBy: 'bob@example.com',
              hlcTimestamp: badFxHlc,
              fxRateMicros: 0,
            ).copyWith(groupId: group.id).toJson(),
          ),
        ],
      );

      final report = await coordinator.syncAll();
      expect(report.downloadedOps, 2);

      final stored = await localDb.getExpenses(groupId: group.id);
      final remoteV1 = stored.firstWhere((e) => e.id == 'exp-remote-v1');
      expect(remoteV1.fxBaseCurrency, isNull);
      expect(remoteV1.itemizedPayload, isNull);

      final remoteV2 = stored.firstWhere((e) => e.id == 'exp-remote-v2');
      expect(remoteV2.fxBaseCurrency, 'EUR');
      expect(remoteV2.fxQuoteCurrency, 'USD');
      expect(remoteV2.fxRateMicros, 1085000);
      expect(remoteV2.receiptLocalId, 'rcpt-gelato');

      expect(stored.any((e) => e.id == 'exp-bad-fx'), isFalse);
      expect(await localDb.hasAppliedOp('op-bad-fx'), isFalse);
    });

    test('handles omitted schemaVersion (v1), v2 itemized/FX ops, and skips unsupported schemaVersion without aborting batch', () async {
      final group = await coordinator.createGroup(
        name: 'Mixed Schema Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      await coordinator.syncAll();

      // Verify SyncOperation.fromJson defaults omitted schemaVersion to 1.
      final legacyJsonOp = SyncOperation.fromJson({
        'opId': 'op-omitted-ver',
        'groupId': group.id,
        'authorId': 'bob@example.com',
        'hlcTimestamp': '0001733097600000-0001-bob@example.com',
        'type': 'upsertExpense',
        'payload': {
          'id': 'exp-omitted-ver',
          'groupId': group.id,
          'title': 'Bus Ticket',
          'amountMinor': 300,
          'currency': 'USD',
          'category': 'Travel',
          'expenseDateMillis': 1000,
          'splitMode': 'equal',
          'payers': [
            {'userId': 'bob@example.com', 'paidMinor': 300},
          ],
          'splits': [
            {'userId': 'alice@example.com', 'owedMinor': 150},
            {'userId': 'bob@example.com', 'owedMinor': 150},
          ],
          'updatedBy': 'bob@example.com',
          'hlcTimestamp': '0001733097600000-0001-bob@example.com',
          'isDeleted': false,
        },
      });
      expect(legacyJsonOp.schemaVersion, 1);

      const v2Hlc = '0001733097600000-0002-bob@example.com';
      const futureHlc = '0001733097600000-0003-bob@example.com';
      final v2Op = SyncOperation(
        schemaVersion: 2,
        opId: 'op-v2-full',
        groupId: group.id,
        authorId: 'bob@example.com',
        hlcTimestamp: v2Hlc,
        type: SyncOpType.upsertExpense,
        payload: Expense(
          id: 'exp-v2-full',
          groupId: group.id,
          title: 'Tokyo Ramen',
          amountMinor: 2400,
          currency: 'JPY',
          category: 'Food & Drink',
          expenseDateMillis: 2000,
          splitMode: SplitMode.exact,
          payers: const [
            ExpensePayer(userId: 'bob@example.com', paidMinor: 2400),
          ],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 1200),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 1200),
          ],
          updatedBy: 'bob@example.com',
          hlcTimestamp: v2Hlc,
          fxBaseCurrency: 'JPY',
          fxQuoteCurrency: 'USD',
          fxRateMicros: 6667,
          fxRateDate: '2026-12-04',
          itemizedPayload: const ItemizedReceiptPayload(
            items: [
              ItemizedReceiptLine(
                id: 'i-1',
                name: 'Ramen',
                amountMinor: 2000,
                assignedMemberIds: ['alice@example.com', 'bob@example.com'],
              ),
            ],
            taxMinor: 200,
            tipMinor: 200,
          ),
        ).toJson(),
      );

      final unsupportedOp = SyncOperation(
        schemaVersion: 99,
        opId: 'op-future-v99',
        groupId: group.id,
        authorId: 'bob@example.com',
        hlcTimestamp: futureHlc,
        type: SyncOpType.upsertExpense,
        payload: {
          'id': 'exp-future-v99',
          'groupId': group.id,
          'title': 'Future Expense',
          'amountMinor': 500,
          'currency': 'USD',
          'category': 'General',
          'expenseDateMillis': 3000,
          'splitMode': 'equal',
          'payers': [
            {'userId': 'bob@example.com', 'paidMinor': 500},
          ],
          'splits': [
            {'userId': 'alice@example.com', 'owedMinor': 500},
          ],
          'updatedBy': 'bob@example.com',
          'hlcTimestamp': futureHlc,
        },
      );

      fakeSync.addRemoteOpsFile(
        containerId: group.driveFolderId!,
        authorEmail: 'bob@example.com',
        operations: [legacyJsonOp, v2Op, unsupportedOp],
      );

      final report = await coordinator.syncAll();
      expect(report.downloadedOps, 2);

      final stored = await localDb.getExpenses(groupId: group.id);
      expect(stored.any((e) => e.id == 'exp-omitted-ver'), isTrue);
      final v2Loaded = stored.firstWhere((e) => e.id == 'exp-v2-full');
      expect(v2Loaded.itemizedPayload?.items.single.name, 'Ramen');
      expect(v2Loaded.fxRateMicros, 6667);
      expect(stored.any((e) => e.id == 'exp-future-v99'), isFalse);
      expect(await localDb.hasAppliedOp('op-future-v99'), isFalse);
    });
  });

  group('ReceiptService compression & offline receipt upload queue lifecycle', () {
    test('ReceiptService steps down compression quality/dimension until <= 512000 bytes and persists to cache dir', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_rcpt_svc_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final sourceFile = File(p.join(tempDir.path, 'source_photo.jpg'));
      await sourceFile.writeAsBytes(List<int>.filled(64, 0xAB), flush: true);

      final cacheDir = Directory(p.join(tempDir.path, 'cache'));
      final attempts = <({int minWidth, int minHeight, int quality, bool auto})>[];

      final service = ReceiptService(
        cacheDirectory: cacheDir,
        compressor: (
          sourcePath, {
          required minWidth,
          required minHeight,
          required quality,
          required autoCorrectionAngle,
        }) async {
          attempts.add((
            minWidth: minWidth,
            minHeight: minHeight,
            quality: quality,
            auto: autoCorrectionAngle,
          ));
          // High-quality steps exceed 500 KB (512000 bytes); step 3 fits.
          if (quality >= 65) {
            return Uint8List(600 * 1024);
          }
          return Uint8List(320 * 1024);
        },
      );

      final stored = await service.prepareAndCacheReceipt(
        sourceFile.path,
        receiptLocalId: 'rcpt-step-1',
      );

      expect(attempts.length, 3);
      expect(attempts[0].quality, 80);
      expect(attempts[1].quality, 65);
      expect(attempts[2].quality, 50);
      expect(attempts.every((a) => a.auto), isTrue);

      expect(stored.receiptLocalId, 'rcpt-step-1');
      expect(stored.sizeBytes, 320 * 1024);
      expect(stored.sizeBytes, lessThanOrEqualTo(512000));
      expect(p.dirname(stored.localPath), cacheDir.path);
      expect(p.basename(stored.localPath), 'rcpt-step-1.jpg');
      expect(await File(stored.localPath).exists(), isTrue);
      expect(
        await service.getCachedReceiptPath('rcpt-step-1'),
        stored.localPath,
      );
      expect((await service.readReceiptBytes('rcpt-step-1'))?.length, 320 * 1024);

      // Throws StateError when every compression ladder step still exceeds 500 KB.
      final alwaysOversized = ReceiptService(
        cacheDirectory: cacheDir,
        compressor: (
          _, {
          required minWidth,
          required minHeight,
          required quality,
          required autoCorrectionAngle,
        }) async =>
            Uint8List(550 * 1024),
      );
      await expectLater(
        alwaysOversized.prepareAndCacheReceipt(sourceFile.path),
        throwsStateError,
      );
    });

    test('offline attach queues pending upload -> syncAll uploads receipt + updates Expense + pushes v2 op -> peer downloads & caches', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_rcpt_sync_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final sourceFile = File(p.join(tempDir.path, 'dinner_raw.jpg'));
      await sourceFile.writeAsBytes([1, 2, 3, 4], flush: true);

      final compressedJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final aliceReceiptService = ReceiptService(
        cacheDirectory: Directory(p.join(tempDir.path, 'alice_cache')),
        compressor: (
          _, {
          required minWidth,
          required minHeight,
          required quality,
          required autoCorrectionAngle,
        }) async =>
            compressedJpeg,
      );
      final aliceCoordinator = LedgerCoordinator(
        localDb: localDb,
        syncRepo: fakeSync,
        receiptService: aliceReceiptService,
      );

      final group = await aliceCoordinator.createGroup(
        name: 'Receipt Sync Trip',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      await aliceCoordinator.syncAll();

      // Simulate going offline while attaching a receipt and recording expense.
      fakeSync.setUser(null);
      final storedReceipt =
          await aliceCoordinator.attachReceiptToCache(sourceFile.path);
      final recorded = await aliceCoordinator.recordExpense(
        groupId: group.id,
        title: 'Bistro Receipt',
        amountMinor: 4000,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 4000)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 2000),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 2000),
        ],
        authorId: alice.id,
        receiptLocalId: storedReceipt.receiptLocalId,
        receiptLocalPath: storedReceipt.localPath,
      );

      expect(recorded.receiptLocalId, storedReceipt.receiptLocalId);
      expect(recorded.receiptDriveFileId, isNull);

      final pendingQueue = await localDb.getPendingReceiptUploads();
      expect(pendingQueue.length, 1);
      expect(pendingQueue.single.receiptId, storedReceipt.receiptLocalId);
      expect(pendingQueue.single.expenseId, recorded.id);
      expect(pendingQueue.single.status, 'pending');
      expect(pendingQueue.single.retryCount, 0);

      // Come back online and sync: uploads main expense op + uploads receipt + pushes updated v2 op.
      fakeSync.setUser(alice);
      final aliceReport = await aliceCoordinator.syncAll();
      expect(aliceReport.uploadedOps, 2);
      expect(fakeSync.uploadedReceipts.length, 1);
      expect(
        fakeSync.uploadedReceipts.single.receiptId,
        storedReceipt.receiptLocalId,
      );
      expect(
        fakeSync.receiptBytesByFileId['receipt-file-${storedReceipt.receiptLocalId}'],
        compressedJpeg,
      );

      expect(await localDb.getPendingReceiptUploads(), isEmpty);
      final uploadedRecord =
          await localDb.getReceiptUploadRecord(storedReceipt.receiptLocalId);
      expect(uploadedRecord?.status, 'uploaded');
      expect(
        uploadedRecord?.driveFileId,
        'receipt-file-${storedReceipt.receiptLocalId}',
      );

      final aliceUpdatedExpense =
          (await localDb.getExpenses(groupId: group.id)).single;
      expect(
        aliceUpdatedExpense.receiptDriveFileId,
        'receipt-file-${storedReceipt.receiptLocalId}',
      );
      expect(await localDb.getPendingOutbox(), isEmpty);

      final lastPushedOp = fakeSync.pushedBatches.last.single;
      expect(lastPushedOp.schemaVersion, 2);
      expect(lastPushedOp.type, SyncOpType.upsertExpense);
      expect(
        lastPushedOp.payload['receiptDriveFileId'],
        'receipt-file-${storedReceipt.receiptLocalId}',
      );

      // Peer Bob syncs from shared Drive folder and downloads receipt on demand.
      final bobOpened = await _openInMemoryDb();
      addTearDown(() async => bobOpened.rawDb.close());
      const bob = AppUser(
        id: 'bob@example.com',
        email: 'bob@example.com',
        displayName: 'Bob',
      );
      final bobReceiptService = ReceiptService(
        cacheDirectory: Directory(p.join(tempDir.path, 'bob_cache')),
      );
      final bobCoordinator = LedgerCoordinator(
        localDb: bobOpened.localDb,
        syncRepo: fakeSync,
        receiptService: bobReceiptService,
      );

      fakeSync.setUser(bob);
      fakeSync.sharedContainerIds.add(group.driveFolderId!);
      final bobReport = await bobCoordinator.syncAll();
      expect(bobReport.downloadedOps, greaterThanOrEqualTo(2));

      final bobExpense =
          (await bobOpened.localDb.getExpenses(groupId: group.id)).single;
      expect(
        bobExpense.receiptDriveFileId,
        'receipt-file-${storedReceipt.receiptLocalId}',
      );
      expect(
        await bobReceiptService.getCachedReceiptPath(storedReceipt.receiptLocalId),
        isNull,
      );

      final downloadedPath =
          await bobCoordinator.ensureReceiptDownloaded(bobExpense);
      expect(downloadedPath, isNotNull);
      expect(await File(downloadedPath!).readAsBytes(), compressedJpeg);
      expect(fakeSync.downloadedReceiptFileIds.length, 1);

      // Second view hits local cache without another Drive download.
      final cachedAgainPath =
          await bobCoordinator.ensureReceiptDownloaded(bobExpense);
      expect(cachedAgainPath, downloadedPath);
      expect(fakeSync.downloadedReceiptFileIds.length, 1);
    });

    test('failed receipt upload increments retryCount and marks failed without failing main op sync', () async {
      final tempDir = Directory.systemTemp.createTempSync('fairledger_rcpt_fail_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final sourceFile = File(p.join(tempDir.path, 'ticket.jpg'));
      await sourceFile.writeAsBytes([10, 20, 30], flush: true);

      final receiptService = ReceiptService(
        cacheDirectory: Directory(p.join(tempDir.path, 'cache')),
        compressor: (
          _, {
          required minWidth,
          required minHeight,
          required quality,
          required autoCorrectionAngle,
        }) async =>
            Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
      );
      final failTestCoordinator = LedgerCoordinator(
        localDb: localDb,
        syncRepo: fakeSync,
        receiptService: receiptService,
      );

      final group = await failTestCoordinator.createGroup(
        name: 'Retry Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: const ['bob@example.com'],
      );
      await failTestCoordinator.syncAll();

      final stored =
          await failTestCoordinator.attachReceiptToCache(sourceFile.path);
      final expWithReceipt = await failTestCoordinator.recordExpense(
        groupId: group.id,
        title: 'Train With Receipt',
        amountMinor: 1200,
        currency: 'USD',
        category: 'Travel',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 1200)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 600),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 600),
        ],
        authorId: alice.id,
        receiptLocalId: stored.receiptLocalId,
        receiptLocalPath: stored.localPath,
      );
      await failTestCoordinator.recordExpense(
        groupId: group.id,
        title: 'Coffee Without Receipt',
        amountMinor: 400,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 400)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 200),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 200),
        ],
        authorId: alice.id,
      );

      fakeSync.failReceiptUpload = true;
      final report = await failTestCoordinator.syncAll();

      // Main ops still uploaded and cleared from sync_outbox despite receipt upload error.
      expect(report.uploadedOps, 2);
      expect(await localDb.getPendingOutbox(), isEmpty);

      final queueRecord =
          await localDb.getReceiptUploadRecord(stored.receiptLocalId);
      expect(queueRecord, isNotNull);
      expect(queueRecord!.status, 'failed');
      expect(queueRecord.retryCount, 1);
      expect(queueRecord.driveFileId, isNull);

      final savedExp = (await localDb.getExpenses(groupId: group.id))
          .firstWhere((e) => e.id == expWithReceipt.id);
      expect(savedExp.receiptDriveFileId, isNull);
    });
  });
}
