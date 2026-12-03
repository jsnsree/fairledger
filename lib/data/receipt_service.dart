import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// Metadata for a locally compressed/cached receipt JPEG image.
class StoredReceipt {
  const StoredReceipt({
    required this.receiptLocalId,
    required this.localPath,
    required this.sizeBytes,
  });

  final String receiptLocalId;
  final String localPath;
  final int sizeBytes;
}

typedef ReceiptCompressor = Future<Uint8List?> Function(
  String sourcePath, {
  required int minWidth,
  required int minHeight,
  required int quality,
  required bool autoCorrectionAngle,
});

typedef ReceiptDirectoryProvider = Future<Directory> Function();

/// Manages on-device receipt JPEG compression (`<= 500 KB`) and local file caching.
class ReceiptService {
  ReceiptService({
    Directory? cacheDirectory,
    ReceiptDirectoryProvider? cacheDirectoryProvider,
    ReceiptCompressor? compressor,
    Uuid? uuid,
  })  : _cacheDirectory = cacheDirectory,
        _cacheDirectoryProvider = cacheDirectoryProvider,
        _compressor = compressor ?? _defaultCompress,
        _uuid = uuid ?? const Uuid();

  static const int maxBytes = 500 * 1024;
  static const int maxDimension = 1600;
  static const List<({int dimension, int quality})> _compressionLadder = [
    (dimension: 1600, quality: 80),
    (dimension: 1600, quality: 65),
    (dimension: 1600, quality: 50),
    (dimension: 1600, quality: 35),
    (dimension: 1200, quality: 35),
    (dimension: 900, quality: 30),
    (dimension: 640, quality: 25),
  ];

  final Directory? _cacheDirectory;
  final ReceiptDirectoryProvider? _cacheDirectoryProvider;
  final ReceiptCompressor _compressor;
  final Uuid _uuid;

  static Future<Uint8List?> _defaultCompress(
    String sourcePath, {
    required int minWidth,
    required int minHeight,
    required int quality,
    required bool autoCorrectionAngle,
  }) {
    return FlutterImageCompress.compressWithFile(
      sourcePath,
      minWidth: minWidth,
      minHeight: minHeight,
      quality: quality,
      autoCorrectionAngle: autoCorrectionAngle,
      format: CompressFormat.jpeg,
    );
  }

  String _safeFileStem(String receiptLocalId) {
    final trimmed = receiptLocalId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        receiptLocalId,
        'receiptLocalId',
        'Receipt ID cannot be empty',
      );
    }
    return trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  }

  /// Resolves and ensures the local `<appDocsDir>/receipts` cache directory exists.
  Future<Directory> getCacheDirectory() async {
    final Directory targetDir;
    if (_cacheDirectory != null) {
      targetDir = _cacheDirectory;
    } else if (_cacheDirectoryProvider != null) {
      targetDir = await _cacheDirectoryProvider();
    } else {
      final appDocs = await getApplicationDocumentsDirectory();
      targetDir = Directory(p.join(appDocs.path, 'receipts'));
    }
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    return targetDir;
  }

  /// Returns the expected local cache [File] for [receiptLocalId].
  Future<File> localReceiptFile(String receiptLocalId) async {
    final dir = await getCacheDirectory();
    final stem = _safeFileStem(receiptLocalId);
    return File(p.join(dir.path, '$stem.jpg'));
  }

  /// Returns the cached local path if `<receiptLocalId>.jpg` exists and is non-empty.
  Future<String?> getCachedReceiptPath(String receiptLocalId) async {
    if (receiptLocalId.trim().isEmpty) return null;
    final file = await localReceiptFile(receiptLocalId);
    if (!await file.exists()) return null;
    final length = await file.length();
    return length > 0 ? file.path : null;
  }

  /// Compresses [sourcePath] to JPEG (`<= 500 KB`, max 1600px, EXIF auto-rotated)
  /// and writes it into the local receipt cache directory.
  Future<StoredReceipt> prepareAndCacheReceipt(
    String sourcePath, {
    String? receiptLocalId,
  }) async {
    final trimmedSource = sourcePath.trim();
    if (trimmedSource.isEmpty) {
      throw ArgumentError.value(
        sourcePath,
        'sourcePath',
        'Source path cannot be empty',
      );
    }
    final sourceFile = File(trimmedSource);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Receipt image not found', trimmedSource);
    }

    final resolvedId =
        (receiptLocalId != null && receiptLocalId.trim().isNotEmpty)
            ? receiptLocalId.trim()
            : _uuid.v4();

    Uint8List? selectedBytes;
    Uint8List? smallestOversizedBytes;

    for (final step in _compressionLadder) {
      final candidate = await _compressor(
        trimmedSource,
        minWidth: step.dimension,
        minHeight: step.dimension,
        quality: step.quality,
        autoCorrectionAngle: true,
      );
      if (candidate == null || candidate.isEmpty) {
        continue;
      }
      if (candidate.length <= maxBytes) {
        selectedBytes = candidate;
        break;
      }
      if (smallestOversizedBytes == null ||
          candidate.length < smallestOversizedBytes.length) {
        smallestOversizedBytes = candidate;
      }
    }

    if (selectedBytes == null) {
      if (smallestOversizedBytes != null) {
        throw StateError(
          'Compressed receipt (${smallestOversizedBytes.length} bytes) exceeds $maxBytes byte limit',
        );
      }
      throw StateError('Failed to compress receipt image: $trimmedSource');
    }

    final targetFile = await localReceiptFile(resolvedId);
    await targetFile.writeAsBytes(selectedBytes, flush: true);

    return StoredReceipt(
      receiptLocalId: resolvedId,
      localPath: targetFile.path,
      sizeBytes: selectedBytes.length,
    );
  }

  /// Saves downloaded remote receipt [bytes] into the local cache under [receiptLocalId].
  Future<StoredReceipt> cacheDownloadedReceipt(
    String receiptLocalId,
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty) {
      throw ArgumentError.value(
        bytes.length,
        'bytes',
        'Downloaded receipt bytes cannot be empty',
      );
    }
    final resolvedId = receiptLocalId.trim();
    final targetFile = await localReceiptFile(resolvedId);
    await targetFile.writeAsBytes(bytes, flush: true);
    return StoredReceipt(
      receiptLocalId: resolvedId,
      localPath: targetFile.path,
      sizeBytes: bytes.length,
    );
  }

  /// Reads cached receipt bytes for [receiptLocalId], or returns `null` if absent.
  Future<Uint8List?> readReceiptBytes(String receiptLocalId) async {
    final path = await getCachedReceiptPath(receiptLocalId);
    if (path == null) return null;
    return File(path).readAsBytes();
  }

  /// Removes a cached receipt file for [receiptLocalId] if present.
  Future<void> deleteCachedReceipt(String receiptLocalId) async {
    if (receiptLocalId.trim().isEmpty) return;
    final file = await localReceiptFile(receiptLocalId);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
