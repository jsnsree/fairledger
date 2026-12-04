import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/background_sync_worker.dart';
import '../data/encrypted_sync_repository.dart';
import '../data/export_service.dart';
import '../data/fx_rate_service.dart';
import '../data/gcp_firestore_sync_repository.dart';
import '../data/google_drive_sync_repository.dart';
import '../data/key_vault_service.dart';
import '../data/ledger_coordinator.dart';
import '../data/local_database.dart';
import '../data/receipt_ocr_service.dart';
import '../data/receipt_service.dart';
import '../data/recurring_expense_engine.dart';
import '../data/reminder_service.dart';
import '../data/sync_repository.dart';
import '../data/widget_bridge_service.dart';
import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import 'settings_provider.dart';

export '../data/gcp_firestore_sync_repository.dart'
    show
        ByoGcpConfig,
        ByoGcpConfigException,
        ByoGcpConnectionTestResult,
        FirestoreTransport,
        GcpFirestoreSyncRepository,
        InMemoryFirestoreTransport,
        SyncBackendType;
export '../data/key_vault_service.dart'
    show GroupKeyBundle, MissingGroupEncryptionKeyException;
export '../data/reminder_service.dart' show ReminderSyncStatus;
export '../data/widget_bridge_service.dart' show WidgetSummaryPayload;

final localDbProvider = Provider<LocalDatabase>((ref) => LocalDatabase());

final widgetBridgeServiceProvider = Provider<WidgetBridgeService>(
  (ref) => WidgetBridgeService(),
);

final reminderServiceProvider = Provider<ReminderService>(
  (ref) => ReminderService(localDb: ref.watch(localDbProvider)),
);

final exportServiceProvider = Provider<ExportService>(
  (ref) => ExportService(localDb: ref.watch(localDbProvider)),
);

final fxRateServiceProvider = Provider<FxRateService>(
  (ref) {
    final service = FxRateService(localDb: ref.watch(localDbProvider));
    ref.onDispose(service.dispose);
    return service;
  },
);

final receiptServiceProvider = Provider<ReceiptService>(
  (ref) => ReceiptService(),
);

final receiptOcrServiceProvider = Provider<ReceiptOcrService>(
  (ref) {
    final service = ReceiptOcrService();
    ref.onDispose(service.dispose);
    return service;
  },
);

final secureSecretStoreProvider = Provider<SecureSecretStore>(
  (ref) => FlutterSecureSecretStore(),
);

final keyVaultServiceProvider = Provider<KeyVaultService>(
  (ref) => KeyVaultService(
    localDb: ref.watch(localDbProvider),
    secretStore: ref.watch(secureSecretStoreProvider),
  ),
);

final firestoreTransportProvider = Provider<FirestoreTransport>(
  (ref) => HttpFirestoreTransport(),
);

final backgroundWorkSchedulerProvider = Provider<BackgroundWorkScheduler>(
  (ref) => WorkmanagerBackgroundScheduler(),
);

final backgroundSyncManagerProvider = Provider<BackgroundSyncManager>(
  (ref) => BackgroundSyncManager(
    localDb: ref.watch(localDbProvider),
    scheduler: ref.watch(backgroundWorkSchedulerProvider),
    secretStore: ref.watch(secureSecretStoreProvider),
    activeForegroundCoordinator: ref.watch(coordinatorProvider),
  ),
);

final rawSyncRepoProvider = Provider<SyncRepository>(
  (ref) {
    final selection = ref.watch(
      settingsProvider.select((s) => (s.syncBackendType, s.byoGcpConfig)),
    );
    final backend = selection.$1;
    final config = selection.$2;
    if (backend == SyncBackendType.gcpFirestore &&
        config != null &&
        config.isValid) {
      return GcpFirestoreSyncRepository(
        config: config,
        transport: ref.watch(firestoreTransportProvider),
        receiptFallback: config.useDriveForReceipts
            ? GoogleDriveSyncRepository()
            : null,
      );
    }
    return GoogleDriveSyncRepository();
  },
);

final syncRepoProvider = Provider<SyncRepository>(
  (ref) => EncryptedSyncRepository(
    inner: ref.watch(rawSyncRepoProvider),
    localDb: ref.watch(localDbProvider),
    keyVault: ref.watch(keyVaultServiceProvider),
  ),
);

final coordinatorProvider = Provider<LedgerCoordinator>(
  (ref) => LedgerCoordinator(
    localDb: ref.watch(localDbProvider),
    syncRepo: ref.watch(syncRepoProvider),
    receiptService: ref.watch(receiptServiceProvider),
  ),
);

class LocalMigrationPrompt {
  const LocalMigrationPrompt({
    required this.targetUser,
    required this.groupCount,
    required this.expenseCount,
    required this.settlementCount,
    required this.outboxCount,
  });

  final AppUser targetUser;
  final int groupCount;
  final int expenseCount;
  final int settlementCount;
  final int outboxCount;

  int get totalCount =>
      groupCount + expenseCount + settlementCount + outboxCount;
}

class LedgerState {
  const LedgerState({
    this.currentUser,
    this.users = const [],
    this.groups = const [],
    this.expenses = const [],
    this.settlements = const [],
    this.recurringRules = const [],
    this.pendingOutboxCount = 0,
    this.isSyncing = false,
    this.lastSyncReport,
    this.errorMessage,
    this.pendingLocalMigration,
    this.unmergedLocalCounts = const LocalMeRecordCounts(),
    this.e2eeEnabledGroupIds = const {},
    this.missingEncryptionKeyGroupIds = const [],
    this.lastReminderSyncStatus,
  });

  final AppUser? currentUser;
  final List<AppUser> users;
  final List<ExpenseGroup> groups;
  final List<Expense> expenses;
  final List<Settlement> settlements;
  final List<RecurringRule> recurringRules;
  final int pendingOutboxCount;
  final bool isSyncing;
  final SyncReport? lastSyncReport;
  final String? errorMessage;
  final LocalMigrationPrompt? pendingLocalMigration;
  final LocalMeRecordCounts unmergedLocalCounts;
  final Set<String> e2eeEnabledGroupIds;
  final List<String> missingEncryptionKeyGroupIds;
  final ReminderSyncStatus? lastReminderSyncStatus;

  String get activeUserId =>
      currentUser?.id ?? LocalDatabase.localFallbackUserId;

  List<ExpenseGroup> get visibleGroups =>
      groups.where((g) => !g.isDirect).toList();

  List<RecurringRule> recurringRulesForGroup(String groupId) => recurringRules
      .where((r) => r.groupId == groupId && !r.isDeleted)
      .toList();

  bool get hasUnmergedLocalData =>
      currentUser != null && unmergedLocalCounts.hasAny;

  bool get hasMissingEncryptionKeys => missingEncryptionKeyGroupIds.isNotEmpty;

  bool isGroupE2eeEnabledLocal(String groupId) =>
      e2eeEnabledGroupIds.contains(groupId);

  Map<String, Map<String, int>> get netBalancesByCurrency =>
      DebtSimplifier.computeNetBalances(
        expenses: expenses,
        settlements: settlements,
      );

  LedgerState copyWith({
    AppUser? currentUser,
    bool clearUser = false,
    List<AppUser>? users,
    List<ExpenseGroup>? groups,
    List<Expense>? expenses,
    List<Settlement>? settlements,
    List<RecurringRule>? recurringRules,
    int? pendingOutboxCount,
    bool? isSyncing,
    SyncReport? lastSyncReport,
    String? errorMessage,
    bool clearError = false,
    LocalMigrationPrompt? pendingLocalMigration,
    bool clearPendingMigration = false,
    LocalMeRecordCounts? unmergedLocalCounts,
    Set<String>? e2eeEnabledGroupIds,
    List<String>? missingEncryptionKeyGroupIds,
    ReminderSyncStatus? lastReminderSyncStatus,
  }) {
    return LedgerState(
      currentUser: clearUser ? null : (currentUser ?? this.currentUser),
      users: users ?? this.users,
      groups: groups ?? this.groups,
      expenses: expenses ?? this.expenses,
      settlements: settlements ?? this.settlements,
      recurringRules: recurringRules ?? this.recurringRules,
      pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
      isSyncing: isSyncing ?? this.isSyncing,
      lastSyncReport: lastSyncReport ?? this.lastSyncReport,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      pendingLocalMigration: clearPendingMigration
          ? null
          : (pendingLocalMigration ?? this.pendingLocalMigration),
      unmergedLocalCounts: unmergedLocalCounts ?? this.unmergedLocalCounts,
      e2eeEnabledGroupIds: e2eeEnabledGroupIds ?? this.e2eeEnabledGroupIds,
      missingEncryptionKeyGroupIds:
          missingEncryptionKeyGroupIds ?? this.missingEncryptionKeyGroupIds,
      lastReminderSyncStatus:
          lastReminderSyncStatus ?? this.lastReminderSyncStatus,
    );
  }
}

class LedgerNotifier extends StateNotifier<LedgerState> {
  LedgerNotifier(
    this._coordinator,
    this._db,
    this._sync, {
    ReceiptOcrService? receiptOcrService,
    FxRateService? fxRateService,
    ExportService? exportService,
    KeyVaultService? keyVaultService,
    WidgetBridgeService? widgetBridgeService,
    ReminderService? reminderService,
    BackgroundSyncManager? backgroundSyncManager,
    FirestoreTransport? firestoreTransport,
    SettingsState Function()? readSettings,
  })  : _receiptOcrService = receiptOcrService,
        _fxRateService = fxRateService,
        _exportService = exportService,
        _keyVaultService = keyVaultService,
        _widgetBridgeService = widgetBridgeService,
        _reminderService = reminderService,
        _backgroundSyncManager = backgroundSyncManager,
        _firestoreTransport = firestoreTransport,
        _readSettings = readSettings,
        super(const LedgerState()) {
    refresh();
  }

  final LedgerCoordinator _coordinator;
  final LocalDatabase _db;
  final SyncRepository _sync;
  ReceiptOcrService? _receiptOcrService;
  bool _ownsReceiptOcrService = false;
  FxRateService? _fxRateService;
  bool _ownsFxRateService = false;
  ExportService? _exportService;
  KeyVaultService? _keyVaultService;
  WidgetBridgeService? _widgetBridgeService;
  ReminderService? _reminderService;
  final BackgroundSyncManager? _backgroundSyncManager;
  final FirestoreTransport? _firestoreTransport;
  final SettingsState Function()? _readSettings;
  bool _isGeneratingRecurring = false;

  ReceiptService get receiptService => _coordinator.receiptService;

  ExportService get exportService =>
      _exportService ??= ExportService(localDb: _db);

  KeyVaultService get keyVaultService =>
      _keyVaultService ??= KeyVaultService(localDb: _db);

  WidgetBridgeService get widgetBridgeService =>
      _widgetBridgeService ??= WidgetBridgeService();

  ReminderService get reminderService =>
      _reminderService ??= ReminderService(localDb: _db);

  FxRateService get fxRateService {
    final existing = _fxRateService;
    if (existing != null) return existing;
    _ownsFxRateService = true;
    return _fxRateService = FxRateService(localDb: _db);
  }

  ReceiptOcrService get _ocrService {
    final existing = _receiptOcrService;
    if (existing != null) return existing;
    _ownsReceiptOcrService = true;
    return _receiptOcrService = ReceiptOcrService();
  }

  @override
  void dispose() {
    if (_ownsReceiptOcrService) {
      _receiptOcrService?.dispose();
    }
    if (_ownsFxRateService) {
      _fxRateService?.dispose();
    }
    super.dispose();
  }

  Future<void> loadInitial() => refresh(generateDue: true);

  Future<void> refresh({bool generateDue = true}) async {
    try {
      final user = await _sync.currentUser();
      final activeUserId = user?.id ?? LocalDatabase.localFallbackUserId;

      if (generateDue && !_isGeneratingRecurring) {
        _isGeneratingRecurring = true;
        try {
          await _coordinator.generateDueRecurringExpenses(
            activeUserId: activeUserId,
            authorDisplayName: user?.displayName,
          );
        } finally {
          _isGeneratingRecurring = false;
        }
      }

      final users = await _db.getUsers();
      final groups = await _db.getGroups();
      final expenses = await _db.getExpenses();
      final settlements = await _db.getSettlements();
      final recurringRules = await _db.getRecurringRules();
      final outbox = await _db.getPendingOutbox();
      final localMeCounts = await _db.countLocalMeRecords();
      final groupKeys = await _db.getAllGroupKeyMetadata();
      final e2eeEnabledIds = {
        for (final k in groupKeys)
          if (k.isE2eeEnabled) k.groupId,
      };

      if (!mounted) return;
      state = state.copyWith(
        currentUser: user,
        clearUser: user == null,
        users: users,
        groups: groups,
        expenses: expenses,
        settlements: settlements,
        recurringRules: recurringRules,
        pendingOutboxCount: outbox.length,
        unmergedLocalCounts: localMeCounts,
        e2eeEnabledGroupIds: e2eeEnabledIds,
        clearError: true,
      );

      await _refreshWidgetAndReminders();
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(errorMessage: e.toString());
    }
  }

  Future<ReminderSyncStatus?> refreshWidgetAndReminders() =>
      _refreshWidgetAndReminders();

  Future<ReminderSyncStatus?> _refreshWidgetAndReminders() async {
    if (!mounted) return null;
    try {
      final settings = await _resolveEffectiveSettings();
      if (!mounted) return null;
      final snapshot = state;

      try {
        await widgetBridgeService.pushSummary(
          groups: snapshot.groups,
          expenses: snapshot.expenses,
          settlements: snapshot.settlements,
          activeUserId: snapshot.activeUserId,
          primaryCurrency: settings.defaultCurrency,
          hideAmounts: settings.hideWidgetAmounts,
        );
      } catch (_) {
        // Non-fatal: missing platform widget plugin must never fail UI loads.
      }

      try {
        await _backgroundSyncManager?.syncPeriodicRegistration(
          enabled: settings.backgroundSyncEnabled,
          pendingOutboxCount: snapshot.pendingOutboxCount,
        );
      } catch (_) {
        // Non-fatal: missing workmanager plugin in tests must never fail UI loads.
      }

      try {
        final status = await reminderService.syncPreferencesAndSchedule(
          recurringEnabled: settings.recurringRemindersEnabled,
          balanceDigestEnabled: settings.balanceDigestEnabled,
          digestCadenceDays: settings.balanceDigestCadenceDays,
          recurringRules: snapshot.recurringRules,
          groups: snapshot.groups,
          expenses: snapshot.expenses,
          settlements: snapshot.settlements,
          activeUserId: snapshot.activeUserId,
        );
        if (mounted) {
          state = state.copyWith(lastReminderSyncStatus: status);
        }
        return status;
      } catch (_) {
        // Non-fatal: missing notification plugin/table must never fail UI loads.
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<SettingsState> _resolveEffectiveSettings() async {
    final loaded = _readSettings?.call();
    if (loaded != null && loaded.isLoaded) {
      return loaded;
    }

    final rawCurrency =
        await _getSettingSafe(SettingsNotifier.defaultCurrencyKey);
    final rawHide = await _getSettingSafe(SettingsNotifier.hideWidgetAmountsKey);
    final rawRecurring =
        await _getSettingSafe(SettingsNotifier.recurringRemindersEnabledKey);
    final rawDigest =
        await _getSettingSafe(SettingsNotifier.balanceDigestEnabledKey);
    final rawCadence =
        await _getSettingSafe(SettingsNotifier.balanceDigestCadenceDaysKey);
    final rawBgSync =
        await _getSettingSafe(SettingsNotifier.backgroundSyncEnabledKey);

    final fallbackCurrency = state.currentUser?.defaultCurrency ?? 'USD';
    final normalizedCurrency = rawCurrency?.trim().toUpperCase() ?? '';
    return SettingsState(
      defaultCurrency: normalizedCurrency.isNotEmpty
          ? normalizedCurrency
          : fallbackCurrency,
      hideWidgetAmounts: rawHide == 'true',
      recurringRemindersEnabled: rawRecurring == 'true',
      balanceDigestEnabled: rawDigest == 'true',
      balanceDigestCadenceDays:
          (int.tryParse(rawCadence ?? '') ?? 7).clamp(1, 365),
      backgroundSyncEnabled: rawBgSync == null ? true : rawBgSync != 'false',
      isLoaded: true,
    );
  }

  Future<String?> _getSettingSafe(String key) async {
    try {
      return await _db.getSetting(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> signInWithGoogle() async {
    try {
      final user = await _sync.signIn();
      if (user == null) {
        return;
      }
      await _db.upsertUser(user);
      final counts = await _db.countLocalMeRecords();
      await refresh();

      if (counts.hasAny) {
        state = state.copyWith(
          pendingLocalMigration: LocalMigrationPrompt(
            targetUser: user,
            groupCount: counts.groupCount,
            expenseCount: counts.expenseCount,
            settlementCount: counts.settlementCount,
            outboxCount: counts.outboxCount,
          ),
        );
      }
    } catch (e) {
      state = state.copyWith(errorMessage: e.toString());
    }
  }

  Future<void> confirmLocalMigration() async {
    final targetUser =
        state.currentUser ?? state.pendingLocalMigration?.targetUser;
    if (targetUser == null) return;
    try {
      await _coordinator.migrateLocalIdentity(targetUser);
      state = state.copyWith(clearPendingMigration: true);
      await refresh();
    } catch (e) {
      state = state.copyWith(errorMessage: e.toString());
    }
  }

  void deferLocalMigration() {
    state = state.copyWith(clearPendingMigration: true);
  }

  Future<void> cancelSignInDuringMigration() async {
    await signOut();
  }

  Future<void> signOut() async {
    await _sync.signOut();
    state = state.copyWith(
      clearUser: true,
      clearPendingMigration: true,
    );
  }

  Future<ExpenseGroup> createGroup({
    required String name,
    required GroupCategory category,
    required String currency,
    required List<String> memberIds,
    bool simplifyDebts = true,
    bool enableE2ee = false,
  }) async {
    final group = await _coordinator.createGroup(
      name: name,
      category: category,
      currency: currency,
      creatorId: state.activeUserId,
      memberIds: memberIds,
      simplifyDebts: simplifyDebts,
      authorDisplayName: state.currentUser?.displayName,
    );
    if (enableE2ee) {
      await enableGroupE2ee(group.id);
    } else {
      await refresh();
    }
    return group;
  }

  Future<ExpenseGroup> createDirectFriendLedger({
    required String friendEmail,
    String? friendDisplayName,
    String? currency,
  }) async {
    final group = await _coordinator.createDirectFriendLedger(
      creatorId: state.activeUserId,
      friendEmail: friendEmail,
      friendDisplayName: friendDisplayName,
      currency: currency ?? state.currentUser?.defaultCurrency ?? 'USD',
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
    return group;
  }

  Future<void> updateGroup(ExpenseGroup updatedGroup) async {
    await _coordinator.updateGroup(
      updatedGroup: updatedGroup,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
  }

  Future<void> addExpense({
    required String groupId,
    required String title,
    required int amountMinor,
    required String currency,
    required String category,
    required SplitMode splitMode,
    required List<ExpensePayer> payers,
    required List<ExpenseSplit> splits,
    int? expenseDateMillis,
    String? notes,
    String? fxBaseCurrency,
    String? fxQuoteCurrency,
    int? fxRateMicros,
    String? fxRateDate,
    String? receiptLocalId,
    String? receiptLocalPath,
    String? receiptDriveFileId,
    ItemizedReceiptPayload? itemizedPayload,
    String? recurringRuleId,
  }) async {
    await _coordinator.recordExpense(
      groupId: groupId,
      title: title,
      amountMinor: amountMinor,
      currency: currency,
      category: category,
      splitMode: splitMode,
      payers: payers,
      splits: splits,
      authorId: state.activeUserId,
      expenseDateMillis: expenseDateMillis,
      notes: notes,
      authorDisplayName: state.currentUser?.displayName,
      fxBaseCurrency: fxBaseCurrency,
      fxQuoteCurrency: fxQuoteCurrency,
      fxRateMicros: fxRateMicros,
      fxRateDate: fxRateDate,
      receiptLocalId: receiptLocalId,
      receiptLocalPath: receiptLocalPath,
      receiptDriveFileId: receiptDriveFileId,
      itemizedPayload: itemizedPayload,
      recurringRuleId: recurringRuleId,
    );
    await refresh();
  }

  Future<void> updateExpense(
    Expense updatedExpense, {
    String? receiptLocalPath,
  }) async {
    await _coordinator.updateExpense(
      updatedExpense: updatedExpense,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
      receiptLocalPath: receiptLocalPath,
    );
    await refresh();
  }

  Future<StoredReceipt> attachAndCompressReceipt(
    String sourcePath, {
    String? receiptLocalId,
  }) {
    return _coordinator.attachReceiptToCache(
      sourcePath,
      receiptLocalId: receiptLocalId,
    );
  }

  Future<OcrReceiptDraft> scanReceiptOnDevice(
    String imagePath, {
    String? currencyCode,
  }) {
    final minorDigits = currencyCode == null
        ? 2
        : CurrencySpec.of(currencyCode).minorDigits;
    return _ocrService.scanReceipt(imagePath, minorDigits: minorDigits);
  }

  Future<String?> downloadReceiptImage(Expense expense) async {
    try {
      return await _coordinator.ensureReceiptDownloaded(expense);
    } on MissingGroupEncryptionKeyException catch (e) {
      final nextMissing = {
        ...state.missingEncryptionKeyGroupIds,
        e.groupId,
      }.toList()
        ..sort();
      state = state.copyWith(
        missingEncryptionKeyGroupIds: nextMissing,
        errorMessage: e.message,
      );
      return null;
    } catch (e) {
      state = state.copyWith(errorMessage: e.toString());
      return null;
    }
  }

  Future<void> deleteExpense(Expense expense) async {
    await _coordinator.deleteExpense(
      expense: expense,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
  }

  Future<void> settleUp({
    required String groupId,
    required String fromUserId,
    required String toUserId,
    required int amountMinor,
    required String currency,
    int? settledAtMillis,
    String method = 'Cash',
    String? note,
  }) async {
    await _coordinator.recordSettlement(
      groupId: groupId,
      fromUserId: fromUserId,
      toUserId: toUserId,
      amountMinor: amountMinor,
      currency: currency,
      authorId: state.activeUserId,
      settledAtMillis: settledAtMillis,
      method: method,
      note: note,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
  }

  Future<void> updateSettlement(Settlement updatedSettlement) async {
    await _coordinator.updateSettlement(
      updatedSettlement: updatedSettlement,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
  }

  Future<void> deleteSettlement(Settlement settlement) async {
    await _coordinator.deleteSettlement(
      settlement: settlement,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
  }

  Future<String> inviteMember({
    required ExpenseGroup group,
    required String email,
  }) async {
    final inviteLink = await _coordinator.inviteMember(
      group: group,
      email: email,
      authorId: state.activeUserId,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
    return inviteLink;
  }

  Future<ExpenseGroup?> joinSharedGroup(String invitePayloadOrFolderId) async {
    try {
      final group = await _coordinator.joinSharedGroup(
        invitePayloadOrFolderId: invitePayloadOrFolderId,
      );
      await refresh();
      return group;
    } on MissingGroupEncryptionKeyException catch (e) {
      final nextMissing = {
        ...state.missingEncryptionKeyGroupIds,
        e.groupId,
      }.toList()
        ..sort();
      await refresh();
      state = state.copyWith(
        missingEncryptionKeyGroupIds: nextMissing,
        errorMessage: e.message,
      );
      rethrow;
    }
  }

  Future<void> syncNow() async {
    state = state.copyWith(isSyncing: true, clearError: true);
    try {
      final report = await _coordinator.syncAll();
      await refresh();
      state = state.copyWith(
        isSyncing: false,
        lastSyncReport: report,
        missingEncryptionKeyGroupIds: report.missingEncryptionKeyGroupIds,
      );
    } on MissingGroupEncryptionKeyException catch (e) {
      final nextMissing = {
        ...state.missingEncryptionKeyGroupIds,
        e.groupId,
      }.toList()
        ..sort();
      state = state.copyWith(
        isSyncing: false,
        missingEncryptionKeyGroupIds: nextMissing,
        errorMessage: e.message,
      );
    } catch (e) {
      state = state.copyWith(isSyncing: false, errorMessage: e.toString());
    }
  }

  // --- E2EE Key Management (`ARCH-501`, `FEAT-P3-03`) ---

  Future<GroupKeyBundle> enableGroupE2ee(String groupId) async {
    final existingEnabled = await keyVaultService.isGroupE2eeEnabled(groupId);
    final existingKey = await keyVaultService.getGroupKey(groupId);
    final bundle = (existingEnabled && existingKey != null)
        ? existingKey
        : await keyVaultService.generateAndEnableGroupKey(groupId);
    final nextMissing = state.missingEncryptionKeyGroupIds
        .where((id) => id != bundle.groupId)
        .toList();
    await refresh(generateDue: false);
    state = state.copyWith(missingEncryptionKeyGroupIds: nextMissing);
    return bundle;
  }

  Future<GroupKeyBundle> importGroupEncryptionKey({
    required String payload,
    String? expectedGroupId,
  }) async {
    final bundle = await keyVaultService.importKeyUriOrRaw(
      payload: payload,
      expectedGroupId: expectedGroupId,
    );
    final nextMissing = state.missingEncryptionKeyGroupIds
        .where((id) => id != bundle.groupId)
        .toList();
    await refresh(generateDue: false);
    state = state.copyWith(
      missingEncryptionKeyGroupIds: nextMissing,
      clearError: true,
    );
    return bundle;
  }

  Future<String?> getGroupKeyShareUri(String groupId) async {
    final bundle = await keyVaultService.getGroupKey(groupId);
    if (bundle == null) return null;
    return keyVaultService.buildShareUri(bundle);
  }

  Future<bool> isGroupE2eeEnabled(String groupId) =>
      keyVaultService.isGroupE2eeEnabled(groupId);

  // --- Recurring Expenses (`CORE-402`, `FEAT-P2-05`) ---

  Future<RecurringRule> createRecurringRule({
    required String groupId,
    required RecurrenceFrequency frequency,
    required RecurringExpenseTemplate template,
    int? anchorDay,
    int? nextDueMillis,
    int? endMillis,
    bool createInitialExpense = false,
    int? initialDateMillis,
  }) async {
    final rule = await _coordinator.createRecurringRule(
      groupId: groupId,
      ownerUserId: state.activeUserId,
      frequency: frequency,
      template: template,
      anchorDay: anchorDay,
      nextDueMillis: nextDueMillis,
      endMillis: endMillis,
      createInitialExpense: createInitialExpense,
      initialDateMillis: initialDateMillis,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh(generateDue: false);
    return rule;
  }

  Future<RecurringRule> updateRecurringRule(RecurringRule updatedRule) async {
    final rule = await _coordinator.updateRecurringRule(
      updatedRule: updatedRule,
      authorId: state.activeUserId,
    );
    await refresh(generateDue: false);
    return rule;
  }

  Future<RecurringRule> pauseRecurringRule(
    RecurringRule rule, {
    bool isPaused = true,
  }) =>
      setRecurringRulePaused(rule, isPaused);

  Future<RecurringRule> setRecurringRulePaused(
    RecurringRule rule,
    bool isPaused,
  ) async {
    final updated = await _coordinator.setRecurringRulePaused(
      rule: rule,
      isPaused: isPaused,
      authorId: state.activeUserId,
    );
    await refresh(generateDue: false);
    return updated;
  }

  Future<RecurringRule> deleteRecurringRule(RecurringRule rule) async {
    final tombstone = await _coordinator.deleteRecurringRule(
      rule: rule,
      authorId: state.activeUserId,
    );
    await refresh(generateDue: false);
    return tombstone;
  }

  Future<List<Expense>> generateDueRecurringExpenses({
    int? nowMillis,
    bool ownerOnly = true,
  }) async {
    final generated = await _coordinator.generateDueRecurringExpenses(
      nowMillis: nowMillis,
      activeUserId: state.activeUserId,
      ownerOnly: ownerOnly,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh(generateDue: false);
    return generated;
  }

  // --- Export & JSON Backup/Restore (`CORE-403`, `FEAT-P2-07`) ---

  Map<String, AppUser> _usersByIdMap() {
    final map = <String, AppUser>{
      for (final u in state.users) u.id.trim().toLowerCase(): u,
    };
    final current = state.currentUser;
    if (current != null) {
      map.putIfAbsent(current.id.trim().toLowerCase(), () => current);
    }
    return map;
  }

  Future<String> exportGroupCsv(
    String groupId, {
    bool share = true,
  }) async {
    final csvStr = exportService.generateCsv(
      groups: state.groups,
      expenses: state.expenses,
      settlements: state.settlements,
      usersById: _usersByIdMap(),
      activeUserId: state.activeUserId,
      filterGroupId: groupId,
    );
    if (share) {
      final group = state.groups.cast<ExpenseGroup?>().firstWhere(
            (g) => g?.id == groupId,
            orElse: () => null,
          );
      final slug = (group?.name ?? groupId)
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
      await exportService.shareFileBytes(
        'fairledger_${slug.isEmpty ? 'group' : slug}.csv',
        Uint8List.fromList(utf8.encode(csvStr)),
        'text/csv',
        subject: 'FairLedger Export (${group?.name ?? groupId})',
      );
    }
    return csvStr;
  }

  Future<String> exportAllCsv({bool share = true}) async {
    final csvStr = exportService.generateCsv(
      groups: state.groups,
      expenses: state.expenses,
      settlements: state.settlements,
      usersById: _usersByIdMap(),
      activeUserId: state.activeUserId,
    );
    if (share) {
      await exportService.shareFileBytes(
        'fairledger_all_expenses.csv',
        Uint8List.fromList(utf8.encode(csvStr)),
        'text/csv',
        subject: 'FairLedger Full CSV Export',
      );
    }
    return csvStr;
  }

  Future<Uint8List> exportGroupPdf(
    ExpenseGroup group, {
    bool share = true,
  }) async {
    final pdfBytes = await exportService.generateGroupPdf(
      group: group,
      expenses: state.expenses,
      settlements: state.settlements,
      usersById: _usersByIdMap(),
    );
    if (share) {
      final slug = group.name
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
      await exportService.shareFileBytes(
        'fairledger_${slug.isEmpty ? 'group' : slug}_report.pdf',
        pdfBytes,
        'application/pdf',
        subject: 'FairLedger Summary: ${group.name}',
      );
    }
    return pdfBytes;
  }

  Future<String> exportFullBackupJson({bool share = true}) async {
    final users = await _db.getUsers();
    final groups = await _db.getGroups();
    final expenses = await _db.getExpenses();
    final settlements = await _db.getSettlements();
    final rules = await _db.getRecurringRules(includeDeleted: true);

    final summary = await exportService.exportFullBackup(
      users: users,
      groups: groups,
      expenses: expenses,
      settlements: settlements,
      recurringRules: rules,
      share: share,
    );
    return summary.jsonContent;
  }

  BackupPreview previewBackupRestore(String jsonStr) =>
      exportService.parseAndValidateBackup(jsonStr);

  Future<String?> pickJsonBackupFile() => exportService.pickJsonBackupFile();

  Future<BackupRestoreResult> restoreBackupJson(
    String jsonStr, {
    bool replaceExisting = false,
  }) async {
    final result = await exportService.restoreFromBackupJson(
      jsonStr,
      replaceExisting: replaceExisting,
    );
    await refresh(generateDue: false);
    return result;
  }

  Future<ByoGcpConnectionTestResult> testByoGcpConnection(
    ByoGcpConfig config,
  ) async {
    try {
      final activeUser = state.currentUser ?? await _sync.currentUser();
      final repo = GcpFirestoreSyncRepository(
        config: config,
        transport: _firestoreTransport ?? HttpFirestoreTransport(),
        testSignedInUser: activeUser,
      );
      return await repo.verifyConnection();
    } on ByoGcpConfigException catch (e) {
      return ByoGcpConnectionTestResult(
        success: false,
        projectId: config.projectId.trim(),
        message: e.message,
      );
    } catch (e) {
      return ByoGcpConnectionTestResult(
        success: false,
        projectId: config.projectId.trim(),
        message: 'Connection test failed: $e',
      );
    }
  }
}

final recurringRulesProvider = Provider<List<RecurringRule>>(
  (ref) => ref.watch(ledgerProvider).recurringRules,
);

final groupRecurringRulesProvider =
    Provider.family<List<RecurringRule>, String>(
  (ref, groupId) => ref
      .watch(recurringRulesProvider)
      .where((r) => r.groupId == groupId && !r.isDeleted)
      .toList(),
);

final ledgerProvider = StateNotifierProvider<LedgerNotifier, LedgerState>(
  (ref) {
    final notifier = LedgerNotifier(
      ref.watch(coordinatorProvider),
      ref.watch(localDbProvider),
      ref.watch(syncRepoProvider),
      receiptOcrService: ref.watch(receiptOcrServiceProvider),
      fxRateService: ref.watch(fxRateServiceProvider),
      exportService: ref.watch(exportServiceProvider),
      keyVaultService: ref.watch(keyVaultServiceProvider),
      widgetBridgeService: ref.watch(widgetBridgeServiceProvider),
      reminderService: ref.watch(reminderServiceProvider),
      backgroundSyncManager: ref.watch(backgroundSyncManagerProvider),
      firestoreTransport: ref.watch(firestoreTransportProvider),
      readSettings: () => ref.read(settingsProvider),
    );
    ref.listen<SettingsState>(settingsProvider, (prev, next) {
      if (prev?.defaultCurrency != next.defaultCurrency ||
          prev?.hideWidgetAmounts != next.hideWidgetAmounts ||
          prev?.recurringRemindersEnabled != next.recurringRemindersEnabled ||
          prev?.balanceDigestEnabled != next.balanceDigestEnabled ||
          prev?.balanceDigestCadenceDays != next.balanceDigestCadenceDays ||
          prev?.backgroundSyncEnabled != next.backgroundSyncEnabled ||
          (prev?.isLoaded != next.isLoaded && next.isLoaded)) {
        notifier.refreshWidgetAndReminders();
      }
    });
    return notifier;
  },
);
