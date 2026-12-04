import 'money.dart';

/// Pure-Dart builder and validator for payment deep links (UPI) and
/// shareable settlement summaries (`FEAT-P3-02`, `CORE-502`).
class PaymentLinkBuilder {
  const PaymentLinkBuilder._();

  static final RegExp _whitespaceRegex = RegExp(r'\s');
  static final RegExp _vpaFormatRegex = RegExp(
    r'^[a-zA-Z0-9._+-]+@[a-zA-Z0-9.-]+$',
  );

  /// Validates a UPI Virtual Payment Address (`user@provider`).
  ///
  /// Rejects empty strings, whitespace, ASCII control characters, missing or
  /// multiple `@` separators, and empty local/provider segments.
  static bool isValidUpiVpa(String vpa) {
    if (vpa.isEmpty) return false;
    if (_whitespaceRegex.hasMatch(vpa)) return false;
    for (final unit in vpa.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) return false;
    }

    final parts = vpa.split('@');
    if (parts.length != 2) return false;
    final user = parts[0];
    final provider = parts[1];
    if (user.isEmpty || provider.isEmpty) return false;
    if (provider.startsWith('.') || provider.endsWith('.')) return false;
    if (provider.contains('..')) return false;

    return _vpaFormatRegex.hasMatch(vpa);
  }

  /// Validates and normalizes an optional user payment handle stored in Settings.
  ///
  /// Empty/whitespace-only values normalize to `''` (clearing the handle).
  /// When `@` is present, strict UPI VPA validation is enforced.
  static String validateAndNormalizePaymentHandle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';

    for (final unit in trimmed.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) {
        throw const FormatException(
          'Payment handle cannot contain control characters',
        );
      }
    }

    if (trimmed.contains('@') && !isValidUpiVpa(trimmed)) {
      throw FormatException('Invalid UPI VPA: $raw');
    }

    return trimmed;
  }

  /// Formats positive [amountMinor] into a plain decimal major-unit string
  /// using exact integer math (never floating-point, no thousands separators).
  static String formatMinorDecimal(int amountMinor, String currency) {
    if (amountMinor <= 0) {
      throw ArgumentError.value(
        amountMinor,
        'amountMinor',
        'Amount must be positive',
      );
    }
    final normalizedCurrency = currency.trim().toUpperCase();
    if (normalizedCurrency.isEmpty) {
      throw ArgumentError.value(
        currency,
        'currency',
        'Currency cannot be empty',
      );
    }

    final spec = CurrencySpec.of(normalizedCurrency);
    final factor = spec.minorFactor;
    final whole = amountMinor ~/ factor;
    if (spec.minorDigits == 0) {
      return whole.toString();
    }
    final frac = (amountMinor % factor).toString().padLeft(spec.minorDigits, '0');
    return '$whole.$frac';
  }

  /// Builds a `upi://pay?...` deep-link URI with exact integer-derived decimal
  /// amount formatting.
  static Uri buildUpiUri({
    required String vpa,
    required String recipientName,
    required int amountMinor,
    String currency = 'INR',
    String transactionNote = 'FairLedger Settlement',
  }) {
    if (!isValidUpiVpa(vpa)) {
      throw ArgumentError.value(vpa, 'vpa', 'Invalid UPI VPA');
    }
    if (amountMinor <= 0) {
      throw ArgumentError.value(
        amountMinor,
        'amountMinor',
        'Amount must be positive',
      );
    }

    final normalizedCurrency = currency.trim().toUpperCase();
    if (normalizedCurrency.isEmpty) {
      throw ArgumentError.value(
        currency,
        'currency',
        'Currency cannot be empty',
      );
    }

    final cleanRecipient = recipientName.trim();
    final resolvedRecipient =
        cleanRecipient.isEmpty ? vpa.split('@').first : cleanRecipient;
    final cleanNote = transactionNote.trim();
    final resolvedNote =
        cleanNote.isEmpty ? 'FairLedger Settlement' : cleanNote;
    final amountStr = formatMinorDecimal(amountMinor, normalizedCurrency);

    return Uri(
      scheme: 'upi',
      host: 'pay',
      queryParameters: {
        'pa': vpa,
        'pn': resolvedRecipient,
        'am': amountStr,
        'cu': normalizedCurrency,
        'tn': resolvedNote,
      },
    );
  }

  /// Formats a human-readable shareable settlement summary string, e.g.:
  /// `"Settling $20.00 with Alice for Weekend Trip via FairLedger"`.
  static String buildSettlementShareSummary({
    required String groupName,
    required int amountMinor,
    required String currency,
    String? recipientName,
    String? methodLabel,
  }) {
    if (amountMinor <= 0) {
      throw ArgumentError.value(
        amountMinor,
        'amountMinor',
        'Amount must be positive',
      );
    }
    final normalizedCurrency = currency.trim().toUpperCase();
    if (normalizedCurrency.isEmpty) {
      throw ArgumentError.value(
        currency,
        'currency',
        'Currency cannot be empty',
      );
    }

    final formattedAmount = Money(
      minorUnits: amountMinor,
      currency: normalizedCurrency,
    ).format();

    final buffer = StringBuffer('Settling $formattedAmount');
    final cleanRecipient = recipientName?.trim() ?? '';
    if (cleanRecipient.isNotEmpty) {
      buffer.write(' with $cleanRecipient');
    }
    final cleanGroup = groupName.trim();
    if (cleanGroup.isNotEmpty) {
      buffer.write(' for $cleanGroup');
    }
    final cleanMethod = methodLabel?.trim() ?? '';
    if (cleanMethod.isNotEmpty) {
      buffer.write(' ($cleanMethod)');
    }
    buffer.write(' via FairLedger');
    return buffer.toString();
  }
}
