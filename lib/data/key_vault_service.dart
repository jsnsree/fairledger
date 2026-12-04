import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'local_database.dart';

/// Raised when an E2EE-protected group payload or receipt cannot be encrypted or
/// decrypted because the symmetric group key is not present in local secure storage.
class MissingGroupEncryptionKeyException implements Exception {
  const MissingGroupEncryptionKeyException(this.groupId, [String? message])
      : message = message ??
            'Missing encryption key for group $groupId. Scan or enter the group key to decrypt.';

  final String groupId;
  final String message;

  @override
  String toString() => 'MissingGroupEncryptionKeyException($groupId): $message';
}

/// 256-bit symmetric group key bundle stored in OS secure storage (never SQLite).
class GroupKeyBundle {
  GroupKeyBundle({
    required this.groupId,
    required this.keyId,
    required Uint8List keyBytes,
  }) : keyBytes = Uint8List.fromList(keyBytes) {
    if (groupId.trim().isEmpty) {
      throw ArgumentError('groupId cannot be empty');
    }
    if (keyId.trim().isEmpty) {
      throw ArgumentError('keyId cannot be empty');
    }
    if (this.keyBytes.length != 32) {
      throw ArgumentError.value(
        this.keyBytes.length,
        'keyBytes',
        'AES-256 group key must be exactly 32 bytes',
      );
    }
  }

  final String groupId;
  final String keyId;
  final Uint8List keyBytes;

  String get keyBase64Url => base64UrlEncode(keyBytes);
}

/// Abstraction over OS-backed secret storage so unit/widget tests can inject
/// [InMemorySecureSecretStore] without invoking platform channels.
abstract class SecureSecretStore {
  Future<void> write({required String key, required String value});
  Future<String?> read({required String key});
  Future<void> delete({required String key});
}

/// Production [SecureSecretStore] backed by Keychain / Android Keystore.
class FlutterSecureSecretStore implements SecureSecretStore {
  FlutterSecureSecretStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<void> write({required String key, required String value}) =>
      _storage.write(key: key, value: value);

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}

/// Deterministic in-memory [SecureSecretStore] for headless tests.
class InMemorySecureSecretStore implements SecureSecretStore {
  final Map<String, String> _secrets = {};

  @override
  Future<void> write({required String key, required String value}) async {
    _secrets[key] = value;
  }

  @override
  Future<String?> read({required String key}) async => _secrets[key];

  @override
  Future<void> delete({required String key}) async {
    _secrets.remove(key);
  }

  void clear() => _secrets.clear();
}

/// Manages 256-bit AES-GCM group keys across [SecureSecretStore] (secrets)
/// and SQLite `group_keys` (metadata only).
class KeyVaultService {
  KeyVaultService({
    required LocalDatabase localDb,
    SecureSecretStore? secretStore,
    AesGcm? aesGcm,
  })  : _localDb = localDb,
        _secretStore = secretStore ?? FlutterSecureSecretStore(),
        _aesGcm = aesGcm ?? AesGcm.with256bits();

  static const String storageKeyPrefix = 'fairledger.group_key.';

  final LocalDatabase _localDb;
  final SecureSecretStore _secretStore;
  final AesGcm _aesGcm;

  static String storageKeyFor(String groupId) =>
      '$storageKeyPrefix${groupId.trim()}';

  static String deriveKeyId(List<int> keyBytes) {
    final digest = sha256.convert(keyBytes).toString();
    return digest.substring(0, 12);
  }

  Future<GroupKeyBundle> generateAndEnableGroupKey(String groupId) async {
    final normalizedGroupId = groupId.trim();
    if (normalizedGroupId.isEmpty) {
      throw ArgumentError('groupId cannot be empty');
    }

    final secretKey = await _aesGcm.newSecretKey();
    final keyBytes = Uint8List.fromList(await secretKey.extractBytes());
    final keyId = deriveKeyId(keyBytes);
    final bundle = GroupKeyBundle(
      groupId: normalizedGroupId,
      keyId: keyId,
      keyBytes: keyBytes,
    );

    await _persistBundle(bundle);
    return bundle;
  }

  Future<GroupKeyBundle?> getGroupKey(String groupId) async {
    final normalizedGroupId = groupId.trim();
    if (normalizedGroupId.isEmpty) return null;

    final raw = await _secretStore.read(key: storageKeyFor(normalizedGroupId));
    if (raw == null || raw.trim().isEmpty) return null;

    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      final keyB64 = decoded['keyB64'] as String?;
      if (keyB64 == null || keyB64.isEmpty) return null;
      final keyBytes = _decodeKeyBytes(keyB64);
      final rawKeyId = (decoded['keyId'] as String?)?.trim();
      final keyId = (rawKeyId != null && rawKeyId.isNotEmpty)
          ? rawKeyId
          : deriveKeyId(keyBytes);
      return GroupKeyBundle(
        groupId: normalizedGroupId,
        keyId: keyId,
        keyBytes: keyBytes,
      );
    }

    final keyBytes = _decodeKeyBytes(trimmed);
    final metadata = await _localDb.getGroupKeyMetadata(normalizedGroupId);
    final keyId = (metadata != null && metadata.keyId.isNotEmpty)
        ? metadata.keyId
        : deriveKeyId(keyBytes);
    return GroupKeyBundle(
      groupId: normalizedGroupId,
      keyId: keyId,
      keyBytes: keyBytes,
    );
  }

  Future<bool> isGroupE2eeEnabled(String groupId) async {
    final normalizedGroupId = groupId.trim();
    if (normalizedGroupId.isEmpty) return false;
    final metadata = await _localDb.getGroupKeyMetadata(normalizedGroupId);
    return metadata?.isE2eeEnabled ?? false;
  }

  String buildShareUri(GroupKeyBundle bundle) {
    return 'fairledger://key'
        '?g=${Uri.encodeQueryComponent(bundle.groupId)}'
        '&kid=${Uri.encodeQueryComponent(bundle.keyId)}'
        '&k=${Uri.encodeQueryComponent(base64UrlEncode(bundle.keyBytes))}';
  }

  Future<GroupKeyBundle> importKeyUriOrRaw({
    required String payload,
    String? expectedGroupId,
  }) async {
    final trimmed = payload.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Group encryption key payload cannot be empty');
    }

    final normalizedExpected = expectedGroupId?.trim();
    String resolvedGroupId;
    String? resolvedKeyId;
    Uint8List keyBytes;

    if (trimmed.startsWith('fairledger://')) {
      final uri = Uri.parse(trimmed);
      if (uri.host != 'key') {
        throw FormatException('Unsupported FairLedger key URI: $trimmed');
      }
      final uriGroupId = uri.queryParameters['g']?.trim();
      final uriKeyId = uri.queryParameters['kid']?.trim();
      final rawKey = uri.queryParameters['k']?.trim();
      if (rawKey == null || rawKey.isEmpty) {
        throw const FormatException('Key URI is missing encryption key (k)');
      }
      if (normalizedExpected != null && normalizedExpected.isNotEmpty) {
        if (uriGroupId != null &&
            uriGroupId.isNotEmpty &&
            uriGroupId != normalizedExpected) {
          throw FormatException(
            'Key belongs to group $uriGroupId, expected $normalizedExpected',
          );
        }
        resolvedGroupId = (uriGroupId != null && uriGroupId.isNotEmpty)
            ? uriGroupId
            : normalizedExpected;
      } else {
        if (uriGroupId == null || uriGroupId.isEmpty) {
          throw const FormatException('Key URI is missing group ID (g)');
        }
        resolvedGroupId = uriGroupId;
      }
      keyBytes = _decodeKeyBytes(rawKey);
      resolvedKeyId =
          (uriKeyId != null && uriKeyId.isNotEmpty) ? uriKeyId : null;
    } else {
      if (normalizedExpected == null || normalizedExpected.isEmpty) {
        throw const FormatException(
          'Expected group ID is required when importing a raw key',
        );
      }
      resolvedGroupId = normalizedExpected;
      keyBytes = _decodeKeyBytes(trimmed);
    }

    if (keyBytes.length != 32) {
      throw FormatException(
        'Invalid AES-256 key length: expected 32 bytes, got ${keyBytes.length}',
      );
    }

    final bundle = GroupKeyBundle(
      groupId: resolvedGroupId,
      keyId: resolvedKeyId ?? deriveKeyId(keyBytes),
      keyBytes: keyBytes,
    );
    await _persistBundle(bundle);
    return bundle;
  }

  Future<SecretBox> encryptBytes({
    required GroupKeyBundle bundle,
    required List<int> plaintext,
    required List<int> aad,
  }) {
    return _aesGcm.encrypt(
      plaintext,
      secretKey: SecretKey(bundle.keyBytes),
      nonce: _aesGcm.newNonce(),
      aad: aad,
    );
  }

  Future<Uint8List> decryptBytes({
    required GroupKeyBundle bundle,
    required SecretBox secretBox,
    required List<int> aad,
  }) async {
    final plaintext = await _aesGcm.decrypt(
      secretBox,
      secretKey: SecretKey(bundle.keyBytes),
      aad: aad,
    );
    return Uint8List.fromList(plaintext);
  }

  Future<void> _persistBundle(GroupKeyBundle bundle) async {
    await _secretStore.write(
      key: storageKeyFor(bundle.groupId),
      value: jsonEncode({
        'keyId': bundle.keyId,
        'keyB64': base64UrlEncode(bundle.keyBytes),
      }),
    );
    await _localDb.upsertGroupKeyMetadata(
      GroupKeyMetadata(
        groupId: bundle.groupId,
        keyId: bundle.keyId,
        isE2eeEnabled: true,
        createdAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      ),
    );
  }

  Uint8List _decodeKeyBytes(String raw) {
    final compact = raw.trim().replaceAll(RegExp(r'\s+'), '');
    if (compact.isEmpty) {
      throw const FormatException('Encryption key cannot be empty');
    }
    try {
      if (compact.contains('+') || compact.contains('/')) {
        return Uint8List.fromList(base64.decode(base64.normalize(compact)));
      }
      return Uint8List.fromList(
        base64Url.decode(base64Url.normalize(compact)),
      );
    } on FormatException {
      throw const FormatException('Invalid base64/base64url encryption key');
    } on ArgumentError {
      throw const FormatException('Invalid base64/base64url encryption key');
    }
  }
}
