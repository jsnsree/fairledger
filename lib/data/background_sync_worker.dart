import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import 'encrypted_sync_repository.dart';
import 'gcp_firestore_sync_repository.dart';
import 'google_drive_sync_repository.dart';
import 'key_vault_service.dart';
import 'ledger_coordinator.dart';
import 'local_database.dart';
import 'sync_repository.dart';

/// Top-level background entry point invoked by `workmanager` on Android/iOS
/// (`CORE-602`, `FEAT-P3-05`).
@pragma('vm:entry-point')
void fairledgerBackgroundCallback() {
  Workmanager().executeTask((taskName, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    final db = LocalDatabase();
    final manager = BackgroundSyncManager(localDb: db);
    final result = await manager.runOutboxSync();
    return result.status != BackgroundSyncStatus.retryScheduled;
  });
}

enum BackgroundSyncStatus {
  skippedDisabled,
  skippedNoPendingOutbox,
  skippedSignedOut,
  skippedAlreadyInFlight,
  succeeded,
  retryScheduled,
}

class BackgroundSyncResult {
  const BackgroundSyncResult({
    required this.status,
    this.pendingOutboxCount = 0,
    this.uploadedOps = 0,
    this.downloadedOps = 0,
    this.message,
  });

  final BackgroundSyncStatus status;
  final int pendingOutboxCount;
  final int uploadedOps;
  final int downloadedOps;
  final String? message;
}

/// Scheduler abstraction so widget/unit tests can verify registration without
/// calling OS WorkManager channels.
abstract class BackgroundWorkScheduler {
  Future<void> initialize(Function callbackDispatcher);

  Future<void> registerPeriodicOutboxSync({
    required Duration frequency,
  });

  Future<void> cancelPeriodicOutboxSync();
}

class WorkmanagerBackgroundScheduler implements BackgroundWorkScheduler {
  WorkmanagerBackgroundScheduler({Workmanager? workmanager})
      : _workmanager = workmanager;

  static const String periodicTaskUniqueName = 'fairledger.periodicOutboxSync';
  static const String periodicTaskName = 'periodicOutboxSync';

  Workmanager? _workmanager;
  bool _initialized = false;

  bool get _isSupportedRuntime {
    if (kIsWeb) return false;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    if (bindingName.contains('TestWidgetsFlutterBinding')) {
      return false;
    }
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  Workmanager get _client => _workmanager ??= Workmanager();

  @override
  Future<void> initialize(Function callbackDispatcher) async {
    if (_initialized || !_isSupportedRuntime) return;
    try {
      await _client.initialize(callbackDispatcher);
      _initialized = true;
    } catch (e) {
      developer.log(
        'Workmanager initialization skipped: $e',
        name: 'FairLedger.BackgroundSync',
      );
    }
  }

  @override
  Future<void> registerPeriodicOutboxSync({
    required Duration frequency,
  }) async {
    if (!_initialized || !_isSupportedRuntime) return;
    final safeFrequency =
        frequency < const Duration(minutes: 15) ? const Duration(minutes: 15) : frequency;
    try {
      await _client.registerPeriodicTask(
        periodicTaskUniqueName,
        periodicTaskName,
        frequency: safeFrequency,
        constraints: Constraints(
          networkType: NetworkType.connected,
          requiresBatteryNotLow: true,
        ),
      );
    } catch (e) {
      developer.log(
        'Failed to register periodic background sync: $e',
        name: 'FairLedger.BackgroundSync',
      );
    }
  }

  @override
  Future<void> cancelPeriodicOutboxSync() async {
    if (!_initialized || !_isSupportedRuntime) return;
    try {
      await _client.cancelByUniqueName(periodicTaskUniqueName);
    } catch (e) {
      developer.log(
        'Failed to cancel periodic background sync: $e',
        name: 'FairLedger.BackgroundSync',
      );
    }
  }
}

class InMemoryBackgroundWorkScheduler implements BackgroundWorkScheduler {
  bool initialized = false;
  bool periodicRegistered = false;
  Duration? lastFrequency;
  int cancelCalls = 0;

  @override
  Future<void> initialize(Function callbackDispatcher) async {
    initialized = true;
  }

  @override
  Future<void> registerPeriodicOutboxSync({
    required Duration frequency,
  }) async {
    periodicRegistered = true;
    lastFrequency = frequency;
  }

  @override
  Future<void> cancelPeriodicOutboxSync() async {
    periodicRegistered = false;
    cancelCalls++;
  }
}

/// Hardens periodic `workmanager` outbox flushing with empty-outbox early exit,
/// signed-out safety, and single-flight mutual exclusion (`CORE-602`).
class BackgroundSyncManager {
  BackgroundSyncManager({
    required this.localDb,
    BackgroundWorkScheduler? scheduler,
    SecureSecretStore? secretStore,
    LedgerCoordinator? activeForegroundCoordinator,
  })  : _scheduler = scheduler ?? WorkmanagerBackgroundScheduler(),
        _secretStore = secretStore,
        _activeForegroundCoordinator = activeForegroundCoordinator;

  static const Duration defaultPeriodicFrequency = Duration(minutes: 15);
  static const String _backgroundSyncSettingKey = 'background_sync_enabled';

  final LocalDatabase localDb;
  final BackgroundWorkScheduler _scheduler;
  final SecureSecretStore? _secretStore;
  final LedgerCoordinator? _activeForegroundCoordinator;

  Future<BackgroundSyncResult>? _inFlightRun;

  Future<void> initialize() => _scheduler.initialize(fairledgerBackgroundCallback);

  Future<void> syncPeriodicRegistration({
    required bool enabled,
    required int pendingOutboxCount,
  }) async {
    await initialize();
    if (!enabled) {
      await _scheduler.cancelPeriodicOutboxSync();
      return;
    }
    await _scheduler.registerPeriodicOutboxSync(
      frequency: defaultPeriodicFrequency,
    );
  }

  Future<BackgroundSyncResult> runOutboxSync({
    SyncRepository? overrideSyncRepo,
    KeyVaultService? overrideKeyVault,
    bool checkEnabledSetting = true,
  }) {
    final existing = _inFlightRun;
    if (existing != null) {
      return Future.value(
        const BackgroundSyncResult(
          status: BackgroundSyncStatus.skippedAlreadyInFlight,
          message: 'Background sync skipped: another sync is in progress.',
        ),
      );
    }

    final run = _executeRun(
      overrideSyncRepo: overrideSyncRepo,
      overrideKeyVault: overrideKeyVault,
      checkEnabledSetting: checkEnabledSetting,
    );
    _inFlightRun = run;
    return run.whenComplete(() {
      if (identical(_inFlightRun, run)) {
        _inFlightRun = null;
      }
    });
  }

  Future<BackgroundSyncResult> _executeRun({
    SyncRepository? overrideSyncRepo,
    KeyVaultService? overrideKeyVault,
    required bool checkEnabledSetting,
  }) async {
    try {
      if (checkEnabledSetting) {
        final rawEnabled = await localDb.getSetting(_backgroundSyncSettingKey);
        if (rawEnabled == 'false') {
          return const BackgroundSyncResult(
            status: BackgroundSyncStatus.skippedDisabled,
          );
        }
      }

      final pending = (await localDb.getPendingOutbox()).length;
      if (pending <= 0) {
        return const BackgroundSyncResult(
          status: BackgroundSyncStatus.skippedNoPendingOutbox,
          pendingOutboxCount: 0,
        );
      }

      final resolvedRepo =
          overrideSyncRepo ?? await _buildConfiguredSyncRepo(overrideKeyVault);
      final user = await resolvedRepo.currentUser();
      if (user == null) {
        return BackgroundSyncResult(
          status: BackgroundSyncStatus.skippedSignedOut,
          pendingOutboxCount: pending,
          message: 'Signed out; deferring background outbox upload.',
        );
      }

      final coordinator = _activeForegroundCoordinator ??
          LedgerCoordinator(
            localDb: localDb,
            syncRepo: resolvedRepo,
          );
      final report = await coordinator.syncAll();
      return BackgroundSyncResult(
        status: BackgroundSyncStatus.succeeded,
        pendingOutboxCount: pending,
        uploadedOps: report.uploadedOps,
        downloadedOps: report.downloadedOps,
      );
    } catch (e) {
      developer.log(
        'Background outbox sync failed (will retry): $e',
        name: 'FairLedger.BackgroundSync',
      );
      return BackgroundSyncResult(
        status: BackgroundSyncStatus.retryScheduled,
        message: e.toString(),
      );
    }
  }

  Future<SyncRepository> _buildConfiguredSyncRepo(
    KeyVaultService? overrideKeyVault,
  ) async {
    final configRecord = await localDb.getSyncAdapterConfig();
    final backend = SyncBackendType.fromWireValue(configRecord?.backendType);
    final byoConfig = ByoGcpConfig.tryFromJsonString(configRecord?.configJson);

    final SyncRepository raw =
        (backend == SyncBackendType.gcpFirestore && byoConfig != null)
            ? GcpFirestoreSyncRepository(config: byoConfig)
            : GoogleDriveSyncRepository();

    final keyVault = overrideKeyVault ??
        KeyVaultService(
          localDb: localDb,
          secretStore: _secretStore ?? FlutterSecureSecretStore(),
        );
    return EncryptedSyncRepository(
      inner: raw,
      localDb: localDb,
      keyVault: keyVault,
    );
  }
}
