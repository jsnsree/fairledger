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
    'USD': CurrencySpec(code: 'USD', symbol: r'$', minorDigits: 2),
    'EUR': CurrencySpec(code: 'EUR', symbol: '€', minorDigits: 2),
    'GBP': CurrencySpec(code: 'GBP', symbol: '£', minorDigits: 2),
    'INR': CurrencySpec(code: 'INR', symbol: '₹', minorDigits: 2),
    'JPY': CurrencySpec(code: 'JPY', symbol: '¥', minorDigits: 0),
    'CAD': CurrencySpec(code: 'CAD', symbol: r'CA$', minorDigits: 2),
    'AUD': CurrencySpec(code: 'AUD', symbol: r'A$', minorDigits: 2),
    'SGD': CurrencySpec(code: 'SGD', symbol: r'S$', minorDigits: 2),
  };

  static CurrencySpec of(String code) {
    return supported[code.toUpperCase()] ??
        CurrencySpec(code: code.toUpperCase(), symbol: '${code.toUpperCase()} ');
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
