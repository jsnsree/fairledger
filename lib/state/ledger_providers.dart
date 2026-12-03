import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/fx_rate_service.dart';
import '../data/google_drive_sync_repository.dart';
import '../data/ledger_coordinator.dart';
import '../data/local_database.dart';
import '../data/receipt_ocr_service.dart';
import '../data/receipt_service.dart';
import '../data/sync_repository.dart';
import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';

final localDbProvider = Provider<LocalDatabase>((ref) => LocalDatabase());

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

final syncRepoProvider = Provider<SyncRepository>(
  (ref) => GoogleDriveSyncRepository(),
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
    this.pendingOutboxCount = 0,
    this.isSyncing = false,
    this.lastSyncReport,
    this.errorMessage,
    this.pendingLocalMigration,
    this.unmergedLocalCounts = const LocalMeRecordCounts(),
  });

  final AppUser? currentUser;
  final List<AppUser> users;
  final List<ExpenseGroup> groups;
  final List<Expense> expenses;
  final List<Settlement> settlements;
  final int pendingOutboxCount;
  final bool isSyncing;
  final SyncReport? lastSyncReport;
  final String? errorMessage;
  final LocalMigrationPrompt? pendingLocalMigration;
  final LocalMeRecordCounts unmergedLocalCounts;

  String get activeUserId =>
      currentUser?.id ?? LocalDatabase.localFallbackUserId;

  List<ExpenseGroup> get visibleGroups =>
      groups.where((g) => !g.isDirect).toList();

  bool get hasUnmergedLocalData =>
      currentUser != null && unmergedLocalCounts.hasAny;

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
    int? pendingOutboxCount,
    bool? isSyncing,
    SyncReport? lastSyncReport,
    String? errorMessage,
    bool clearError = false,
    LocalMigrationPrompt? pendingLocalMigration,
    bool clearPendingMigration = false,
    LocalMeRecordCounts? unmergedLocalCounts,
  }) {
    return LedgerState(
      currentUser: clearUser ? null : (currentUser ?? this.currentUser),
      users: users ?? this.users,
      groups: groups ?? this.groups,
      expenses: expenses ?? this.expenses,
      settlements: settlements ?? this.settlements,
      pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
      isSyncing: isSyncing ?? this.isSyncing,
      lastSyncReport: lastSyncReport ?? this.lastSyncReport,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      pendingLocalMigration: clearPendingMigration
          ? null
          : (pendingLocalMigration ?? this.pendingLocalMigration),
      unmergedLocalCounts: unmergedLocalCounts ?? this.unmergedLocalCounts,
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
  })  : _receiptOcrService = receiptOcrService,
        _fxRateService = fxRateService,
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

  ReceiptService get receiptService => _coordinator.receiptService;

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

  Future<void> refresh() async {
    try {
      final user = await _sync.currentUser();
      final users = await _db.getUsers();
      final groups = await _db.getGroups();
      final expenses = await _db.getExpenses();
      final settlements = await _db.getSettlements();
      final outbox = await _db.getPendingOutbox();
      final localMeCounts = await _db.countLocalMeRecords();

      state = state.copyWith(
        currentUser: user,
        clearUser: user == null,
        users: users,
        groups: groups,
        expenses: expenses,
        settlements: settlements,
        pendingOutboxCount: outbox.length,
        unmergedLocalCounts: localMeCounts,
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(errorMessage: e.toString());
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

  Future<void> createGroup({
    required String name,
    required GroupCategory category,
    required String currency,
    required List<String> memberIds,
    bool simplifyDebts = true,
  }) async {
    await _coordinator.createGroup(
      name: name,
      category: category,
      currency: currency,
      creatorId: state.activeUserId,
      memberIds: memberIds,
      simplifyDebts: simplifyDebts,
      authorDisplayName: state.currentUser?.displayName,
    );
    await refresh();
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
    final group = await _coordinator.joinSharedGroup(
      invitePayloadOrFolderId: invitePayloadOrFolderId,
    );
    await refresh();
    return group;
  }

  Future<void> syncNow() async {
    state = state.copyWith(isSyncing: true, clearError: true);
    try {
      final report = await _coordinator.syncAll();
      await refresh();
      state = state.copyWith(isSyncing: false, lastSyncReport: report);
    } catch (e) {
      state = state.copyWith(isSyncing: false, errorMessage: e.toString());
    }
  }
}

final ledgerProvider = StateNotifierProvider<LedgerNotifier, LedgerState>(
  (ref) => LedgerNotifier(
    ref.watch(coordinatorProvider),
    ref.watch(localDbProvider),
    ref.watch(syncRepoProvider),
    receiptOcrService: ref.watch(receiptOcrServiceProvider),
    fxRateService: ref.watch(fxRateServiceProvider),
  ),
);
