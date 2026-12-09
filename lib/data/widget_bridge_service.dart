import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';

import '../domain/models.dart';
import '../domain/money.dart';

/// Platform abstraction over shared home-screen widget key-value storage and
/// click/launch events (`package:home_widget`), enabling headless tests.
abstract interface class WidgetStorageAdapter {
  Future<void> saveWidgetData<T>(String id, T? data);

  Future<void> updateWidget({
    String? androidName,
    String? iOSName,
  });

  Future<Uri?> initiallyLaunchedFromHomeWidget();

  Stream<Uri?> get widgetClicked;
}

class _HomeWidgetStorageAdapter implements WidgetStorageAdapter {
  _HomeWidgetStorageAdapter();

  static const String iosAppGroupId = 'group.dev.fairledger.fairledger';
  bool _iosGroupConfigured = false;

  Future<void> _ensureIosAppGroup() async {
    if (_iosGroupConfigured ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    _iosGroupConfigured = true;
    try {
      await HomeWidget.setAppGroupId(iosAppGroupId);
    } catch (_) {
      // Non-fatal if App Group entitlement is not yet enabled on iOS runner.
    }
  }

  @override
  Future<void> saveWidgetData<T>(String id, T? data) async {
    await _ensureIosAppGroup();
    await HomeWidget.saveWidgetData<T>(id, data);
  }

  @override
  Future<void> updateWidget({
    String? androidName,
    String? iOSName,
  }) async {
    await _ensureIosAppGroup();
    await HomeWidget.updateWidget(
      androidName: androidName,
      iOSName: iOSName,
    );
  }

  @override
  Future<Uri?> initiallyLaunchedFromHomeWidget() =>
      HomeWidget.initiallyLaunchedFromHomeWidget();

  @override
  Stream<Uri?> get widgetClicked => HomeWidget.widgetClicked;
}

/// Pure-Dart in-memory [WidgetStorageAdapter] for headless unit and widget tests.
class InMemoryWidgetStorageAdapter implements WidgetStorageAdapter {
  InMemoryWidgetStorageAdapter({this.initialLaunchUri});

  final Map<String, Object?> data = {};
  int updateCallCount = 0;
  String? lastAndroidName;
  String? lastIosName;
  Uri? initialLaunchUri;
  final StreamController<Uri?> _clickController =
      StreamController<Uri?>.broadcast();

  @override
  Future<void> saveWidgetData<T>(String id, T? data) async {
    if (data == null) {
      this.data.remove(id);
    } else {
      this.data[id] = data;
    }
  }

  @override
  Future<void> updateWidget({
    String? androidName,
    String? iOSName,
  }) async {
    updateCallCount += 1;
    lastAndroidName = androidName;
    lastIosName = iOSName;
  }

  @override
  Future<Uri?> initiallyLaunchedFromHomeWidget() async => initialLaunchUri;

  @override
  Stream<Uri?> get widgetClicked => _clickController.stream;

  void emitWidgetClick(Uri? uri) {
    if (!_clickController.isClosed) {
      _clickController.add(uri);
    }
  }

  Future<void> dispose() => _clickController.close();
}

/// Snapshot payload persisted for Android AppWidget and iOS WidgetKit views.
class WidgetSummaryPayload {
  const WidgetSummaryPayload({
    required this.summaryText,
    required this.netMinor,
    required this.currency,
    required this.hideAmounts,
    this.defaultGroupId,
    required this.updatedAtMillis,
  });

  final String summaryText;
  final int netMinor;
  final String currency;
  final bool hideAmounts;
  final String? defaultGroupId;
  final int updatedAtMillis;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WidgetSummaryPayload &&
          summaryText == other.summaryText &&
          netMinor == other.netMinor &&
          currency == other.currency &&
          hideAmounts == other.hideAmounts &&
          defaultGroupId == other.defaultGroupId &&
          updatedAtMillis == other.updatedAtMillis;

  @override
  int get hashCode => Object.hash(
        summaryText,
        netMinor,
        currency,
        hideAmounts,
        defaultGroupId,
        updatedAtMillis,
      );

  @override
  String toString() =>
      'WidgetSummaryPayload(summaryText: $summaryText, netMinor: $netMinor, '
      'currency: $currency, hideAmounts: $hideAmounts, '
      'defaultGroupId: $defaultGroupId, updatedAtMillis: $updatedAtMillis)';
}

/// Bridges FairLedger net balances and Quick-Add default group state to native
/// home screen widgets (`FEAT-P3-01`, `CORE-502`).
class WidgetBridgeService {
  WidgetBridgeService({WidgetStorageAdapter? adapter})
      : _adapter = adapter ?? _HomeWidgetStorageAdapter();

  static const String summaryTextKey = 'fl_summary_text';
  static const String netMinorKey = 'fl_net_minor';
  static const String currencyKey = 'fl_currency';
  static const String hideAmountsKey = 'fl_hide_amounts';
  static const String defaultGroupIdKey = 'fl_default_group_id';
  static const String updatedAtMillisKey = 'fl_updated_at_millis';

  static const String androidWidgetProviderName = 'FairLedgerWidgetProvider';
  static const String iosWidgetKind = 'FairLedgerWidget';

  final WidgetStorageAdapter _adapter;

  /// Computes a privacy-aware [WidgetSummaryPayload] from current ledger state.
  static WidgetSummaryPayload buildSummaryPayload({
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String activeUserId,
    required String primaryCurrency,
    required bool hideAmounts,
    int? nowMillis,
  }) {
    final normalizedUser = activeUserId.trim().toLowerCase();
    final rawCurrency = primaryCurrency.trim().toUpperCase();
    final normalizedCurrency = rawCurrency.isEmpty ? 'USD' : rawCurrency;
    final effectiveNow =
        nowMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    final defaultGroupId = _pickMostRecentlyActiveGroupId(
      groups: groups,
      expenses: expenses,
      settlements: settlements,
    );

    if (hideAmounts) {
      return WidgetSummaryPayload(
        summaryText: 'Balances hidden',
        netMinor: 0,
        currency: normalizedCurrency,
        hideAmounts: true,
        defaultGroupId: defaultGroupId,
        updatedAtMillis: effectiveNow,
      );
    }

    var netMinor = 0;
    for (final exp in expenses) {
      if (exp.isDeleted) continue;

      var userExpNet = 0;
      for (final payer in exp.payers) {
        if (payer.userId.trim().toLowerCase() == normalizedUser) {
          userExpNet += payer.paidMinor;
        }
      }
      for (final split in exp.splits) {
        if (split.userId.trim().toLowerCase() == normalizedUser) {
          userExpNet -= split.owedMinor;
        }
      }
      if (userExpNet == 0) continue;

      final expCurrency = exp.currency.trim().toUpperCase();
      if (expCurrency == normalizedCurrency) {
        netMinor += userExpNet;
      } else {
        final rateMicros = exp.fxRateMicros;
        final base = exp.fxBaseCurrency?.trim().toUpperCase();
        final quote = exp.fxQuoteCurrency?.trim().toUpperCase();
        final hasMatchingSnapshot = rateMicros != null &&
            rateMicros > 0 &&
            quote == normalizedCurrency &&
            (base == null || base == expCurrency);
        if (hasMatchingSnapshot) {
          netMinor += Money.convertWithMicros(
            amountMinor: userExpNet,
            fromCurrency: expCurrency,
            toCurrency: normalizedCurrency,
            fxRateMicros: rateMicros,
          );
        }
      }
    }

    for (final s in settlements) {
      if (s.isDeleted) continue;
      if (s.currency.trim().toUpperCase() != normalizedCurrency) continue;

      final from = s.fromUserId.trim().toLowerCase();
      final to = s.toUserId.trim().toLowerCase();
      if (from == normalizedUser) {
        netMinor += s.amountMinor;
      }
      if (to == normalizedUser) {
        netMinor -= s.amountMinor;
      }
    }

    final formatted = Money(
      minorUnits: netMinor,
      currency: normalizedCurrency,
    ).format(showSign: true);

    final String summaryText;
    if (netMinor > 0) {
      summaryText = '$formatted owed to you';
    } else if (netMinor < 0) {
      summaryText = '$formatted you owe';
    } else {
      summaryText = 'All settled up';
    }

    return WidgetSummaryPayload(
      summaryText: summaryText,
      netMinor: netMinor,
      currency: normalizedCurrency,
      hideAmounts: false,
      defaultGroupId: defaultGroupId,
      updatedAtMillis: effectiveNow,
    );
  }

  static String? _pickMostRecentlyActiveGroupId({
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
  }) {
    final candidateGroups = groups.where((g) => !g.isDirect).toList();
    if (candidateGroups.isEmpty) return null;

    final latestActivityByGroup = <String, int>{
      for (final g in candidateGroups) g.id: g.createdAtMillis,
    };

    for (final exp in expenses) {
      if (exp.isDeleted) continue;
      final existing = latestActivityByGroup[exp.groupId];
      if (existing != null && exp.expenseDateMillis > existing) {
        latestActivityByGroup[exp.groupId] = exp.expenseDateMillis;
      }
    }

    for (final s in settlements) {
      if (s.isDeleted) continue;
      final existing = latestActivityByGroup[s.groupId];
      if (existing != null && s.settledAtMillis > existing) {
        latestActivityByGroup[s.groupId] = s.settledAtMillis;
      }
    }

    candidateGroups.sort((a, b) {
      final activityA = latestActivityByGroup[a.id] ?? a.createdAtMillis;
      final activityB = latestActivityByGroup[b.id] ?? b.createdAtMillis;
      final activityCmp = activityB.compareTo(activityA);
      if (activityCmp != 0) return activityCmp;
      final createdCmp = b.createdAtMillis.compareTo(a.createdAtMillis);
      if (createdCmp != 0) return createdCmp;
      return a.id.compareTo(b.id);
    });

    return candidateGroups.first.id;
  }

  /// Computes, persists, and triggers a widget refresh for current ledger state.
  Future<WidgetSummaryPayload> pushSummary({
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    required String activeUserId,
    required String primaryCurrency,
    required bool hideAmounts,
    int? nowMillis,
  }) async {
    final payload = buildSummaryPayload(
      groups: groups,
      expenses: expenses,
      settlements: settlements,
      activeUserId: activeUserId,
      primaryCurrency: primaryCurrency,
      hideAmounts: hideAmounts,
      nowMillis: nowMillis,
    );
    await savePayload(payload);
    return payload;
  }

  /// Writes [payload] keys to shared widget storage and requests native redraw.
  ///
  /// Gracefully no-ops on platforms without `home_widget` plugin support.
  Future<void> savePayload(WidgetSummaryPayload payload) async {
    await _runSafe(() async {
      await _adapter.saveWidgetData<String>(
        summaryTextKey,
        payload.summaryText,
      );
      await _adapter.saveWidgetData<int>(
        netMinorKey,
        payload.netMinor,
      );
      await _adapter.saveWidgetData<String>(
        currencyKey,
        payload.currency,
      );
      await _adapter.saveWidgetData<bool>(
        hideAmountsKey,
        payload.hideAmounts,
      );
      await _adapter.saveWidgetData<String>(
        defaultGroupIdKey,
        payload.defaultGroupId,
      );
      await _adapter.saveWidgetData<int>(
        updatedAtMillisKey,
        payload.updatedAtMillis,
      );
      await _adapter.updateWidget(
        androidName: androidWidgetProviderName,
        iOSName: iosWidgetKind,
      );
    });
  }

  /// Returns the deep-link [Uri] if the app was cold-launched from the widget.
  Future<Uri?> getInitialLaunchUri() async {
    try {
      return await _adapter.initiallyLaunchedFromHomeWidget();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on UnimplementedError {
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  /// Stream of widget click URIs while the app is running.
  Stream<Uri?> get widgetClicked {
    try {
      return _adapter.widgetClicked.handleError(
        (_) {},
        test: (e) =>
            e is MissingPluginException ||
            e is PlatformException ||
            e is UnimplementedError ||
            e is UnsupportedError,
      );
    } on MissingPluginException {
      return const Stream<Uri?>.empty();
    } on PlatformException {
      return const Stream<Uri?>.empty();
    } on UnimplementedError {
      return const Stream<Uri?>.empty();
    } on UnsupportedError {
      return const Stream<Uri?>.empty();
    }
  }

  Future<void> _runSafe(Future<void> Function() action) async {
    try {
      await action();
    } on MissingPluginException {
      // Expected in unit/widget tests or unsupported desktop environments.
    } on PlatformException {
      // Ignore transient platform bridge failures when updating widget cache.
    } on UnimplementedError {
      // Ignore unimplemented platform stubs.
    } on UnsupportedError {
      // Ignore unsupported platforms.
    }
  }
}
