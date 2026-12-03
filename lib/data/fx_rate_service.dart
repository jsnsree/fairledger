import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'local_database.dart';

/// Resolved FX exchange rate quote (`baseCurrency -> quoteCurrency`).
class FxQuote {
  const FxQuote({
    required this.baseCurrency,
    required this.quoteCurrency,
    required this.rateDate,
    required this.rateMicros,
    required this.source,
    this.isStale = false,
    required this.fetchedAtMillis,
  });

  final String baseCurrency;
  final String quoteCurrency;
  final String rateDate;
  final int rateMicros;
  final String source;
  final bool isStale;
  final int fetchedAtMillis;

  factory FxQuote.fromRecord(
    FxRateRecord record, {
    required bool isStale,
  }) {
    return FxQuote(
      baseCurrency: record.baseCurrency,
      quoteCurrency: record.quoteCurrency,
      rateDate: record.rateDate,
      rateMicros: record.rateMicros,
      source: record.source,
      isStale: isStale,
      fetchedAtMillis: record.fetchedAtMillis,
    );
  }
}

/// Zero-PII daily FX rate fetcher & SQLite cache backed by Frankfurter / ECB.
class FxRateService {
  FxRateService({
    required LocalDatabase localDb,
    http.Client? httpClient,
    DateTime Function()? nowProvider,
  })  : _localDb = localDb,
        _httpClient = httpClient ?? http.Client(),
        _ownsClient = httpClient == null,
        _nowProvider = nowProvider ?? (() => DateTime.now().toUtc());

  static const int identityRateMicros = 1000000;
  static const String frankfurterHost = 'api.frankfurter.app';
  static const String frankfurterSource = 'frankfurter_ecb';
  static const String manualSource = 'manual';
  static const String identitySource = 'identity';
  static const Duration requestTimeout = Duration(seconds: 5);

  final LocalDatabase _localDb;
  final http.Client _httpClient;
  final bool _ownsClient;
  final DateTime Function() _nowProvider;

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }

  String _normalizeCurrency(String code) {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) {
      throw ArgumentError.value(code, 'currency', 'Currency code cannot be empty');
    }
    return normalized;
  }

  String _formatDate(DateTime dt) {
    final utc = dt.toUtc();
    final y = utc.year.toString().padLeft(4, '0');
    final m = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  int? _numToMicros(Object? raw) {
    if (raw is! num) return null;
    final asDouble = raw.toDouble();
    if (!asDouble.isFinite || asDouble <= 0) return null;
    final micros = (asDouble * 1000000.0).round();
    return micros > 0 ? micros : null;
  }

  int _invertMicros(int rateMicros) {
    final numerator = BigInt.from(1000000) * BigInt.from(1000000);
    final divisor = BigInt.from(rateMicros);
    final inverted = (numerator + (divisor ~/ BigInt.two)) ~/ divisor;
    return inverted.toInt();
  }

  /// Resolves an FX quote for [fromCurrency] -> [toCurrency]:
  /// 1) Identity (`1_000_000`) when currencies match.
  /// 2) Today's cached row in SQLite `fx_rates`.
  /// 3) Live Frankfurter/ECB fetch (zero PII, 5s timeout), caching direct & inverse pairs.
  /// 4) Most recent cached/cross rate (`isStale: true` if older date), or `null`.
  Future<FxQuote?> getRate({
    required String fromCurrency,
    required String toCurrency,
  }) async {
    final from = _normalizeCurrency(fromCurrency);
    final to = _normalizeCurrency(toCurrency);
    final now = _nowProvider().toUtc();
    final today = _formatDate(now);
    final nowMillis = now.millisecondsSinceEpoch;

    if (from == to) {
      return FxQuote(
        baseCurrency: from,
        quoteCurrency: to,
        rateDate: today,
        rateMicros: identityRateMicros,
        source: identitySource,
        isStale: false,
        fetchedAtMillis: nowMillis,
      );
    }

    final cachedToday = await _localDb.getFxRate(from, to, today);
    if (cachedToday != null && cachedToday.rateMicros > 0) {
      return FxQuote.fromRecord(cachedToday, isStale: false);
    }

    final latestCached = await _localDb.getLatestFxRate(from, to);
    if (latestCached != null && latestCached.rateMicros > 0) {
      final fetchedDay = _formatDate(
        DateTime.fromMillisecondsSinceEpoch(
          latestCached.fetchedAtMillis,
          isUtc: true,
        ),
      );
      if (fetchedDay == today) {
        return FxQuote.fromRecord(latestCached, isStale: false);
      }
    }

    final fetched = await _fetchAndCacheFromFrankfurter(
      baseCurrency: from,
      fetchedAtMillis: nowMillis,
    );
    final fresh = fetched?[to];
    if (fresh != null) {
      return FxQuote.fromRecord(fresh, isStale: false);
    }

    final fallback = latestCached ?? await _localDb.getLatestFxRate(from, to);
    if (fallback != null && fallback.rateMicros > 0) {
      return FxQuote.fromRecord(
        fallback,
        isStale: fallback.rateDate != today,
      );
    }

    return _findCrossRateFallback(
      fromCurrency: from,
      toCurrency: to,
      today: today,
    );
  }

  /// Fetches and caches all available ECB rates for [baseCurrency].
  Future<Map<String, FxQuote>> fetchRatesForBase(String baseCurrency) async {
    final base = _normalizeCurrency(baseCurrency);
    final nowMillis = _nowProvider().toUtc().millisecondsSinceEpoch;
    final fetched = await _fetchAndCacheFromFrankfurter(
      baseCurrency: base,
      fetchedAtMillis: nowMillis,
    );
    if (fetched == null) return const {};
    return {
      for (final entry in fetched.entries)
        entry.key: FxQuote.fromRecord(entry.value, isStale: false),
    };
  }

  /// Saves a user-entered manual FX rate in SQLite `fx_rates`.
  Future<FxQuote> saveManualRate({
    required String fromCurrency,
    required String toCurrency,
    required int rateMicros,
    String? rateDate,
  }) async {
    final from = _normalizeCurrency(fromCurrency);
    final to = _normalizeCurrency(toCurrency);
    if (rateMicros <= 0) {
      throw ArgumentError.value(
        rateMicros,
        'rateMicros',
        'FX rate micros must be positive',
      );
    }

    final now = _nowProvider().toUtc();
    final resolvedDate =
        (rateDate != null && rateDate.trim().isNotEmpty)
            ? rateDate.trim()
            : _formatDate(now);
    final record = FxRateRecord(
      baseCurrency: from,
      quoteCurrency: to,
      rateDate: resolvedDate,
      rateMicros: rateMicros,
      source: manualSource,
      fetchedAtMillis: now.millisecondsSinceEpoch,
    );
    await _localDb.upsertFxRate(record, overwriteExisting: true);
    return FxQuote.fromRecord(record, isStale: false);
  }

  Future<Map<String, FxRateRecord>?> _fetchAndCacheFromFrankfurter({
    required String baseCurrency,
    required int fetchedAtMillis,
  }) async {
    final uri = Uri.https(
      frankfurterHost,
      '/latest',
      <String, String>{'from': baseCurrency},
    );

    try {
      final response = await _httpClient.get(uri).timeout(requestTimeout);
      if (response.statusCode != 200) {
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final rawRates = decoded['rates'];
      if (rawRates is! Map) {
        return null;
      }

      final rawDate = decoded['date'];
      final rateDate = (rawDate is String && rawDate.trim().isNotEmpty)
          ? rawDate.trim()
          : _formatDate(
              DateTime.fromMillisecondsSinceEpoch(fetchedAtMillis, isUtc: true),
            );

      final directByQuote = <String, FxRateRecord>{};
      final directRecords = <FxRateRecord>[];
      final inverseRecords = <FxRateRecord>[];

      for (final entry in rawRates.entries) {
        final quote = entry.key.toString().trim().toUpperCase();
        if (quote.isEmpty) continue;
        final micros = _numToMicros(entry.value);
        if (micros == null) continue;

        final direct = FxRateRecord(
          baseCurrency: baseCurrency,
          quoteCurrency: quote,
          rateDate: rateDate,
          rateMicros: micros,
          source: frankfurterSource,
          fetchedAtMillis: fetchedAtMillis,
        );
        directByQuote[quote] = direct;
        directRecords.add(direct);

        if (quote != baseCurrency) {
          final invMicros = _invertMicros(micros);
          if (invMicros > 0) {
            inverseRecords.add(
              FxRateRecord(
                baseCurrency: quote,
                quoteCurrency: baseCurrency,
                rateDate: rateDate,
                rateMicros: invMicros,
                source: frankfurterSource,
                fetchedAtMillis: fetchedAtMillis,
              ),
            );
          }
        }
      }

      await _localDb.upsertFxRates(directRecords, overwriteExisting: true);
      await _localDb.upsertFxRates(inverseRecords, overwriteExisting: false);
      return directByQuote;
    } on TimeoutException {
      return null;
    } on http.ClientException {
      return null;
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<FxQuote?> _findCrossRateFallback({
    required String fromCurrency,
    required String toCurrency,
    required String today,
  }) async {
    const pivots = ['EUR', 'USD'];
    for (final pivot in pivots) {
      if (pivot == fromCurrency || pivot == toCurrency) continue;
      final pivotToFrom = await _localDb.getLatestFxRate(pivot, fromCurrency);
      final pivotToTo = await _localDb.getLatestFxRate(pivot, toCurrency);
      if (pivotToFrom == null ||
          pivotToTo == null ||
          pivotToFrom.rateMicros <= 0 ||
          pivotToTo.rateMicros <= 0) {
        continue;
      }
      if (pivotToFrom.source != frankfurterSource ||
          pivotToTo.source != frankfurterSource ||
          pivotToFrom.rateDate != pivotToTo.rateDate) {
        continue;
      }

      final numerator = BigInt.from(pivotToTo.rateMicros) * BigInt.from(1000000);
      final divisor = BigInt.from(pivotToFrom.rateMicros);
      final crossMicros =
          ((numerator + (divisor ~/ BigInt.two)) ~/ divisor).toInt();
      if (crossMicros <= 0) continue;

      return FxQuote(
        baseCurrency: fromCurrency,
        quoteCurrency: toCurrency,
        rateDate: pivotToTo.rateDate,
        rateMicros: crossMicros,
        source: frankfurterSource,
        isStale: pivotToTo.rateDate != today,
        fetchedAtMillis: pivotToTo.fetchedAtMillis,
      );
    }
    return null;
  }
}
