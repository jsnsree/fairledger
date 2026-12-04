import 'dart:convert';

import 'package:fairledger/data/background_sync_worker.dart';
import 'package:fairledger/data/encrypted_sync_repository.dart';
import 'package:fairledger/data/gcp_firestore_sync_repository.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/key_vault_service.dart';
import 'package:fairledger/data/ledger_coordinator.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/reminder_service.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/data/widget_bridge_service.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/state/ledger_providers.dart';
import 'package:fairledger/state/settings_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
          CREATE TABLE IF NOT EXISTS groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            category TEXT NOT NULL,
            default_currency TEXT NOT NULL,
            member_ids_json TEXT NOT NULL,
            created_at_millis INTEGER NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            drive_folder_id TEXT,
            simplify_debts INTEGER NOT NULL DEFAULT 1,
            is_direct INTEGER NOT NULL DEFAULT 0
          )
        ''');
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
          CREATE TABLE IF NOT EXISTS settlements (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            from_user_id TEXT NOT NULL,
            to_user_id TEXT NOT NULL,
            amount_minor INTEGER NOT NULL,
            currency TEXT NOT NULL,
            settled_at_millis INTEGER NOT NULL,
            updated_by TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            method TEXT NOT NULL,
            note TEXT,
            is_deleted INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_outbox (
            op_id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            hlc_timestamp TEXT NOT NULL,
            op_json TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS applied_ops (
            op_id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            applied_at_millis INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_cursors (
            group_id TEXT NOT NULL,
            file_id TEXT NOT NULL,
            author_key TEXT NOT NULL,
            last_revision_id TEXT,
            last_md5 TEXT,
            last_hlc TEXT,
            last_compaction_epoch INTEGER NOT NULL DEFAULT 0,
            last_synced_millis INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (group_id, file_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS app_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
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
        await db.execute('''
          CREATE TABLE IF NOT EXISTS receipt_upload_queue (
            receipt_id TEXT PRIMARY KEY,
            expense_id TEXT NOT NULL,
            group_id TEXT NOT NULL,
            local_path TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending',
            retry_count INTEGER NOT NULL DEFAULT 0,
            drive_file_id TEXT,
            created_at_millis INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS recurring_rules (
            id TEXT PRIMARY KEY,
            group_id TEXT NOT NULL,
            owner_user_id TEXT NOT NULL,
            frequency TEXT NOT NULL,
            anchor_day INTEGER NOT NULL,
            next_due_millis INTEGER NOT NULL,
            end_millis INTEGER,
            occurrence_index INTEGER NOT NULL DEFAULT 0,
            template_json TEXT NOT NULL,
            is_paused INTEGER NOT NULL DEFAULT 0,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            hlc_timestamp TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS group_keys (
            group_id TEXT PRIMARY KEY,
            key_id TEXT NOT NULL,
            is_e2ee_enabled INTEGER NOT NULL DEFAULT 0,
            created_at_millis INTEGER NOT NULL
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
        await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_adapter_config (
            id TEXT PRIMARY KEY,
            backend_type TEXT NOT NULL DEFAULT 'google_drive',
            config_json TEXT,
            updated_at_millis INTEGER NOT NULL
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

  group('ByoGcpConfig validation & parsing', () {
    test('parses valid Firebase config JSON and google-services.json', () {
      final direct = ByoGcpConfig.fromJsonString(
        '{"projectId":"family-ledger-01","apiKey":"AIzaSyTestKey12345","databaseId":"(default)"}',
      );
      expect(direct.projectId, 'family-ledger-01');
      expect(direct.apiKey, 'AIzaSyTestKey12345');
      expect(direct.normalizedDatabaseId, '(default)');
      expect(direct.isValid, isTrue);

      final googleServices = ByoGcpConfig.fromJsonString(
        jsonEncode({
          'project_info': {'project_id': 'home-bills-prod'},
          'client': [
            {
              'client_info': {
                'mobilesdk_app_id': '1:999:android:abc123',
              },
              'api_key': [
                {'current_key': 'AIzaSyGoogleServices999'},
              ],
            },
          ],
        }),
      );
      expect(googleServices.projectId, 'home-bills-prod');
      expect(googleServices.apiKey, 'AIzaSyGoogleServices999');
      expect(googleServices.appId, '1:999:android:abc123');
    });

    test('rejects invalid or incomplete config with actionable errors', () {
      expect(
        () => ByoGcpConfig.fromJsonString('not-json'),
        throwsA(isA<ByoGcpConfigException>()),
      );
      expect(
        () => const ByoGcpConfig(
          projectId: 'BAD_ID',
          apiKey: 'short',
          databaseId: 'Bad DB!',
        ).normalizedOrThrow(),
        throwsA(isA<ByoGcpConfigException>()),
      );
    });
  });

  group('HttpFirestoreTransport REST codec & CAS errors', () {
    test('exchanges Google ID token and enforces Firestore CAS 409 conflict',
        () async {
      final client = MockClient((req) async {
        if (req.url.host == 'identitytoolkit.googleapis.com') {
          expect(req.method, 'POST');
          return http.Response(
            jsonEncode({'idToken': 'fb-token-xyz'}),
            200,
          );
        }
        if (req.url.host == 'firestore.googleapis.com' &&
            req.method == 'PATCH') {
          if (req.url.queryParameters['currentDocument.updateTime'] ==
              'stale-rev') {
            return http.Response(
              jsonEncode({
                'error': {
                  'code': 409,
                  'status': 'FAILED_PRECONDITION',
                  'message': 'updateTime mismatch',
                },
              }),
              409,
            );
          }
          return http.Response(
            jsonEncode({
              'name':
                  'projects/my-proj/databases/(default)/documents/groups/g1/memberLogs/ops_a.json',
              'updateTime': '2026-12-04T10:00:00Z',
              'fields': {
                'fileId': {'stringValue': 'ops_a.json'},
                'compactionEpoch': {'integerValue': '1'},
                'isDirect': {'booleanValue': false},
              },
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final transport = HttpFirestoreTransport(client: client);
      final fbToken = await transport.exchangeGoogleIdTokenForFirebaseIdToken(
        apiKey: 'AIzaSyTestKey12345',
        googleIdToken: 'google-id-token',
      );
      expect(fbToken, 'fb-token-xyz');

      final doc = await transport.setDocument(
        projectId: 'my-proj',
        databaseId: '(default)',
        documentPath: 'groups/g1/memberLogs/ops_a.json',
        fields: {'fileId': 'ops_a.json', 'compactionEpoch': 1},
        idToken: fbToken,
      );
      expect(doc.updateTime, '2026-12-04T10:00:00Z');
      expect(doc.fields['compactionEpoch'], 1);

      expect(
        () => transport.setDocument(
          projectId: 'my-proj',
          databaseId: '(default)',
          documentPath: 'groups/g1/memberLogs/ops_a.json',
          fields: {'fileId': 'ops_a.json'},
          expectedUpdateTime: 'stale-rev',
          idToken: fbToken,
        ),
        throwsA(isA<RemoteRevisionConflictException>()),
      );
    });
  });

  group('2-device BYO-GCP Firestore sync, E2EE & dynamic backend switch', () {
    const config = ByoGcpConfig(
      projectId: 'fairledger-byo-test',
      apiKey: 'AIzaSyByoGcpUnitTestKey',
    );
    const alice = AppUser(
      id: 'alice@example.com',
      email: 'alice@example.com',
      displayName: 'Alice',
    );
    const bob = AppUser(
      id: 'bob@example.com',
      email: 'bob@example.com',
      displayName: 'Bob',
    );

    test(
      'two devices converge over shared BYO-GCP Firestore + E2EE stays encrypted',
      () async {
        final transport = InMemoryFirestoreTransport();
        final openA = await _openV4InMemoryDb();
        final openB = await _openV4InMemoryDb();
        final dbA = openA.localDb;
        final dbB = openB.localDb;
        await dbA.upsertUser(alice);
        await dbB.upsertUser(bob);

        final vaultA = KeyVaultService(
          localDb: dbA,
          secretStore: InMemorySecureSecretStore(),
        );
        final vaultB = KeyVaultService(
          localDb: dbB,
          secretStore: InMemorySecureSecretStore(),
        );

        final rawRepoA = GcpFirestoreSyncRepository(
          config: config,
          transport: transport,
          testSignedInUser: alice,
        );
        final rawRepoB = GcpFirestoreSyncRepository(
          config: config,
          transport: transport,
          testSignedInUser: bob,
        );

        final coordA = LedgerCoordinator(
          localDb: dbA,
          syncRepo: EncryptedSyncRepository(
            inner: rawRepoA,
            localDb: dbA,
            keyVault: vaultA,
          ),
        );
        final coordB = LedgerCoordinator(
          localDb: dbB,
          syncRepo: EncryptedSyncRepository(
            inner: rawRepoB,
            localDb: dbB,
            keyVault: vaultB,
          ),
        );

        final group = await coordA.createGroup(
          name: 'BYO Villa',
          category: GroupCategory.trip,
          currency: 'USD',
          creatorId: alice.id,
          memberIds: [alice.id, bob.id],
        );
        final keyBundle = await vaultA.generateAndEnableGroupKey(group.id);

        await coordA.recordExpense(
          groupId: group.id,
          title: 'Secret Medical Bill',
          amountMinor: 4000,
          currency: 'USD',
          category: 'Health',
          expenseDateMillis: 1733097600000,
          splitMode: SplitMode.equal,
          payers: const [
            ExpensePayer(userId: 'alice@example.com', paidMinor: 4000),
          ],
          splits: const [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 2000),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 2000),
          ],
          authorId: alice.id,
        );
        await coordA.syncAll();

        // Inspect raw Firestore document bytes: plaintext expense title must NOT leak.
        final remoteDocs = await transport.listDocuments(
          projectId: config.projectId,
          databaseId: config.normalizedDatabaseId,
          collectionPath: 'groups/${group.id}/memberLogs',
        );
        expect(remoteDocs, isNotEmpty);
        var sawEncryptedEnvelope = false;
        for (final doc in remoteDocs) {
          final rawB64 = doc.fields['rawBytesB64'] as String? ?? '';
          final decodedText = utf8.decode(base64Decode(rawB64));
          expect(decodedText.contains('Secret Medical Bill'), isFalse);
          if (decodedText.contains('encVersion')) {
            sawEncryptedEnvelope = true;
          } else {
            expect(decodedText.trim(), '[]');
          }
        }
        expect(sawEncryptedEnvelope, isTrue);

        // Joining before key import fails closed with MissingGroupEncryptionKeyException.
        await expectLater(
          () => coordB.joinSharedGroup(
            invitePayloadOrFolderId: GcpFirestoreSyncRepository.buildInviteUri(
              projectId: config.projectId,
              groupId: group.id,
              groupName: group.name,
            ),
          ),
          throwsA(isA<MissingGroupEncryptionKeyException>()),
        );
        await vaultB.importKeyUriOrRaw(
          payload: vaultA.buildShareUri(keyBundle),
          expectedGroupId: group.id,
        );
        await coordB.syncAll();

        final bobExpenses = await dbB.getExpenses(groupId: group.id);
        expect(bobExpenses.map((e) => e.title), contains('Secret Medical Bill'));

        await coordB.recordSettlement(
          groupId: group.id,
          fromUserId: bob.id,
          toUserId: alice.id,
          amountMinor: 1500,
          currency: 'USD',
          settledAtMillis: 1733099000000,
          authorId: bob.id,
        );
        await coordB.syncAll();
        await coordA.syncAll();

        final aSettlements = await dbA.getSettlements(groupId: group.id);
        final bSettlements = await dbB.getSettlements(groupId: group.id);
        expect(aSettlements.length, 1);
        expect(bSettlements.length, 1);
        expect(aSettlements.first.amountMinor, 1500);

        await openA.rawDb.close();
        await openB.rawDb.close();
      },
    );

    test(
      'dynamic syncRepoProvider swaps Drive <-> BYO-GCP without domain changes',
      () async {
        final opened = await _openV4InMemoryDb();
        final db = opened.localDb;
        final transport = InMemoryFirestoreTransport();
        final widgetAdapter = InMemoryWidgetStorageAdapter();
        final notificationAdapter = InMemoryLocalNotificationAdapter();
        final bgScheduler = InMemoryBackgroundWorkScheduler();

        final container = ProviderContainer(
          overrides: [
            localDbProvider.overrideWithValue(db),
            firestoreTransportProvider.overrideWithValue(transport),
            secureSecretStoreProvider
                .overrideWithValue(InMemorySecureSecretStore()),
            widgetBridgeServiceProvider
                .overrideWithValue(WidgetBridgeService(adapter: widgetAdapter)),
            reminderServiceProvider.overrideWithValue(
              ReminderService(localDb: db, adapter: notificationAdapter),
            ),
            backgroundWorkSchedulerProvider.overrideWithValue(bgScheduler),
          ],
        );
        addTearDown(() async {
          widgetAdapter.dispose();
          container.dispose();
          await opened.rawDb.close();
        });

        expect(
          container.read(rawSyncRepoProvider),
          isA<GoogleDriveSyncRepository>(),
        );

        await container.read(settingsProvider.notifier).setByoGcpBackend(config);
        expect(
          container.read(rawSyncRepoProvider),
          isA<GcpFirestoreSyncRepository>(),
        );
        expect(container.read(syncRepoProvider), isA<EncryptedSyncRepository>());

        await container
            .read(settingsProvider.notifier)
            .revertToGoogleDriveBackend();
        expect(
          container.read(rawSyncRepoProvider),
          isA<GoogleDriveSyncRepository>(),
        );
      },
    );
  });

  group('CORE-602 BackgroundSyncManager hardening', () {
    test(
      'skips gracefully when disabled, empty outbox, or signed out and flushes when ready',
      () async {
        final opened = await _openV4InMemoryDb();
        final db = opened.localDb;
        final scheduler = InMemoryBackgroundWorkScheduler();
        final transport = InMemoryFirestoreTransport();
        const config = ByoGcpConfig(
          projectId: 'bg-sync-project',
          apiKey: 'AIzaSyBackgroundTest123',
        );
        await db.upsertSyncAdapterConfig(
          SyncAdapterConfigRecord(
            backendType: SyncBackendType.gcpFirestore.wireValue,
            configJson: config.toJsonString(),
            updatedAtMillis: 1000,
          ),
        );

        final manager = BackgroundSyncManager(
          localDb: db,
          scheduler: scheduler,
          secretStore: InMemorySecureSecretStore(),
        );

        await manager.syncPeriodicRegistration(
          enabled: true,
          pendingOutboxCount: 1,
        );
        expect(scheduler.initialized, isTrue);
        expect(scheduler.periodicRegistered, isTrue);

        // 1. Empty outbox skips cleanly.
        final emptyResult = await manager.runOutboxSync();
        expect(emptyResult.status, BackgroundSyncStatus.skippedNoPendingOutbox);

        // Seed a pending outbox op via coordinator.
        final coord = LedgerCoordinator(
          localDb: db,
          syncRepo: GcpFirestoreSyncRepository(
            config: config,
            transport: transport,
            testSignedInUser: const AppUser(
              id: 'alice@example.com',
              email: 'alice@example.com',
              displayName: 'Alice',
            ),
          ),
        );
        await coord.createGroup(
          name: 'Offline Queue Group',
          category: GroupCategory.home,
          currency: 'USD',
          creatorId: 'alice@example.com',
          memberIds: const ['alice@example.com'],
        );
        expect((await db.getPendingOutbox()).length, 1);

        // 2. Signed-out state never crashes.
        final signedOutRepo = GcpFirestoreSyncRepository(
          config: config,
          transport: transport,
          testSignedInUser: null,
        );
        final signedOutResult = await manager.runOutboxSync(
          overrideSyncRepo: signedOutRepo,
        );
        expect(signedOutResult.status, BackgroundSyncStatus.skippedSignedOut);
        expect((await db.getPendingOutbox()).length, 1);

        // 3. Disabled setting skips cleanly and unregisters task.
        await db.setSetting(SettingsNotifier.backgroundSyncEnabledKey, 'false');
        await manager.syncPeriodicRegistration(
          enabled: false,
          pendingOutboxCount: 1,
        );
        expect(scheduler.periodicRegistered, isFalse);
        final disabledResult = await manager.runOutboxSync();
        expect(disabledResult.status, BackgroundSyncStatus.skippedDisabled);

        // 4. Signed-in with pending outbox flushes cleanly to 0 pending ops.
        await db.setSetting(SettingsNotifier.backgroundSyncEnabledKey, 'true');
        final signedInRepo = GcpFirestoreSyncRepository(
          config: config,
          transport: transport,
          testSignedInUser: const AppUser(
            id: 'alice@example.com',
            email: 'alice@example.com',
            displayName: 'Alice',
          ),
        );
        final flushedResult = await manager.runOutboxSync(
          overrideSyncRepo: signedInRepo,
        );
        expect(flushedResult.status, BackgroundSyncStatus.succeeded);
        expect(flushedResult.uploadedOps, 1);
        expect((await db.getPendingOutbox()).length, 0);

        await opened.rawDb.close();
      },
    );
  });
}
