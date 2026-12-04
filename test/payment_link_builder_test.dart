import 'package:fairledger/domain/payment_link_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PaymentLinkBuilder.isValidUpiVpa', () {
    test('accepts standard and punctuated UPI VPAs', () {
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@okaxis'), isTrue);
      expect(PaymentLinkBuilder.isValidUpiVpa('me@okhdfc'), isTrue);
      expect(
        PaymentLinkBuilder.isValidUpiVpa('bob.smith+pay_1-2@sbi.bank'),
        isTrue,
      );
      expect(PaymentLinkBuilder.isValidUpiVpa('9876543210@upi'), isTrue);
    });

    test('rejects empty, whitespace, malformed domains, missing local, and control chars', () {
      expect(PaymentLinkBuilder.isValidUpiVpa(''), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('   '), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('bad vpa@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa(' alice@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@okaxis '), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('aliceokaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('a@b@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@.okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@okaxis.'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice@ok..axis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice\n@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice\x00@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice\x7F@okaxis'), isFalse);
      expect(PaymentLinkBuilder.isValidUpiVpa('alice!@okaxis'), isFalse);
    });
  });

  group('PaymentLinkBuilder.validateAndNormalizePaymentHandle', () {
    test('normalizes blank values to empty and trims valid VPAs or non-UPI handles', () {
      expect(PaymentLinkBuilder.validateAndNormalizePaymentHandle(''), '');
      expect(PaymentLinkBuilder.validateAndNormalizePaymentHandle('   \t '), '');
      expect(
        PaymentLinkBuilder.validateAndNormalizePaymentHandle('  me@okhdfc  '),
        'me@okhdfc',
      );
      expect(
        PaymentLinkBuilder.validateAndNormalizePaymentHandle('  \$alicepay  '),
        r'$alicepay',
      );
    });

    test('throws FormatException on invalid VPA with @ or control characters', () {
      expect(
        () => PaymentLinkBuilder.validateAndNormalizePaymentHandle('bad vpa@'),
        throwsFormatException,
      );
      expect(
        () => PaymentLinkBuilder.validateAndNormalizePaymentHandle('alice@.bank'),
        throwsFormatException,
      );
      expect(
        () => PaymentLinkBuilder.validateAndNormalizePaymentHandle('@okaxis'),
        throwsFormatException,
      );
      expect(
        () => PaymentLinkBuilder.validateAndNormalizePaymentHandle('alice\n@okaxis'),
        throwsFormatException,
      );
      expect(
        () => PaymentLinkBuilder.validateAndNormalizePaymentHandle('alice\x07handle'),
        throwsFormatException,
      );
    });
  });

  group('PaymentLinkBuilder.buildUpiUri & formatMinorDecimal', () {
    test('formats exact 2-decimal major units without floating-point drift', () {
      expect(PaymentLinkBuilder.formatMinorDecimal(50, 'INR'), '0.50');
      expect(PaymentLinkBuilder.formatMinorDecimal(12500, 'INR'), '125.00');
      expect(PaymentLinkBuilder.formatMinorDecimal(12550, 'INR'), '125.50');
      expect(PaymentLinkBuilder.formatMinorDecimal(500, 'JPY'), '500');
      expect(PaymentLinkBuilder.formatMinorDecimal(1050, 'KWD'), '1.050');

      final uri50 = PaymentLinkBuilder.buildUpiUri(
        vpa: 'alice@okaxis',
        recipientName: 'Alice',
        amountMinor: 50,
      );
      expect(uri50.queryParameters['am'], '0.50');

      final uri12500 = PaymentLinkBuilder.buildUpiUri(
        vpa: 'alice@okaxis',
        recipientName: 'Alice',
        amountMinor: 12500,
      );
      expect(uri12500.queryParameters['am'], '125.00');

      final uri12550 = PaymentLinkBuilder.buildUpiUri(
        vpa: 'alice@okaxis',
        recipientName: 'Alice',
        amountMinor: 12550,
      );
      expect(uri12550.queryParameters['am'], '125.50');
      expect(uri12550.toString(), isNot(contains('am=125.5&')));
    });

    test('properly encodes recipient name and transaction note with fallbacks', () {
      final uri = PaymentLinkBuilder.buildUpiUri(
        vpa: 'alice@okaxis',
        recipientName: 'Alice & Bob',
        amountMinor: 12550,
        currency: 'inr',
        transactionNote: 'FairLedger: Goa Trip & Dinner',
      );

      expect(uri.scheme, 'upi');
      expect(uri.host, 'pay');
      expect(uri.queryParameters['pa'], 'alice@okaxis');
      expect(uri.queryParameters['pn'], 'Alice & Bob');
      expect(uri.queryParameters['am'], '125.50');
      expect(uri.queryParameters['cu'], 'INR');
      expect(uri.queryParameters['tn'], 'FairLedger: Goa Trip & Dinner');

      final encoded = uri.toString();
      expect(encoded, startsWith('upi://pay?'));
      expect(encoded, contains('pn=Alice+%26+Bob'));
      expect(encoded, contains('tn=FairLedger%3A+Goa+Trip+%26+Dinner'));

      final fallbackUri = PaymentLinkBuilder.buildUpiUri(
        vpa: 'bob.pay@sbi',
        recipientName: '   ',
        amountMinor: 100,
        transactionNote: '   ',
      );
      expect(fallbackUri.queryParameters['pn'], 'bob.pay');
      expect(fallbackUri.queryParameters['tn'], 'FairLedger Settlement');
    });

    test('throws ArgumentError on invalid VPA, non-positive amount, or empty currency', () {
      expect(
        () => PaymentLinkBuilder.buildUpiUri(
          vpa: 'bad vpa@',
          recipientName: 'Alice',
          amountMinor: 100,
        ),
        throwsArgumentError,
      );
      expect(
        () => PaymentLinkBuilder.buildUpiUri(
          vpa: 'alice@okaxis',
          recipientName: 'Alice',
          amountMinor: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => PaymentLinkBuilder.buildUpiUri(
          vpa: 'alice@okaxis',
          recipientName: 'Alice',
          amountMinor: -500,
        ),
        throwsArgumentError,
      );
      expect(
        () => PaymentLinkBuilder.buildUpiUri(
          vpa: 'alice@okaxis',
          recipientName: 'Alice',
          amountMinor: 500,
          currency: '   ',
        ),
        throwsArgumentError,
      );
    });
  });

  group('PaymentLinkBuilder.buildSettlementShareSummary', () {
    test('formats clean-room shareable summary with and without optional labels', () {
      final full = PaymentLinkBuilder.buildSettlementShareSummary(
        groupName: 'Weekend Trip',
        amountMinor: 2000,
        currency: 'usd',
        recipientName: 'Alice',
        methodLabel: 'UPI',
      );
      expect(
        full,
        r'Settling $20.00 with Alice for Weekend Trip (UPI) via FairLedger',
      );

      final minimal = PaymentLinkBuilder.buildSettlementShareSummary(
        groupName: '   ',
        amountMinor: 5050,
        currency: 'INR',
      );
      expect(minimal, 'Settling ₹50.50 via FairLedger');

      // Clean-room branding invariant: zero competitor marks.
      final bannedMark = String.fromCharCodes(
        const [115, 112, 108, 105, 116, 119, 105, 115, 101],
      );
      expect(full.toLowerCase(), isNot(contains(bannedMark)));
      expect(minimal.toLowerCase(), isNot(contains(bannedMark)));
    });

    test('throws ArgumentError on non-positive amount or empty currency', () {
      expect(
        () => PaymentLinkBuilder.buildSettlementShareSummary(
          groupName: 'Trip',
          amountMinor: 0,
          currency: 'USD',
        ),
        throwsArgumentError,
      );
      expect(
        () => PaymentLinkBuilder.buildSettlementShareSummary(
          groupName: 'Trip',
          amountMinor: -10,
          currency: 'USD',
        ),
        throwsArgumentError,
      );
      expect(
        () => PaymentLinkBuilder.buildSettlementShareSummary(
          groupName: 'Trip',
          amountMinor: 100,
          currency: '',
        ),
        throwsArgumentError,
      );
    });
  });
}
