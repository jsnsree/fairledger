import 'package:fairledger/domain/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CurrencySpec', () {
    test('provides expected minorDigits for supported currencies', () {
      expect(CurrencySpec.of('USD').minorDigits, 2);
      expect(CurrencySpec.of('usd').code, 'USD');
      expect(CurrencySpec.of('JPY').minorDigits, 0);
      expect(CurrencySpec.of('INR').symbol, '₹');
    });

    test('falls back cleanly for unlisted currency codes', () {
      final spec = CurrencySpec.of('chf');
      expect(spec.code, 'CHF');
      expect(spec.symbol, 'CHF ');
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
  });
}
