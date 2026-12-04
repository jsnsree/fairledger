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
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

    test('two devices converge over shared BYO-GCP Firestore + E2EE stays encrypted',
        () async {
      final transport = InMemoryFirestoreTransport();
      final dbA = LocalDatabase(pathOverride: inMemoryDatabasePath);
      final dbB = LocalDatabase(pathOverride: inMemoryDatabasePath);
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

      // Device A creates an E2EE group, adds a sensitive expense, and syncs.
      final group = await coordA.createGroup(
        name: 'BYO Villa',
        category: GroupCategory.trip,
        currency: 'USD',
        creatorId: alice.id,
        memberIds: [alice.id, bob.id],
      );
      final keyBundle = await vaultA.generateAndEnableGroupKey(group.id);

      await coordA.addExpense(
        groupId: group.id,
        title: 'Secret Medical Bill',
        amountMinor: 4000,
        currency: 'USD',
        category: 'Health',
        expenseDateMillis: 1733097600000,
        splitMode: SplitMode.equal,
        payers: const [ExpensePayer(userId: 'alice@example.com', paidMinor: 4000)],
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
      for (final doc in remoteDocs) {
        final rawB64 = doc.fields['rawBytesB64'] as String? ?? '';
        final decodedText = utf8.decode(base64Decode(rawB64));
        expect(decodedText.contains('Secret Medical Bill'), isFalse);
        expect(decodedText.contains('encVersion'), isTrue);
      }

      // Device B joins BYO-GCP group, imports out-of-band key, syncs, and adds settlement.
      await coordB.joinSharedGroup(
        invitePayloadOrFolderId: GcpFirestoreSyncRepository.buildInviteUri(
          projectId: config.projectId,
          groupId: group.id,
          groupName: group.name,
        ),
      );
      await vaultB.importKeyUriOrRaw(
        payload: vaultA.buildShareUri(keyBundle),
        expectedGroupId: group.id,
      );
      await coordB.syncAll();

      final bobExpenses = await dbB.getExpenses(groupId: group.id);
      expect(bobExpenses.map((e) => e.title), contains('Secret Medical Bill'));

      await coordB.addSettlement(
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

      await dbA.close();
      await dbB.close();
    });

    test('dynamic syncRepoProvider swaps Drive <-> BYO-GCP without domain changes',
        () async {
      final db = LocalDatabase(pathOverride: inMemoryDatabasePath);
      final transport = InMemoryFirestoreTransport();
      final widgetAdapter = InMemoryWidgetStorageAdapter();
      final notificationAdapter = InMemoryLocalNotificationAdapter();
      final bgScheduler = InMemoryBackgroundWorkScheduler();

      final container = ProviderContainer(
        overrides: [
          localDbProvider.overrideWithValue(db),
          firestoreTransportProvider.overrideWithValue(transport),
          secureSecretStoreProvider.overrideWithValue(InMemorySecureSecretStore()),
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
        await db.close();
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
    });
  });

  group('CORE-602 BackgroundSyncManager hardening', () {
    test('skips gracefully when disabled, empty outbox, or signed out and flushes when ready',
        () async {
      final db = LocalDatabase(pathOverride: inMemoryDatabasePath);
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
      expect(await db.getPendingOutboxCount(), 1);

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
      expect(await db.getPendingOutboxCount(), 1);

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
      expect(await db.getPendingOutboxCount(), 0);

      await db.close();
    });
  });
}
