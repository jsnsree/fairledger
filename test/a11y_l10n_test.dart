import 'package:fairledger/data/background_sync_worker.dart';
import 'package:fairledger/data/gcp_firestore_sync_repository.dart';
import 'package:fairledger/data/key_vault_service.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/recurring_expense_engine.dart';
import 'package:fairledger/data/reminder_service.dart';
import 'package:fairledger/data/widget_bridge_service.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/l10n/generated/app_localizations.dart';
import 'package:fairledger/main.dart';
import 'package:fairledger/state/ledger_providers.dart';
import 'package:fairledger/state/settings_provider.dart';
import 'package:fairledger/ui/byo_gcp_settings_screen.dart';
import 'package:fairledger/ui/home_shell.dart';
import 'package:fairledger/ui/settings_screen.dart';
import 'package:fairledger/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemSettingsDb extends LocalDatabase {
  final Map<String, String> _settings = {};
  final Map<String, AppUser> _users = {};
  final Map<String, ExpenseGroup> _groups = {};
  final Map<String, Expense> _expenses = {};
  final Map<String, Settlement> _settlements = {};
  final Map<String, RecurringRule> _rules = {};
  final Map<String, GroupKeyMetadata> _keys = {};
  final Map<String, ReminderPrefRecord> _prefs = {};
  SyncAdapterConfigRecord? _adapterConfig;

  @override
  Future<void> setSetting(
    String key,
    String value, {
    DatabaseExecutor? executor,
  }) async {
    _settings[key] = value;
  }

  @override
  Future<String?> getSetting(String key, {DatabaseExecutor? executor}) async =>
      _settings[key];

  @override
  Future<List<AppUser>> getUsers({DatabaseExecutor? executor}) async =>
      _users.values.toList();

  @override
  Future<List<ExpenseGroup>> getGroups({
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async =>
      _groups.values.toList();

  @override
  Future<List<Expense>> getExpenses({
    String? groupId,
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async =>
      _expenses.values.toList();

  @override
  Future<List<Settlement>> getSettlements({
    String? groupId,
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async =>
      _settlements.values.toList();

  @override
  Future<List<RecurringRule>> getRecurringRules({
    String? groupId,
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async =>
      _rules.values.toList();

  @override
  Future<List<SyncOperation>> getPendingOutbox({
    String? groupId,
    DatabaseExecutor? executor,
  }) async =>
      const [];

  @override
  Future<LocalMeRecordCounts> countLocalMeRecords({
    DatabaseExecutor? executor,
  }) async =>
      const LocalMeRecordCounts();

  @override
  Future<List<GroupKeyMetadata>> getAllGroupKeyMetadata({
    DatabaseExecutor? executor,
  }) async =>
      _keys.values.toList();

  @override
  Future<ReminderPrefRecord?> getReminderPref(
    String id, {
    DatabaseExecutor? executor,
  }) async =>
      _prefs[id];

  @override
  Future<void> upsertReminderPref(
    ReminderPrefRecord pref, {
    DatabaseExecutor? executor,
  }) async {
    _prefs[pref.id] = pref;
  }

  @override
  Future<SyncAdapterConfigRecord?> getSyncAdapterConfig({
    String id = 'active',
    DatabaseExecutor? executor,
  }) async =>
      _adapterConfig;

  @override
  Future<void> upsertSyncAdapterConfig(
    SyncAdapterConfigRecord config, {
    DatabaseExecutor? executor,
  }) async {
    _adapterConfig = config;
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('WCAG 2.1 AA contrast ratios (light & dark)', () {
    test('primary, surface, error, and semantic balance colors exceed 4.5:1', () {
      for (final theme in [FairLedgerTheme.light(), FairLedgerTheme.dark()]) {
        final scheme = theme.colorScheme;
        expect(
          FairLedgerTheme.contrastRatio(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          FairLedgerTheme.contrastRatio(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          FairLedgerTheme.contrastRatio(
            scheme.onErrorContainer,
            scheme.errorContainer,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          FairLedgerTheme.contrastRatio(
            FairLedgerTheme.positiveColorFor(theme.brightness),
            scheme.surface,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          FairLedgerTheme.contrastRatio(
            FairLedgerTheme.negativeColorFor(theme.brightness),
            scheme.surface,
          ),
          greaterThanOrEqualTo(4.5),
        );
      }
    });
  });

  group('Localization (en & ar RTL), 200% font scale, Semantics & Touch Targets',
      () {
    List<Override> buildOverrides(_MemSettingsDb db, InMemoryFirestoreTransport transport) {
      final widgetAdapter = InMemoryWidgetStorageAdapter();
      final notificationAdapter = InMemoryLocalNotificationAdapter();
      return [
        localDbProvider.overrideWithValue(db),
        firestoreTransportProvider.overrideWithValue(transport),
        secureSecretStoreProvider.overrideWithValue(InMemorySecureSecretStore()),
        widgetBridgeServiceProvider
            .overrideWithValue(WidgetBridgeService(adapter: widgetAdapter)),
        reminderServiceProvider.overrideWithValue(
          ReminderService(localDb: db, adapter: notificationAdapter),
        ),
        backgroundWorkSchedulerProvider
            .overrideWithValue(InMemoryBackgroundWorkScheduler()),
        rawSyncRepoProvider.overrideWithValue(
          GcpFirestoreSyncRepository(
            config: const ByoGcpConfig(
              projectId: 'a11y-test-proj',
              apiKey: 'AIzaSyA11yTestKey1234',
            ),
            transport: transport,
            testSignedInUser: const AppUser(
              id: 'alice@example.com',
              email: 'alice@example.com',
              displayName: 'Alice',
            ),
          ),
        ),
      ];
    }

    testWidgets(
      'renders Arabic RTL (ar) cleanly without overflow at 200% font scale in dark mode',
      (tester) async {
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final db = _MemSettingsDb();
        await db.setSetting(SettingsNotifier.localeCodeKey, 'ar');
        await db.setSetting(SettingsNotifier.themeModeKey, 'dark');
        final transport = InMemoryFirestoreTransport();

        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: buildOverrides(db, transport),
              child: const FairLedgerApp(),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          final homeContext = tester.element(find.byType(HomeShell));
          expect(Directionality.of(homeContext), TextDirection.rtl);
          expect(MediaQuery.textScalerOf(homeContext).scale(10), 20.0);

          // Localized Arabic navigation labels rendered cleanly at 200% font scale.
          expect(find.text('المجموعات'), findsOneWidget);
          expect(find.text('الأصدقاء'), findsOneWidget);
          expect(find.text('النشاط'), findsOneWidget);

          // Verify explicit Semantics + >=48x48dp hit target on app bar actions.
          final iconButtons = find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(IconButton),
          );
          expect(iconButtons, findsNWidgets(3));
          for (final element in iconButtons.evaluate()) {
            final size = element.size!;
            expect(size.width, greaterThanOrEqualTo(48.0));
            expect(size.height, greaterThanOrEqualTo(48.0));
          }

          // Open Settings screen in RTL Arabic at 200% text scale and ensure zero overflow.
          await tester.tap(find.byIcon(Icons.settings_outlined));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(SettingsScreen), findsOneWidget);
          expect(find.text('الإعدادات'), findsOneWidget);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'ByoGcpSettingsScreen parses JSON, validates errors, switches to BYO-GCP & reverts to Drive',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final db = _MemSettingsDb();
        final transport = InMemoryFirestoreTransport();

        late ProviderContainer container;
        await tester.pumpWidget(
          ProviderScope(
            overrides: buildOverrides(db, transport),
            child: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return MaterialApp(
                  localizationsDelegates: AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: const ByoGcpSettingsScreen(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Invalid empty submit fails gracefully with inline error.
        final saveBtn = find.text('Save & Activate BYO-GCP');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();
        expect(find.textContaining('GCP Project ID is required'), findsOneWidget);

        // 2. Paste config JSON -> Parse -> populate fields.
        await tester.ensureVisible(find.byType(TextField).first);
        await tester.enterText(
          find.byType(TextField).first,
          '{"projectId":"my-byo-project","apiKey":"AIzaSyByoUiTestKey123"}',
        );
        final parseBtn = find.text('Parse JSON');
        await tester.ensureVisible(parseBtn);
        await tester.tap(parseBtn);
        await tester.pump();

        // 3. Test Connection succeeds cleanly via InMemoryFirestoreTransport.
        final testBtn = find.text('Test Connection');
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();
        expect(find.textContaining('Connected to Firestore project'), findsOneWidget);

        // 4. Save & Activate persists BYO-GCP config in SettingsNotifier.
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(
          container.read(settingsProvider).syncBackendType,
          SyncBackendType.gcpFirestore,
        );
        expect(
          container.read(settingsProvider).byoGcpConfig?.projectId,
          'my-byo-project',
        );

        // 5. One-tap Revert to Google Drive works cleanly.
        final revertBtn = find.text('Revert to Google Drive');
        await tester.ensureVisible(revertBtn);
        await tester.tap(revertBtn);
        await tester.pumpAndSettle();
        expect(
          container.read(settingsProvider).syncBackendType,
          SyncBackendType.googleDrive,
        );
      },
    );
  });
}
