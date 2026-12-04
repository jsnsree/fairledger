import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'sync_repository.dart';

class ParsedInvitePayload {
  const ParsedInvitePayload({
    required this.folderId,
    this.groupId,
    this.snapshotFileId,
    this.groupName,
  });

  final String folderId;
  final String? groupId;
  final String? snapshotFileId;
  final String? groupName;
}

class _CasHttpClient extends http.BaseClient {
  _CasHttpClient(
    this._inner, {
    this.extraHeaders = const {},
    this.onEtag,
  });

  final http.Client _inner;
  final Map<String, String> extraHeaders;
  final void Function(String etag)? onEtag;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (extraHeaders.isNotEmpty) {
      request.headers.addAll(extraHeaders);
    }
    final response = await _inner.send(request);
    final etag = response.headers['etag'];
    if (etag != null && etag.isNotEmpty) {
      onEtag?.call(etag);
    }
    return response;
  }

  @override
  void close() => _inner.close();
}

/// Stores and syncs all ledger data in each user's own Google Drive
/// using the least-privilege `drive.file` scope (ADR-001).
class GoogleDriveSyncRepository implements SyncRepository {
  GoogleDriveSyncRepository({GoogleSignIn? googleSignIn})
      : _googleSignIn = googleSignIn ??
            GoogleSignIn(
              scopes: <String>[
                'email',
                'profile',
                drive.DriveApi.driveFileScope,
              ],
            );

  static const _rootFolderName = 'FairLedger_Groups';
  static const _folderMimeType = 'application/vnd.google-apps.folder';
  static const _jsonMimeType = 'application/json';
  static const _snapshotFileName = 'snapshot.json';
  static const _manifestFileName = 'group_manifest.json';

  static const int compactionOpThreshold = 500;
  static const int compactionByteThreshold = 1500 * 1024;
  static const int _maxRetryAttempts = 3;
  static const int _maxCasAttempts = 3;

  final GoogleSignIn _googleSignIn;
  final Random _random = Random();
  final Map<String, String> _etagsByFileId = {};

  /// Deterministic 16-hex-char member key derived from normalized email.
  static String memberKeyFor(String emailOrUserId) {
    final normalized = emailOrUserId.trim().toLowerCase();
    final digest = sha256.convert(utf8.encode(normalized)).toString();
    return digest.substring(0, 16);
  }

  /// Builds a shareable `fairledger://join` URI for Invite / Join under `drive.file`.
  static String buildInviteUri({
    required String driveFolderId,
    String? groupId,
    String? snapshotFileId,
    String? groupName,
  }) {
    final encodedName = groupName == null || groupName.trim().isEmpty
        ? null
        : base64UrlEncode(utf8.encode(groupName.trim()));
    final params = <String, String>{
      'v': '1',
      'f': driveFolderId,
      if (groupId != null && groupId.isNotEmpty) 'g': groupId,
      if (snapshotFileId != null && snapshotFileId.isNotEmpty)
        's': snapshotFileId,
      if (encodedName != null) 'n': encodedName,
    };
    return Uri(
      scheme: 'fairledger',
      host: 'join',
      queryParameters: params,
    ).toString();
  }

  /// Parses either a `fairledger://join?...` URI, JSON payload, or raw Drive folder ID.
  static ParsedInvitePayload parseInvitePayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Invite link or folder ID cannot be empty');
    }

    if (trimmed.startsWith('fairledger://')) {
      final uri = Uri.parse(trimmed);
      if (uri.host != 'join') {
        throw FormatException('Unsupported FairLedger invite URI: $trimmed');
      }
      final folderId = uri.queryParameters['f']?.trim() ?? '';
      if (folderId.isEmpty) {
        throw const FormatException('Invite URI is missing Drive folder ID');
      }
      String? decodedName;
      final rawName = uri.queryParameters['n'];
      if (rawName != null && rawName.isNotEmpty) {
        try {
          decodedName = utf8.decode(base64Url.decode(rawName));
        } on FormatException {
          decodedName = rawName;
        }
      }
      return ParsedInvitePayload(
        folderId: folderId,
        groupId: uri.queryParameters['g']?.trim(),
        snapshotFileId: uri.queryParameters['s']?.trim(),
        groupName: decodedName,
      );
    }

    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed) as Map<String, dynamic>;
      final folderId =
          ((decoded['f'] ?? decoded['driveFolderId'] ?? decoded['folderId'])
                  as String?)
              ?.trim();
      if (folderId == null || folderId.isEmpty) {
        throw const FormatException('Invite payload is missing folder ID');
      }
      return ParsedInvitePayload(
        folderId: folderId,
        groupId: (decoded['g'] ?? decoded['groupId']) as String?,
        snapshotFileId: (decoded['s'] ?? decoded['snapshotFileId']) as String?,
        groupName: (decoded['n'] ?? decoded['name']) as String?,
      );
    }

    return ParsedInvitePayload(folderId: trimmed);
  }

  AppUser _toAppUser(GoogleSignInAccount account) {
    return AppUser(
      id: account.email.toLowerCase(),
      email: account.email.toLowerCase(),
      displayName: account.displayName ?? account.email.split('@').first,
      avatarUrl: account.photoUrl,
    );
  }

  @override
  Future<AppUser?> signIn() async {
    final account = await _googleSignIn.signIn();
    return account == null ? null : _toAppUser(account);
  }

  @override
  Future<AppUser?> currentUser() async {
    final account =
        _googleSignIn.currentUser ?? await _googleSignIn.signInSilently();
    return account == null ? null : _toAppUser(account);
  }

  @override
  Future<void> signOut() async {
    await _googleSignIn.signOut();
  }

  Future<drive.DriveApi> _driveApi({
    Map<String, String> extraHeaders = const {},
    void Function(String etag)? onEtag,
  }) async {
    final client = await _googleSignIn.authenticatedClient();
    if (client == null) {
      throw StateError('User is not signed in to Google Drive');
    }
    if (extraHeaders.isEmpty && onEtag == null) {
      return drive.DriveApi(client);
    }
    return drive.DriveApi(
      _CasHttpClient(
        client,
        extraHeaders: extraHeaders,
        onEtag: onEtag,
      ),
    );
  }

  bool _isRateLimitOrTransientError(Object error) {
    if (error is TimeoutException || error is http.ClientException) {
      return true;
    }
    if (error is drive.DetailedApiRequestError) {
      final status = error.status;
      if (status == null) return false;
      if (status == 429 || (status >= 500 && status < 600)) {
        return true;
      }
      if (status == 403) {
        final hasRateReason = error.errors.any(
          (detail) =>
              detail.reason == 'userRateLimitExceeded' ||
              detail.reason == 'rateLimitExceeded',
        );
        if (hasRateReason) return true;
        final msg = error.message?.toLowerCase() ?? '';
        return msg.contains('rate limit');
      }
    }
    return false;
  }

  Future<T> _withRetry<T>(Future<T> Function() action) async {
    var attempt = 0;
    while (true) {
      try {
        return await action();
      } catch (error) {
        attempt++;
        if (attempt >= _maxRetryAttempts ||
            !_isRateLimitOrTransientError(error)) {
          rethrow;
        }
        final baseMs = 1000 * (1 << (attempt - 1));
        final jitterMs = _random.nextInt(250);
        await Future<void>.delayed(Duration(milliseconds: baseMs + jitterMs));
      }
    }
  }

  String _escapeQueryLiteral(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  Future<String> _ensureRootFolder(drive.DriveApi api) async {
    final found = await _withRetry(
      () => api.files.list(
        q: "name = '$_rootFolderName' and mimeType = '$_folderMimeType' and trashed = false",
        $fields: 'files(id, name)',
        spaces: 'drive',
      ),
    );
    final existing = found.files;
    if (existing != null && existing.isNotEmpty && existing.first.id != null) {
      return existing.first.id!;
    }

    final created = await _withRetry(
      () => api.files.create(
        drive.File()
          ..name = _rootFolderName
          ..mimeType = _folderMimeType,
      ),
    );
    return created.id!;
  }

  Future<drive.File?> _findChildFileByName(
    drive.DriveApi api,
    String parentFolderId,
    String fileName, {
    String fields = 'files(id, name, headRevisionId, md5Checksum, appProperties)',
  }) async {
    final escapedName = _escapeQueryLiteral(fileName);
    final escapedParent = _escapeQueryLiteral(parentFolderId);
    final resp = await _withRetry(
      () => api.files.list(
        q: "name = '$escapedName' and '$escapedParent' in parents and trashed = false",
        $fields: fields,
        pageSize: 10,
      ),
    );
    final files = resp.files;
    if (files == null || files.isEmpty) return null;
    return files.first;
  }

  Future<String> _ensureSnapshotFile(
    drive.DriveApi api, {
    required String remoteContainerId,
    required ExpenseGroup? group,
    required String groupId,
  }) async {
    final existing = await _findChildFileByName(
      api,
      remoteContainerId,
      _snapshotFileName,
    );
    if (existing?.id != null) {
      return existing!.id!;
    }

    final initialBytes = utf8.encode(
      jsonEncode({
        'schemaVersion': 2,
        'groupId': groupId,
        'compactionEpoch': 0,
        if (group != null) 'group': group.toJson(),
        'expenses': const <Map<String, dynamic>>[],
        'settlements': const <Map<String, dynamic>>[],
      }),
    );

    final created = await _withRetry(
      () => api.files.create(
        drive.File()
          ..name = _snapshotFileName
          ..parents = [remoteContainerId]
          ..mimeType = _jsonMimeType
          ..appProperties = {
            'flType': 'snapshot',
            'flGroupId': groupId,
            'flCompactionEpoch': '0',
          },
        uploadMedia: drive.Media(
          Stream<List<int>>.value(initialBytes),
          initialBytes.length,
        ),
        $fields: 'id',
      ),
    );
    return created.id!;
  }

  Future<void> _ensureManifestFile(
    drive.DriveApi api, {
    required String remoteContainerId,
    required ExpenseGroup group,
    required String snapshotFileId,
  }) async {
    final existing = await _findChildFileByName(
      api,
      remoteContainerId,
      _manifestFileName,
    );
    if (existing?.id != null) return;

    final manifestBytes = utf8.encode(
      jsonEncode({
        'schemaVersion': 2,
        'groupId': group.id,
        'name': group.name,
        'category': group.category.name,
        'defaultCurrency': group.defaultCurrency,
        'isDirect': group.isDirect,
        'simplifyDebts': group.simplifyDebts,
        'memberIds': group.memberIds,
        'createdAtMillis': group.createdAtMillis,
        'hlcTimestamp': group.hlcTimestamp,
        'snapshotFileId': snapshotFileId,
        'memberFileMap': <String, String>{},
        'memberDisplayNames': <String, String>{},
      }),
    );

    await _withRetry(
      () => api.files.create(
        drive.File()
          ..name = _manifestFileName
          ..parents = [remoteContainerId]
          ..mimeType = _jsonMimeType
          ..appProperties = {
            'flType': 'manifest',
            'flGroupId': group.id,
          },
        uploadMedia: drive.Media(
          Stream<List<int>>.value(manifestBytes),
          manifestBytes.length,
        ),
        $fields: 'id',
      ),
    );
  }

  ExpenseGroup? _groupFromManifest(
    Map<String, dynamic> manifest,
    String remoteContainerId,
  ) {
    final rawHlc = manifest['hlcTimestamp'] as String?;
    if (rawHlc == null || rawHlc.isEmpty) return null;
    try {
      HlcTimestamp.parse(rawHlc);
    } on FormatException {
      return null;
    }
    return ExpenseGroup(
      id: manifest['groupId'] as String,
      name: manifest['name'] as String,
      category: GroupCategory.values.byName(
        (manifest['category'] as String?) ?? 'other',
      ),
      defaultCurrency: (manifest['defaultCurrency'] as String?) ?? 'USD',
      memberIds: List<String>.from(
        (manifest['memberIds'] as List<dynamic>?) ?? const [],
      ),
      createdAtMillis: (manifest['createdAtMillis'] as int?) ?? 0,
      hlcTimestamp: rawHlc,
      driveFolderId: remoteContainerId,
      simplifyDebts: (manifest['simplifyDebts'] as bool?) ?? true,
      isDirect: (manifest['isDirect'] as bool?) ?? false,
    );
  }

  Future<Map<String, dynamic>?> _readManifest(
    drive.DriveApi api,
    String remoteContainerId,
  ) async {
    final manifestFile = await _findChildFileByName(
      api,
      remoteContainerId,
      _manifestFileName,
    );
    final fileId = manifestFile?.id;
    if (fileId == null) return null;
    final log = await readMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: fileId,
    );
    if (log == null || log.rawBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(log.rawBytes)) as Map<String, dynamic>;
    } on FormatException {
      return null;
    }
  }

  Future<void> _updateManifestMemberFile(
    drive.DriveApi api, {
    required String remoteContainerId,
    required String memberKey,
    required String opFileId,
  }) async {
    final manifestFile = await _findChildFileByName(
      api,
      remoteContainerId,
      _manifestFileName,
    );
    final manifestId = manifestFile?.id;
    if (manifestId == null) return;

    final log = await readMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: manifestId,
    );
    if (log == null || log.rawBytes.isEmpty) return;

    try {
      final decoded =
          jsonDecode(utf8.decode(log.rawBytes)) as Map<String, dynamic>;
      final memberFileMap = Map<String, String>.from(
        (decoded['memberFileMap'] as Map?) ?? const {},
      );
      if (memberFileMap[memberKey] == opFileId) return;
      memberFileMap[memberKey] = opFileId;
      decoded['memberFileMap'] = memberFileMap;
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
      await writeMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: manifestId,
        rawBytes: bytes,
        expectedRevisionId: log.headRevisionId,
      );
    } catch (_) {
      // Best-effort manifest map update; ops files remain discoverable via list.
    }
  }

  @override
  Future<String> ensureGroupContainer(ExpenseGroup group) async {
    final api = await _driveApi();
    if (group.driveFolderId != null && group.driveFolderId!.isNotEmpty) {
      final folderId = group.driveFolderId!;
      try {
        final snapshotId = await _ensureSnapshotFile(
          api,
          remoteContainerId: folderId,
          group: group,
          groupId: group.id,
        );
        await _ensureManifestFile(
          api,
          remoteContainerId: folderId,
          group: group,
          snapshotFileId: snapshotId,
        );
      } on drive.DetailedApiRequestError catch (e) {
        // If another member owns the folder and hasn't granted write access
        // to missing metadata files, return existing folderId cleanly.
        if (e.status != 403 && e.status != 404) rethrow;
      }
      return folderId;
    }

    final rootId = await _ensureRootFolder(api);
    final folderName = 'group_${group.id}';
    final existing = await _findChildFileByName(api, rootId, folderName);

    final String folderId;
    if (existing?.id != null) {
      folderId = existing!.id!;
    } else {
      final created = await _withRetry(
        () => api.files.create(
          drive.File()
            ..name = folderName
            ..mimeType = _folderMimeType
            ..parents = [rootId]
            ..appProperties = {
              'flType': 'groupFolder',
              'flGroupId': group.id,
            },
          $fields: 'id',
        ),
      );
      folderId = created.id!;
    }

    final snapshotId = await _ensureSnapshotFile(
      api,
      remoteContainerId: folderId,
      group: group,
      groupId: group.id,
    );
    await _ensureManifestFile(
      api,
      remoteContainerId: folderId,
      group: group,
      snapshotFileId: snapshotId,
    );

    return folderId;
  }

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) async {
    final api = await _driveApi();
    final normalizedEmail = memberEmail.trim().toLowerCase();
    final memberKey = memberKeyFor(normalizedEmail);
    final fileName = 'ops_$memberKey.json';

    final existing = await _findChildFileByName(
      api,
      remoteContainerId,
      fileName,
    );
    if (existing?.id != null) {
      await _updateManifestMemberFile(
        api,
        remoteContainerId: remoteContainerId,
        memberKey: memberKey,
        opFileId: existing!.id!,
      );
      return existing.id!;
    }

    final initialBytes = utf8.encode(
      jsonEncode({
        'schemaVersion': 2,
        'authorId': normalizedEmail,
        'compactionEpoch': 0,
        'operations': const <Map<String, dynamic>>[],
      }),
    );

    final created = await _withRetry(
      () => api.files.create(
        drive.File()
          ..name = fileName
          ..parents = [remoteContainerId]
          ..mimeType = _jsonMimeType
          ..appProperties = {
            'flType': 'memberOps',
            'flGroupId': groupId,
            'flAuthorHash': memberKey,
            'flCompactionEpoch': '0',
          },
        uploadMedia: drive.Media(
          Stream<List<int>>.value(initialBytes),
          initialBytes.length,
        ),
        $fields: 'id',
      ),
    );
    final fileId = created.id!;

    await _updateManifestMemberFile(
      api,
      remoteContainerId: remoteContainerId,
      memberKey: memberKey,
      opFileId: fileId,
    );
    return fileId;
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    final api = await _driveApi();
    final normalizedEmail = email.trim().toLowerCase();

    await _withRetry(
      () => api.permissions.create(
        drive.Permission()
          ..type = 'user'
          ..role = 'writer'
          ..emailAddress = normalizedEmail,
        remoteContainerId,
        sendNotificationEmail: true,
      ),
    );

    // Pre-grant writer permission on fixed-ID snapshot, manifest, and member op file.
    final memberKey = memberKeyFor(normalizedEmail);
    final targetNames = {
      _snapshotFileName,
      _manifestFileName,
      'ops_$memberKey.json',
    };
    final manifest = await _readManifest(api, remoteContainerId);
    final groupId = manifest?['groupId'] as String?;
    if (groupId != null && groupId.isNotEmpty) {
      await ensureMemberOpFile(
        remoteContainerId: remoteContainerId,
        groupId: groupId,
        memberEmail: normalizedEmail,
      );
    }

    final filesResp = await _withRetry(
      () => api.files.list(
        q: "'${_escapeQueryLiteral(remoteContainerId)}' in parents and trashed = false",
        $fields: 'files(id, name)',
        pageSize: 100,
      ),
    );
    for (final file in filesResp.files ?? const <drive.File>[]) {
      if (file.id == null || !targetNames.contains(file.name)) continue;
      try {
        await _withRetry(
          () => api.permissions.create(
            drive.Permission()
              ..type = 'user'
              ..role = 'writer'
              ..emailAddress = normalizedEmail,
            file.id!,
            sendNotificationEmail: false,
          ),
        );
      } on drive.DetailedApiRequestError catch (e) {
        if (e.status != 403 && e.status != 404) rethrow;
      }
    }

    return buildInviteUri(
      driveFolderId: remoteContainerId,
      groupId: groupId,
      snapshotFileId: manifest?['snapshotFileId'] as String?,
      groupName: manifest?['name'] as String?,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async {
    final api = await _driveApi();
    final folderIds = <String>[];
    String? pageToken;

    do {
      final result = await _withRetry(
        () => api.files.list(
          q: "mimeType = '$_folderMimeType' and sharedWithMe = true and trashed = false and name contains 'group_'",
          $fields: 'nextPageToken, files(id, name, appProperties)',
          pageSize: 100,
          pageToken: pageToken,
        ),
      );
      for (final file in result.files ?? const <drive.File>[]) {
        if (file.id != null) {
          folderIds.add(file.id!);
        }
      }
      pageToken = result.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    return folderIds;
  }

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    final api = await _driveApi(
      onEtag: (etag) => _etagsByFileId[fileId] = etag,
    );

    final drive.File meta;
    try {
      meta = await _withRetry(
        () => api.files.get(
          fileId,
          $fields: 'id, headRevisionId, md5Checksum, appProperties',
        ),
      ) as drive.File;
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }

    final drive.Media media;
    try {
      media = await _withRetry(
        () => api.files.get(
          fileId,
          downloadOptions: drive.DownloadOptions.fullMedia,
        ),
      ) as drive.Media;
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }

    final chunks = <int>[];
    await for (final chunk in media.stream) {
      chunks.addAll(chunk);
    }

    final epoch =
        int.tryParse(meta.appProperties?['flCompactionEpoch'] ?? '0') ?? 0;

    return RemoteMemberLog(
      fileId: fileId,
      rawBytes: Uint8List.fromList(chunks),
      headRevisionId: meta.headRevisionId,
      md5Checksum: meta.md5Checksum,
      compactionEpoch: epoch,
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
    final checkApi = await _driveApi();
    if (expectedRevisionId != null) {
      final currentMeta = await _withRetry(
        () => checkApi.files.get(
          fileId,
          $fields: 'id, headRevisionId',
        ),
      ) as drive.File;
      if (currentMeta.headRevisionId != null &&
          currentMeta.headRevisionId != expectedRevisionId) {
        throw RemoteRevisionConflictException(
          fileId,
          'Expected revision $expectedRevisionId, found ${currentMeta.headRevisionId}',
        );
      }
    }

    final knownEtag = _etagsByFileId[fileId];
    final extraHeaders = <String, String>{
      if (knownEtag != null && knownEtag.isNotEmpty)
        'If-Match': knownEtag
      else if (expectedRevisionId != null && expectedRevisionId.startsWith('"'))
        'If-Match': expectedRevisionId,
    };

    final writeApi = await _driveApi(
      extraHeaders: extraHeaders,
      onEtag: (etag) => _etagsByFileId[fileId] = etag,
    );

    try {
      final updated = await _withRetry(
        () => writeApi.files.update(
          drive.File()
            ..appProperties = {'flCompactionEpoch': '$compactionEpoch'},
          fileId,
          uploadMedia: drive.Media(
            Stream<List<int>>.value(rawBytes),
            rawBytes.length,
          ),
          $fields: 'id, headRevisionId, md5Checksum, appProperties',
        ),
      );
      return RemoteCursorState(
        fileId: updated.id ?? fileId,
        authorKey: updated.appProperties?['flAuthorHash'] ?? '',
        headRevisionId: updated.headRevisionId,
        md5Checksum: updated.md5Checksum,
        compactionEpoch: compactionEpoch,
      );
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 412) {
        throw RemoteRevisionConflictException(fileId, e.message);
      }
      rethrow;
    }
  }

  @override
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  }) async {
    if (operations.isEmpty) return;

    final groupId = operations.first.groupId;
    final fileId = await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: groupId,
      memberEmail: authorId,
    );

    for (var attempt = 0; attempt < _maxCasAttempts; attempt++) {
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
        if (attempt == _maxCasAttempts - 1) rethrow;
      }
    }
  }

  /// Compacts group state into the pre-provisioned fixed-ID `snapshot.json`
  /// in place and resets the local member's `ops_<memberKey>.json` log (ADR-001).
  Future<void> compactSnapshot({
    required String remoteContainerId,
    required ExpenseGroup group,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String authorId,
  }) async {
    final api = await _driveApi();
    final snapshotId = await _ensureSnapshotFile(
      api,
      remoteContainerId: remoteContainerId,
      group: group,
      groupId: group.id,
    );

    final currentSnapshot = await readMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: snapshotId,
    );
    final nextEpoch = (currentSnapshot?.compactionEpoch ?? 0) + 1;
    final snapshotBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'groupId': group.id,
          'compactionEpoch': nextEpoch,
          'group': group.toJson(),
          'expenses': expenses.map((e) => e.toJson()).toList(),
          'settlements': settlements.map((s) => s.toJson()).toList(),
        }),
      ),
    );

    await writeMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: snapshotId,
      rawBytes: snapshotBytes,
      expectedRevisionId: currentSnapshot?.headRevisionId,
      compactionEpoch: nextEpoch,
    );

    final memberOpFileId = await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: group.id,
      memberEmail: authorId,
    );
    final currentMemberLog = await readMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: memberOpFileId,
    );
    final resetBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': authorId,
          'compactionEpoch': nextEpoch,
          'operations': const <Map<String, dynamic>>[],
        }),
      ),
    );
    await writeMemberLog(
      remoteContainerId: remoteContainerId,
      fileId: memberOpFileId,
      rawBytes: resetBytes,
      expectedRevisionId: currentMemberLog?.headRevisionId,
      compactionEpoch: nextEpoch,
    );
  }

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    final api = await _driveApi();
    final listedFiles = <drive.File>[];
    String? pageToken;

    do {
      final resp = await _withRetry(
        () => api.files.list(
          q: "'${_escapeQueryLiteral(remoteContainerId)}' in parents and trashed = false",
          $fields:
              'nextPageToken, files(id, name, headRevisionId, md5Checksum, modifiedTime, appProperties)',
          orderBy: 'name asc',
          pageSize: 100,
          pageToken: pageToken,
        ),
      );
      if (resp.files != null) {
        listedFiles.addAll(resp.files!);
      }
      pageToken = resp.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    final allOps = <SyncOperation>[];
    final updatedCursors = <RemoteCursorState>[];
    final missingAuthorizedFileIds = <String>[];
    final encryptedLogs = <RemoteEncryptedLog>[];
    final visibleFileIds = <String>{};
    ExpenseGroup? discoveredGroup;
    final manifestReferencedFileIds = <String>[];

    // 1. Inspect group_manifest.json if present.
    for (final file in listedFiles) {
      final fileId = file.id;
      if (fileId == null) continue;
      visibleFileIds.add(fileId);

      if (file.name == _manifestFileName ||
          file.appProperties?['flType'] == 'manifest') {
        final manifestLog = await readMemberLog(
          remoteContainerId: remoteContainerId,
          fileId: fileId,
        );
        if (manifestLog != null && manifestLog.rawBytes.isNotEmpty) {
          try {
            final manifest = jsonDecode(utf8.decode(manifestLog.rawBytes))
                as Map<String, dynamic>;
            final memberFileMap =
                manifest['memberFileMap'] as Map<String, dynamic>?;
            if (memberFileMap != null) {
              for (final val in memberFileMap.values) {
                if (val is String && val.isNotEmpty) {
                  manifestReferencedFileIds.add(val);
                }
              }
            }
            if (manifest['groupId'] is String && manifest['name'] is String) {
              discoveredGroup = _groupFromManifest(manifest, remoteContainerId);
            }
          } on FormatException {
            // Ignore malformed manifest.
          }
        }
      }
    }

    // 2. Pull snapshot.json first if compactionEpoch advanced.
    for (final file in listedFiles) {
      final fileId = file.id;
      if (fileId == null) continue;
      final isSnapshot = file.name == _snapshotFileName ||
          file.appProperties?['flType'] == 'snapshot';
      if (!isSnapshot) continue;

      final remoteEpoch =
          int.tryParse(file.appProperties?['flCompactionEpoch'] ?? '0') ?? 0;
      if (remoteEpoch <= 0) continue;

      final cursor = knownCursors[fileId];
      if (cursor != null &&
          file.headRevisionId != null &&
          file.headRevisionId == cursor.headRevisionId &&
          file.md5Checksum == cursor.md5Checksum &&
          remoteEpoch == cursor.compactionEpoch) {
        continue;
      }

      final log = await _tryReadWithAuthTracking(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
        missingAuthorizedFileIds: missingAuthorizedFileIds,
      );
      if (log == null) continue;

      final parsedSnapshot = _decodeSnapshotAsOps(log.rawBytes);
      if (parsedSnapshot.group != null) {
        discoveredGroup =
            parsedSnapshot.group!.copyWith(driveFolderId: remoteContainerId);
      }
      allOps.addAll(parsedSnapshot.operations);

      updatedCursors.add(
        RemoteCursorState(
          fileId: fileId,
          authorKey: 'snapshot',
          headRevisionId: log.headRevisionId ?? file.headRevisionId,
          md5Checksum: log.md5Checksum ?? file.md5Checksum,
          compactionEpoch: remoteEpoch,
          lastHlc: parsedSnapshot.operations.isNotEmpty
              ? parsedSnapshot.operations.last.hlcTimestamp
              : cursor?.lastHlc,
        ),
      );
    }

    // 3. Pull member ops_<memberKey>.json logs incrementally.
    for (final file in listedFiles) {
      final fileId = file.id;
      if (fileId == null) continue;
      final isMemberOps = file.appProperties?['flType'] == 'memberOps' ||
          (file.name?.startsWith('ops_') ?? false);
      if (!isMemberOps) continue;

      final remoteEpoch =
          int.tryParse(file.appProperties?['flCompactionEpoch'] ?? '0') ?? 0;
      final cursor = knownCursors[fileId];

      if (cursor != null &&
          file.headRevisionId != null &&
          file.headRevisionId == cursor.headRevisionId &&
          file.md5Checksum == cursor.md5Checksum &&
          remoteEpoch == cursor.compactionEpoch) {
        continue;
      }

      final log = await _tryReadWithAuthTracking(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
        missingAuthorizedFileIds: missingAuthorizedFileIds,
      );
      if (log == null) continue;

      final authorKey = file.appProperties?['flAuthorHash'] ??
          _extractAuthorKeyFromName(file.name) ??
          fileId;

      if (_isEncryptedEnvelope(log.rawBytes)) {
        encryptedLogs.add(
          RemoteEncryptedLog(
            fileId: fileId,
            authorKey: authorKey,
            rawBytes: log.rawBytes,
            headRevisionId: log.headRevisionId ?? file.headRevisionId,
            md5Checksum: log.md5Checksum ?? file.md5Checksum,
            compactionEpoch: remoteEpoch,
          ),
        );
        continue;
      }

      final parsedOps = _decodeMemberOps(log.rawBytes);
      allOps.addAll(parsedOps);

      final lastHlc =
          parsedOps.isNotEmpty ? parsedOps.last.hlcTimestamp : cursor?.lastHlc;

      updatedCursors.add(
        RemoteCursorState(
          fileId: fileId,
          authorKey: authorKey,
          headRevisionId: log.headRevisionId ?? file.headRevisionId,
          md5Checksum: log.md5Checksum ?? file.md5Checksum,
          compactionEpoch: remoteEpoch,
          lastHlc: lastHlc,
        ),
      );
    }

    // Detect any manifest-referenced files not yet authorized under drive.file.
    for (final referencedId in manifestReferencedFileIds) {
      if (!visibleFileIds.contains(referencedId) &&
          !missingAuthorizedFileIds.contains(referencedId)) {
        missingAuthorizedFileIds.add(referencedId);
      }
    }

    allOps.sort(_compareOpHlc);

    return SyncPullResult(
      operations: allOps,
      updatedCursors: updatedCursors,
      missingAuthorizedFileIds: missingAuthorizedFileIds,
      discoveredGroup: discoveredGroup,
      encryptedLogs: encryptedLogs,
    );
  }

  bool _isEncryptedEnvelope(Uint8List rawBytes) {
    if (rawBytes.isEmpty) return false;
    try {
      final decoded = jsonDecode(utf8.decode(rawBytes));
      return decoded is Map && decoded['encVersion'] == 1;
    } on FormatException {
      return false;
    }
  }

  Future<RemoteMemberLog?> _tryReadWithAuthTracking({
    required String remoteContainerId,
    required String fileId,
    required List<String> missingAuthorizedFileIds,
  }) async {
    try {
      return await readMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
      );
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 403 || e.status == 404) {
        if (!missingAuthorizedFileIds.contains(fileId)) {
          missingAuthorizedFileIds.add(fileId);
        }
        return null;
      }
      rethrow;
    }
  }

  List<SyncOperation> _decodeMemberOps(Uint8List rawBytes) {
    if (rawBytes.isEmpty) return const [];
    final decoded = jsonDecode(utf8.decode(rawBytes)) as Map<String, dynamic>;
    final rawOps = decoded['operations'] as List<dynamic>? ?? const [];
    return rawOps
        .map((raw) => SyncOperation.fromJson(raw as Map<String, dynamic>))
        .toList();
  }

  ({ExpenseGroup? group, List<SyncOperation> operations}) _decodeSnapshotAsOps(
    Uint8List rawBytes,
  ) {
    if (rawBytes.isEmpty) {
      return (group: null, operations: const []);
    }
    final decoded = jsonDecode(utf8.decode(rawBytes)) as Map<String, dynamic>;
    final ops = <SyncOperation>[];
    ExpenseGroup? group;

    final rawGroup = decoded['group'];
    if (rawGroup is Map<String, dynamic>) {
      group = ExpenseGroup.fromJson(rawGroup);
      ops.add(
        SyncOperation(
          schemaVersion: 2,
          opId: 'snapshot-group-${group.id}-${group.hlcTimestamp}',
          groupId: group.id,
          authorId: 'snapshot',
          hlcTimestamp: group.hlcTimestamp,
          type: SyncOpType.upsertGroup,
          payload: group.toJson(),
        ),
      );
    }

    final rawExpenses = decoded['expenses'] as List<dynamic>? ?? const [];
    for (final raw in rawExpenses) {
      final exp = Expense.fromJson(raw as Map<String, dynamic>);
      ops.add(
        SyncOperation(
          schemaVersion: 2,
          opId: 'snapshot-exp-${exp.id}-${exp.hlcTimestamp}',
          groupId: exp.groupId,
          authorId: exp.updatedBy,
          hlcTimestamp: exp.hlcTimestamp,
          type: exp.isDeleted
              ? SyncOpType.deleteExpense
              : SyncOpType.upsertExpense,
          payload: exp.toJson(),
        ),
      );
    }

    final rawSettlements =
        decoded['settlements'] as List<dynamic>? ?? const [];
    for (final raw in rawSettlements) {
      final s = Settlement.fromJson(raw as Map<String, dynamic>);
      ops.add(
        SyncOperation(
          schemaVersion: 2,
          opId: 'snapshot-stl-${s.id}-${s.hlcTimestamp}',
          groupId: s.groupId,
          authorId: s.updatedBy,
          hlcTimestamp: s.hlcTimestamp,
          type: s.isDeleted
              ? SyncOpType.deleteSettlement
              : SyncOpType.upsertSettlement,
          payload: s.toJson(),
        ),
      );
    }

    return (group: group, operations: ops);
  }

  String? _extractAuthorKeyFromName(String? name) {
    if (name == null || !name.startsWith('ops_') || !name.endsWith('.json')) {
      return null;
    }
    return name.substring(4, name.length - 5);
  }

  int _compareOpHlc(SyncOperation a, SyncOperation b) {
    try {
      return HlcTimestamp.parse(a.hlcTimestamp)
          .compareTo(HlcTimestamp.parse(b.hlcTimestamp));
    } on FormatException {
      return a.hlcTimestamp.compareTo(b.hlcTimestamp);
    }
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
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) async {
    final parsed = parseInvitePayload(invitePayloadOrFolderId);
    final api = await _driveApi();

    // Verify folder is accessible under drive.file (opened via Picker / shared).
    try {
      await _withRetry(
        () => api.files.get(
          parsed.folderId,
          $fields: 'id, name, appProperties',
        ),
      );
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 403 || e.status == 404) {
        throw StateError(
          'Google Drive access is not yet authorized for folder ${parsed.folderId}. Please open it using Google Picker first.',
        );
      }
      rethrow;
    }

    ExpenseGroup? resolvedGroup;
    final manifest = await _readManifest(api, parsed.folderId);
    if (manifest != null &&
        manifest['groupId'] is String &&
        manifest['name'] is String) {
      resolvedGroup = _groupFromManifest(manifest, parsed.folderId);
    }

    final user = await currentUser();
    final groupIdForOpFile = resolvedGroup?.id ?? parsed.groupId;
    if (user != null && groupIdForOpFile != null && groupIdForOpFile.isNotEmpty) {
      try {
        await ensureMemberOpFile(
          remoteContainerId: parsed.folderId,
          groupId: groupIdForOpFile,
          memberEmail: user.email,
        );
      } on drive.DetailedApiRequestError catch (e) {
        if (e.status != 403 && e.status != 404) rethrow;
      }
    }

    return resolvedGroup;
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final api = await _driveApi();
    final created = await _withRetry(
      () => api.files.create(
        drive.File()
          ..name = 'receipt_$receiptId.jpg'
          ..parents = [remoteContainerId]
          ..mimeType = 'image/jpeg'
          ..appProperties = {
            'flType': 'receipt',
            'flReceiptId': receiptId,
          },
        uploadMedia: drive.Media(
          Stream<List<int>>.value(jpegBytes),
          jpegBytes.length,
        ),
        $fields: 'id',
      ),
    );
    return created.id!;
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    final api = await _driveApi();
    final media = await _withRetry(
      () => api.files.get(
        remoteFileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ),
    ) as drive.Media;

    final chunks = <int>[];
    await for (final chunk in media.stream) {
      chunks.addAll(chunk);
    }
    return Uint8List.fromList(chunks);
  }
}
