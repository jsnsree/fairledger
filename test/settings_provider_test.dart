import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/state/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<({Database rawDb, LocalDatabase localDb})> _openInMemoryDb() async {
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

  late Database rawDb;
  late LocalDatabase localDb;

  setUp(() async {
    final opened = await _openInMemoryDb();
    rawDb = opened.rawDb;
    localDb = opened.localDb;
  });

  tearDown(() async {
    await rawDb.close();
  });

  group('SettingsNotifier', () {
    test('initializes with default ThemeMode.system, USD, and empty displayName',
        () async {
      final notifier = SettingsNotifier(localDb);
      addTearDown(notifier.dispose);

      expect(notifier.state.themeMode, ThemeMode.system);
      expect(notifier.state.defaultCurrency, 'USD');
      expect(notifier.state.displayName, '');
      expect(notifier.state.hideWidgetAmounts, isFalse);
      expect(notifier.state.paymentHandle, '');
      expect(notifier.state.recurringRemindersEnabled, isFalse);
      expect(notifier.state.balanceDigestEnabled, isFalse);
      expect(notifier.state.balanceDigestCadenceDays, 7);

      await notifier.load();
      expect(notifier.state.isLoaded, isTrue);
      expect(notifier.state.themeMode, ThemeMode.system);
      expect(notifier.state.defaultCurrency, 'USD');
      expect(notifier.state.displayName, '');
      expect(notifier.state.hideWidgetAmounts, isFalse);
      expect(notifier.state.paymentHandle, '');
      expect(notifier.state.recurringRemindersEnabled, isFalse);
      expect(notifier.state.balanceDigestEnabled, isFalse);
      expect(notifier.state.balanceDigestCadenceDays, 7);
    });

    test(
        'persists themeMode, defaultCurrency, and displayName (upserting AppUser) across notifier restarts',
        () async {
      const alice = AppUser(
        id: 'alice@example.com',
        email: 'alice@example.com',
        displayName: 'Alice',
      );
      await localDb.upsertUser(alice);

      final notifier = SettingsNotifier(localDb);
      addTearDown(notifier.dispose);
      await notifier.load();

      await notifier.setThemeMode(ThemeMode.dark);
      expect(notifier.state.themeMode, ThemeMode.dark);
      expect(await localDb.getSetting(SettingsNotifier.themeModeKey), 'dark');

      await notifier.setDefaultCurrency(
        'eur',
        activeUserId: alice.id,
      );
      expect(notifier.state.defaultCurrency, 'EUR');
      expect(
        await localDb.getSetting(SettingsNotifier.defaultCurrencyKey),
        'EUR',
      );
      expect(
        (await localDb.getUserById(alice.id))?.defaultCurrency,
        'EUR',
      );

      await notifier.setDisplayName(
        '  Alice Updated  ',
        activeUserId: alice.id,
        email: alice.email,
        avatarUrl: 'https://example.com/alice.png',
      );
      expect(notifier.state.displayName, 'Alice Updated');
      expect(
        await localDb.getSetting(SettingsNotifier.displayNameKey),
        'Alice Updated',
      );

      final storedUser = await localDb.getUserById(alice.id);
      expect(storedUser, isNotNull);
      expect(storedUser!.displayName, 'Alice Updated');
      expect(storedUser.defaultCurrency, 'EUR');
      expect(storedUser.avatarUrl, 'https://example.com/alice.png');

      // Also verify upserting a user that didn't exist in users yet.
      await notifier.setDisplayName(
        'Bob Offline',
        activeUserId: 'bob@example.com',
      );
      final storedBob = await localDb.getUserById('bob@example.com');
      expect(storedBob, isNotNull);
      expect(storedBob!.displayName, 'Bob Offline');
      expect(storedBob.email, 'bob@example.com');
      expect(storedBob.defaultCurrency, 'EUR');

      // Reload fresh SettingsNotifier from the same DB.
      await notifier.setThemeMode(ThemeMode.light);
      final reloaded = SettingsNotifier(localDb);
      addTearDown(reloaded.dispose);
      await reloaded.load();

      expect(reloaded.state.isLoaded, isTrue);
      expect(reloaded.state.themeMode, ThemeMode.light);
      expect(reloaded.state.defaultCurrency, 'EUR');
      expect(reloaded.state.displayName, 'Bob Offline');
    });

    test('rejects invalid currency codes and empty display names with FormatException',
        () async {
      final notifier = SettingsNotifier(localDb);
      addTearDown(notifier.dispose);
      await notifier.load();

      for (final badCurrency in ['', '   ', 'US', 'USDD', '123', r'U$D']) {
        await expectLater(
          () => notifier.setDefaultCurrency(badCurrency),
          throwsFormatException,
          reason: 'Expected FormatException for currency "$badCurrency"',
        );
      }
      expect(notifier.state.defaultCurrency, 'USD');

      for (final badName in ['', '   ', '\t\n']) {
        await expectLater(
          () => notifier.setDisplayName(
            badName,
            activeUserId: 'alice@example.com',
          ),
          throwsFormatException,
          reason: 'Expected FormatException for displayName "$badName"',
        );
      }
      expect(notifier.state.displayName, '');
      expect(await localDb.getUserById('alice@example.com'), isNull);
    });

    test(
        'persists Phase 3 widget privacy, payment handle, and reminder preferences across restarts',
        () async {
      final notifier = SettingsNotifier(localDb);
      addTearDown(notifier.dispose);
      await notifier.load();

      await notifier.setHideWidgetAmounts(true);
      expect(notifier.state.hideWidgetAmounts, isTrue);
      expect(
        await localDb.getSetting(SettingsNotifier.hideWidgetAmountsKey),
        'true',
      );

      await notifier.setPaymentHandle('  alice@okicici  ');
      expect(notifier.state.paymentHandle, 'alice@okicici');
      expect(
        await localDb.getSetting(SettingsNotifier.paymentHandleKey),
        'alice@okicici',
      );

      await notifier.setRecurringRemindersEnabled(true);
      expect(notifier.state.recurringRemindersEnabled, isTrue);
      final recurringPref = await localDb.getReminderPref('recurring');
      expect(recurringPref, isNotNull);
      expect(recurringPref!.enabled, isTrue);

      await notifier.setBalanceDigestCadenceDays(14);
      await notifier.setBalanceDigestEnabled(true);
      expect(notifier.state.balanceDigestCadenceDays, 14);
      expect(notifier.state.balanceDigestEnabled, isTrue);
      final digestPref = await localDb.getReminderPref('balance_digest');
      expect(digestPref, isNotNull);
      expect(digestPref!.enabled, isTrue);
      expect(digestPref.cadenceDays, 14);

      // Reload fresh SettingsNotifier and verify all Phase 3 fields persist.
      final reloaded = SettingsNotifier(localDb);
      addTearDown(reloaded.dispose);
      await reloaded.load();

      expect(reloaded.state.hideWidgetAmounts, isTrue);
      expect(reloaded.state.paymentHandle, 'alice@okicici');
      expect(reloaded.state.recurringRemindersEnabled, isTrue);
      expect(reloaded.state.balanceDigestEnabled, isTrue);
      expect(reloaded.state.balanceDigestCadenceDays, 14);

      // Clearing payment handle with empty/whitespace string succeeds.
      await reloaded.setPaymentHandle('   ');
      expect(reloaded.state.paymentHandle, '');

      // Generic non-UPI handle without @ trims cleanly.
      await reloaded.setPaymentHandle('  paypal.me/alice  ');
      expect(reloaded.state.paymentHandle, 'paypal.me/alice');
    });

    test(
        'rejects invalid UPI payment handles and out-of-range digest cadence days',
        () async {
      final notifier = SettingsNotifier(localDb);
      addTearDown(notifier.dispose);
      await notifier.load();

      for (final badHandle in [
        '@bank',
        'alice@',
        'alice @bank',
        'alice@bank@upi',
        'alice\nbank',
      ]) {
        await expectLater(
          () => notifier.setPaymentHandle(badHandle),
          throwsFormatException,
          reason: 'Expected FormatException for paymentHandle "$badHandle"',
        );
      }
      expect(notifier.state.paymentHandle, '');

      for (final badDays in [0, -5, 366]) {
        await expectLater(
          () => notifier.setBalanceDigestCadenceDays(badDays),
          throwsFormatException,
          reason: 'Expected FormatException for cadenceDays $badDays',
        );
      }
      expect(notifier.state.balanceDigestCadenceDays, 7);
    });
  });
}
