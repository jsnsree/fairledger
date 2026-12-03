/// Pure-Dart receipt OCR line item candidate.
class OcrLineItem {
  const OcrLineItem({
    required this.name,
    required this.amountMinor,
    this.quantity = 1,
  });

  final String name;
  final int amountMinor;
  final int quantity;
}

/// Pure-Dart structured receipt OCR draft returned for human review.
class OcrReceiptDraft {
  const OcrReceiptDraft({
    required this.rawText,
    this.merchantTitle,
    this.receiptDate,
    this.subtotalMinor,
    this.taxMinor,
    this.tipMinor,
    this.grandTotalMinor,
    this.lineItems = const [],
    this.confidenceNote,
  });

  final String rawText;
  final String? merchantTitle;
  final DateTime? receiptDate;
  final int? subtotalMinor;
  final int? taxMinor;
  final int? tipMinor;
  final int? grandTotalMinor;
  final List<OcrLineItem> lineItems;
  final String? confidenceNote;

  bool get hasAnyParsedFields =>
      (merchantTitle != null && merchantTitle!.isNotEmpty) ||
      receiptDate != null ||
      subtotalMinor != null ||
      taxMinor != null ||
      tipMinor != null ||
      grandTotalMinor != null ||
      lineItems.isNotEmpty;
}

/// Deterministic, zero-dependency printed receipt text parser.
class ReceiptOcrParser {
  static const String lowConfidenceNote =
      "Couldn't read all items clearly — enter or adjust manually";

  static final RegExp _letterRegex = RegExp(r'\p{L}', unicode: true);
  static final RegExp _trailingAmountRegex = RegExp(
    r'(?:^|\s)((?:(?:US|CA|AU|NZ|HK|SG|MX|R|S|A)?[$€£₹¥₩₫₱₺₴]|(?:USD|EUR|GBP|INR|JPY|CAD|AUD|SGD|CHF|KWD|BHD|OMR|JOD|AED|SAR)\s*)?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:[.,][0-9]{1,3})?)(?:\s+[A-Za-z*])?$',
    caseSensitive: false,
  );
  static final RegExp _currencyMarkerRegex = RegExp(
    r'(?:US|CA|AU|NZ|HK|SG|MX|R|S|A)?[$€£₹¥₩₫₱₺₴]|\b(?:USD|EUR|GBP|INR|JPY|CAD|AUD|SGD|CHF|KWD|BHD|OMR|JOD|AED|SAR)\b',
    caseSensitive: false,
  );
  static final RegExp _thousandsGroupingRegex =
      RegExp(r'^[0-9]{1,3}(?:,[0-9]{3})+$');
  static final RegExp _decimalCommaRegex = RegExp(r'^[0-9]+,[0-9]{1,3}$');

  static final RegExp _isoDateRegex = RegExp(
    r'\b(19\d{2}|20\d{2})[-/](0?[1-9]|1[0-2])[-/](0?[1-9]|[12]\d|3[01])\b',
  );
  static final RegExp _slashDateRegex = RegExp(
    r'\b(0?[1-9]|[12]\d|3[01])[-/](0?[1-9]|[12]\d|3[01])[-/](19\d{2}|20\d{2}|\d{2})\b',
  );
  static final RegExp _monthFirstDateRegex = RegExp(
    r'\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+(0?[1-9]|[12]\d|3[01]),?\s+(19\d{2}|20\d{2})\b',
    caseSensitive: false,
  );
  static final RegExp _dayFirstDateRegex = RegExp(
    r'\b(0?[1-9]|[12]\d|3[01])\s+(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?),?\s+(19\d{2}|20\d{2})\b',
    caseSensitive: false,
  );

  static final RegExp _subtotalRegex = RegExp(r'\bsub[-\s]*total\b');
  static final RegExp _taxRegex = RegExp(
    r'\b(sales\s+tax|tax|vat|gst|hst|pst|cgst|sgst)\b',
  );
  static final RegExp _taxNonAmountRegex = RegExp(
    r'\b(tax\s+id|tax\s+invoice|tax\s+exempt|taxable|before\s+tax|after\s+tax|tax\s+no)\b',
  );
  static final RegExp _tipRegex = RegExp(
    r'\b(tip|gratuity|service\s+charge)\b',
  );
  static final RegExp _tipGuideRegex = RegExp(
    r'\b(suggested|guide|example|recommended)\b',
  );
  static final RegExp _grandTotalRegex = RegExp(
    r'\b(grand\s+total|amount\s+due|balance\s+due|total\s+due|net\s+total|total\s+paid|total)\b',
  );
  static final RegExp _nonGrandTotalRegex = RegExp(
    r'\b(total\s+items|items?\s+sold|item\s+count|total\s+qty|total\s+quantity|total\s+savings|total\s+discount|you\s+saved|savings)\b',
  );
  static final RegExp _paymentOrFooterRegex = RegExp(
    r'\b(change|cash|credit\s+card|debit\s+card|visa|mastercard|amex|discover|tender|tendered|balance|paid|discount|coupon|savings|rounding|auth\s*code|approval|terminal|cashier|server|table|order\s*#|check\s*#|receipt\s*#|invoice\s*#|www\.|https?://)\b',
  );
  static final RegExp _boilerplateHeaderRegex = RegExp(
    r'\b(receipt|welcome|thank\s+you|thanks|customer\s+copy|merchant\s+copy|tax\s+invoice|duplicate|reprint|order\s*#|check\s*#|store\s*#|table\s+\d|server\b|cashier\b|tel\s*:|phone\s*:|fax\s*:|www\.|https?://)\b',
    caseSensitive: false,
  );
  static final RegExp _phoneLineRegex = RegExp(
    r'(?:^|\s)(?:tel|phone|ph|fax)?[\s:]*\+?\(?\d[\d\s\-().]{6,}\d\s*$',
    caseSensitive: false,
  );
  static final RegExp _timeOnlyOrStampRegex = RegExp(
    r'\b\d{1,2}:\d{2}(?::\d{2})?\s*(?:am|pm)?\b',
    caseSensitive: false,
  );
  static final RegExp _qtyPrefixRegex = RegExp(
    r'^(\d{1,2})\s*[xX*]\s+(.+)$',
  );
  static final RegExp _maskedCardRegex = RegExp(r'(?:\*{3,}|[xX]{4,})\d{2,4}');

  static const Map<String, int> _monthLookup = {
    'jan': 1,
    'january': 1,
    'feb': 2,
    'february': 2,
    'mar': 3,
    'march': 3,
    'apr': 4,
    'april': 4,
    'may': 5,
    'jun': 6,
    'june': 6,
    'jul': 7,
    'july': 7,
    'aug': 8,
    'august': 8,
    'sep': 9,
    'sept': 9,
    'september': 9,
    'oct': 10,
    'october': 10,
    'nov': 11,
    'november': 11,
    'dec': 12,
    'december': 12,
  };

  /// Parses raw OCR [rawText] into structured receipt fields using integer minor units.
  static OcrReceiptDraft parseText(String rawText, {int minorDigits = 2}) {
    final safeMinorDigits = minorDigits.clamp(0, 3);
    final lines = rawText
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();

    if (lines.isEmpty) {
      return OcrReceiptDraft(
        rawText: rawText,
        confidenceNote: lowConfidenceNote,
      );
    }

    final receiptDate = _extractDate(lines);
    final merchantTitle = _extractMerchantTitle(lines, safeMinorDigits);

    int? subtotalMinor;
    var taxAccum = 0;
    var hasTax = false;
    var tipAccum = 0;
    var hasTip = false;
    int? grandTotalMinor;
    final lineItems = <OcrLineItem>[];

    final consumedIndices = <int>{};

    for (var i = 0; i < lines.length; i++) {
      if (consumedIndices.contains(i)) continue;
      final line = lines[i];
      final extracted = _extractTrailingAmount(
        line,
        safeMinorDigits,
        allowBareInteger: false,
      );
      final lowerLine = line.toLowerCase();

      // Check for summary keyword lines (even when amount sits on the next line).
      final isSubtotalLine = _subtotalRegex.hasMatch(lowerLine);
      final isTaxLine =
          _taxRegex.hasMatch(lowerLine) && !_taxNonAmountRegex.hasMatch(lowerLine);
      final isTipLine =
          _tipRegex.hasMatch(lowerLine) && !_tipGuideRegex.hasMatch(lowerLine);
      final isGrandTotalLine = _grandTotalRegex.hasMatch(lowerLine) &&
          !isSubtotalLine &&
          !_nonGrandTotalRegex.hasMatch(lowerLine);

      if (isSubtotalLine || isTaxLine || isTipLine || isGrandTotalLine) {
        var amount = _extractTrailingAmount(
          line,
          safeMinorDigits,
          allowBareInteger: true,
        )?.amountMinor;
        if (amount == null && i + 1 < lines.length) {
          final nextLine = lines[i + 1];
          final nextExtracted = _extractTrailingAmount(
            nextLine,
            safeMinorDigits,
            allowBareInteger: true,
          );
          if (nextExtracted != null && nextExtracted.prefix.isEmpty) {
            amount = nextExtracted.amountMinor;
            consumedIndices.add(i + 1);
          }
        }
        if (amount != null && amount >= 0) {
          if (isSubtotalLine) {
            subtotalMinor = amount;
          } else if (isTaxLine) {
            taxAccum += amount;
            hasTax = true;
          } else if (isTipLine) {
            tipAccum += amount;
            hasTip = true;
          } else if (isGrandTotalLine) {
            grandTotalMinor = amount;
          }
        }
        continue;
      }

      if (_tipGuideRegex.hasMatch(lowerLine) ||
          _nonGrandTotalRegex.hasMatch(lowerLine) ||
          _paymentOrFooterRegex.hasMatch(lowerLine) ||
          _maskedCardRegex.hasMatch(line)) {
        continue;
      }

      if (extracted == null || extracted.amountMinor <= 0) {
        continue;
      }

      final parsedItem = _parseLineItem(
        prefix: extracted.prefix,
        amountMinor: extracted.amountMinor,
      );
      if (parsedItem != null) {
        lineItems.add(parsedItem);
      }
    }

    final draft = OcrReceiptDraft(
      rawText: rawText,
      merchantTitle: merchantTitle,
      receiptDate: receiptDate,
      subtotalMinor: subtotalMinor,
      taxMinor: hasTax ? taxAccum : null,
      tipMinor: hasTip ? tipAccum : null,
      grandTotalMinor: grandTotalMinor,
      lineItems: lineItems,
    );

    final isSparse = !draft.hasAnyParsedFields ||
        (draft.grandTotalMinor == null && draft.lineItems.isEmpty);
    return OcrReceiptDraft(
      rawText: rawText,
      merchantTitle: draft.merchantTitle,
      receiptDate: draft.receiptDate,
      subtotalMinor: draft.subtotalMinor,
      taxMinor: draft.taxMinor,
      tipMinor: draft.tipMinor,
      grandTotalMinor: draft.grandTotalMinor,
      lineItems: draft.lineItems,
      confidenceNote: isSparse ? lowConfidenceNote : null,
    );
  }

  static String? _extractMerchantTitle(List<String> lines, int minorDigits) {
    final limit = lines.length < 8 ? lines.length : 8;
    for (var i = 0; i < limit; i++) {
      final line = lines[i];
      if (line.length < 2) continue;
      if (!_letterRegex.hasMatch(line)) continue;
      if (_boilerplateHeaderRegex.hasMatch(line)) continue;
      if (_phoneLineRegex.hasMatch(line)) continue;
      if (_extractDateFromLine(line) != null) continue;
      if (_timeOnlyOrStampRegex.hasMatch(line) &&
          line.replaceAll(_timeOnlyOrStampRegex, '').trim().length < 3) {
        continue;
      }

      final lower = line.toLowerCase();
      if (_subtotalRegex.hasMatch(lower) ||
          _taxRegex.hasMatch(lower) ||
          _tipRegex.hasMatch(lower) ||
          _grandTotalRegex.hasMatch(lower) ||
          _paymentOrFooterRegex.hasMatch(lower)) {
        continue;
      }

      final trailing = _extractTrailingAmount(
        line,
        minorDigits,
        allowBareInteger: false,
      );
      if (trailing != null) continue;

      return line;
    }
    return null;
  }

  static DateTime? _extractDate(List<String> lines) {
    for (final line in lines) {
      final parsed = _extractDateFromLine(line);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static DateTime? _extractDateFromLine(String line) {
    final iso = _isoDateRegex.firstMatch(line);
    if (iso != null) {
      final y = int.tryParse(iso.group(1)!);
      final m = int.tryParse(iso.group(2)!);
      final d = int.tryParse(iso.group(3)!);
      final dt = _tryBuildDate(y, m, d);
      if (dt != null) return dt;
    }

    final monthFirst = _monthFirstDateRegex.firstMatch(line);
    if (monthFirst != null) {
      final m = _monthLookup[monthFirst.group(1)!.toLowerCase()];
      final d = int.tryParse(monthFirst.group(2)!);
      final y = int.tryParse(monthFirst.group(3)!);
      final dt = _tryBuildDate(y, m, d);
      if (dt != null) return dt;
    }

    final dayFirst = _dayFirstDateRegex.firstMatch(line);
    if (dayFirst != null) {
      final d = int.tryParse(dayFirst.group(1)!);
      final m = _monthLookup[dayFirst.group(2)!.toLowerCase()];
      final y = int.tryParse(dayFirst.group(3)!);
      final dt = _tryBuildDate(y, m, d);
      if (dt != null) return dt;
    }

    final slash = _slashDateRegex.firstMatch(line);
    if (slash != null) {
      final part1 = int.tryParse(slash.group(1)!);
      final part2 = int.tryParse(slash.group(2)!);
      final rawYear = int.tryParse(slash.group(3)!);
      if (part1 != null && part2 != null && rawYear != null) {
        final year = rawYear < 100
            ? (rawYear >= 70 ? 1900 + rawYear : 2000 + rawYear)
            : rawYear;
        if (part1 > 12) {
          return _tryBuildDate(year, part2, part1);
        }
        return _tryBuildDate(year, part1, part2) ??
            _tryBuildDate(year, part2, part1);
      }
    }

    return null;
  }

  static DateTime? _tryBuildDate(int? year, int? month, int? day) {
    if (year == null || month == null || day == null) return null;
    if (year < 1990 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
      return null;
    }
    final candidate = DateTime(year, month, day);
    if (candidate.year != year ||
        candidate.month != month ||
        candidate.day != day) {
      return null;
    }
    return candidate;
  }

  static ({String prefix, int amountMinor})? _extractTrailingAmount(
    String line,
    int minorDigits, {
    required bool allowBareInteger,
  }) {
    final match = _trailingAmountRegex.firstMatch(line);
    if (match == null) return null;
    final token = match.group(1);
    if (token == null || token.trim().isEmpty) return null;

    final amountMinor = _parseMinorUnits(
      token,
      minorDigits,
      allowBareInteger: allowBareInteger,
    );
    if (amountMinor == null) return null;

    final prefix = line.substring(0, match.start).trim();
    return (prefix: prefix, amountMinor: amountMinor);
  }

  static int? _parseMinorUnits(
    String rawToken,
    int minorDigits, {
    required bool allowBareInteger,
  }) {
    final hasCurrency = _currencyMarkerRegex.hasMatch(rawToken);
    final cleaned = rawToken
        .replaceAll(_currencyMarkerRegex, '')
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return null;

    var factor = 1;
    for (var i = 0; i < minorDigits; i++) {
      factor *= 10;
    }

    if (cleaned.contains('.')) {
      final noCommas = cleaned.replaceAll(',', '');
      final parts = noCommas.split('.');
      if (parts.length != 2) return null;
      final wholeStr = parts[0];
      final fracStr = parts[1];
      if (wholeStr.isEmpty || fracStr.isEmpty) return null;
      if (wholeStr.length > 9) return null;
      final whole = int.tryParse(wholeStr);
      if (whole == null) return null;

      if (minorDigits == 0) {
        if (fracStr.length > 2 || int.tryParse(fracStr) == null) return null;
        return whole;
      }

      if (fracStr.length > minorDigits) return null;
      final frac = int.tryParse(fracStr.padRight(minorDigits, '0'));
      if (frac == null) return null;
      return whole * factor + frac;
    }

    if (cleaned.contains(',')) {
      if (_thousandsGroupingRegex.hasMatch(cleaned)) {
        if (minorDigits == 0 || hasCurrency || allowBareInteger) {
          final whole = int.tryParse(cleaned.replaceAll(',', ''));
          if (whole == null || whole > 999999999) return null;
          return whole * factor;
        }
        return null;
      }

      if (_decimalCommaRegex.hasMatch(cleaned)) {
        final parts = cleaned.split(',');
        final wholeStr = parts[0];
        final fracStr = parts[1];
        if (wholeStr.length > 9) return null;
        final whole = int.tryParse(wholeStr);
        if (whole == null) return null;
        if (minorDigits == 0) {
          return fracStr.length <= 2 ? whole : null;
        }
        if (fracStr.length > minorDigits) return null;
        final frac = int.tryParse(fracStr.padRight(minorDigits, '0'));
        if (frac == null) return null;
        return whole * factor + frac;
      }

      return null;
    }

    if (!RegExp(r'^[0-9]+$').hasMatch(cleaned)) return null;
    if (minorDigits == 0) {
      if (cleaned.length > 8) return null;
      return int.tryParse(cleaned);
    }
    if (hasCurrency || allowBareInteger) {
      if (cleaned.length > 6) return null;
      final whole = int.tryParse(cleaned);
      if (whole == null) return null;
      return whole * factor;
    }
    return null;
  }

  static OcrLineItem? _parseLineItem({
    required String prefix,
    required int amountMinor,
  }) {
    var itemName = prefix.trim();
    if (itemName.isEmpty) return null;
    if (!_letterRegex.hasMatch(itemName)) return null;
    if (_extractDateFromLine(itemName) != null) return null;
    if (_phoneLineRegex.hasMatch(itemName)) return null;

    var quantity = 1;
    final qtyMatch = _qtyPrefixRegex.firstMatch(itemName);
    if (qtyMatch != null) {
      final parsedQty = int.tryParse(qtyMatch.group(1)!);
      final rest = qtyMatch.group(2)!.trim();
      if (parsedQty != null &&
          parsedQty >= 1 &&
          rest.isNotEmpty &&
          _letterRegex.hasMatch(rest)) {
        quantity = parsedQty;
        itemName = rest;
      }
    }

    return OcrLineItem(
      name: itemName,
      amountMinor: amountMinor,
      quantity: quantity,
    );
  }
}
