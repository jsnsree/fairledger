import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'key_vault_service.dart';
import 'local_database.dart';
import 'sync_repository.dart';

/// Decorator over [SyncRepository] that transparently encrypts and decrypts
/// member operation logs and receipt photos client-side with AES-256-GCM
/// whenever E2EE is enabled for a group (`ADR-008`, `FEAT-P3-03`).
class EncryptedSyncRepository implements SyncRepository {
  EncryptedSyncRepository({
    required this.inner,
    required this.localDb,
    required this.keyVault,
    AesGcm? aesGcm,
  }) : _aesGcm = aesGcm ?? AesGcm.with256bits();

  static const int _maxCasAttempts = 3;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static final Uint8List _receiptMagic =
      Uint8List.fromList(utf8.encode('FLENC1'));

  final SyncRepository inner;
  final LocalDatabase localDb;
  final KeyVaultService keyVault;
  final AesGcm _aesGcm;

  static List<int> opLogAad(String groupId, String fileId) =>
      utf8.encode('fairledger-v1|$groupId|$fileId');

  static List<int> receiptAad(String groupId, String receiptId) =>
      utf8.encode('fairledger-v1|$groupId|$receiptId');

  @override
  Future<AppUser?> signIn() => inner.signIn();

  @override
  Future<AppUser?> currentUser() => inner.currentUser();

  @override
  Future<void> signOut() => inner.signOut();

  @override
  Future<String> ensureGroupContainer(ExpenseGroup group) =>
      inner.ensureGroupContainer(group);

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) =>
      inner.ensureMemberOpFile(
        remoteContainerId: remoteContainerId,
        groupId: groupId,
        memberEmail: memberEmail,
      );

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) =>
      inner.inviteMemberByEmail(
        remoteContainerId: remoteContainerId,
        email: email,
      );

  @override
  Future<List<String>> discoverSharedGroupContainers() =>
      inner.discoverSharedGroupContainers();

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) =>
      inner.readMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
      );

  @override
  Future<RemoteCursorState> writeMemberLog({
    required String remoteContainerId,
    required String fileId,
    required Uint8List rawBytes,
    String? expectedRevisionId,
    int compactionEpoch = 0,
  }) =>
      inner.writeMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
        rawBytes: rawBytes,
        expectedRevisionId: expectedRevisionId,
        compactionEpoch: compactionEpoch,
      );

  @override
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) =>
      inner.joinGroupContainer(
        invitePayloadOrFolderId: invitePayloadOrFolderId,
      );

  @override
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  }) async {
    if (operations.isEmpty) return;

    final groupId = operations.first.groupId;
    if (operations.any((op) => op.groupId != groupId)) {
      throw ArgumentError('All pushed operations must belong to the same group');
    }

    final isE2eeEnabled = await keyVault.isGroupE2eeEnabled(groupId);
    if (!isE2eeEnabled) {
      return inner.pushOperations(
        remoteContainerId: remoteContainerId,
        authorId: authorId,
        operations: operations,
      );
    }

    final bundle = await keyVault.getGroupKey(groupId);
    if (bundle == null) {
      throw MissingGroupEncryptionKeyException(groupId);
    }

    final fileId = await inner.ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: groupId,
      memberEmail: authorId,
    );

    for (var attempt = 0; attempt < _maxCasAttempts; attempt++) {
      final existing = await inner.readMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
      );

      final mergedById = <String, SyncOperation>{};
      var epoch = existing?.compactionEpoch ?? 0;

      if (existing != null && existing.rawBytes.isNotEmpty) {
        final existingJson = jsonDecode(utf8.decode(existing.rawBytes));
        if (existingJson is Map) {
          final existingMap = Map<String, dynamic>.from(existingJson);
          final Map<String, dynamic> opLogMap;
          if (existingMap['encVersion'] == 1) {
            opLogMap = await _decryptEnvelopeMap(
              envelope: existingMap,
              fileId: fileId,
              expectedGroupId: groupId,
            );
          } else {
            opLogMap = existingMap;
          }

          epoch = (opLogMap['compactionEpoch'] as int?) ?? epoch;
          final rawOps = opLogMap['operations'] as List<dynamic>? ?? const [];
          for (final raw in rawOps) {
            final op = SyncOperation.fromJson(
              Map<String, dynamic>.from(raw as Map),
            );
            mergedById[op.opId] = op;
          }
        }
      }

      for (final op in operations) {
        mergedById[op.opId] = op;
      }

      final sortedOps = mergedById.values.toList()..sort(_compareOpHlc);
      final plaintextBytes = utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': authorId,
          'compactionEpoch': epoch,
          'operations': sortedOps.map((op) => op.toJson()).toList(),
        }),
      );

      final envelopeBytes = await _encryptOpLogEnvelope(
        plaintextBytes: plaintextBytes,
        bundle: bundle,
        fileId: fileId,
      );

      try {
        await inner.writeMemberLog(
          remoteContainerId: remoteContainerId,
          fileId: fileId,
          rawBytes: envelopeBytes,
          expectedRevisionId: existing?.headRevisionId,
          compactionEpoch: epoch,
        );
        return;
      } on RemoteRevisionConflictException {
        if (attempt == _maxCasAttempts - 1) rethrow;
      }
    }
  }

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    final result = await inner.pullOperationsIncremental(
      remoteContainerId: remoteContainerId,
      knownCursors: knownCursors,
    );
    if (result.encryptedLogs.isEmpty) {
      return result;
    }

    final mergedOps = List<SyncOperation>.from(result.operations);
    final updatedCursors = List<RemoteCursorState>.from(result.updatedCursors);

    for (final encLog in result.encryptedLogs) {
      final decoded = jsonDecode(utf8.decode(encLog.rawBytes));
      if (decoded is! Map) {
        throw const FormatException('Encrypted op-log payload is not a JSON map');
      }
      final envelope = Map<String, dynamic>.from(decoded);
      final groupId = (envelope['groupId'] as String?)?.trim() ?? '';
      if (groupId.isEmpty) {
        throw const FormatException('Encrypted op-log envelope missing groupId');
      }

      final decryptedMap = await _decryptEnvelopeMap(
        envelope: envelope,
        fileId: encLog.fileId,
        expectedGroupId: groupId,
      );

      final rawOps = decryptedMap['operations'] as List<dynamic>? ?? const [];
      final ops = rawOps
          .map(
            (raw) => SyncOperation.fromJson(
              Map<String, dynamic>.from(raw as Map),
            ),
          )
          .toList();
      for (final op in ops) {
        if (op.groupId != groupId) {
          throw FormatException(
            'Decrypted operation groupId mismatch: expected $groupId, got ${op.groupId}',
          );
        }
      }

      mergedOps.addAll(ops);
      final prevCursor = knownCursors[encLog.fileId];
      final lastHlc =
          ops.isNotEmpty ? ops.last.hlcTimestamp : prevCursor?.lastHlc;

      updatedCursors.add(
        RemoteCursorState(
          fileId: encLog.fileId,
          authorKey: encLog.authorKey,
          headRevisionId: encLog.headRevisionId,
          md5Checksum: encLog.md5Checksum,
          compactionEpoch: encLog.compactionEpoch,
          lastHlc: lastHlc,
        ),
      );
    }

    mergedOps.sort(_compareOpHlc);

    return SyncPullResult(
      operations: mergedOps,
      updatedCursors: updatedCursors,
      missingAuthorizedFileIds: result.missingAuthorizedFileIds,
      discoveredGroup: result.discoveredGroup,
    );
  }

  @override
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  }) async {
    final result = await pullOperationsIncremental(
      remoteContainerId: remoteContainerId,
      knownCursors: const {},
    );
    return result.operations;
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final group = await localDb.getGroupByDriveFolderId(remoteContainerId);
    if (group == null || !(await keyVault.isGroupE2eeEnabled(group.id))) {
      return inner.uploadReceipt(
        remoteContainerId: remoteContainerId,
        receiptId: receiptId,
        jpegBytes: jpegBytes,
      );
    }

    final bundle = await keyVault.getGroupKey(group.id);
    if (bundle == null) {
      throw MissingGroupEncryptionKeyException(group.id);
    }

    final secretBox = await _aesGcm.encrypt(
      jpegBytes,
      secretKey: SecretKey(bundle.keyBytes),
      nonce: _aesGcm.newNonce(),
      aad: receiptAad(group.id, receiptId),
    );
    if (secretBox.nonce.length != _nonceLength ||
        secretBox.mac.bytes.length != _macLength) {
      throw StateError('Unexpected AES-256-GCM nonce or MAC length');
    }

    final groupIdBytes = utf8.encode(group.id);
    final receiptIdBytes = utf8.encode(receiptId);
    if (groupIdBytes.length > 0xFFFF || receiptIdBytes.length > 0xFFFF) {
      throw ArgumentError('Receipt header identifier exceeds uint16 length');
    }

    final headerLengths = ByteData(4)
      ..setUint16(0, groupIdBytes.length, Endian.big)
      ..setUint16(2, receiptIdBytes.length, Endian.big);

    final builder = BytesBuilder(copy: false)
      ..add(_receiptMagic)
      ..add(headerLengths.buffer.asUint8List(0, 2))
      ..add(groupIdBytes)
      ..add(headerLengths.buffer.asUint8List(2, 2))
      ..add(receiptIdBytes)
      ..add(secretBox.nonce)
      ..add(secretBox.mac.bytes)
      ..add(secretBox.cipherText);

    return inner.uploadReceipt(
      remoteContainerId: remoteContainerId,
      receiptId: receiptId,
      jpegBytes: builder.takeBytes(),
    );
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    final rawBytes = await inner.downloadReceipt(remoteFileId: remoteFileId);
    if (!_hasFlenc1Prefix(rawBytes)) {
      return rawBytes;
    }

    var offset = _receiptMagic.length;
    if (rawBytes.length < offset + 2) {
      throw const FormatException('Truncated FLENC1 receipt header (groupIdLen)');
    }
    final byteData = ByteData.sublistView(rawBytes);
    final groupIdLen = byteData.getUint16(offset, Endian.big);
    offset += 2;

    if (rawBytes.length < offset + groupIdLen + 2) {
      throw const FormatException('Truncated FLENC1 receipt header (groupId)');
    }
    final groupId = utf8.decode(rawBytes.sublist(offset, offset + groupIdLen));
    offset += groupIdLen;

    final receiptIdLen = byteData.getUint16(offset, Endian.big);
    offset += 2;

    if (rawBytes.length <
        offset + receiptIdLen + _nonceLength + _macLength) {
      throw const FormatException('Truncated FLENC1 receipt header (payload)');
    }
    final receiptId =
        utf8.decode(rawBytes.sublist(offset, offset + receiptIdLen));
    offset += receiptIdLen;

    final nonce = rawBytes.sublist(offset, offset + _nonceLength);
    offset += _nonceLength;

    final macBytes = rawBytes.sublist(offset, offset + _macLength);
    offset += _macLength;

    final cipherText = rawBytes.sublist(offset);

    final bundle = await keyVault.getGroupKey(groupId);
    if (bundle == null) {
      throw MissingGroupEncryptionKeyException(groupId);
    }

    final plaintext = await _aesGcm.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
      secretKey: SecretKey(bundle.keyBytes),
      aad: receiptAad(groupId, receiptId),
    );
    return Uint8List.fromList(plaintext);
  }

  Future<Uint8List> _encryptOpLogEnvelope({
    required List<int> plaintextBytes,
    required GroupKeyBundle bundle,
    required String fileId,
  }) async {
    final secretBox = await _aesGcm.encrypt(
      plaintextBytes,
      secretKey: SecretKey(bundle.keyBytes),
      nonce: _aesGcm.newNonce(),
      aad: opLogAad(bundle.groupId, fileId),
    );
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'encVersion': 1,
          'groupId': bundle.groupId,
          'keyId': bundle.keyId,
          'nonceB64': base64Encode(secretBox.nonce),
          'ciphertextB64': base64Encode(secretBox.cipherText),
          'macB64': base64Encode(secretBox.mac.bytes),
        }),
      ),
    );
  }

  Future<Map<String, dynamic>> _decryptEnvelopeMap({
    required Map<String, dynamic> envelope,
    required String fileId,
    required String expectedGroupId,
  }) async {
    if (envelope['encVersion'] != 1) {
      throw FormatException(
        'Unsupported encrypted envelope version: ${envelope['encVersion']}',
      );
    }
    final groupId = (envelope['groupId'] as String?)?.trim() ?? '';
    if (groupId.isEmpty || groupId != expectedGroupId) {
      throw FormatException(
        'Encrypted envelope groupId mismatch: expected $expectedGroupId, got $groupId',
      );
    }

    final bundle = await keyVault.getGroupKey(groupId);
    if (bundle == null) {
      throw MissingGroupEncryptionKeyException(groupId);
    }

    final nonceB64 = envelope['nonceB64'] as String?;
    final ciphertextB64 = envelope['ciphertextB64'] as String?;
    final macB64 = envelope['macB64'] as String?;
    if (nonceB64 == null || ciphertextB64 == null || macB64 == null) {
      throw const FormatException(
        'Encrypted envelope is missing nonceB64, ciphertextB64, or macB64',
      );
    }

    final nonce = base64Decode(nonceB64);
    final ciphertext = base64Decode(ciphertextB64);
    final macBytes = base64Decode(macB64);
    if (nonce.length != _nonceLength || macBytes.length != _macLength) {
      throw const FormatException('Invalid AES-256-GCM nonce or MAC length');
    }

    final plaintextBytes = await _aesGcm.decrypt(
      SecretBox(ciphertext, nonce: nonce, mac: Mac(macBytes)),
      secretKey: SecretKey(bundle.keyBytes),
      aad: opLogAad(groupId, fileId),
    );

    final decoded = jsonDecode(utf8.decode(plaintextBytes));
    if (decoded is! Map) {
      throw const FormatException('Decrypted op-log payload is not a JSON map');
    }
    return Map<String, dynamic>.from(decoded);
  }

  bool _hasFlenc1Prefix(Uint8List bytes) {
    if (bytes.length < _receiptMagic.length) return false;
    for (var i = 0; i < _receiptMagic.length; i++) {
      if (bytes[i] != _receiptMagic[i]) return false;
    }
    return true;
  }

  int _compareOpHlc(SyncOperation a, SyncOperation b) {
    try {
      return HlcTimestamp.parse(a.hlcTimestamp)
          .compareTo(HlcTimestamp.parse(b.hlcTimestamp));
    } on FormatException {
      return a.hlcTimestamp.compareTo(b.hlcTimestamp);
    }
  }
}
