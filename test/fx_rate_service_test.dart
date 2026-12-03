import 'dart:convert';

import 'package:fairledger/data/fx_rate_service.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<({Database rawDb, LocalDatabase localDb})> _openInMemoryFxDb() async {
  final rawDb = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: LocalDatabase.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS expenses (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            title TEXT NOT NULL,
            amount_minor INTEGER NOT NULL,
            currency TEXT NOT NULL,
            category TEXT NOT NULL,
            expense_date_millis INTEGER NOT NULL,
            split_mode TEXT NOT NULL,
            payers_json TEXT NOT NULL,
            splits_json TEXT NOT NULL,
            updated_by TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            notes TEXT,
            receipt_drive_file_id TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            fx_base_currency TEXT,
            fx_quote_currency TEXT,
            fx_rate_micros INTEGER,
            fx_rate_date TEXT,
            receipt_local_id TEXT,
            itemized_json TEXT,
            recurring_rule_id TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS fx_rates (
            base_currency TEXT NOT NULL,
            quote_currency TEXT NOT NULL,
            rate_date TEXT NOT NULL,
            rate_micros INTEGER NOT NULL,
            source TEXT NOT NULL,
            fetched_at_millis INTEGER NOT NULL,
            PRIMARY KEY (base_currency, quote_currency, rate_date)
          )
        ''');
      },
    ),
  );
  return (rawDb: rawDb, localDb: LocalDatabase(database: rawDb));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database rawDb;
  late LocalDatabase localDb;

  setUp(() async {
    final opened = await _openInMemoryFxDb();
    rawDb = opened.rawDb;
    localDb = opened.localDb;
  });

  tearDown(() async {
    await rawDb.close();
  });

  test('returns identity 1_000_000 immediately without HTTP calls', () async {
    var httpCalls = 0;
    final client = MockClient((request) async {
      httpCalls++;
      return http.Response('{}', 500);
    });
    final service = FxRateService(
      localDb: localDb,
      httpClient: client,
      nowProvider: () => DateTime.utc(2026, 12, 4, 10),
    );

    final quote = await service.getRate(fromCurrency: 'usd', toCurrency: 'USD');
    expect(quote, isNotNull);
    expect(quote!.rateMicros, 1000000);
    expect(quote.source, FxRateService.identitySource);
    expect(quote.isStale, isFalse);
    expect(httpCalls, 0);
  });

  test('fetches from Frankfurter zero-PII endpoint, caches direct + inverse, and hits cache on repeat', () async {
    var httpCalls = 0;
    Uri? requestedUri;
    final client = MockClient((request) async {
      httpCalls++;
      requestedUri = request.url;
      return http.Response(
        jsonEncode({
          'amount': 1.0,
          'base': 'EUR',
          'date': '2026-12-04',
          'rates': {
            'USD': 1.085,
            'GBP': 0.85,
            'JPY': 162.5,
          },
        }),
        200,
      );
    });

    final service = FxRateService(
      localDb: localDb,
      httpClient: client,
      nowProvider: () => DateTime.utc(2026, 12, 4, 12),
    );

    final eurUsd = await service.getRate(fromCurrency: 'EUR', toCurrency: 'USD');
    expect(httpCalls, 1);
    expect(
      requestedUri.toString(),
      'https://api.frankfurter.app/latest?from=EUR',
    );
    expect(eurUsd, isNotNull);
    expect(eurUsd!.rateMicros, 1085000);
    expect(eurUsd.rateDate, '2026-12-04');
    expect(eurUsd.source, FxRateService.frankfurterSource);
    expect(eurUsd.isStale, isFalse);

    // Repeat query for EUR->GBP hits SQLite cache with zero extra HTTP calls.
    final eurGbp = await service.getRate(fromCurrency: 'EUR', toCurrency: 'GBP');
    expect(httpCalls, 1);
    expect(eurGbp?.rateMicros, 850000);

    // Cached inverse USD->EUR also exists in SQLite.
    final cachedInv = await localDb.getFxRate('USD', 'EUR', '2026-12-04');
    expect(cachedInv, isNotNull);
    expect(cachedInv!.rateMicros, 921659);
  });

  test('falls back to latest cached rate (isStale: true) and cross rate when offline', () async {
    await localDb.upsertFxRates([
      FxRateRecord(
        baseCurrency: 'EUR',
        quoteCurrency: 'USD',
        rateDate: '2026-12-01',
        rateMicros: 1080000,
        source: FxRateService.frankfurterSource,
        fetchedAtMillis: DateTime.utc(2026, 12, 1, 12).millisecondsSinceEpoch,
      ),
      FxRateRecord(
        baseCurrency: 'EUR',
        quoteCurrency: 'GBP',
        rateDate: '2026-12-01',
        rateMicros: 864000,
        source: FxRateService.frankfurterSource,
        fetchedAtMillis: DateTime.utc(2026, 12, 1, 12).millisecondsSinceEpoch,
      ),
    ]);

    final offlineClient = MockClient(
      (_) async => throw http.ClientException('Offline'),
    );
    final service = FxRateService(
      localDb: localDb,
      httpClient: offlineClient,
      nowProvider: () => DateTime.utc(2026, 12, 4, 12),
    );

    final staleDirect =
        await service.getRate(fromCurrency: 'EUR', toCurrency: 'USD');
    expect(staleDirect, isNotNull);
    expect(staleDirect!.rateMicros, 1080000);
    expect(staleDirect.rateDate, '2026-12-01');
    expect(staleDirect.isStale, isTrue);

    // Cross-rate USD -> GBP via EUR pivot: 864000 / 1080000 = 0.800000
    final staleCross =
        await service.getRate(fromCurrency: 'USD', toCurrency: 'GBP');
    expect(staleCross, isNotNull);
    expect(staleCross!.rateMicros, 800000);
    expect(staleCross.isStale, isTrue);
  });

  test('returns null for unsupported uncached currency and supports manual rate + immutable expense snapshots', () async {
    final client = MockClient((request) async {
      if (request.url.queryParameters['from'] == 'AED') {
        return http.Response('{"message":"not found"}', 404);
      }
      return http.Response(
        jsonEncode({
          'amount': 1.0,
          'base': 'EUR',
          'date': '2026-12-04',
          'rates': {'USD': 1.1000},
        }),
        200,
      );
    });

    final service = FxRateService(
      localDb: localDb,
      httpClient: client,
      nowProvider: () => DateTime.utc(2026, 12, 4, 12),
    );

    // Unsupported Frankfurter currency with no cache -> null (triggers manual entry UI).
    expect(
      await service.getRate(fromCurrency: 'AED', toCurrency: 'USD'),
      isNull,
    );

    // Save manual rate.
    final savedManual = await service.saveManualRate(
      fromCurrency: 'AED',
      toCurrency: 'USD',
      rateMicros: 272294,
    );
    expect(savedManual.source, FxRateService.manualSource);
    expect(savedManual.isStale, isFalse);

    final resolvedManual =
        await service.getRate(fromCurrency: 'AED', toCurrency: 'USD');
    expect(resolvedManual?.rateMicros, 272294);

    // Historical expense FX snapshot is NEVER mutated when fx_rates refreshes.
    await localDb.upsertExpenseLww(
      const Expense(
        id: 'exp-hist',
        groupId: 'g-1',
        title: 'Historical Euro Dinner',
        amountMinor: 5000,
        currency: 'EUR',
        category: 'Food & Drink',
        expenseDateMillis: 1733000000000,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: 'alice', paidMinor: 5000)],
        splits: [ExpenseSplit(userId: 'alice', owedMinor: 5000)],
        updatedBy: 'alice',
        hlcTimestamp: '0001733000000000-0001-alice',
        fxBaseCurrency: 'EUR',
        fxQuoteCurrency: 'USD',
        fxRateMicros: 1050000,
        fxRateDate: '2026-11-20',
      ),
    );

    final refreshedEurUsd =
        await service.getRate(fromCurrency: 'EUR', toCurrency: 'USD');
    expect(refreshedEurUsd?.rateMicros, 1100000);

    final historicalExpense =
        (await localDb.getExpenses(groupId: 'g-1')).single;
    expect(historicalExpense.fxRateMicros, 1050000);
    expect(historicalExpense.fxRateDate, '2026-11-20');
  });

  test('fetchRatesForBase refreshes daily cache while historical expense FX snapshot stays immutable and rejects non-positive manual rates', () async {
    var currentDay = DateTime.utc(2026, 12, 4, 12);
    var rateForUsd = 1.085;
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'amount': 1.0,
          'base': 'EUR',
          'date':
              '${currentDay.year}-${currentDay.month.toString().padLeft(2, '0')}-${currentDay.day.toString().padLeft(2, '0')}',
          'rates': {
            'USD': rateForUsd,
            'JPY': 162.5,
          },
        }),
        200,
      );
    });

    final service = FxRateService(
      localDb: localDb,
      httpClient: client,
      nowProvider: () => currentDay,
    );
    addTearDown(service.dispose);

    final day1Quotes = await service.fetchRatesForBase('eur');
    expect(day1Quotes['USD']?.rateMicros, 1085000);
    expect(day1Quotes['JPY']?.rateMicros, 162500000);

    // Lock snapshot on expense at day 1 rate.
    await localDb.upsertExpenseLww(
      const Expense(
        id: 'exp-day1-lock',
        groupId: 'g-lock',
        title: 'Day 1 Hotel',
        amountMinor: 10000,
        currency: 'EUR',
        category: 'Lodging',
        expenseDateMillis: 1733313600000,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: 'alice', paidMinor: 10000)],
        splits: [ExpenseSplit(userId: 'alice', owedMinor: 10000)],
        updatedBy: 'alice',
        hlcTimestamp: '0001733313600000-0001-alice',
        fxBaseCurrency: 'EUR',
        fxQuoteCurrency: 'USD',
        fxRateMicros: 1085000,
        fxRateDate: '2026-12-04',
      ),
    );

    // Next day ECB rate jumps to 1.150.
    currentDay = DateTime.utc(2026, 12, 5, 12);
    rateForUsd = 1.15;
    final day2Usd = await service.getRate(fromCurrency: 'EUR', toCurrency: 'USD');
    expect(day2Usd?.rateMicros, 1150000);
    expect(day2Usd?.rateDate, '2026-12-05');

    // Locked expense snapshot remains untouched at 1.085 / 2026-12-04.
    final locked = (await localDb.getExpenses(groupId: 'g-lock')).single;
    expect(locked.fxRateMicros, 1085000);
    expect(locked.fxRateDate, '2026-12-04');

    // Guard against non-positive manual rate.
    await expectLater(
      service.saveManualRate(
        fromCurrency: 'EUR',
        toCurrency: 'USD',
        rateMicros: 0,
      ),
      throwsArgumentError,
    );
    await expectLater(
      service.saveManualRate(
        fromCurrency: 'EUR',
        toCurrency: 'USD',
        rateMicros: -500,
      ),
      throwsArgumentError,
    );
  });
}
