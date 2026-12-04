import 'dart:async';

import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/recurring_expense_engine.dart';
import 'package:fairledger/data/reminder_service.dart';
import 'package:fairledger/data/widget_bridge_service.dart';
import 'package:fairledger/domain/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ThrowingWidgetStorageAdapter implements WidgetStorageAdapter {
  _ThrowingWidgetStorageAdapter({this.throwOnStreamAccess = false});

  final bool throwOnStreamAccess;

  @override
  Future<void> saveWidgetData<T>(String id, T? data) async {
    throw MissingPluginException('No home_widget plugin');
  }

  @override
  Future<void> updateWidget({String? androidName, String? iOSName}) async {
    throw MissingPluginException('No home_widget plugin');
  }

  @override
  Future<Uri?> initiallyLaunchedFromHomeWidget() async {
    throw MissingPluginException('No home_widget plugin');
  }

  @override
  Stream<Uri?> get widgetClicked {
    if (throwOnStreamAccess) {
      throw MissingPluginException('No home_widget stream');
    }
    return Stream<Uri?>.error(MissingPluginException('Stream error'));
  }
}

Future<({Database rawDb, LocalDatabase localDb})> _openV4InMemoryDb() async {
  final rawDb = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: LocalDatabase.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            display_name TEXT NOT NULL,
            avatar_url TEXT,
            default_currency TEXT NOT NULL DEFAULT 'USD'
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS app_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS reminder_prefs (
            id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 0,
            cadence_days INTEGER NOT NULL DEFAULT 7,
            last_notified_millis INTEGER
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

  const aliceId = 'alice@example.com';
  const bobId = 'bob@example.com';

  group('WidgetBridgeService', () {
    test('computes exact active user net balance strings (owed to you / you owe / settled up)', () {
      const group = ExpenseGroup(
        id: 'g-1',
        name: 'Trip',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );

      // Positive: Alice paid $85.00 split equally -> +$42.50 owed to you
      final positive = WidgetBridgeService.buildSummaryPayload(
        groups: const [group],
        expenses: const [
          Expense(
            id: 'e-pos',
            groupId: 'g-1',
            title: 'Hotel',
            amountMinor: 8500,
            currency: 'USD',
            category: 'Travel',
            expenseDateMillis: 2000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: aliceId, paidMinor: 8500)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 4250),
              ExpenseSplit(userId: bobId, owedMinor: 4250),
            ],
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0002-alice@example.com',
          ),
          // Deleted expense must be ignored.
          Expense(
            id: 'e-del',
            groupId: 'g-1',
            title: 'Canceled',
            amountMinor: 9900,
            currency: 'USD',
            category: 'Travel',
            expenseDateMillis: 3000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: bobId, paidMinor: 9900)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 4950),
              ExpenseSplit(userId: bobId, owedMinor: 4950),
            ],
            updatedBy: bobId,
            hlcTimestamp: '0001733097600000-0003-bob@example.com',
            isDeleted: true,
          ),
        ],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
        nowMillis: 5000,
      );
      expect(positive.netMinor, 4250);
      expect(positive.summaryText, r'+$42.50 owed to you');
      expect(positive.currency, 'USD');
      expect(positive.hideAmounts, isFalse);
      expect(positive.defaultGroupId, 'g-1');
      expect(positive.updatedAtMillis, 5000);

      // Negative: Bob paid $60.00 split equally (-$30.00) + Alice settled $12.00 (+$12.00) -> -$18.00 you owe
      final negative = WidgetBridgeService.buildSummaryPayload(
        groups: const [group],
        expenses: const [
          Expense(
            id: 'e-neg',
            groupId: 'g-1',
            title: 'Dinner',
            amountMinor: 6000,
            currency: 'USD',
            category: 'Food & Drink',
            expenseDateMillis: 2000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: bobId, paidMinor: 6000)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 3000),
              ExpenseSplit(userId: bobId, owedMinor: 3000),
            ],
            updatedBy: bobId,
            hlcTimestamp: '0001733097600000-0004-bob@example.com',
          ),
        ],
        settlements: const [
          Settlement(
            id: 's-1',
            groupId: 'g-1',
            fromUserId: aliceId,
            toUserId: bobId,
            amountMinor: 1200,
            currency: 'USD',
            settledAtMillis: 2500,
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0005-alice@example.com',
          ),
        ],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
        nowMillis: 6000,
      );
      expect(negative.netMinor, -1800);
      expect(negative.summaryText, r'-$18.00 you owe');

      // Settled up: empty or fully settled -> All settled up
      final settled = WidgetBridgeService.buildSummaryPayload(
        groups: const [group],
        expenses: const [],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
        nowMillis: 7000,
      );
      expect(settled.netMinor, 0);
      expect(settled.summaryText, 'All settled up');
    });

    test('converts foreign expenses using locked FX snapshot and ignores unmatched foreign currencies', () {
      const group = ExpenseGroup(
        id: 'g-fx',
        name: 'Euro Trip',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );

      final payload = WidgetBridgeService.buildSummaryPayload(
        groups: const [group],
        expenses: const [
          // Alice paid EUR 100.00 split equally -> +5000 EUR minor * 1.10 USD/EUR = +5500 USD minor ($55.00)
          Expense(
            id: 'e-eur-fx',
            groupId: 'g-fx',
            title: 'Train',
            amountMinor: 10000,
            currency: 'EUR',
            category: 'Travel',
            expenseDateMillis: 2000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: aliceId, paidMinor: 10000)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 5000),
              ExpenseSplit(userId: bobId, owedMinor: 5000),
            ],
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0002-alice@example.com',
            fxBaseCurrency: 'EUR',
            fxQuoteCurrency: 'USD',
            fxRateMicros: 1100000,
            fxRateDate: '2026-12-01',
          ),
          // Unmatched GBP expense without USD snapshot should be skipped safely.
          Expense(
            id: 'e-gbp-nofx',
            groupId: 'g-fx',
            title: 'Tube',
            amountMinor: 2000,
            currency: 'GBP',
            category: 'Travel',
            expenseDateMillis: 2500,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: bobId, paidMinor: 2000)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 1000),
              ExpenseSplit(userId: bobId, owedMinor: 1000),
            ],
            updatedBy: bobId,
            hlcTimestamp: '0001733097600000-0003-bob@example.com',
          ),
        ],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
        nowMillis: 8000,
      );

      expect(payload.netMinor, 5500);
      expect(payload.summaryText, r'+$55.00 owed to you');
    });

    test('masks summaryText and netMinor when hideAmounts is true and persists via adapter', () async {
      final adapter = InMemoryWidgetStorageAdapter();
      final service = WidgetBridgeService(adapter: adapter);

      const group = ExpenseGroup(
        id: 'g-mask',
        name: 'Home',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );

      final payload = await service.pushSummary(
        groups: const [group],
        expenses: const [
          Expense(
            id: 'e-1',
            groupId: 'g-mask',
            title: 'Rent',
            amountMinor: 10000,
            currency: 'USD',
            category: 'Home',
            expenseDateMillis: 2000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: aliceId, paidMinor: 10000)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 5000),
              ExpenseSplit(userId: bobId, owedMinor: 5000),
            ],
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0002-alice@example.com',
          ),
        ],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: true,
        nowMillis: 9000,
      );

      expect(payload.summaryText, 'Balances hidden');
      expect(payload.netMinor, 0);
      expect(payload.hideAmounts, isTrue);
      expect(payload.defaultGroupId, 'g-mask');

      expect(
        adapter.data[WidgetBridgeService.summaryTextKey],
        'Balances hidden',
      );
      expect(adapter.data[WidgetBridgeService.netMinorKey], 0);
      expect(adapter.data[WidgetBridgeService.hideAmountsKey], isTrue);
      expect(adapter.data[WidgetBridgeService.currencyKey], 'USD');
      expect(adapter.data[WidgetBridgeService.defaultGroupIdKey], 'g-mask');
      expect(adapter.data[WidgetBridgeService.updatedAtMillisKey], 9000);
      expect(adapter.updateCallCount, 1);
    });

    test('picks most recently active non-direct group for defaultGroupId', () {
      const directNewer = ExpenseGroup(
        id: 'g-direct',
        name: 'Direct Bob',
        category: GroupCategory.friends,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 90000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
        isDirect: true,
      );
      const olderCreatedActiveLater = ExpenseGroup(
        id: 'g-old-active',
        name: 'Old Group With Recent Expense',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0002-alice@example.com',
      );
      const newerCreatedQuiet = ExpenseGroup(
        id: 'g-new-quiet',
        name: 'New Quiet Group',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 5000,
        hlcTimestamp: '0001733097600000-0003-alice@example.com',
      );

      final payload = WidgetBridgeService.buildSummaryPayload(
        groups: const [directNewer, olderCreatedActiveLater, newerCreatedQuiet],
        expenses: const [
          Expense(
            id: 'e-direct',
            groupId: 'g-direct',
            title: 'Direct Coffee',
            amountMinor: 400,
            currency: 'USD',
            category: 'Food & Drink',
            expenseDateMillis: 999999,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: aliceId, paidMinor: 400)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 200),
              ExpenseSplit(userId: bobId, owedMinor: 200),
            ],
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0004-alice@example.com',
          ),
          Expense(
            id: 'e-old-group',
            groupId: 'g-old-active',
            title: 'Recent Lunch',
            amountMinor: 1200,
            currency: 'USD',
            category: 'Food & Drink',
            expenseDateMillis: 25000,
            splitMode: SplitMode.equal,
            payers: [ExpensePayer(userId: aliceId, paidMinor: 1200)],
            splits: [
              ExpenseSplit(userId: aliceId, owedMinor: 600),
              ExpenseSplit(userId: bobId, owedMinor: 600),
            ],
            updatedBy: aliceId,
            hlcTimestamp: '0001733097600000-0005-alice@example.com',
          ),
        ],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
      );

      expect(payload.defaultGroupId, 'g-old-active');

      final directOnly = WidgetBridgeService.buildSummaryPayload(
        groups: const [directNewer],
        expenses: const [],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
      );
      expect(directOnly.defaultGroupId, isNull);
    });

    test('degrades gracefully when WidgetStorageAdapter throws MissingPluginException', () async {
      final throwingAdapter = _ThrowingWidgetStorageAdapter();
      final service = WidgetBridgeService(adapter: throwingAdapter);

      final payload = await service.pushSummary(
        groups: const [],
        expenses: const [],
        settlements: const [],
        activeUserId: aliceId,
        primaryCurrency: 'USD',
        hideAmounts: false,
      );
      expect(payload.summaryText, 'All settled up');
      expect(await service.getInitialLaunchUri(), isNull);
      expect(await service.widgetClicked.toList(), isEmpty);

      final syncThrowService = WidgetBridgeService(
        adapter: _ThrowingWidgetStorageAdapter(throwOnStreamAccess: true),
      );
      expect(await syncThrowService.widgetClicked.toList(), isEmpty);
    });
  });

  group('ReminderService', () {
    late Database rawDb;
    late LocalDatabase localDb;
    late InMemoryLocalNotificationAdapter notificationAdapter;
    late ReminderService reminderService;

    setUp(() async {
      final opened = await _openV4InMemoryDb();
      rawDb = opened.rawDb;
      localDb = opened.localDb;
      notificationAdapter = InMemoryLocalNotificationAdapter();
      reminderService = ReminderService(
        localDb: localDb,
        adapter: notificationAdapter,
      );
    });

    tearDown(() async {
      await rawDb.close();
    });

    test('writes reminder_prefs rows and schedules recurring & negative-balance digest notifications', () async {
      const now = 1733097600000; // base timestamp
      final dueSoon = RecurringRule(
        id: 'rule-rent',
        groupId: 'g-1',
        ownerUserId: aliceId,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 1,
        nextDueMillis: now + const Duration(hours: 6).inMilliseconds,
        template: const RecurringExpenseTemplate(
          title: 'Apartment Rent',
          amountMinor: 100000,
          currency: 'USD',
          category: 'Home',
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: aliceId, paidMinor: 100000)],
          splits: [
            ExpenseSplit(userId: aliceId, owedMinor: 50000),
            ExpenseSplit(userId: bobId, owedMinor: 50000),
          ],
        ),
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );
      final farFutureRule = RecurringRule(
        id: 'rule-future',
        groupId: 'g-1',
        ownerUserId: aliceId,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 15,
        nextDueMillis: now + const Duration(days: 10).inMilliseconds,
        template: dueSoon.template.copyWith(title: 'Future Gym'),
        hlcTimestamp: '0001733097600000-0002-alice@example.com',
      );

      const g1 = ExpenseGroup(
        id: 'g-1',
        name: 'Home',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );
      const g2 = ExpenseGroup(
        id: 'g-2',
        name: 'Trip',
        category: GroupCategory.trip,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 2000,
        hlcTimestamp: '0001733097600000-0002-alice@example.com',
      );
      const g3 = ExpenseGroup(
        id: 'g-3',
        name: 'Positive Group',
        category: GroupCategory.friends,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 3000,
        hlcTimestamp: '0001733097600000-0003-alice@example.com',
      );

      final expenses = [
        // g-1: Alice owes Bob $20 (negative -> counted)
        const Expense(
          id: 'e-g1',
          groupId: 'g-1',
          title: 'Utilities',
          amountMinor: 4000,
          currency: 'USD',
          category: 'Utilities',
          expenseDateMillis: now,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: bobId, paidMinor: 4000)],
          splits: [
            ExpenseSplit(userId: aliceId, owedMinor: 2000),
            ExpenseSplit(userId: bobId, owedMinor: 2000),
          ],
          updatedBy: bobId,
          hlcTimestamp: '0001733097600000-0003-bob@example.com',
        ),
        // g-2: Alice owes Bob $10 (negative -> counted)
        const Expense(
          id: 'e-g2',
          groupId: 'g-2',
          title: 'Cab',
          amountMinor: 2000,
          currency: 'USD',
          category: 'Travel',
          expenseDateMillis: now,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: bobId, paidMinor: 2000)],
          splits: [
            ExpenseSplit(userId: aliceId, owedMinor: 1000),
            ExpenseSplit(userId: bobId, owedMinor: 1000),
          ],
          updatedBy: bobId,
          hlcTimestamp: '0001733097600000-0004-bob@example.com',
        ),
        // g-3: Bob owes Alice $15 (positive -> NOT counted)
        const Expense(
          id: 'e-g3',
          groupId: 'g-3',
          title: 'Snacks',
          amountMinor: 3000,
          currency: 'USD',
          category: 'Food & Drink',
          expenseDateMillis: now,
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: aliceId, paidMinor: 3000)],
          splits: [
            ExpenseSplit(userId: aliceId, owedMinor: 1500),
            ExpenseSplit(userId: bobId, owedMinor: 1500),
          ],
          updatedBy: aliceId,
          hlcTimestamp: '0001733097600000-0005-alice@example.com',
        ),
      ];

      final status = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: true,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: [dueSoon, farFutureRule],
        groups: const [g1, g2, g3],
        expenses: expenses,
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: now,
      );

      expect(status.permissionGranted, isTrue);
      expect(status.dueRecurringCount, 1);
      expect(status.unsettledGroupCount, 2);
      expect(status.recurringNotified, isTrue);
      expect(status.balanceDigestNotified, isTrue);

      final recurringNotif = notificationAdapter
          .shownNotifications[ReminderService.recurringNotificationId];
      expect(recurringNotif, isNotNull);
      expect(recurringNotif!.body, 'Apartment Rent is due soon');
      expect(recurringNotif.payload, 'fairledger://recurring');

      final digestShown = notificationAdapter
          .shownNotifications[ReminderService.balanceDigestNotificationId];
      expect(digestShown, isNotNull);
      expect(digestShown!.body, 'You have unsettled balances in 2 groups');
      expect(digestShown.payload, 'fairledger://balances');

      final digestWeekly = notificationAdapter.scheduledWeeklyNotifications[
          ReminderService.balanceDigestNotificationId];
      expect(digestWeekly, isNotNull);
      expect(digestWeekly!.body, 'You have unsettled balances in 2 groups');

      final recurringPref =
          await localDb.getReminderPref(ReminderService.recurringPrefId);
      expect(recurringPref?.enabled, isTrue);
      expect(recurringPref?.lastNotifiedMillis, now);

      final digestPref =
          await localDb.getReminderPref(ReminderService.balanceDigestPrefId);
      expect(digestPref?.enabled, isTrue);
      expect(digestPref?.cadenceDays, 7);
      expect(digestPref?.lastNotifiedMillis, now);
    });

    test('skips balance digest within cadenceDays deduplication window and fires after window elapses', () async {
      const t0 = 1733097600000;
      const g1 = ExpenseGroup(
        id: 'g-dedup',
        name: 'Home',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );
      const exp = Expense(
        id: 'e-dedup',
        groupId: 'g-dedup',
        title: 'Water',
        amountMinor: 2000,
        currency: 'USD',
        category: 'Utilities',
        expenseDateMillis: t0,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: bobId, paidMinor: 2000)],
        splits: [
          ExpenseSplit(userId: aliceId, owedMinor: 1000),
          ExpenseSplit(userId: bobId, owedMinor: 1000),
        ],
        updatedBy: bobId,
        hlcTimestamp: '0001733097600000-0002-bob@example.com',
      );

      final first = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: false,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: const [],
        groups: const [g1],
        expenses: const [exp],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: t0,
      );
      expect(first.balanceDigestNotified, isTrue);

      notificationAdapter.shownNotifications.clear();

      // Within 7-day window (3 days later): should NOT re-show immediate digest.
      final withinWindow = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: false,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: const [],
        groups: const [g1],
        expenses: const [exp],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: t0 + const Duration(days: 3).inMilliseconds,
      );
      expect(withinWindow.balanceDigestNotified, isFalse);
      expect(
        notificationAdapter
            .shownNotifications[ReminderService.balanceDigestNotificationId],
        isNull,
      );
      expect(
        (await localDb.getReminderPref(ReminderService.balanceDigestPrefId))
            ?.lastNotifiedMillis,
        t0,
      );

      // After 7 days: fires again and updates lastNotifiedMillis.
      const tAfter = t0 + 7 * Duration.millisecondsPerDay;
      final afterWindow = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: false,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: const [],
        groups: const [g1],
        expenses: const [exp],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: tAfter,
      );
      expect(afterWindow.balanceDigestNotified, isTrue);
      expect(
        notificationAdapter
            .shownNotifications[ReminderService.balanceDigestNotificationId],
        isNotNull,
      );
      expect(
        (await localDb.getReminderPref(ReminderService.balanceDigestPrefId))
            ?.lastNotifiedMillis,
        tAfter,
      );
    });

    test('cancels notification IDs when reminders are turned off', () async {
      const now = 1733097600000;
      const g1 = ExpenseGroup(
        id: 'g-cancel',
        name: 'Home',
        category: GroupCategory.home,
        defaultCurrency: 'USD',
        memberIds: [aliceId, bobId],
        createdAtMillis: 1000,
        hlcTimestamp: '0001733097600000-0001-alice@example.com',
      );
      const exp = Expense(
        id: 'e-cancel',
        groupId: 'g-cancel',
        title: 'Internet',
        amountMinor: 4000,
        currency: 'USD',
        category: 'Utilities',
        expenseDateMillis: now,
        splitMode: SplitMode.equal,
        payers: [ExpensePayer(userId: bobId, paidMinor: 4000)],
        splits: [
          ExpenseSplit(userId: aliceId, owedMinor: 2000),
          ExpenseSplit(userId: bobId, owedMinor: 2000),
        ],
        updatedBy: bobId,
        hlcTimestamp: '0001733097600000-0002-bob@example.com',
      );
      final dueRule = RecurringRule(
        id: 'rule-cancel',
        groupId: 'g-cancel',
        ownerUserId: aliceId,
        frequency: RecurrenceFrequency.monthly,
        anchorDay: 1,
        nextDueMillis: now,
        template: const RecurringExpenseTemplate(
          title: 'Internet',
          amountMinor: 4000,
          currency: 'USD',
          category: 'Utilities',
          splitMode: SplitMode.equal,
          payers: [ExpensePayer(userId: bobId, paidMinor: 4000)],
          splits: [
            ExpenseSplit(userId: aliceId, owedMinor: 2000),
            ExpenseSplit(userId: bobId, owedMinor: 2000),
          ],
        ),
        hlcTimestamp: '0001733097600000-0003-alice@example.com',
      );

      await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: true,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: [dueRule],
        groups: const [g1],
        expenses: const [exp],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: now,
      );
      expect(notificationAdapter.shownNotifications, isNotEmpty);
      expect(notificationAdapter.scheduledWeeklyNotifications, isNotEmpty);

      final turnedOff = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: false,
        balanceDigestEnabled: false,
        digestCadenceDays: 7,
        recurringRules: [dueRule],
        groups: const [g1],
        expenses: const [exp],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: now + 1000,
      );

      expect(turnedOff.recurringEnabled, isFalse);
      expect(turnedOff.balanceDigestEnabled, isFalse);
      expect(turnedOff.recurringNotified, isFalse);
      expect(turnedOff.balanceDigestNotified, isFalse);
      expect(
        notificationAdapter.cancelledIds,
        containsAll([
          ReminderService.recurringNotificationId,
          ReminderService.balanceDigestNotificationId,
        ]),
      );
      expect(notificationAdapter.shownNotifications, isEmpty);
      expect(notificationAdapter.scheduledWeeklyNotifications, isEmpty);
      expect(
        (await localDb.getReminderPref(ReminderService.recurringPrefId))
            ?.enabled,
        isFalse,
      );
      expect(
        (await localDb.getReminderPref(ReminderService.balanceDigestPrefId))
            ?.enabled,
        isFalse,
      );
    });

    test('degrades gracefully with permissionGranted: false when permission is denied', () async {
      notificationAdapter.permissionGranted = false;

      final status = await reminderService.syncPreferencesAndSchedule(
        recurringEnabled: true,
        balanceDigestEnabled: true,
        digestCadenceDays: 7,
        recurringRules: const [],
        groups: const [],
        expenses: const [],
        settlements: const [],
        activeUserId: aliceId,
        nowMillis: 1733097600000,
      );

      expect(status.permissionGranted, isFalse);
      expect(status.recurringEnabled, isTrue);
      expect(status.balanceDigestEnabled, isTrue);
      expect(status.recurringNotified, isFalse);
      expect(status.balanceDigestNotified, isFalse);
      expect(notificationAdapter.ensurePermissionCalls, 1);
      expect(notificationAdapter.shownNotifications, isEmpty);
      expect(notificationAdapter.scheduledWeeklyNotifications, isEmpty);
      expect(
        notificationAdapter.cancelledIds,
        containsAll([
          ReminderService.recurringNotificationId,
          ReminderService.balanceDigestNotificationId,
        ]),
      );
      expect(
        (await localDb.getReminderPref(ReminderService.recurringPrefId))
            ?.enabled,
        isTrue,
      );
    });
  });
}
