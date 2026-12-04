import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:fairledger/data/encrypted_sync_repository.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/key_vault_service.dart';
import 'package:fairledger/data/ledger_coordinator.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RemoteBlob {
  _RemoteBlob({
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

class _SharedCloudMock {
  int _revSeq = 0;
  int _fileSeq = 0;
  int _receiptSeq = 0;

  final Map<String, String> folderByGroupId = {};
  final Map<String, ExpenseGroup> groupsByFolder = {};
  final Map<String, Map<String, _RemoteBlob>> filesByFolder = {};
  final Map<String, Uint8List> receiptsByFileId = {};

  String nextRev() => 'rev-${++_revSeq}';
  String nextFileId(String key) => 'file-${++_fileSeq}-$key';
  String nextReceiptFileId() => 'rcpt-drive-${++_receiptSeq}';
}

class _InMemoryInnerSync implements SyncRepository {
  _InMemoryInnerSync(this.cloud, this._user);

  final _SharedCloudMock cloud;
  AppUser? _user;
  void Function(String containerId, String fileId, int attempt)?
      onBeforeWrite;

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
            : cloud.folderByGroupId
                .putIfAbsent(group.id, () => 'folder-${group.id}');
    cloud.folderByGroupId[group.id] = folderId;
    cloud.groupsByFolder[folderId] = group.copyWith(driveFolderId: folderId);
    cloud.filesByFolder.putIfAbsent(folderId, () => {});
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
    final folder = cloud.filesByFolder.putIfAbsent(remoteContainerId, () => {});
    for (final existing in folder.values) {
      if (existing.authorKey == authorKey) {
        return existing.fileId;
      }
    }
    final fileId = cloud.nextFileId(authorKey);
    folder[fileId] = _RemoteBlob(
      fileId: fileId,
      authorKey: authorKey,
      revisionId: cloud.nextRev(),
      bytes: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'schemaVersion': 2,
            'authorId': normalized,
            'compactionEpoch': 0,
            'operations': const <Map<String, dynamic>>[],
          }),
        ),
      ),
    );
    return fileId;
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    final g = cloud.groupsByFolder[remoteContainerId];
    return GoogleDriveSyncRepository.buildInviteUri(
      driveFolderId: remoteContainerId,
      groupId: g?.id,
      groupName: g?.name,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async =>
      cloud.filesByFolder.keys.toList();

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    final blob = cloud.filesByFolder[remoteContainerId]?[fileId];
    if (blob == null) return null;
    return RemoteMemberLog(
      fileId: blob.fileId,
      rawBytes: Uint8List.fromList(blob.bytes),
      headRevisionId: blob.revisionId,
      md5Checksum: blob.md5Checksum,
      compactionEpoch: blob.compactionEpoch,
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
    final folder = cloud.filesByFolder.putIfAbsent(remoteContainerId, () => {});
    final existing = folder[fileId];
    onBeforeWrite?.call(remoteContainerId, fileId, 0);
    if (expectedRevisionId != null &&
        existing != null &&
        existing.revisionId != expectedRevisionId) {
      throw RemoteRevisionConflictException(fileId);
    }
    final updated = _RemoteBlob(
      fileId: fileId,
      authorKey: existing?.authorKey ?? fileId,
      revisionId: cloud.nextRev(),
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
    final merged = <String, SyncOperation>{};
    if (existing != null && existing.rawBytes.isNotEmpty) {
      final decoded =
          jsonDecode(utf8.decode(existing.rawBytes)) as Map<String, dynamic>;
      for (final raw in decoded['operations'] as List<dynamic>? ?? const []) {
        final op = SyncOperation.fromJson(raw as Map<String, dynamic>);
        merged[op.opId] = op;
      }
    }
    for (final op in operations) {
      merged[op.opId] = op;
    }
    final sorted = merged.values.toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    await writeMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: fileId,
      rawBytes: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'schemaVersion': 2,
            'authorId': authorId,
            'compactionEpoch': 0,
            'operations': sorted.map((o) => o.toJson()).toList(),
          }),
        ),
      ),
      expectedRevisionId: existing?.headRevisionId,
    );
  }

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    final folder = cloud.filesByFolder[remoteContainerId] ?? const {};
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
      final ops = (decoded['operations'] as List<dynamic>? ?? const [])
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

    return SyncPullResult(
      operations: allOps,
      updatedCursors: updatedCursors,
      discoveredGroup: cloud.groupsByFolder[remoteContainerId],
      encryptedLogs: encryptedLogs,
    );
  }

  @override
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  }) async {
    final r = await pullOperationsIncremental(
      remoteContainerId: remoteContainerId,
      knownCursors: const {},
    );
    return r.operations;
  }

  @override
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) async {
    final parsed =
        GoogleDriveSyncRepository.parseInvitePayload(invitePayloadOrFolderId);
    return cloud.groupsByFolder[parsed.folderId];
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final id = cloud.nextReceiptFileId();
    cloud.receiptsByFileId[id] = Uint8List.fromList(jpegBytes);
    return id;
  }

  @override
  Future<Uint8List> downloadReceipt({required String remoteFileId}) async {
    final bytes = cloud.receiptsByFileId[remoteFileId];
    if (bytes == null) {
      throw StateError('Receipt not found: $remoteFileId');
    }
    return Uint8List.fromList(bytes);
  }
}

Future<({Database rawDb, LocalDatabase localDb})> _openV4InMemoryDb() async {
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
  const bob = AppUser(
    id: 'bob@example.com',
    email: 'bob@example.com',
    displayName: 'Bob',
  );

  late Database rawAliceDb;
  late LocalDatabase aliceDb;
  late InMemorySecureSecretStore aliceSecrets;
  late KeyVaultService aliceVault;

  late Database rawBobDb;
  late LocalDatabase bobDb;
  late InMemorySecureSecretStore bobSecrets;
  late KeyVaultService bobVault;

  late _SharedCloudMock cloud;
  late _InMemoryInnerSync aliceInner;
  late _InMemoryInnerSync bobInner;
  late EncryptedSyncRepository aliceEncSync;
  late EncryptedSyncRepository bobEncSync;

  setUp(() async {
    final a = await _openV4InMemoryDb();
    rawAliceDb = a.rawDb;
    aliceDb = a.localDb;
    aliceSecrets = InMemorySecureSecretStore();
    aliceVault = KeyVaultService(localDb: aliceDb, secretStore: aliceSecrets);

    final b = await _openV4InMemoryDb();
    rawBobDb = b.rawDb;
    bobDb = b.localDb;
    bobSecrets = InMemorySecureSecretStore();
    bobVault = KeyVaultService(localDb: bobDb, secretStore: bobSecrets);

    cloud = _SharedCloudMock();
    aliceInner = _InMemoryInnerSync(cloud, alice);
    bobInner = _InMemoryInnerSync(cloud, bob);
    aliceEncSync = EncryptedSyncRepository(
      inner: aliceInner,
      localDb: aliceDb,
      keyVault: aliceVault,
    );
    bobEncSync = EncryptedSyncRepository(
      inner: bobInner,
      localDb: bobDb,
      keyVault: bobVault,
    );
  });

  tearDown(() async {
    await rawAliceDb.close();
    await rawBobDb.close();
  });

  group('KeyVaultService & EncryptedSyncRepository', () {
    test('generates 256-bit key in SecureSecretStore only, builds/imports URI (with & without kid) and raw base64url', () async {
      final bundle = await aliceVault.generateAndEnableGroupKey('g-vault');
      expect(bundle.keyBytes.length, 32);
      expect(await aliceVault.isGroupE2eeEnabled('g-vault'), isTrue);

      final shareUri = aliceVault.buildShareUri(bundle);
      expect(shareUri, startsWith('fairledger://key?'));
      expect(shareUri, contains('g=g-vault'));
      expect(shareUri, contains('kid=${bundle.keyId}'));

      // SQLite group_keys contains metadata only, never the key bytes.
      final rows = await rawAliceDb.query('group_keys');
      expect(rows.single['group_id'], 'g-vault');
      expect(rows.single['key_id'], bundle.keyId);
      expect(jsonEncode(rows), isNot(contains(bundle.keyBase64Url)));

      // Bob imports URI with kid.
      final imported = await bobVault.importKeyUriOrRaw(payload: shareUri);
      expect(imported.groupId, 'g-vault');
      expect(imported.keyId, bundle.keyId);
      expect(imported.keyBytes, bundle.keyBytes);

      // URI without kid + unpadded base64url also imports cleanly.
      final unpadded = base64UrlEncode(bundle.keyBytes).replaceAll('=', '');
      final uriNoKid = 'fairledger://key?g=g-no-kid&k=$unpadded';
      final importedNoKid = await bobVault.importKeyUriOrRaw(payload: uriNoKid);
      expect(importedNoKid.groupId, 'g-no-kid');
      expect(importedNoKid.keyBytes, bundle.keyBytes);

      // Raw base64url import requires expectedGroupId.
      expect(
        () => bobVault.importKeyUriOrRaw(payload: unpadded),
        throwsFormatException,
      );
      final importedRaw = await bobVault.importKeyUriOrRaw(
        payload: unpadded,
        expectedGroupId: 'g-raw',
      );
      expect(importedRaw.groupId, 'g-raw');
      expect(importedRaw.keyBytes, bundle.keyBytes);

      // Wrong length rejected.
      expect(
        () => bobVault.importKeyUriOrRaw(
          payload: base64UrlEncode(const [1, 2, 3]),
          expectedGroupId: 'g-bad',
        ),
        throwsFormatException,
      );

      // Group mismatch rejected.
      expect(
        () => bobVault.importKeyUriOrRaw(
          payload: shareUri,
          expectedGroupId: 'other-group',
        ),
        throwsFormatException,
      );
    });

    test('encrypts op logs with zero plaintext PII on Drive and decrypts on peer with key', () async {
      final aliceCoord = LedgerCoordinator(
        localDb: aliceDb,
        syncRepo: aliceEncSync,
      );
      final bobCoord = LedgerCoordinator(
        localDb: bobDb,
        syncRepo: bobEncSync,
      );

      final group = await aliceCoord.createGroup(
        name: 'Secret Ski Trip',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      final bundle = await aliceVault.generateAndEnableGroupKey(group.id);

      await aliceCoord.recordExpense(
        groupId: group.id,
        title: 'Secret Fondue Dinner',
        amountMinor: 12345,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 12345)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 6173),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 6172),
        ],
        authorId: alice.id,
        notes: 'Private note 999',
      );

      await aliceCoord.syncAll();

      // Inspect raw remote bytes stored in cloud: zero plaintext titles/amounts/emails!
      final folder = cloud.filesByFolder[group.driveFolderId!]!;
      expect(folder.values.length, greaterThanOrEqualTo(1));
      final aliceKeyHash = GoogleDriveSyncRepository.memberKeyFor(alice.id);
      final aliceBlob =
          folder.values.firstWhere((b) => b.authorKey == aliceKeyHash);
      final rawText = utf8.decode(aliceBlob.bytes);
      final envelope = jsonDecode(rawText) as Map<String, dynamic>;
      expect(envelope['encVersion'], 1);
      expect(envelope['groupId'], group.id);
      expect(envelope['keyId'], bundle.keyId);
      expect(rawText, isNot(contains('Secret Fondue Dinner')));
      expect(rawText, isNot(contains('12345')));
      expect(rawText, isNot(contains('alice@example.com')));
      expect(rawText, isNot(contains('Private note 999')));

      // Bob without key gets MissingGroupEncryptionKeyException and does not advance cursors.
      final reportMissing = await bobCoord.syncAll();
      expect(reportMissing.missingEncryptionKeyGroupIds, [group.id]);
      expect(await bobDb.getExpenses(groupId: group.id), isEmpty);
      expect(await bobDb.getSyncCursors(group.id), isEmpty);

      // Bob imports key via share URI and syncs cleanly.
      final uri = aliceVault.buildShareUri(bundle);
      await bobVault.importKeyUriOrRaw(payload: uri);

      final reportOk = await bobCoord.syncAll();
      expect(reportOk.missingEncryptionKeyGroupIds, isEmpty);
      final bobExpenses = await bobDb.getExpenses(groupId: group.id);
      expect(bobExpenses.single.title, 'Secret Fondue Dinner');
      expect(bobExpenses.single.amountMinor, 12345);
      expect(bobExpenses.single.notes, 'Private note 999');
    });

    test('retries CAS 412 conflict during encrypted pushOperations without losing concurrent ops', () async {
      final aliceCoord = LedgerCoordinator(
        localDb: aliceDb,
        syncRepo: aliceEncSync,
      );
      final group = await aliceCoord.createGroup(
        name: 'CAS Encrypted',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id],
      );
      await aliceVault.generateAndEnableGroupKey(group.id);
      await aliceCoord.syncAll();

      await aliceCoord.recordExpense(
        groupId: group.id,
        title: 'Local Encrypted Bill',
        amountMinor: 500,
        currency: 'USD',
        category: 'General',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 500)],
        splits: const [ExpenseSplit(userId: 'alice@example.com', owedMinor: 500)],
        authorId: alice.id,
      );

      var conflictedOnce = false;
      aliceInner.onBeforeWrite = (containerId, fileId, _) {
        if (!conflictedOnce) {
          conflictedOnce = true;
          final blob = cloud.filesByFolder[containerId]![fileId]!;
          blob.revisionId = 'rev-raced';
        }
      };

      final report = await aliceCoord.syncAll();
      expect(report.uploadedOps, 1);
      final pulled =
          await aliceEncSync.pullOperations(remoteContainerId: group.driveFolderId!);
      expect(
        pulled.any((op) => op.payload['title'] == 'Local Encrypted Bill'),
        isTrue,
      );
    });

    test('encrypts and decrypts FLENC1 receipts and passes through unencrypted receipts', () async {
      const group = ExpenseGroup(
        id: 'g-rcpt-enc',
        name: 'Receipt E2EE',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: ['alice@example.com', 'bob@example.com'],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
        driveFolderId: 'folder-rcpt-enc',
      );
      await aliceDb.upsertGroupLww(group);
      await bobDb.upsertGroupLww(group);
      final bundle = await aliceVault.generateAndEnableGroupKey(group.id);

      final plaintextJpeg =
          Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 1, 2, 3, 4]);
      final remoteFileId = await aliceEncSync.uploadReceipt(
        remoteContainerId: group.driveFolderId!,
        receiptId: 'r-1',
        jpegBytes: plaintextJpeg,
      );

      final storedCipherBytes = cloud.receiptsByFileId[remoteFileId]!;
      expect(utf8.decode(storedCipherBytes.sublist(0, 6)), 'FLENC1');
      expect(storedCipherBytes, isNot(equals(plaintextJpeg)));

      // Bob without key throws MissingGroupEncryptionKeyException.
      await expectLater(
        () => bobEncSync.downloadReceipt(remoteFileId: remoteFileId),
        throwsA(isA<MissingGroupEncryptionKeyException>()),
      );

      // Bob imports key and downloads plaintext JPEG.
      await bobVault.importKeyUriOrRaw(
        payload: aliceVault.buildShareUri(bundle),
      );
      final decryptedJpeg =
          await bobEncSync.downloadReceipt(remoteFileId: remoteFileId);
      expect(decryptedJpeg, equals(plaintextJpeg));

      // Unencrypted receipt passes through untouched.
      final plainFileId = await aliceInner.uploadReceipt(
        remoteContainerId: 'folder-plain',
        receiptId: 'r-plain',
        jpegBytes: plaintextJpeg,
      );
      expect(
        await bobEncSync.downloadReceipt(remoteFileId: plainFileId),
        equals(plaintextJpeg),
      );
    });

    test('syncAll surfaces missingEncryptionKeyGroupIds without aborting unencrypted groups', () async {
      final aliceCoord = LedgerCoordinator(
        localDb: aliceDb,
        syncRepo: aliceEncSync,
      );
      final bobCoord = LedgerCoordinator(
        localDb: bobDb,
        syncRepo: bobEncSync,
      );

      final encGroup = await aliceCoord.createGroup(
        name: 'Encrypted Group',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      await aliceVault.generateAndEnableGroupKey(encGroup.id);

      final plainGroup = await aliceCoord.createGroup(
        name: 'Plain Group',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      await aliceCoord.recordExpense(
        groupId: plainGroup.id,
        title: 'Plain Coffee',
        amountMinor: 600,
        currency: 'USD',
        category: 'Food & Drink',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 600)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 300),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 300),
        ],
        authorId: alice.id,
      );

      await aliceCoord.syncAll();

      // Bob lacks key for encGroup, but plainGroup must still sync cleanly.
      final report = await bobCoord.syncAll();
      expect(report.missingEncryptionKeyGroupIds, [encGroup.id]);
      final plainExpenses = await bobDb.getExpenses(groupId: plainGroup.id);
      expect(plainExpenses.single.title, 'Plain Coffee');
    });

    test('rejects tampered ciphertext and wrong-group/file AAD replay without corrupting SQLite', () async {
      final aliceCoord = LedgerCoordinator(
        localDb: aliceDb,
        syncRepo: aliceEncSync,
      );
      final bobCoord = LedgerCoordinator(
        localDb: bobDb,
        syncRepo: bobEncSync,
      );

      final groupA = await aliceCoord.createGroup(
        name: 'Vault A',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      final groupB = await aliceCoord.createGroup(
        name: 'Vault B',
        category: GroupCategory.home,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      final bundleA = await aliceVault.generateAndEnableGroupKey(groupA.id);
      final bundleB = await aliceVault.generateAndEnableGroupKey(groupB.id);
      await bobVault.importKeyUriOrRaw(
        payload: aliceVault.buildShareUri(bundleA),
      );
      await bobVault.importKeyUriOrRaw(
        payload: aliceVault.buildShareUri(bundleB),
      );
      await bobDb.upsertGroupLww(groupA);
      await bobDb.upsertGroupLww(groupB);

      await aliceCoord.recordExpense(
        groupId: groupA.id,
        title: 'Authentic Expense A',
        amountMinor: 2000,
        currency: 'USD',
        category: 'General',
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 2000)],
        splits: const [
          ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
          ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
        ],
        authorId: alice.id,
      );
      await aliceCoord.syncAll();

      final folderA = cloud.filesByFolder[groupA.driveFolderId!]!;
      final aliceKeyHash = GoogleDriveSyncRepository.memberKeyFor(alice.id);
      final blobA = folderA.values.firstWhere((b) => b.authorKey == aliceKeyHash);
      final originalBytesA = Uint8List.fromList(blobA.bytes);

      // 1. Tamper ciphertext in blobA -> AES-GCM authentication must fail.
      final tamperedMap =
          Map<String, dynamic>.from(jsonDecode(utf8.decode(originalBytesA)) as Map);
      final cipherBytes = base64Decode(tamperedMap['ciphertextB64'] as String);
      cipherBytes[0] = cipherBytes[0] ^ 0xFF;
      tamperedMap['ciphertextB64'] = base64Encode(cipherBytes);
      blobA.bytes = Uint8List.fromList(utf8.encode(jsonEncode(tamperedMap)));

      await expectLater(
        () => bobCoord.syncAll(),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect(await bobDb.getExpenses(groupId: groupA.id), isEmpty);
      expect(
        (await bobDb.getSyncCursors(groupA.id)).every(
          (c) =>
              c.lastRevisionId == null &&
              c.lastMd5 == null &&
              c.lastHlc == null,
        ),
        isTrue,
      );

      // Restore valid blobA, then replay it into groupB under groupB's groupId (wrong AAD/key).
      blobA.bytes = originalBytesA;
      final folderB = cloud.filesByFolder[groupB.driveFolderId!]!;
      final blobB = folderB.values.firstWhere((b) => b.authorKey == aliceKeyHash);
      final replayedMap =
          Map<String, dynamic>.from(jsonDecode(utf8.decode(originalBytesA)) as Map);
      replayedMap['groupId'] = groupB.id;
      blobB.bytes = Uint8List.fromList(utf8.encode(jsonEncode(replayedMap)));
      blobB.revisionId = cloud.nextRev();

      await expectLater(
        () => bobEncSync.pullOperationsIncremental(
          remoteContainerId: groupB.driveFolderId!,
          knownCursors: const {},
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect(await bobDb.getExpenses(groupId: groupB.id), isEmpty);

      // 2. Tamper FLENC1 receipt ciphertext -> downloadReceipt rejects with MAC failure.
      final receiptId = await aliceEncSync.uploadReceipt(
        remoteContainerId: groupA.driveFolderId!,
        receiptId: 'r-tamper',
        jpegBytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 9, 8, 7]),
      );
      final rawReceipt = cloud.receiptsByFileId[receiptId]!;
      rawReceipt[rawReceipt.length - 1] ^= 0x01;

      await expectLater(
        () => bobEncSync.downloadReceipt(remoteFileId: receiptId),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    });
  });
}
