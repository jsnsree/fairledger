import 'dart:io';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../domain/receipt_ocr_parser.dart';

export '../domain/receipt_ocr_parser.dart';

typedef OcrTextExtractor = Future<String> Function(String imagePath);

/// 100% on-device receipt OCR service backed by Google ML Kit Text Recognition.
class ReceiptOcrService {
  ReceiptOcrService({
    OcrTextExtractor? textExtractor,
    TextRecognitionScript script = TextRecognitionScript.latin,
  })  : _textExtractor = textExtractor,
        _script = script;

  final OcrTextExtractor? _textExtractor;
  final TextRecognitionScript _script;
  TextRecognizer? _recognizer;
  bool _disposed = false;

  /// Scans [imagePath] completely on-device and parses structured receipt fields.
  ///
  /// Never throws on missing/blurry/blank images or plugin errors; returns a
  /// graceful fallback [OcrReceiptDraft] with [OcrReceiptDraft.confidenceNote].
  Future<OcrReceiptDraft> scanReceipt(
    String imagePath, {
    int minorDigits = 2,
  }) async {
    if (_disposed) {
      return const OcrReceiptDraft(
        rawText: '',
        confidenceNote: ReceiptOcrParser.lowConfidenceNote,
      );
    }

    final trimmedPath = imagePath.trim();
    if (trimmedPath.isEmpty) {
      return const OcrReceiptDraft(
        rawText: '',
        confidenceNote: ReceiptOcrParser.lowConfidenceNote,
      );
    }

    try {
      final String rawText;
      if (_textExtractor != null) {
        rawText = await _textExtractor(trimmedPath);
      } else {
        final file = File(trimmedPath);
        if (!await file.exists()) {
          return const OcrReceiptDraft(
            rawText: '',
            confidenceNote: ReceiptOcrParser.lowConfidenceNote,
          );
        }
        final recognizer = _recognizer ??= TextRecognizer(script: _script);
        final inputImage = InputImage.fromFilePath(trimmedPath);
        final recognized = await recognizer.processImage(inputImage);
        rawText = _flattenRecognizedLines(recognized);
      }
      return ReceiptOcrParser.parseText(rawText, minorDigits: minorDigits);
    } catch (_) {
      return const OcrReceiptDraft(
        rawText: '',
        confidenceNote: ReceiptOcrParser.lowConfidenceNote,
      );
    }
  }

  /// Reconstructs visual horizontal lines across ML Kit columns by clustering
  /// [TextLine]s with similar vertical center coordinates.
  String _flattenRecognizedLines(RecognizedText recognized) {
    final allLines = <TextLine>[];
    for (final block in recognized.blocks) {
      for (final line in block.lines) {
        if (line.text.trim().isNotEmpty) {
          allLines.add(line);
        }
      }
    }
    if (allLines.isEmpty) {
      return recognized.text;
    }

    allLines.sort((a, b) {
      final aCenterY = (a.boundingBox.top + a.boundingBox.bottom) / 2.0;
      final bCenterY = (b.boundingBox.top + b.boundingBox.bottom) / 2.0;
      final yCmp = aCenterY.compareTo(bCenterY);
      if (yCmp != 0) return yCmp;
      return a.boundingBox.left.compareTo(b.boundingBox.left);
    });

    final rows = <List<TextLine>>[];
    for (final line in allLines) {
      final lineCenterY =
          (line.boundingBox.top + line.boundingBox.bottom) / 2.0;
      final lineHeight = line.boundingBox.height.abs();

      if (rows.isEmpty) {
        rows.add([line]);
        continue;
      }

      final currentRow = rows.last;
      final anchor = currentRow.first;
      final anchorCenterY =
          (anchor.boundingBox.top + anchor.boundingBox.bottom) / 2.0;
      final anchorHeight = anchor.boundingBox.height.abs();
      final minHeight =
          lineHeight < anchorHeight ? lineHeight : anchorHeight;
      final tolerance = minHeight > 0 ? minHeight * 0.6 : 12.0;

      if ((lineCenterY - anchorCenterY).abs() <= tolerance) {
        currentRow.add(line);
      } else {
        rows.add([line]);
      }
    }

    final buffer = StringBuffer();
    for (final row in rows) {
      row.sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
      final joined = row
          .map((line) => line.text.trim())
          .where((text) => text.isNotEmpty)
          .join(' ');
      if (joined.isNotEmpty) {
        buffer.writeln(joined);
      }
    }
    final result = buffer.toString().trim();
    return result.isNotEmpty ? result : recognized.text;
  }

  /// Releases native ML Kit resources if initialized.
  Future<void> dispose() async {
    _disposed = true;
    final recognizer = _recognizer;
    _recognizer = null;
    if (recognizer != null) {
      await recognizer.close();
    }
  }
}
