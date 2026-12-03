import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/ledger_coordinator.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/domain/debt_simplifier.dart';
import 'package:fairledger/domain/hlc.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/domain/split_calculator.dart';
import 'package:flutter_test/flutter_test.dart';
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

    for (final file in folder.values) {
      final cursor = knownCursors[file.fileId];
      if (cursor != null &&
          cursor.headRevisionId == file.revisionId &&
          cursor.md5Checksum == file.md5Checksum &&
          cursor.compactionEpoch == file.compactionEpoch) {
        skippedByCursorCount++;
        continue;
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
    return 'receipt-file-$receiptId';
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

  setUp(() async {
    final opened = await _openInMemoryDb();
    rawDb = opened.rawDb;
    localDb = opened.localDb;
    fakeSync = FakeSyncRepository(user: alice);
    coordinator = LedgerCoordinator(localDb: localDb, syncRepo: fakeSync);
  });

  tearDown(() async {
    await rawDb.close();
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
}
