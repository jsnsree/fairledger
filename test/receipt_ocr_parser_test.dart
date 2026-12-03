import 'package:fairledger/data/receipt_ocr_service.dart';
import 'package:fairledger/domain/receipt_ocr_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ReceiptOcrParser', () {
    test('parses printed grocery receipt with YYYY-MM-DD, subtotal, tax, bottom-most GRAND TOTAL, and filters footer/payment rows', () {
      const rawText = '''
CUSTOMER COPY
Tel: (415) 555-0192
GREEN VALLEY MARKET
2026-12-03 14:22
2x Organic Milk      \$4.99
Sourdough Bread      \$3.50
Total Items          2
You Saved            \$1.00
Subtotal             \$8.49
Sales Tax            \$0.76
TOTAL                \$9.25
GRAND TOTAL          \$9.25
VISA ****1234        \$9.25
Change               \$0.00
Thank You!
''';

      final draft = ReceiptOcrParser.parseText(rawText);

      expect(draft.merchantTitle, 'GREEN VALLEY MARKET');
      expect(draft.receiptDate, DateTime(2026, 12, 3));
      expect(draft.subtotalMinor, 849);
      expect(draft.taxMinor, 76);
      expect(draft.tipMinor, isNull);
      expect(draft.grandTotalMinor, 925);
      expect(draft.confidenceNote, isNull);
      expect(draft.lineItems.length, 2);
      expect(draft.lineItems[0].quantity, 2);
      expect(draft.lineItems[0].name, 'Organic Milk');
      expect(draft.lineItems[0].amountMinor, 499);
      expect(draft.lineItems[1].quantity, 1);
      expect(draft.lineItems[1].name, 'Sourdough Bread');
      expect(draft.lineItems[1].amountMinor, 350);
    });

    test('parses restaurant receipt with MM/DD/YYYY, next-line subtotal, multi-tax, tip, and ignores suggested tip guide', () {
      const rawText = '''
BISTRO LUNA
12/04/2026
Tax ID 99-1234567
Pasta Carbonara 18.00
Tiramisu 8.50
Subtotal
26.50
GST 1.33
PST 1.86
Tip 5.00
Suggested Tip 18% 4.77
Total 29.69
Grand Total \$34.69
Cash 40.00
Change 5.31
''';

      final draft = ReceiptOcrParser.parseText(rawText);

      expect(draft.merchantTitle, 'BISTRO LUNA');
      expect(draft.receiptDate, DateTime(2026, 12, 4));
      expect(draft.subtotalMinor, 2650);
      expect(draft.taxMinor, 319);
      expect(draft.tipMinor, 500);
      expect(draft.grandTotalMinor, 3469);
      expect(draft.confidenceNote, isNull);
      expect(draft.lineItems.map((i) => i.name).toList(), [
        'Pasta Carbonara',
        'Tiramisu',
      ]);
      expect(draft.lineItems.map((i) => i.amountMinor).toList(), [1800, 850]);
    });

    test('parses named-month date format (Dec 01, 2026)', () {
      const rawText = '''
CAFE SOL
Dec 01, 2026
Espresso \$3.50
Grand Total \$3.50
''';

      final draft = ReceiptOcrParser.parseText(rawText);

      expect(draft.merchantTitle, 'CAFE SOL');
      expect(draft.receiptDate, DateTime(2026, 12, 1));
      expect(draft.grandTotalMinor, 350);
      expect(draft.lineItems.single.name, 'Espresso');
      expect(draft.confidenceNote, isNull);
    });

    test(r'parses multi-currency symbols ($, €, £, ₹, ¥) and 0/3-decimal currencies (JPY, KWD)', () {
      // USD ($)
      final usd = ReceiptOcrParser.parseText(
        'Corner Deli\nBagel \$4.25\nTotal \$4.25',
      );
      expect(usd.lineItems.single.amountMinor, 425);
      expect(usd.grandTotalMinor, 425);

      // EUR (€) with decimal comma
      final eur = ReceiptOcrParser.parseText(
        'Boulangerie Paris\nCroissant €2,40\nTotal €2,40',
      );
      expect(eur.lineItems.single.amountMinor, 240);
      expect(eur.grandTotalMinor, 240);

      // GBP (£)
      final gbp = ReceiptOcrParser.parseText(
        'London Tea Room\nScone £3.75\nTotal £3.75',
      );
      expect(gbp.lineItems.single.amountMinor, 375);
      expect(gbp.grandTotalMinor, 375);

      // INR (₹) with thousands separator
      final inr = ReceiptOcrParser.parseText(
        'Spice House\nThali ₹1,250.00\nGrand Total ₹1,250.00',
      );
      expect(inr.lineItems.single.amountMinor, 125000);
      expect(inr.grandTotalMinor, 125000);

      // JPY (¥) with minorDigits: 0
      final jpy = ReceiptOcrParser.parseText(
        '''
Tokyo Ramen
2026-12-03
Tonkotsu Ramen ¥1,200
Gyoza ¥550
Tax ¥175
Total ¥1,925
''',
        minorDigits: 0,
      );
      expect(jpy.merchantTitle, 'Tokyo Ramen');
      expect(jpy.lineItems.map((i) => i.amountMinor).toList(), [1200, 550]);
      expect(jpy.taxMinor, 175);
      expect(jpy.grandTotalMinor, 1925);

      // KWD with minorDigits: 3
      final kwd = ReceiptOcrParser.parseText(
        '''
Kuwait Roasters
Arabic Coffee KWD 1.750
Dates KWD 2.500
Total KWD 4.250
''',
        minorDigits: 3,
      );
      expect(kwd.merchantTitle, 'Kuwait Roasters');
      expect(kwd.lineItems.map((i) => i.amountMinor).toList(), [1750, 2500]);
      expect(kwd.grandTotalMinor, 4250);
    });

    test('returns graceful lowConfidenceNote on blank, corrupted, unreadable, or sparse text without throwing', () {
      for (final raw in [
        '',
        '   \r\n\t  ',
        '### *** --- 0000 ???',
        '\u0000\ufffd !!! ???',
      ]) {
        final draft = ReceiptOcrParser.parseText(raw);
        expect(draft.confidenceNote, ReceiptOcrParser.lowConfidenceNote);
        expect(draft.hasAnyParsedFields, isFalse);
        expect(draft.grandTotalMinor, isNull);
        expect(draft.lineItems, isEmpty);
      }

      // Sparse receipt with only a merchant header still flags lowConfidenceNote.
      final sparse = ReceiptOcrParser.parseText('CORNER SHOP\nTHANK YOU');
      expect(sparse.merchantTitle, 'CORNER SHOP');
      expect(sparse.grandTotalMinor, isNull);
      expect(sparse.lineItems, isEmpty);
      expect(sparse.confidenceNote, ReceiptOcrParser.lowConfidenceNote);
    });
  });

  group('ReceiptOcrService', () {
    test('scanReceipt parses text from injected textExtractor and respects minorDigits', () async {
      final service = ReceiptOcrService(
        textExtractor: (imagePath) async => '''
KYOTO MATCHA BAR
2026-12-03
Matcha Latte ¥650
Dorayaki ¥350
Total ¥1,000
''',
      );
      addTearDown(service.dispose);

      final draft = await service.scanReceipt('/tmp/receipt.jpg', minorDigits: 0);
      expect(draft.merchantTitle, 'KYOTO MATCHA BAR');
      expect(draft.receiptDate, DateTime(2026, 12, 3));
      expect(draft.grandTotalMinor, 1000);
      expect(draft.lineItems.length, 2);
      expect(draft.confidenceNote, isNull);
    });

    test('scanReceipt falls back gracefully when textExtractor throws, returns empty, path is blank, or service is disposed', () async {
      final failingService = ReceiptOcrService(
        textExtractor: (_) async => throw StateError('ML Kit crashed'),
      );
      addTearDown(failingService.dispose);

      final failedDraft = await failingService.scanReceipt('/tmp/bad.jpg');
      expect(failedDraft.rawText, '');
      expect(failedDraft.confidenceNote, ReceiptOcrParser.lowConfidenceNote);
      expect(failedDraft.hasAnyParsedFields, isFalse);

      var extractorCalled = false;
      final blankService = ReceiptOcrService(
        textExtractor: (_) async {
          extractorCalled = true;
          return '   ';
        },
      );
      addTearDown(blankService.dispose);

      // Blank path short-circuits before calling extractor.
      final blankPathDraft = await blankService.scanReceipt('   ');
      expect(extractorCalled, isFalse);
      expect(blankPathDraft.confidenceNote, ReceiptOcrParser.lowConfidenceNote);

      // Empty extracted text returns lowConfidenceNote.
      final emptyTextDraft = await blankService.scanReceipt('/tmp/blank.jpg');
      expect(extractorCalled, isTrue);
      expect(emptyTextDraft.confidenceNote, ReceiptOcrParser.lowConfidenceNote);

      // Disposed service short-circuits gracefully.
      extractorCalled = false;
      await blankService.dispose();
      final disposedDraft = await blankService.scanReceipt('/tmp/after.jpg');
      expect(extractorCalled, isFalse);
      expect(disposedDraft.confidenceNote, ReceiptOcrParser.lowConfidenceNote);
    });
  });
}
