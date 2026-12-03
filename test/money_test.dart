import 'package:fairledger/domain/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CurrencySpec', () {
    test('provides expected minorDigits across ISO-4217 0, 2, and 3 decimal currencies', () {
      expect(CurrencySpec.of('USD').minorDigits, 2);
      expect(CurrencySpec.of('usd').code, 'USD');
      expect(CurrencySpec.of('INR').symbol, '₹');
      expect(CurrencySpec.of('CHF').symbol, 'CHF ');
      expect(CurrencySpec.of('AED').minorDigits, 2);
      expect(CurrencySpec.of('CNY').minorDigits, 2);

      // 0-decimal ISO-4217 currencies
      for (final code in ['JPY', 'KRW', 'VND', 'CLP', 'ISK', 'XOF']) {
        expect(CurrencySpec.of(code).minorDigits, 0, reason: code);
        expect(CurrencySpec.of(code).minorFactor, 1, reason: code);
      }

      // 3-decimal ISO-4217 currencies
      for (final code in ['KWD', 'BHD', 'JOD', 'OMR', 'TND', 'IQD', 'LYD']) {
        expect(CurrencySpec.of(code).minorDigits, 3, reason: code);
        expect(CurrencySpec.of(code).minorFactor, 1000, reason: code);
      }
    });

    test('falls back cleanly for unlisted currency codes', () {
      final spec = CurrencySpec.of('xyz');
      expect(spec.code, 'XYZ');
      expect(spec.symbol, 'XYZ ');
      expect(spec.minorDigits, 2);
      expect(spec.minorFactor, 100);
    });
  });

  group('Money.parseMajor', () {
    test('parses valid major amounts across supported currencies', () {
      expect(Money.parseMajor('12.34', 'USD').minorUnits, 1234);
      expect(Money.parseMajor(' 12.5 ', 'USD').minorUnits, 1250);
      expect(Money.parseMajor('.50', 'EUR').minorUnits, 50);
      expect(Money.parseMajor('12.', 'GBP').minorUnits, 1200);
      expect(Money.parseMajor('0', 'USD').minorUnits, 0);
      expect(Money.parseMajor('-45.09', 'CAD').minorUnits, -4509);
      expect(Money.parseMajor('1250', 'JPY').minorUnits, 1250);
      expect(Money.parseMajor('-500', 'JPY').minorUnits, -500);
    });

    test('rejects over-precision decimals with FormatException', () {
      expect(
        () => Money.parseMajor('12.345', 'USD'),
        throwsFormatException,
      );
      expect(
        () => Money.parseMajor('1.999', 'EUR'),
        throwsFormatException,
      );
      expect(
        () => Money.parseMajor('10.5', 'JPY'),
        throwsFormatException,
      );
      expect(
        () => Money.parseMajor('10.0', 'JPY'),
        throwsFormatException,
      );
      expect(
        () => Money.parseMajor('0.001', 'INR'),
        throwsFormatException,
      );
    });

    test('rejects invalid characters and malformed inputs', () {
      const invalidInputs = [
        '',
        '   ',
        '-',
        '+',
        '.',
        '+12.34',
        '12..34',
        '12.3.4',
        '12.3a',
        r'$12.34',
        '1,234.56',
        '12.-3',
        '12.+3',
        '12 34',
        'NaN',
        'Infinity',
      ];
      for (final raw in invalidInputs) {
        expect(
          () => Money.parseMajor(raw, 'USD'),
          throwsFormatException,
          reason: 'Expected FormatException for "$raw"',
        );
      }
    });
  });

  group('Money formatting and arithmetic', () {
    test('formats positive, negative, zero, and zero-decimal values', () {
      const posUsd = Money(minorUnits: 1234567, currency: 'USD');
      const negUsd = Money(minorUnits: -1250, currency: 'USD');
      const zeroUsd = Money(minorUnits: 0, currency: 'USD');
      const jpy = Money(minorUnits: 1250000, currency: 'JPY');

      expect(posUsd.format(), r'$12,345.67');
      expect(posUsd.format(showSign: true), r'+$12,345.67');
      expect(negUsd.format(), r'-$12.50');
      expect(negUsd.format(showSign: true), r'-$12.50');
      expect(zeroUsd.format(showSign: true), r'$0.00');
      expect(jpy.format(), '¥1,250,000');
      expect(posUsd.toString(), r'$12,345.67');
    });

    test('supports addition, subtraction, equality, and currency guard', () {
      const a = Money(minorUnits: 1500, currency: 'USD');
      const b = Money(minorUnits: 450, currency: 'USD');
      const eur = Money(minorUnits: 450, currency: 'EUR');

      expect(a + b, const Money(minorUnits: 1950, currency: 'USD'));
      expect(a - b, const Money(minorUnits: 1050, currency: 'USD'));
      expect((a + b).hashCode, const Money(minorUnits: 1950, currency: 'USD').hashCode);
      expect(() => a + eur, throwsArgumentError);
      expect(() => a - eur, throwsArgumentError);
    });

    test('parses and formats 0-decimal and 3-decimal ISO-4217 currencies', () {
      final kwd = Money.parseMajor('12.345', 'KWD');
      expect(kwd.minorUnits, 12345);
      expect(kwd.format(), 'KWD 12.345');
      expect(() => Money.parseMajor('12.3456', 'KWD'), throwsFormatException);

      final vnd = Money.parseMajor('50000', 'VND');
      expect(vnd.minorUnits, 50000);
      expect(vnd.format(), '₫50,000');
      expect(() => Money.parseMajor('50.5', 'VND'), throwsFormatException);
    });
  });

  group('Money FX rational integer helpers', () {
    test('convertWithMicros handles cross-decimal currencies and half-up rounding deterministically', () {
      // $10.00 USD (2 decimals) -> JPY (0 decimals) @ 150.000000
      expect(
        Money.convertWithMicros(
          amountMinor: 1000,
          fromCurrency: 'USD',
          toCurrency: 'JPY',
          fxRateMicros: 150000000,
        ),
        1500,
      );

      // ¥100 JPY (0 decimals) -> USD (2 decimals) @ 0.006667 -> 0.6667 -> 67 cents
      expect(
        Money.convertWithMicros(
          amountMinor: 100,
          fromCurrency: 'JPY',
          toCurrency: 'USD',
          fxRateMicros: 6667,
        ),
        67,
      );

      // $10.00 USD (2 decimals) -> KWD (3 decimals) @ 0.307500 -> 3.075 KWD (3075 fils)
      expect(
        Money.convertWithMicros(
          amountMinor: 1000,
          fromCurrency: 'USD',
          toCurrency: 'KWD',
          fxRateMicros: 307500,
        ),
        3075,
      );

      // Symmetric half-up tie-breaking around zero
      expect(
        Money.convertWithMicros(
          amountMinor: 1,
          fromCurrency: 'USD',
          toCurrency: 'USD',
          fxRateMicros: 1500000,
        ),
        2,
      );
      expect(
        Money.convertWithMicros(
          amountMinor: -1,
          fromCurrency: 'USD',
          toCurrency: 'USD',
          fxRateMicros: 1500000,
        ),
        -2,
      );
      expect(
        Money.convertWithMicros(
          amountMinor: 0,
          fromCurrency: 'USD',
          toCurrency: 'KWD',
          fxRateMicros: 307500,
        ),
        0,
      );

      // Huge amount + 3-decimal target would overflow 64-bit int without BigInt
      expect(
        Money.convertWithMicros(
          amountMinor: 9000000000000,
          fromCurrency: 'USD',
          toCurrency: 'KWD',
          fxRateMicros: 150000000,
        ),
        13500000000000000,
      );

      expect(
        () => Money.convertWithMicros(
          amountMinor: 100,
          fromCurrency: 'USD',
          toCurrency: 'EUR',
          fxRateMicros: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => Money.convertWithMicros(
          amountMinor: 100,
          fromCurrency: 'USD',
          toCurrency: 'EUR',
          fxRateMicros: -100,
        ),
        throwsArgumentError,
      );
    });

    test('parseFxRateToMicros and formatFxRateMicros round-trip cleanly', () {
      expect(Money.parseFxRateToMicros('1.0850'), 1085000);
      expect(Money.parseFxRateToMicros('150'), 150000000);
      expect(Money.parseFxRateToMicros('.5'), 500000);
      expect(Money.parseFxRateToMicros('0.0066667'), 6667);

      expect(Money.formatFxRateMicros(1085000), '1.085');
      expect(Money.formatFxRateMicros(1000000), '1.00');
      expect(Money.formatFxRateMicros(6667), '0.006667');

      for (final bad in ['', '0', '0.0', '0.0000004', '-1.2', '1..2', 'abc']) {
        expect(
          () => Money.parseFxRateToMicros(bad),
          throwsFormatException,
          reason: 'Expected FormatException for "$bad"',
        );
      }
      expect(() => Money.formatFxRateMicros(0), throwsArgumentError);
      expect(Money.formatFxRateMicros(1000000, minFractionDigits: 0), '1');
    });

    test('convertWithMicros rounds accurately across JPY (0), USD (2), and KWD (3) boundaries', () {
      // JPY (0 decimals) -> KWD (3 decimals):
      // ¥1000 * 0.002050 = 2.050 KWD = 2050 fils
      expect(
        Money.convertWithMicros(
          amountMinor: 1000,
          fromCurrency: 'JPY',
          toCurrency: 'KWD',
          fxRateMicros: 2050,
        ),
        2050,
      );

      // KWD (3 decimals) -> JPY (0 decimals):
      // KWD 1.500 (1500 fils) * 487.804878 = 731.707317 -> 732 yen
      expect(
        Money.convertWithMicros(
          amountMinor: 1500,
          fromCurrency: 'KWD',
          toCurrency: 'JPY',
          fxRateMicros: 487804878,
        ),
        732,
      );

      // Exact half-up boundary KWD (3 decimals) -> JPY (0 decimals):
      // KWD 0.500 (500 fils) * 1.000000 = 0.5 -> 1 yen; -500 fils -> -1 yen
      expect(
        Money.convertWithMicros(
          amountMinor: 500,
          fromCurrency: 'KWD',
          toCurrency: 'JPY',
          fxRateMicros: 1000000,
        ),
        1,
      );
      expect(
        Money.convertWithMicros(
          amountMinor: -500,
          fromCurrency: 'KWD',
          toCurrency: 'JPY',
          fxRateMicros: 1000000,
        ),
        -1,
      );

      // KWD (3 decimals) -> USD (2 decimals):
      // KWD 1.005 (1005 fils) * 3.250000 = 3.26625 USD -> 327 cents
      expect(
        Money.convertWithMicros(
          amountMinor: 1005,
          fromCurrency: 'KWD',
          toCurrency: 'USD',
          fxRateMicros: 3250000,
        ),
        327,
      );
    });
  });
}
