import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import '../domain/models.dart';
import 'google_drive_sync_repository.dart';
import 'sync_repository.dart';

/// Active remote sync backend stored in `sync_adapter_config`.
enum SyncBackendType {
  googleDrive('google_drive'),
  gcpFirestore('gcp_firestore');

  const SyncBackendType(this.wireValue);

  final String wireValue;

  static SyncBackendType fromWireValue(String? raw) {
    if (raw?.trim().toLowerCase() == gcpFirestore.wireValue) {
      return SyncBackendType.gcpFirestore;
    }
    return SyncBackendType.googleDrive;
  }
}

class ByoGcpConfigException implements Exception {
  const ByoGcpConfigException(this.message);

  final String message;

  @override
  String toString() => 'ByoGcpConfigException: $message';
}

/// User-supplied Firebase / GCP Firestore runtime configuration (`ADR-008`, `FEAT-P3-04`).
class ByoGcpConfig {
  const ByoGcpConfig({
    required this.projectId,
    required this.apiKey,
    this.appId = '',
    this.databaseId = defaultDatabaseId,
    this.useDriveForReceipts = false,
  });

  static const String defaultDatabaseId = '(default)';
  static final RegExp _projectIdRegex = RegExp(r'^[a-z][a-z0-9-]{4,29}$');
  static final RegExp _databaseIdRegex =
      RegExp(r'^(\(default\)|[a-z]([a-z0-9-]{0,61}[a-z0-9])?)$');

  final String projectId;
  final String apiKey;
  final String appId;
  final String databaseId;
  final bool useDriveForReceipts;

  String get normalizedDatabaseId =>
      databaseId.trim().isEmpty ? defaultDatabaseId : databaseId.trim();

  List<String> validationErrors() {
    final errors = <String>[];
    final pid = projectId.trim();
    final key = apiKey.trim();
    final db = normalizedDatabaseId;

    if (pid.isEmpty) {
      errors.add('GCP Project ID is required.');
    } else if (!_projectIdRegex.hasMatch(pid)) {
      errors.add(
        'Project ID must be 5–30 lowercase letters, digits, or hyphens and start with a letter.',
      );
    }

    if (key.isEmpty) {
      errors.add('Firebase Web API Key is required.');
    } else if (key.length < 10 || RegExp(r'\s').hasMatch(key)) {
      errors.add('API Key format looks invalid.');
    }

    if (!_databaseIdRegex.hasMatch(db)) {
      errors.add(
        'Database ID must be "(default)" or a valid lowercase Firestore database ID.',
      );
    }

    return errors;
  }

  bool get isValid => validationErrors().isEmpty;

  ByoGcpConfig normalizedOrThrow() {
    final normalized = ByoGcpConfig(
      projectId: projectId.trim(),
      apiKey: apiKey.trim(),
      appId: appId.trim(),
      databaseId: normalizedDatabaseId,
      useDriveForReceipts: useDriveForReceipts,
    );
    final errors = normalized.validationErrors();
    if (errors.isNotEmpty) {
      throw ByoGcpConfigException(errors.join(' '));
    }
    return normalized;
  }

  Map<String, Object?> toJson() => {
        'projectId': projectId.trim(),
        'apiKey': apiKey.trim(),
        'appId': appId.trim(),
        'databaseId': normalizedDatabaseId,
        'useDriveForReceipts': useDriveForReceipts,
      };

  String toJsonString() => jsonEncode(toJson());

  /// Parses either a FairLedger config JSON object or a Firebase `google-services.json`.
  factory ByoGcpConfig.fromJsonString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const ByoGcpConfigException('Configuration JSON cannot be empty.');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      throw const ByoGcpConfigException(
        'Configuration must be valid JSON.',
      );
    }
    if (decoded is! Map) {
      throw const ByoGcpConfigException(
        'Configuration JSON must be a JSON object.',
      );
    }

    final map = decoded.cast<String, Object?>();

    // Standard Firebase google-services.json format support.
    if (map.containsKey('project_info')) {
      final projectInfo =
          (map['project_info'] as Map?)?.cast<String, Object?>() ?? const {};
      final pid = (projectInfo['project_id'] as String?)?.trim() ?? '';
      String extractedKey = '';
      String extractedAppId = '';
      final clients = map['client'];
      if (clients is List && clients.isNotEmpty && clients.first is Map) {
        final firstClient =
            (clients.first as Map).cast<String, Object?>();
        final clientInfo =
            (firstClient['client_info'] as Map?)?.cast<String, Object?>() ??
                const {};
        extractedAppId =
            (clientInfo['mobilesdk_app_id'] as String?)?.trim() ?? '';
        final apiKeys = firstClient['api_key'];
        if (apiKeys is List && apiKeys.isNotEmpty && apiKeys.first is Map) {
          extractedKey =
              ((apiKeys.first as Map)['current_key'] as String?)?.trim() ?? '';
        }
      }
      return ByoGcpConfig(
        projectId: pid,
        apiKey: extractedKey,
        appId: extractedAppId,
        databaseId: defaultDatabaseId,
        useDriveForReceipts: (map['useDriveForReceipts'] as bool?) ?? false,
      ).normalizedOrThrow();
    }

    return ByoGcpConfig(
      projectId: (map['projectId'] as String?) ??
          (map['project_id'] as String?) ??
          '',
      apiKey:
          (map['apiKey'] as String?) ?? (map['api_key'] as String?) ?? '',
      appId: (map['appId'] as String?) ?? (map['app_id'] as String?) ?? '',
      databaseId: (map['databaseId'] as String?) ??
          (map['database_id'] as String?) ??
          defaultDatabaseId,
      useDriveForReceipts: (map['useDriveForReceipts'] as bool?) ?? false,
    ).normalizedOrThrow();
  }

  static ByoGcpConfig? tryFromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return ByoGcpConfig.fromJsonString(raw);
    } on ByoGcpConfigException {
      return null;
    }
  }
}

class ByoGcpConnectionTestResult {
  const ByoGcpConnectionTestResult({
    required this.success,
    required this.message,
    this.projectId,
    this.signedInEmail,
    this.discoveredGroupsCount,
  });

  final bool success;
  final String message;
  final String? projectId;
  final String? signedInEmail;
  final int? discoveredGroupsCount;
}

class FirestoreDocument {
  const FirestoreDocument({
    required this.path,
    required this.fields,
    required this.updateTime,
  });

  final String path;
  final Map<String, Object?> fields;
  final String updateTime;

  String get id {
    final idx = path.lastIndexOf('/');
    return idx < 0 ? path : path.substring(idx + 1);
  }
}

class FirestoreTransportException implements Exception {
  const FirestoreTransportException(
    this.message, {
    this.statusCode,
  });

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? 'FirestoreTransportException: $message'
      : 'FirestoreTransportException($statusCode): $message';
}

/// Transport abstraction for Cloud Firestore v1 + Firebase Identity Toolkit.
abstract class FirestoreTransport {
  Future<String?> exchangeGoogleIdTokenForFirebaseIdToken({
    required String apiKey,
    required String googleIdToken,
  });

  Future<FirestoreDocument?> getDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    String? idToken,
    String? apiKey,
  });

  Future<FirestoreDocument> setDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    required Map<String, Object?> fields,
    String? expectedUpdateTime,
    bool? mustNotExist,
    String? idToken,
    String? apiKey,
  });

  Future<List<FirestoreDocument>> listDocuments({
    required String projectId,
    required String databaseId,
    required String collectionPath,
    String? idToken,
    String? apiKey,
  });
}

/// Official Google Cloud Firestore v1 REST + Identity Toolkit REST transport.
class HttpFirestoreTransport implements FirestoreTransport {
  HttpFirestoreTransport({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  Uri _docUri({
    required String projectId,
    required String databaseId,
    required String path,
    Map<String, String>? queryParameters,
  }) {
    final cleanPath = path.startsWith('/') ? path.substring(1) : path;
    final encodedDb = Uri.encodeComponent(databaseId);
    final encodedProject = Uri.encodeComponent(projectId);
    final base =
        'https://firestore.googleapis.com/v1/projects/$encodedProject/databases/$encodedDb/documents/$cleanPath';
    return Uri.parse(base).replace(
      queryParameters:
          queryParameters == null || queryParameters.isEmpty ? null : queryParameters,
    );
  }

  Map<String, String> _headers(String? idToken) => {
        'Content-Type': 'application/json',
        if (idToken != null && idToken.isNotEmpty)
          'Authorization': 'Bearer $idToken',
      };

  @override
  Future<String?> exchangeGoogleIdTokenForFirebaseIdToken({
    required String apiKey,
    required String googleIdToken,
  }) async {
    final uri = Uri.parse(
      'https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp',
    ).replace(queryParameters: {'key': apiKey});

    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'postBody': 'id_token=$googleIdToken&providerId=google.com',
        'requestUri': 'http://localhost',
        'returnIdpCredential': true,
        'returnSecureToken': true,
      }),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FirestoreTransportException(
        'Firebase Auth signInWithIdp failed (${response.statusCode}): ${_extractError(response.body)}',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final token = decoded['idToken'] as String?;
    if (token == null || token.isEmpty) {
      throw const FirestoreTransportException(
        'Firebase Auth response did not include an idToken.',
      );
    }
    return token;
  }

  @override
  Future<FirestoreDocument?> getDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    String? idToken,
    String? apiKey,
  }) async {
    final query = <String, String>{
      if (apiKey != null && apiKey.isNotEmpty) 'key': apiKey,
    };
    final response = await _client.get(
      _docUri(
        projectId: projectId,
        databaseId: databaseId,
        path: documentPath,
        queryParameters: query,
      ),
      headers: _headers(idToken),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FirestoreTransportException(
        'Firestore getDocument failed (${response.statusCode}): ${_extractError(response.body)}',
        statusCode: response.statusCode,
      );
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return _decodeDoc(documentPath, decoded);
  }

  @override
  Future<FirestoreDocument> setDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    required Map<String, Object?> fields,
    String? expectedUpdateTime,
    bool? mustNotExist,
    String? idToken,
    String? apiKey,
  }) async {
    final query = <String, String>{
      if (apiKey != null && apiKey.isNotEmpty) 'key': apiKey,
      if (expectedUpdateTime != null && expectedUpdateTime.isNotEmpty)
        'currentDocument.updateTime': expectedUpdateTime,
      if (mustNotExist == true) 'currentDocument.exists': 'false',
    };

    final body = jsonEncode({
      'fields': {
        for (final entry in fields.entries)
          entry.key: encodeFirestoreValue(entry.value),
      },
    });

    final response = await _client.patch(
      _docUri(
        projectId: projectId,
        databaseId: databaseId,
        path: documentPath,
        queryParameters: query,
      ),
      headers: _headers(idToken),
      body: body,
    );

    if (response.statusCode == 409 || response.statusCode == 412) {
      throw RemoteRevisionConflictException(
        documentPath,
        'Firestore precondition failed (${response.statusCode})',
      );
    }
    if (response.statusCode == 400 &&
        response.body.contains('FAILED_PRECONDITION')) {
      throw RemoteRevisionConflictException(
        documentPath,
        'Firestore FAILED_PRECONDITION',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FirestoreTransportException(
        'Firestore setDocument failed (${response.statusCode}): ${_extractError(response.body)}',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return _decodeDoc(documentPath, decoded);
  }

  @override
  Future<List<FirestoreDocument>> listDocuments({
    required String projectId,
    required String databaseId,
    required String collectionPath,
    String? idToken,
    String? apiKey,
  }) async {
    final results = <FirestoreDocument>[];
    String? nextPageToken;

    do {
      final query = <String, String>{
        'pageSize': '200',
        if (apiKey != null && apiKey.isNotEmpty) 'key': apiKey,
        if (nextPageToken != null && nextPageToken.isNotEmpty)
          'pageToken': nextPageToken,
      };
      final response = await _client.get(
        _docUri(
          projectId: projectId,
          databaseId: databaseId,
          path: collectionPath,
          queryParameters: query,
        ),
        headers: _headers(idToken),
      );
      if (response.statusCode == 404) {
        return results;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FirestoreTransportException(
          'Firestore listDocuments failed (${response.statusCode}): ${_extractError(response.body)}',
          statusCode: response.statusCode,
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final docs = decoded['documents'] as List<dynamic>? ?? const [];
      for (final rawDoc in docs) {
        if (rawDoc is Map<String, dynamic>) {
          final fullName = rawDoc['name'] as String? ?? '';
          const marker = '/documents/';
          final markerIdx = fullName.indexOf(marker);
          final relPath = markerIdx >= 0
              ? fullName.substring(markerIdx + marker.length)
              : collectionPath;
          results.add(_decodeDoc(relPath, rawDoc));
        }
      }
      nextPageToken = decoded['nextPageToken'] as String?;
    } while (nextPageToken != null && nextPageToken.isNotEmpty);

    return results;
  }

  String _extractError(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final msg = (decoded['error'] as Map)['message'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
    } catch (_) {
      // Fall back to bounded raw body.
    }
    return body.length > 240 ? '${body.substring(0, 240)}...' : body;
  }

  FirestoreDocument _decodeDoc(
    String fallbackPath,
    Map<String, dynamic> decoded,
  ) {
    final fullName = decoded['name'] as String? ?? '';
    const marker = '/documents/';
    final markerIdx = fullName.indexOf(marker);
    final relPath =
        markerIdx >= 0 ? fullName.substring(markerIdx + marker.length) : fallbackPath;
    final rawFields =
        (decoded['fields'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final decodedFields = <String, Object?>{
      for (final entry in rawFields.entries)
        entry.key: decodeFirestoreValue(entry.value),
    };
    final updateTime = decoded['updateTime'] as String? ?? '';
    return FirestoreDocument(
      path: relPath,
      fields: decodedFields,
      updateTime: updateTime,
    );
  }

  static Map<String, Object?> encodeFirestoreValue(Object? value) {
    if (value == null) return {'nullValue': null};
    if (value is bool) return {'booleanValue': value};
    if (value is int) return {'integerValue': value.toString()};
    if (value is double) return {'doubleValue': value};
    if (value is Uint8List) return {'bytesValue': base64Encode(value)};
    if (value is String) return {'stringValue': value};
    if (value is List) {
      return {
        'arrayValue': {
          'values': [for (final item in value) encodeFirestoreValue(item)],
        },
      };
    }
    if (value is Map) {
      return {
        'mapValue': {
          'fields': {
            for (final entry in value.entries)
              entry.key.toString(): encodeFirestoreValue(entry.value),
          },
        },
      };
    }
    return {'stringValue': value.toString()};
  }

  static Object? decodeFirestoreValue(Object? raw) {
    if (raw is! Map) return null;
    if (raw.containsKey('nullValue')) return null;
    if (raw.containsKey('booleanValue')) return raw['booleanValue'] as bool;
    if (raw.containsKey('integerValue')) {
      final v = raw['integerValue'];
      if (v is int) return v;
      return int.parse(v.toString());
    }
    if (raw.containsKey('doubleValue')) {
      return (raw['doubleValue'] as num).toDouble();
    }
    if (raw.containsKey('stringValue')) return raw['stringValue'] as String;
    if (raw.containsKey('bytesValue')) {
      return base64Decode(raw['bytesValue'] as String);
    }
    if (raw.containsKey('arrayValue')) {
      final arr = raw['arrayValue'] as Map?;
      final values = arr?['values'] as List? ?? const [];
      return [for (final v in values) decodeFirestoreValue(v)];
    }
    if (raw.containsKey('mapValue')) {
      final map = raw['mapValue'] as Map?;
      final fields = map?['fields'] as Map? ?? const {};
      return <String, Object?>{
        for (final entry in fields.entries)
          entry.key.toString(): decodeFirestoreValue(entry.value),
      };
    }
    return null;
  }
}

/// Deterministic in-memory [FirestoreTransport] with CAS revision preconditions
/// for multi-device BYO-GCP tests without live Firebase credentials.
class InMemoryFirestoreTransport implements FirestoreTransport {
  final Map<String, Map<String, FirestoreDocument>> _docsByProjectDb = {};
  int _revCounter = 0;

  Map<String, FirestoreDocument> _bucket(String projectId, String databaseId) =>
      _docsByProjectDb.putIfAbsent('$projectId|$databaseId', () => {});

  String _nextUpdateTime() {
    _revCounter++;
    return 'rev-${_revCounter.toString().padLeft(8, '0')}';
  }

  @override
  Future<String?> exchangeGoogleIdTokenForFirebaseIdToken({
    required String apiKey,
    required String googleIdToken,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw const FirestoreTransportException('Missing API Key', statusCode: 400);
    }
    return 'firebase-token-$googleIdToken';
  }

  @override
  Future<FirestoreDocument?> getDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    String? idToken,
    String? apiKey,
  }) async {
    final doc = _bucket(projectId, databaseId)[documentPath];
    if (doc == null) return null;
    return FirestoreDocument(
      path: doc.path,
      fields: Map<String, Object?>.from(doc.fields),
      updateTime: doc.updateTime,
    );
  }

  @override
  Future<FirestoreDocument> setDocument({
    required String projectId,
    required String databaseId,
    required String documentPath,
    required Map<String, Object?> fields,
    String? expectedUpdateTime,
    bool? mustNotExist,
    String? idToken,
    String? apiKey,
  }) async {
    final store = _bucket(projectId, databaseId);
    final existing = store[documentPath];
    if (mustNotExist == true && existing != null) {
      throw RemoteRevisionConflictException(
        documentPath,
        'Document already exists',
      );
    }
    if (expectedUpdateTime != null && expectedUpdateTime.isNotEmpty) {
      if (existing == null || existing.updateTime != expectedUpdateTime) {
        throw RemoteRevisionConflictException(
          documentPath,
          'Expected updateTime $expectedUpdateTime, actual ${existing?.updateTime}',
        );
      }
    }

    final saved = FirestoreDocument(
      path: documentPath,
      fields: Map<String, Object?>.from(fields),
      updateTime: _nextUpdateTime(),
    );
    store[documentPath] = saved;
    return saved;
  }

  @override
  Future<List<FirestoreDocument>> listDocuments({
    required String projectId,
    required String databaseId,
    required String collectionPath,
    String? idToken,
    String? apiKey,
  }) async {
    final prefix = '$collectionPath/';
    final store = _bucket(projectId, databaseId);
    return store.values.where((doc) {
      if (!doc.path.startsWith(prefix)) return false;
      final rest = doc.path.substring(prefix.length);
      return rest.isNotEmpty && !rest.contains('/');
    }).toList();
  }
}

/// Optional Bring-Your-Own-GCP Cloud Firestore sync repository (`ADR-008`, `FEAT-P3-04`).
///
/// Stores group metadata under `groups/{groupId}`, byte-addressable CAS member
/// logs under `groups/{groupId}/memberLogs/{fileId}` (compatible with
/// [EncryptedSyncRepository] AES-256-GCM envelopes), mirrored ops under
/// `groups/{groupId}/ops/{opId}`, and receipts under `receipts/{receiptId}`.
class GcpFirestoreSyncRepository implements SyncRepository {
  GcpFirestoreSyncRepository({
    required ByoGcpConfig config,
    GoogleSignIn? googleSignIn,
    FirestoreTransport? transport,
    SyncRepository? receiptFallback,
    AppUser? testSignedInUser,
  })  : config = config.normalizedOrThrow(),
        _googleSignIn = googleSignIn ??
            GoogleSignIn(scopes: const <String>['email', 'profile']),
        _transport = transport ?? HttpFirestoreTransport(),
        _receiptFallback = receiptFallback,
        _signedInUser = testSignedInUser;

  static const int _maxCasAttempts = 3;
  static const int _maxReceiptFirestoreBytes = 700 * 1024;

  final ByoGcpConfig config;
  final GoogleSignIn _googleSignIn;
  final FirestoreTransport _transport;
  final SyncRepository? _receiptFallback;

  AppUser? _signedInUser;
  String? _cachedFirebaseIdToken;
  int _cachedTokenIssuedAtMillis = 0;

  static String buildInviteUri({
    required String projectId,
    required String groupId,
    String? groupName,
  }) {
    final encodedName = groupName == null || groupName.trim().isEmpty
        ? null
        : base64UrlEncode(utf8.encode(groupName.trim()));
    return Uri(
      scheme: 'fairledger',
      host: 'join',
      queryParameters: {
        'v': '1',
        'backend': SyncBackendType.gcpFirestore.wireValue,
        'p': projectId.trim(),
        'f': groupId,
        'g': groupId,
        if (encodedName != null) 'n': encodedName,
      },
    ).toString();
  }

  static String parseGroupIdFromInvite(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Invite link or group ID cannot be empty');
    }
    if (trimmed.startsWith('fairledger://')) {
      final parsed = GoogleDriveSyncRepository.parseInvitePayload(trimmed);
      return (parsed.groupId != null && parsed.groupId!.isNotEmpty)
          ? parsed.groupId!
          : parsed.folderId;
    }
    return trimmed;
  }

  String _memberLogPath(String groupId, String fileId) =>
      'groups/$groupId/memberLogs/$fileId';

  String _receiptDocId(String groupId, String receiptId) =>
      '${groupId}__$receiptId';

  Future<String> _requireUserEmail() async {
    final user = await currentUser();
    if (user == null) {
      throw StateError('Sign in with Google before syncing with BYO-GCP.');
    }
    return user.email.trim().toLowerCase();
  }

  Future<String?> _resolveFirebaseToken() async {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (_cachedFirebaseIdToken != null &&
        now - _cachedTokenIssuedAtMillis < 45 * 60 * 1000) {
      return _cachedFirebaseIdToken;
    }

    String? googleIdToken;
    final current = _googleSignIn.currentUser;
    if (current != null) {
      final auth = await current.authentication;
      googleIdToken = auth.idToken;
    } else if (_signedInUser != null) {
      googleIdToken = _signedInUser!.id;
    } else {
      final silent = await _googleSignIn.signInSilently();
      if (silent != null) {
        final auth = await silent.authentication;
        googleIdToken = auth.idToken;
      }
    }

    if (googleIdToken == null || googleIdToken.isEmpty) {
      return null;
    }

    final exchanged =
        await _transport.exchangeGoogleIdTokenForFirebaseIdToken(
      apiKey: config.apiKey,
      googleIdToken: googleIdToken,
    );
    _cachedFirebaseIdToken = exchanged;
    _cachedTokenIssuedAtMillis = now;
    return exchanged;
  }

  @override
  Future<AppUser?> signIn() async {
    if (_signedInUser != null) return _signedInUser;
    final account = await _googleSignIn.signIn();
    if (account == null) return null;
    final email = account.email.trim().toLowerCase();
    _signedInUser = AppUser(
      id: email,
      email: email,
      displayName: (account.displayName ?? '').trim().isNotEmpty
          ? account.displayName!.trim()
          : email.split('@').first,
      avatarUrl: account.photoUrl,
    );
    _cachedFirebaseIdToken = null;
    return _signedInUser;
  }

  @override
  Future<AppUser?> currentUser() async {
    if (_signedInUser != null) return _signedInUser;
    final account =
        _googleSignIn.currentUser ?? await _googleSignIn.signInSilently();
    if (account == null) return null;
    final email = account.email.trim().toLowerCase();
    _signedInUser = AppUser(
      id: email,
      email: email,
      displayName: (account.displayName ?? '').trim().isNotEmpty
          ? account.displayName!.trim()
          : email.split('@').first,
      avatarUrl: account.photoUrl,
    );
    return _signedInUser;
  }

  @override
  Future<void> signOut() async {
    _signedInUser = null;
    _cachedFirebaseIdToken = null;
    _cachedTokenIssuedAtMillis = 0;
    try {
      await _googleSignIn.signOut();
    } catch (_) {
      // Ignore platform channel unavailability in tests.
    }
  }

  /// Verifies BYO-GCP config, active Google auth, Firebase ID token exchange,
  /// and Firestore read permissions.
  Future<ByoGcpConnectionTestResult> verifyConnection() async {
    final user = await currentUser();
    if (user == null) {
      return ByoGcpConnectionTestResult(
        success: false,
        projectId: config.projectId,
        message: 'Sign in with Google first to test BYO-GCP access.',
      );
    }

    try {
      final token = await _resolveFirebaseToken();
      if (token == null || token.isEmpty) {
        return ByoGcpConnectionTestResult(
          success: false,
          projectId: config.projectId,
          signedInEmail: user.email,
          message:
              'Google sign-in did not provide an ID token for Firebase Auth exchange.',
        );
      }
      final groups = await _transport.listDocuments(
        projectId: config.projectId,
        databaseId: config.normalizedDatabaseId,
        collectionPath: 'groups',
        idToken: token,
        apiKey: config.apiKey,
      );
      final accessibleCount = groups
          .where((doc) => _extractMemberIds(doc.fields).contains(user.email))
          .length;
      return ByoGcpConnectionTestResult(
        success: true,
        projectId: config.projectId,
        signedInEmail: user.email,
        discoveredGroupsCount: accessibleCount,
        message:
            'Connected to Firestore project "${config.projectId}" as ${user.email}.',
      );
    } catch (e) {
      return ByoGcpConnectionTestResult(
        success: false,
        projectId: config.projectId,
        signedInEmail: user.email,
        message: 'BYO-GCP connection failed: $e',
      );
    }
  }

  @override
  Future<String> ensureGroupContainer(ExpenseGroup group) async {
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final docPath = 'groups/${group.id}';
    final existing = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: docPath,
      idToken: token,
      apiKey: config.apiKey,
    );

    final mergedMembers = <String>{
      if (existing != null) ..._extractMemberIds(existing.fields),
      for (final m in group.memberIds) m.trim().toLowerCase(),
    }.toList()
      ..sort();

    final fields = <String, Object?>{
      'id': group.id,
      'name': group.name,
      'category': group.category.name,
      'defaultCurrency': group.defaultCurrency,
      'memberIds': mergedMembers,
      'createdAtMillis': group.createdAtMillis,
      'hlcTimestamp': group.hlcTimestamp,
      'isDirect': group.isDirect,
      'simplifyDebts': group.simplifyDebts,
      'driveFolderId': group.id,
    };

    if (existing == null ||
        mergedMembers.length != _extractMemberIds(existing.fields).length) {
      await _transport.setDocument(
        projectId: config.projectId,
        databaseId: config.normalizedDatabaseId,
        documentPath: docPath,
        fields: fields,
        idToken: token,
        apiKey: config.apiKey,
      );
    }

    return group.id;
  }

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) async {
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final normalizedEmail = memberEmail.trim().toLowerCase();
    final fileId =
        'ops_${GoogleDriveSyncRepository.memberKeyFor(normalizedEmail)}.json';
    final docPath = _memberLogPath(remoteContainerId, fileId);

    // Ensure group memberIds includes invited member so security rules allow read/write.
    final groupDoc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'groups/$remoteContainerId',
      idToken: token,
      apiKey: config.apiKey,
    );
    if (groupDoc != null) {
      final members = _extractMemberIds(groupDoc.fields);
      if (!members.contains(normalizedEmail)) {
        final updated = {...members, normalizedEmail}.toList()..sort();
        await _transport.setDocument(
          projectId: config.projectId,
          databaseId: config.normalizedDatabaseId,
          documentPath: 'groups/$remoteContainerId',
          fields: {
            ...groupDoc.fields,
            'memberIds': updated,
          },
          idToken: token,
          apiKey: config.apiKey,
        );
      }
    }

    try {
      await _transport.setDocument(
        projectId: config.projectId,
        databaseId: config.normalizedDatabaseId,
        documentPath: docPath,
        mustNotExist: true,
        fields: {
          'fileId': fileId,
          'groupId': groupId,
          'authorKey': GoogleDriveSyncRepository.memberKeyFor(normalizedEmail),
          'rawBytesB64': base64Encode(utf8.encode('[]')),
          'md5Checksum':
              md5.convert(utf8.encode('[]')).toString(),
          'compactionEpoch': 0,
        },
        idToken: token,
        apiKey: config.apiKey,
      );
    } on RemoteRevisionConflictException {
      // File already exists; fixed ID is idempotent.
    }

    return fileId;
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: remoteContainerId,
      memberEmail: email,
    );
    final token = await _resolveFirebaseToken();
    final groupDoc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'groups/$remoteContainerId',
      idToken: token,
      apiKey: config.apiKey,
    );
    final groupName = groupDoc?.fields['name'] as String?;
    return buildInviteUri(
      projectId: config.projectId,
      groupId: remoteContainerId,
      groupName: groupName,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async {
    final user = await currentUser();
    if (user == null) return const [];
    final token = await _resolveFirebaseToken();
    final docs = await _transport.listDocuments(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      collectionPath: 'groups',
      idToken: token,
      apiKey: config.apiKey,
    );
    return docs
        .where((doc) => _extractMemberIds(doc.fields).contains(user.email))
        .map((doc) => doc.id)
        .toList();
  }

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final doc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: _memberLogPath(remoteContainerId, fileId),
      idToken: token,
      apiKey: config.apiKey,
    );
    if (doc == null) return null;
    final b64 = doc.fields['rawBytesB64'] as String? ?? '';
    final bytes = b64.isEmpty ? Uint8List(0) : Uint8List.fromList(base64Decode(b64));
    return RemoteMemberLog(
      fileId: fileId,
      rawBytes: bytes,
      headRevisionId: doc.updateTime,
      md5Checksum: doc.fields['md5Checksum'] as String?,
      compactionEpoch: (doc.fields['compactionEpoch'] as int?) ?? 0,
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
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final docPath = _memberLogPath(remoteContainerId, fileId);
    final existing = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: docPath,
      idToken: token,
      apiKey: config.apiKey,
    );

    final checksum = md5.convert(rawBytes).toString();
    final authorKey = _extractAuthorKey(fileId);
    final saved = await _transport.setDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: docPath,
      expectedUpdateTime: expectedRevisionId,
      mustNotExist: expectedRevisionId == null && existing == null ? true : null,
      fields: {
        'fileId': fileId,
        'groupId': remoteContainerId,
        'authorKey': existing?.fields['authorKey'] ?? authorKey,
        'rawBytesB64': base64Encode(rawBytes),
        'md5Checksum': checksum,
        'compactionEpoch': compactionEpoch,
      },
      idToken: token,
      apiKey: config.apiKey,
    );

    return RemoteCursorState(
      fileId: fileId,
      authorKey: (saved.fields['authorKey'] as String?) ?? authorKey,
      headRevisionId: saved.updateTime,
      md5Checksum: checksum,
      compactionEpoch: compactionEpoch,
    );
  }

  @override
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  }) async {
    if (operations.isEmpty) return;
    await _requireUserEmail();
    final normalizedAuthor = authorId.trim().toLowerCase();
    final fileId = await ensureMemberOpFile(
      remoteContainerId: remoteContainerId,
      groupId: operations.first.groupId,
      memberEmail: normalizedAuthor,
    );

    for (var attempt = 0; attempt < _maxCasAttempts; attempt++) {
      final remote = await readMemberLog(
        remoteContainerId: remoteContainerId,
        fileId: fileId,
      );
      final mergedById = <String, SyncOperation>{};
      if (remote != null && remote.rawBytes.isNotEmpty) {
        final existingList = jsonDecode(utf8.decode(remote.rawBytes));
        if (existingList is List) {
          for (final item in existingList) {
            if (item is Map) {
              final op = SyncOperation.fromJson(item.cast<String, dynamic>());
              mergedById[op.opId] = op;
            }
          }
        }
      }
      for (final op in operations) {
        mergedById[op.opId] = op;
      }

      final sorted = mergedById.values.toList()
        ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
      final bytes = Uint8List.fromList(
        utf8.encode(jsonEncode([for (final op in sorted) op.toJson()])),
      );

      try {
        await writeMemberLog(
          remoteContainerId: remoteContainerId,
          fileId: fileId,
          rawBytes: bytes,
          expectedRevisionId: remote?.headRevisionId,
          compactionEpoch: remote?.compactionEpoch ?? 0,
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
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();

    ExpenseGroup? discoveredGroup;
    final groupDoc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'groups/$remoteContainerId',
      idToken: token,
      apiKey: config.apiKey,
    );
    if (groupDoc != null) {
      discoveredGroup = _docToGroup(groupDoc);
    }

    final logDocs = await _transport.listDocuments(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      collectionPath: 'groups/$remoteContainerId/memberLogs',
      idToken: token,
      apiKey: config.apiKey,
    );

    final operationsById = <String, SyncOperation>{};
    final updatedCursors = <RemoteCursorState>[];
    final encryptedLogs = <RemoteEncryptedLog>[];

    for (final doc in logDocs) {
      final fileId = (doc.fields['fileId'] as String?) ?? doc.id;
      final authorKey =
          (doc.fields['authorKey'] as String?) ?? _extractAuthorKey(fileId);
      final revId = doc.updateTime;
      final md5Checksum = doc.fields['md5Checksum'] as String?;
      final epoch = (doc.fields['compactionEpoch'] as int?) ?? 0;

      final known = knownCursors[fileId];
      if (known != null &&
          known.headRevisionId == revId &&
          known.md5Checksum == md5Checksum &&
          known.compactionEpoch == epoch) {
        continue;
      }

      final b64 = doc.fields['rawBytesB64'] as String? ?? '';
      final rawBytes =
          b64.isEmpty ? Uint8List(0) : Uint8List.fromList(base64Decode(b64));

      String? latestHlc = known?.lastHlc;
      var isEncryptedEnvelope = false;

      if (rawBytes.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(rawBytes));
        if (decoded is Map<String, dynamic> &&
            decoded.containsKey('encVersion')) {
          isEncryptedEnvelope = true;
          encryptedLogs.add(
            RemoteEncryptedLog(
              fileId: fileId,
              authorKey: authorKey,
              rawBytes: rawBytes,
              headRevisionId: revId,
              md5Checksum: md5Checksum,
              compactionEpoch: epoch,
            ),
          );
        } else if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final op = SyncOperation.fromJson(item.cast<String, dynamic>());
              operationsById[op.opId] = op;
              if (latestHlc == null || op.hlcTimestamp.compareTo(latestHlc) > 0) {
                latestHlc = op.hlcTimestamp;
              }
            }
          }
        }
      }

      if (!isEncryptedEnvelope) {
        updatedCursors.add(
          RemoteCursorState(
            fileId: fileId,
            authorKey: authorKey,
            headRevisionId: revId,
            md5Checksum: md5Checksum,
            compactionEpoch: epoch,
            lastHlc: latestHlc,
          ),
        );
      }
    }

    final sortedOps = operationsById.values.toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));

    return SyncPullResult(
      operations: sortedOps,
      updatedCursors: updatedCursors,
      discoveredGroup: discoveredGroup,
      encryptedLogs: encryptedLogs,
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
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) async {
    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final groupId = parseGroupIdFromInvite(invitePayloadOrFolderId);
    final doc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'groups/$groupId',
      idToken: token,
      apiKey: config.apiKey,
    );
    if (doc == null) return null;
    return _docToGroup(doc);
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final fallback = _receiptFallback;
    if (config.useDriveForReceipts && fallback != null) {
      return fallback.uploadReceipt(
        remoteContainerId: remoteContainerId,
        receiptId: receiptId,
        jpegBytes: jpegBytes,
      );
    }

    await _requireUserEmail();
    if (jpegBytes.length > _maxReceiptFirestoreBytes) {
      throw StateError(
        'Receipt payload (${jpegBytes.length} bytes) exceeds BYO-GCP Firestore document limit.',
      );
    }

    final token = await _resolveFirebaseToken();
    final docId = _receiptDocId(remoteContainerId, receiptId);
    await _transport.setDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'receipts/$docId',
      fields: {
        'groupId': remoteContainerId,
        'receiptId': receiptId,
        'bytesB64': base64Encode(jpegBytes),
      },
      idToken: token,
      apiKey: config.apiKey,
    );
    return 'firestore:$docId';
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    if (!remoteFileId.startsWith('firestore:')) {
      final fallback = _receiptFallback;
      if (fallback != null) {
        return fallback.downloadReceipt(remoteFileId: remoteFileId);
      }
      throw StateError(
        'Cannot download non-Firestore receipt $remoteFileId without Drive fallback.',
      );
    }

    await _requireUserEmail();
    final token = await _resolveFirebaseToken();
    final docId = remoteFileId.substring('firestore:'.length);
    final doc = await _transport.getDocument(
      projectId: config.projectId,
      databaseId: config.normalizedDatabaseId,
      documentPath: 'receipts/$docId',
      idToken: token,
      apiKey: config.apiKey,
    );
    if (doc == null) {
      throw StateError('Receipt $docId was not found in Firestore.');
    }
    final b64 = doc.fields['bytesB64'] as String? ?? '';
    return Uint8List.fromList(base64Decode(b64));
  }

  List<String> _extractMemberIds(Map<String, Object?> fields) {
    final raw = fields['memberIds'];
    if (raw is! List) return const [];
    return raw
        .map((e) => e.toString().trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  String _extractAuthorKey(String fileId) {
    if (fileId.startsWith('ops_') && fileId.endsWith('.json')) {
      return fileId.substring(4, fileId.length - 5);
    }
    return fileId;
  }

  ExpenseGroup _docToGroup(FirestoreDocument doc) {
    final fields = doc.fields;
    final rawCategory = fields['category'] as String? ?? GroupCategory.other.name;
    final category = GroupCategory.values.firstWhere(
      (c) => c.name == rawCategory,
      orElse: () => GroupCategory.other,
    );
    return ExpenseGroup(
      id: (fields['id'] as String?) ?? doc.id,
      name: (fields['name'] as String?) ?? 'Shared Group',
      category: category,
      defaultCurrency: (fields['defaultCurrency'] as String?) ?? 'USD',
      memberIds: _extractMemberIds(fields),
      createdAtMillis: (fields['createdAtMillis'] as int?) ?? 0,
      hlcTimestamp: (fields['hlcTimestamp'] as String?) ?? '',
      isDirect: (fields['isDirect'] as bool?) ?? false,
      simplifyDebts: (fields['simplifyDebts'] as bool?) ?? true,
      driveFolderId: (fields['driveFolderId'] as String?) ?? doc.id,
    );
  }
}
