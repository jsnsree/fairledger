import 'dart:typed_data';

import '../domain/models.dart';

class SyncReport {
  const SyncReport({
    required this.uploadedOps,
    required this.downloadedOps,
    required this.syncedAtMillis,
    this.missingEncryptionKeyGroupIds = const [],
  });

  final int uploadedOps;
  final int downloadedOps;
  final int syncedAtMillis;
  final List<String> missingEncryptionKeyGroupIds;
}

class RemoteCursorState {
  const RemoteCursorState({
    required this.fileId,
    required this.authorKey,
    this.headRevisionId,
    this.md5Checksum,
    this.compactionEpoch = 0,
    this.lastHlc,
  });

  final String fileId;
  final String authorKey;
  final String? headRevisionId;
  final String? md5Checksum;
  final int compactionEpoch;
  final String? lastHlc;
}

class RemoteMemberLog {
  const RemoteMemberLog({
    required this.fileId,
    required this.rawBytes,
    this.headRevisionId,
    this.md5Checksum,
    this.compactionEpoch = 0,
  });

  final String fileId;
  final Uint8List rawBytes;
  final String? headRevisionId;
  final String? md5Checksum;
  final int compactionEpoch;
}

class RemoteRevisionConflictException implements Exception {
  const RemoteRevisionConflictException(this.fileId, [this.message]);

  final String fileId;
  final String? message;

  @override
  String toString() => message == null
      ? 'RemoteRevisionConflictException(fileId: $fileId)'
      : 'RemoteRevisionConflictException(fileId: $fileId): $message';
}

class RemoteEncryptedLog {
  const RemoteEncryptedLog({
    required this.fileId,
    required this.authorKey,
    required this.rawBytes,
    this.headRevisionId,
    this.md5Checksum,
    this.compactionEpoch = 0,
  });

  final String fileId;
  final String authorKey;
  final Uint8List rawBytes;
  final String? headRevisionId;
  final String? md5Checksum;
  final int compactionEpoch;
}

class SyncPullResult {
  const SyncPullResult({
    required this.operations,
    required this.updatedCursors,
    this.missingAuthorizedFileIds = const [],
    this.discoveredGroup,
    this.encryptedLogs = const [],
  });

  final List<SyncOperation> operations;
  final List<RemoteCursorState> updatedCursors;
  final List<String> missingAuthorizedFileIds;
  final ExpenseGroup? discoveredGroup;
  final List<RemoteEncryptedLog> encryptedLogs;
}

/// Storage-agnostic sync contract.
/// Default implementation uses each user's own Google Drive (`GoogleDriveSyncRepository`).
/// Alternative implementations can target a BYO-GCP / Firestore backend.
abstract class SyncRepository {
  Future<AppUser?> signIn();
  Future<AppUser?> currentUser();
  Future<void> signOut();

  /// Ensures a shared remote container (Drive folder + fixed snapshot/manifest)
  /// exists for [group].
  Future<String> ensureGroupContainer(ExpenseGroup group);

  /// Ensures a fixed-ID per-member op file (`ops_<memberKey>.json`) exists
  /// inside [remoteContainerId] and returns its remote `fileId`.
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  });

  /// Shares the group's remote container with another member's email and
  /// optionally returns a shareable invite link/code.
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  });

  /// Discovers remote group folders shared with the signed-in user.
  Future<List<String>> discoverSharedGroupContainers();

  /// Reads raw bytes and revision metadata for a remote member op log or snapshot.
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  });

  /// Writes raw bytes to a fixed-ID remote file with optimistic CAS (`If-Match`).
  /// Throws [RemoteRevisionConflictException] on HTTP 412 / revision mismatch.
  Future<RemoteCursorState> writeMemberLog({
    required String remoteContainerId,
    required String fileId,
    required Uint8List rawBytes,
    String? expectedRevisionId,
    int compactionEpoch = 0,
  });

  /// Uploads a batch of operations authored by the local user into their
  /// fixed-ID member op file.
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  });

  /// Pulls remote operations incrementally using pagination and [knownCursors].
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  });

  /// Pulls all remote operations in the group's container.
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  });

  /// Authorizes/opens a shared remote group container from an invite URI, code,
  /// or Drive folder ID under `drive.file`.
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  });

  /// Uploads a compressed receipt photo into the group's container.
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  });

  /// Downloads compressed receipt JPEG bytes from remote storage by [remoteFileId].
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  });
}
