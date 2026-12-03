import 'package:intl/intl.dart';

/// Metadata for a supported ISO-4217 currency.
class CurrencySpec {
  const CurrencySpec({
    required this.code,
    required this.symbol,
    this.minorDigits = 2,
  });

  final String code;
  final String symbol;
  final int minorDigits;

  int get minorFactor {
    var factor = 1;
    for (var i = 0; i < minorDigits; i++) {
      factor *= 10;
    }
    return factor;
  }

  static const Map<String, CurrencySpec> supported = {
    // Primary quick-pick currencies (kept first for dropdown ergonomics)
    'USD': CurrencySpec(code: 'USD', symbol: r'$', minorDigits: 2),
    'EUR': CurrencySpec(code: 'EUR', symbol: '€', minorDigits: 2),
    'GBP': CurrencySpec(code: 'GBP', symbol: '£', minorDigits: 2),
    'INR': CurrencySpec(code: 'INR', symbol: '₹', minorDigits: 2),
    'JPY': CurrencySpec(code: 'JPY', symbol: '¥', minorDigits: 0),
    'CAD': CurrencySpec(code: 'CAD', symbol: r'CA$', minorDigits: 2),
    'AUD': CurrencySpec(code: 'AUD', symbol: r'A$', minorDigits: 2),
    'SGD': CurrencySpec(code: 'SGD', symbol: r'S$', minorDigits: 2),

    // Full ISO-4217 catalog (alphabetical)
    'AED': CurrencySpec(code: 'AED', symbol: 'AED ', minorDigits: 2),
    'AFN': CurrencySpec(code: 'AFN', symbol: 'AFN ', minorDigits: 2),
    'ALL': CurrencySpec(code: 'ALL', symbol: 'ALL ', minorDigits: 2),
    'AMD': CurrencySpec(code: 'AMD', symbol: 'AMD ', minorDigits: 2),
    'ANG': CurrencySpec(code: 'ANG', symbol: 'ANG ', minorDigits: 2),
    'AOA': CurrencySpec(code: 'AOA', symbol: 'AOA ', minorDigits: 2),
    'ARS': CurrencySpec(code: 'ARS', symbol: r'ARS$', minorDigits: 2),
    'AWG': CurrencySpec(code: 'AWG', symbol: 'AWG ', minorDigits: 2),
    'AZN': CurrencySpec(code: 'AZN', symbol: '₼', minorDigits: 2),
    'BAM': CurrencySpec(code: 'BAM', symbol: 'BAM ', minorDigits: 2),
    'BBD': CurrencySpec(code: 'BBD', symbol: r'Bds$', minorDigits: 2),
    'BDT': CurrencySpec(code: 'BDT', symbol: '৳', minorDigits: 2),
    'BGN': CurrencySpec(code: 'BGN', symbol: 'BGN ', minorDigits: 2),
    'BHD': CurrencySpec(code: 'BHD', symbol: 'BHD ', minorDigits: 3),
    'BIF': CurrencySpec(code: 'BIF', symbol: 'BIF ', minorDigits: 0),
    'BMD': CurrencySpec(code: 'BMD', symbol: r'BD$', minorDigits: 2),
    'BND': CurrencySpec(code: 'BND', symbol: r'B$', minorDigits: 2),
    'BOB': CurrencySpec(code: 'BOB', symbol: 'Bs ', minorDigits: 2),
    'BRL': CurrencySpec(code: 'BRL', symbol: r'R$', minorDigits: 2),
    'BSD': CurrencySpec(code: 'BSD', symbol: r'B$', minorDigits: 2),
    'BTN': CurrencySpec(code: 'BTN', symbol: 'Nu.', minorDigits: 2),
    'BWP': CurrencySpec(code: 'BWP', symbol: 'P ', minorDigits: 2),
    'BYN': CurrencySpec(code: 'BYN', symbol: 'Br ', minorDigits: 2),
    'BZD': CurrencySpec(code: 'BZD', symbol: r'BZ$', minorDigits: 2),
    'CDF': CurrencySpec(code: 'CDF', symbol: 'CDF ', minorDigits: 2),
    'CHF': CurrencySpec(code: 'CHF', symbol: 'CHF ', minorDigits: 2),
    'CLP': CurrencySpec(code: 'CLP', symbol: r'CLP$', minorDigits: 0),
    'CNY': CurrencySpec(code: 'CNY', symbol: 'CN¥', minorDigits: 2),
    'COP': CurrencySpec(code: 'COP', symbol: r'COP$', minorDigits: 2),
    'CRC': CurrencySpec(code: 'CRC', symbol: '₡', minorDigits: 2),
    'CUP': CurrencySpec(code: 'CUP', symbol: 'CUP ', minorDigits: 2),
    'CVE': CurrencySpec(code: 'CVE', symbol: 'CVE ', minorDigits: 2),
    'CZK': CurrencySpec(code: 'CZK', symbol: 'Kč ', minorDigits: 2),
    'DJF': CurrencySpec(code: 'DJF', symbol: 'DJF ', minorDigits: 0),
    'DKK': CurrencySpec(code: 'DKK', symbol: 'kr ', minorDigits: 2),
    'DOP': CurrencySpec(code: 'DOP', symbol: r'RD$', minorDigits: 2),
    'DZD': CurrencySpec(code: 'DZD', symbol: 'DZD ', minorDigits: 2),
    'EGP': CurrencySpec(code: 'EGP', symbol: 'E£', minorDigits: 2),
    'ERN': CurrencySpec(code: 'ERN', symbol: 'Nfk ', minorDigits: 2),
    'ETB': CurrencySpec(code: 'ETB', symbol: 'Br ', minorDigits: 2),
    'FJD': CurrencySpec(code: 'FJD', symbol: r'FJ$', minorDigits: 2),
    'FKP': CurrencySpec(code: 'FKP', symbol: 'FK£', minorDigits: 2),
    'GEL': CurrencySpec(code: 'GEL', symbol: '₾', minorDigits: 2),
    'GHS': CurrencySpec(code: 'GHS', symbol: '₵', minorDigits: 2),
    'GIP': CurrencySpec(code: 'GIP', symbol: 'GIP£', minorDigits: 2),
    'GMD': CurrencySpec(code: 'GMD', symbol: 'D ', minorDigits: 2),
    'GNF': CurrencySpec(code: 'GNF', symbol: 'GNF ', minorDigits: 0),
    'GTQ': CurrencySpec(code: 'GTQ', symbol: 'Q ', minorDigits: 2),
    'GYD': CurrencySpec(code: 'GYD', symbol: r'GY$', minorDigits: 2),
    'HKD': CurrencySpec(code: 'HKD', symbol: r'HK$', minorDigits: 2),
    'HNL': CurrencySpec(code: 'HNL', symbol: 'L ', minorDigits: 2),
    'HTG': CurrencySpec(code: 'HTG', symbol: 'G ', minorDigits: 2),
    'HUF': CurrencySpec(code: 'HUF', symbol: 'Ft ', minorDigits: 2),
    'IDR': CurrencySpec(code: 'IDR', symbol: 'Rp ', minorDigits: 2),
    'ILS': CurrencySpec(code: 'ILS', symbol: '₪', minorDigits: 2),
    'IQD': CurrencySpec(code: 'IQD', symbol: 'IQD ', minorDigits: 3),
    'IRR': CurrencySpec(code: 'IRR', symbol: 'IRR ', minorDigits: 2),
    'ISK': CurrencySpec(code: 'ISK', symbol: 'ISK ', minorDigits: 0),
    'JMD': CurrencySpec(code: 'JMD', symbol: r'J$', minorDigits: 2),
    'JOD': CurrencySpec(code: 'JOD', symbol: 'JOD ', minorDigits: 3),
    'KES': CurrencySpec(code: 'KES', symbol: 'KSh ', minorDigits: 2),
    'KGS': CurrencySpec(code: 'KGS', symbol: 'KGS ', minorDigits: 2),
    'KHR': CurrencySpec(code: 'KHR', symbol: '៛', minorDigits: 2),
    'KMF': CurrencySpec(code: 'KMF', symbol: 'KMF ', minorDigits: 0),
    'KRW': CurrencySpec(code: 'KRW', symbol: '₩', minorDigits: 0),
    'KWD': CurrencySpec(code: 'KWD', symbol: 'KWD ', minorDigits: 3),
    'KYD': CurrencySpec(code: 'KYD', symbol: r'CI$', minorDigits: 2),
    'KZT': CurrencySpec(code: 'KZT', symbol: '₸', minorDigits: 2),
    'LAK': CurrencySpec(code: 'LAK', symbol: '₭', minorDigits: 2),
    'LBP': CurrencySpec(code: 'LBP', symbol: 'LBP ', minorDigits: 2),
    'LKR': CurrencySpec(code: 'LKR', symbol: 'Rs ', minorDigits: 2),
    'LRD': CurrencySpec(code: 'LRD', symbol: r'L$', minorDigits: 2),
    'LSL': CurrencySpec(code: 'LSL', symbol: 'L ', minorDigits: 2),
    'LYD': CurrencySpec(code: 'LYD', symbol: 'LYD ', minorDigits: 3),
    'MAD': CurrencySpec(code: 'MAD', symbol: 'MAD ', minorDigits: 2),
    'MDL': CurrencySpec(code: 'MDL', symbol: 'MDL ', minorDigits: 2),
    'MGA': CurrencySpec(code: 'MGA', symbol: 'Ar ', minorDigits: 2),
    'MKD': CurrencySpec(code: 'MKD', symbol: 'MKD ', minorDigits: 2),
    'MMK': CurrencySpec(code: 'MMK', symbol: 'Ks ', minorDigits: 2),
    'MNT': CurrencySpec(code: 'MNT', symbol: '₮', minorDigits: 2),
    'MOP': CurrencySpec(code: 'MOP', symbol: r'MOP$', minorDigits: 2),
    'MRU': CurrencySpec(code: 'MRU', symbol: 'UM ', minorDigits: 2),
    'MUR': CurrencySpec(code: 'MUR', symbol: 'MUR ', minorDigits: 2),
    'MVR': CurrencySpec(code: 'MVR', symbol: 'Rf ', minorDigits: 2),
    'MWK': CurrencySpec(code: 'MWK', symbol: 'MK ', minorDigits: 2),
    'MXN': CurrencySpec(code: 'MXN', symbol: r'MX$', minorDigits: 2),
    'MYR': CurrencySpec(code: 'MYR', symbol: 'RM ', minorDigits: 2),
    'MZN': CurrencySpec(code: 'MZN', symbol: 'MT ', minorDigits: 2),
    'NAD': CurrencySpec(code: 'NAD', symbol: r'N$', minorDigits: 2),
    'NGN': CurrencySpec(code: 'NGN', symbol: '₦', minorDigits: 2),
    'NIO': CurrencySpec(code: 'NIO', symbol: r'C$', minorDigits: 2),
    'NOK': CurrencySpec(code: 'NOK', symbol: 'kr ', minorDigits: 2),
    'NPR': CurrencySpec(code: 'NPR', symbol: 'NPR ', minorDigits: 2),
    'NZD': CurrencySpec(code: 'NZD', symbol: r'NZ$', minorDigits: 2),
    'OMR': CurrencySpec(code: 'OMR', symbol: 'OMR ', minorDigits: 3),
    'PAB': CurrencySpec(code: 'PAB', symbol: 'B/.', minorDigits: 2),
    'PEN': CurrencySpec(code: 'PEN', symbol: 'S/ ', minorDigits: 2),
    'PGK': CurrencySpec(code: 'PGK', symbol: 'K ', minorDigits: 2),
    'PHP': CurrencySpec(code: 'PHP', symbol: '₱', minorDigits: 2),
    'PKR': CurrencySpec(code: 'PKR', symbol: 'PKR ', minorDigits: 2),
    'PLN': CurrencySpec(code: 'PLN', symbol: 'zł ', minorDigits: 2),
    'PYG': CurrencySpec(code: 'PYG', symbol: '₲', minorDigits: 0),
    'QAR': CurrencySpec(code: 'QAR', symbol: 'QAR ', minorDigits: 2),
    'RON': CurrencySpec(code: 'RON', symbol: 'RON ', minorDigits: 2),
    'RSD': CurrencySpec(code: 'RSD', symbol: 'RSD ', minorDigits: 2),
    'RUB': CurrencySpec(code: 'RUB', symbol: '₽', minorDigits: 2),
    'RWF': CurrencySpec(code: 'RWF', symbol: 'RWF ', minorDigits: 0),
    'SAR': CurrencySpec(code: 'SAR', symbol: 'SAR ', minorDigits: 2),
    'SBD': CurrencySpec(code: 'SBD', symbol: r'SI$', minorDigits: 2),
    'SCR': CurrencySpec(code: 'SCR', symbol: 'SCR ', minorDigits: 2),
    'SDG': CurrencySpec(code: 'SDG', symbol: 'SDG ', minorDigits: 2),
    'SEK': CurrencySpec(code: 'SEK', symbol: 'kr ', minorDigits: 2),
    'SHP': CurrencySpec(code: 'SHP', symbol: 'SH£', minorDigits: 2),
    'SLE': CurrencySpec(code: 'SLE', symbol: 'Le ', minorDigits: 2),
    'SOS': CurrencySpec(code: 'SOS', symbol: 'SOS ', minorDigits: 2),
    'SRD': CurrencySpec(code: 'SRD', symbol: r'SR$', minorDigits: 2),
    'SSP': CurrencySpec(code: 'SSP', symbol: 'SSP ', minorDigits: 2),
    'STN': CurrencySpec(code: 'STN', symbol: 'Db ', minorDigits: 2),
    'SYP': CurrencySpec(code: 'SYP', symbol: 'SYP ', minorDigits: 2),
    'SZL': CurrencySpec(code: 'SZL', symbol: 'E ', minorDigits: 2),
    'THB': CurrencySpec(code: 'THB', symbol: '฿', minorDigits: 2),
    'TJS': CurrencySpec(code: 'TJS', symbol: 'TJS ', minorDigits: 2),
    'TMT': CurrencySpec(code: 'TMT', symbol: 'TMT ', minorDigits: 2),
    'TND': CurrencySpec(code: 'TND', symbol: 'TND ', minorDigits: 3),
    'TOP': CurrencySpec(code: 'TOP', symbol: r'T$', minorDigits: 2),
    'TRY': CurrencySpec(code: 'TRY', symbol: '₺', minorDigits: 2),
    'TTD': CurrencySpec(code: 'TTD', symbol: r'TT$', minorDigits: 2),
    'TWD': CurrencySpec(code: 'TWD', symbol: r'NT$', minorDigits: 2),
    'TZS': CurrencySpec(code: 'TZS', symbol: 'TZS ', minorDigits: 2),
    'UAH': CurrencySpec(code: 'UAH', symbol: '₴', minorDigits: 2),
    'UGX': CurrencySpec(code: 'UGX', symbol: 'UGX ', minorDigits: 0),
    'UYU': CurrencySpec(code: 'UYU', symbol: r'$U', minorDigits: 2),
    'UZS': CurrencySpec(code: 'UZS', symbol: 'UZS ', minorDigits: 2),
    'VES': CurrencySpec(code: 'VES', symbol: 'Bs.S ', minorDigits: 2),
    'VND': CurrencySpec(code: 'VND', symbol: '₫', minorDigits: 0),
    'VUV': CurrencySpec(code: 'VUV', symbol: 'VT ', minorDigits: 0),
    'WST': CurrencySpec(code: 'WST', symbol: r'WS$', minorDigits: 2),
    'XAF': CurrencySpec(code: 'XAF', symbol: 'FCFA ', minorDigits: 0),
    'XCD': CurrencySpec(code: 'XCD', symbol: r'EC$', minorDigits: 2),
    'XOF': CurrencySpec(code: 'XOF', symbol: 'CFA ', minorDigits: 0),
    'XPF': CurrencySpec(code: 'XPF', symbol: 'CFPF ', minorDigits: 0),
    'YER': CurrencySpec(code: 'YER', symbol: 'YER ', minorDigits: 2),
    'ZAR': CurrencySpec(code: 'ZAR', symbol: 'R ', minorDigits: 2),
    'ZMW': CurrencySpec(code: 'ZMW', symbol: 'ZK ', minorDigits: 2),
    'ZWG': CurrencySpec(code: 'ZWG', symbol: 'ZiG ', minorDigits: 2),
    'ZWL': CurrencySpec(code: 'ZWL', symbol: 'ZWL ', minorDigits: 2),
  };

  static CurrencySpec of(String code) {
    final normalized = code.trim().toUpperCase();
    return supported[normalized] ??
        CurrencySpec(code: normalized, symbol: '$normalized ');
  }
}

/// Exact integer-based monetary value stored in minor units (e.g. cents).
class Money {
  const Money({
    required this.minorUnits,
    required this.currency,
  });

  final int minorUnits;
  final String currency;

  CurrencySpec get spec => CurrencySpec.of(currency);

  static final RegExp _digitsOnly = RegExp(r'^[0-9]+$');

  /// Parses a human-entered decimal string (e.g. "12.50") without floating-point drift.
  static Money parseMajor(String input, String currency) {
    final spec = CurrencySpec.of(currency);
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Amount cannot be empty');
    }
    final negative = trimmed.startsWith('-');
    final unsigned = negative ? trimmed.substring(1) : trimmed;
    if (unsigned.isEmpty) {
      throw FormatException('Invalid monetary amount: $input');
    }
    final parts = unsigned.split('.');
    if (parts.length > 2) {
      throw FormatException('Invalid monetary amount: $input');
    }

    final wholeStr = parts[0];
    final fracStr = parts.length == 2 ? parts[1] : '';
    if (wholeStr.isEmpty && fracStr.isEmpty) {
      throw FormatException('Invalid monetary amount: $input');
    }
    if (wholeStr.isNotEmpty && !_digitsOnly.hasMatch(wholeStr)) {
      throw FormatException('Invalid monetary amount: $input');
    }
    if (fracStr.isNotEmpty && !_digitsOnly.hasMatch(fracStr)) {
      throw FormatException('Invalid monetary amount: $input');
    }
    if (fracStr.length > spec.minorDigits) {
      throw FormatException(
        'Too many decimal places for ${spec.code} (max ${spec.minorDigits}): $input',
      );
    }

    final wholePart = wholeStr.isEmpty ? 0 : int.parse(wholeStr);
    final paddedFrac = fracStr.padRight(spec.minorDigits, '0');
    final fracPart = paddedFrac.isEmpty ? 0 : int.parse(paddedFrac);
    final total = wholePart * spec.minorFactor + fracPart;
    return Money(minorUnits: negative ? -total : total, currency: spec.code);
  }

  /// Pure-integer rational FX conversion using [BigInt] and half-up rounding (ADR-005).
  ///
  /// Converts [amountMinor] from [fromCurrency] to [toCurrency] using
  /// [fxRateMicros] (`major(toCurrency) / major(fromCurrency) * 1_000_000`).
  static int convertWithMicros({
    required int amountMinor,
    required String fromCurrency,
    required String toCurrency,
    required int fxRateMicros,
  }) {
    if (fxRateMicros <= 0) {
      throw ArgumentError.value(
        fxRateMicros,
        'fxRateMicros',
        'FX rate micros must be positive',
      );
    }
    if (amountMinor == 0) return 0;

    final sourceSpec = CurrencySpec.of(fromCurrency);
    final targetSpec = CurrencySpec.of(toCurrency);
    final sign = amountMinor < 0 ? -1 : 1;
    final absAmount = BigInt.from(amountMinor).abs();
    final pow10Target = BigInt.from(10).pow(targetSpec.minorDigits);
    final pow10Source = BigInt.from(10).pow(sourceSpec.minorDigits);

    final numerator = absAmount * BigInt.from(fxRateMicros) * pow10Target;
    final denominator = BigInt.from(1000000) * pow10Source;
    final roundedAbs =
        (numerator + (denominator ~/ BigInt.two)) ~/ denominator;
    return roundedAbs.toInt() * sign;
  }

  /// Parses a human-entered FX rate string (e.g. "1.0850") into integer micros
  /// (`rate * 1_000_000`) without floating-point arithmetic.
  static int parseFxRateToMicros(String rawRate) {
    final trimmed = rawRate.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('FX rate cannot be empty');
    }
    if (trimmed.startsWith('-') || trimmed.startsWith('+')) {
      throw FormatException('FX rate must be positive: $rawRate');
    }
    final parts = trimmed.split('.');
    if (parts.length > 2) {
      throw FormatException('Invalid FX rate: $rawRate');
    }
    final wholeStr = parts[0];
    final fracStr = parts.length == 2 ? parts[1] : '';
    if (wholeStr.isEmpty && fracStr.isEmpty) {
      throw FormatException('Invalid FX rate: $rawRate');
    }
    if (wholeStr.isNotEmpty && !_digitsOnly.hasMatch(wholeStr)) {
      throw FormatException('Invalid FX rate: $rawRate');
    }
    if (fracStr.isNotEmpty && !_digitsOnly.hasMatch(fracStr)) {
      throw FormatException('Invalid FX rate: $rawRate');
    }

    final whole = wholeStr.isEmpty ? 0 : int.parse(wholeStr);
    final String sixDigits;
    var roundUp = false;
    if (fracStr.length <= 6) {
      sixDigits = fracStr.padRight(6, '0');
    } else {
      sixDigits = fracStr.substring(0, 6);
      roundUp = fracStr.codeUnitAt(6) >= 0x35; // '5'..'9'
    }
    final frac = int.parse(sixDigits);
    final micros = whole * 1000000 + frac + (roundUp ? 1 : 0);
    if (micros <= 0) {
      throw FormatException('FX rate must be greater than zero: $rawRate');
    }
    return micros;
  }

  /// Formats integer FX rate micros (`1_085_000` -> `"1.085"`).
  static String formatFxRateMicros(
    int rateMicros, {
    int minFractionDigits = 2,
  }) {
    if (rateMicros <= 0) {
      throw ArgumentError.value(
        rateMicros,
        'rateMicros',
        'FX rate micros must be positive',
      );
    }
    if (minFractionDigits < 0 || minFractionDigits > 6) {
      throw ArgumentError.value(
        minFractionDigits,
        'minFractionDigits',
        'Must be between 0 and 6',
      );
    }
    final whole = rateMicros ~/ 1000000;
    final fracPadded = (rateMicros % 1000000).toString().padLeft(6, '0');
    var end = fracPadded.length;
    while (end > minFractionDigits && fracPadded.codeUnitAt(end - 1) == 0x30) {
      end--;
    }
    if (end == 0) {
      return whole.toString();
    }
    return '$whole.${fracPadded.substring(0, end)}';
  }

  String format({bool showSign = false}) {
    final isNeg = minorUnits < 0;
    final absUnits = minorUnits.abs();
    final factor = spec.minorFactor;
    final whole = absUnits ~/ factor;
    final frac = absUnits % factor;

    final wholeFormatted = NumberFormat('#,##0').format(whole);
    final valueStr = spec.minorDigits == 0
        ? wholeFormatted
        : '$wholeFormatted.${frac.toString().padLeft(spec.minorDigits, '0')}';

    final prefix = isNeg
        ? '-'
        : showSign && minorUnits > 0
            ? '+'
            : '';
    return '$prefix${spec.symbol}$valueStr';
  }

  Money operator +(Money other) {
    if (currency != other.currency) {
      throw ArgumentError('Currency mismatch: $currency vs ${other.currency}');
    }
    return Money(minorUnits: minorUnits + other.minorUnits, currency: currency);
  }

  Money operator -(Money other) {
    if (currency != other.currency) {
      throw ArgumentError('Currency mismatch: $currency vs ${other.currency}');
    }
    return Money(minorUnits: minorUnits - other.minorUnits, currency: currency);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Money &&
          minorUnits == other.minorUnits &&
          currency == other.currency;

  @override
  int get hashCode => Object.hash(minorUnits, currency);

  @override
  String toString() => format();
}
