import 'dart:io';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'google_drive_sync_repository.dart';
import 'key_vault_service.dart';
import 'local_database.dart';
import 'receipt_service.dart';
import 'recurring_expense_engine.dart';
import 'sync_repository.dart';

/// Coordinates local-first writes, HLC ordering, validation, and remote sync.
class LedgerCoordinator {
  LedgerCoordinator({
    required this.localDb,
    required this.syncRepo,
    ReceiptService? receiptService,
    RecurringExpenseEngine? recurringEngine,
    Uuid? uuid,
  })  : receiptService = receiptService ?? ReceiptService(),
        _uuid = uuid ?? const Uuid() {
    _recurringEngine = recurringEngine ??
        RecurringExpenseEngine(localDb: localDb, uuid: _uuid);
  }

  final LocalDatabase localDb;
  final SyncRepository syncRepo;
  final ReceiptService receiptService;
  late final RecurringExpenseEngine _recurringEngine;
  final Uuid _uuid;

  HlcTimestamp? _clock;
  bool _clockSeeded = false;
  Future<SyncReport>? _inFlightSync;

  Future<void> _ensureClockSeeded(String nodeId) async {
    if (_clockSeeded) return;
    final persistedMax = await localDb.getMaxHlcTimestamp();
    if (persistedMax != null) {
      if (_clock == null || persistedMax.compareTo(_clock!) > 0) {
        _clock = persistedMax;
      }
    }
    _clockSeeded = true;
  }

  Future<void> _enqueueLocalOp(
    SyncOperation op,
    DatabaseExecutor executor,
  ) async {
    await localDb.enqueueOutbox(op, executor: executor);
    await localDb.markOpApplied(op.opId, op.groupId, executor: executor);
  }

  Future<String> _nextHlc(String nodeId) async {
    await _ensureClockSeeded(nodeId);
    _clock = HlcTimestamp.nextLocal(_clock, nodeId);
    return _clock.toString();
  }

  List<String> _normalizeMembers(Iterable<String> memberIds) {
    return memberIds
        .map((m) => m.trim().toLowerCase())
        .where((m) => m.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  bool _isValidEmail(String email) {
    final trimmed = email.trim();
    if (trimmed.isEmpty || trimmed.contains(' ')) return false;
    final atIdx = trimmed.indexOf('@');
    if (atIdx <= 0 || atIdx == trimmed.length - 1) return false;
    final domain = trimmed.substring(atIdx + 1);
    return domain.contains('.') &&
        !domain.startsWith('.') &&
        !domain.endsWith('.');
  }

  Future<ExpenseGroup> createGroup({
    required String name,
    required GroupCategory category,
    required String currency,
    required String creatorId,
    required List<String> memberIds,
    bool simplifyDebts = true,
    String? authorDisplayName,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Group name cannot be empty');
    }

    final normalizedCreator = creatorId.trim().toLowerCase();
    final groupId = _uuid.v4();
    final hlc = await _nextHlc(normalizedCreator);
    final uniqueMembers = _normalizeMembers([...memberIds, normalizedCreator]);

    var group = ExpenseGroup(
      id: groupId,
      name: trimmedName,
      category: category,
      defaultCurrency: currency.toUpperCase(),
      memberIds: uniqueMembers,
      createdAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      hlcTimestamp: hlc,
      simplifyDebts: simplifyDebts,
    );

    // Try creating Drive folder eagerly if online & signed in; otherwise sync later.
    if (normalizedCreator != LocalDatabase.localFallbackUserId) {
      try {
        final user = await syncRepo.currentUser();
        if (user != null) {
          final existingFolderId = group.driveFolderId;
      final folderId = (existingFolderId != null && existingFolderId.isNotEmpty)
          ? existingFolderId
          : await syncRepo.ensureGroupContainer(group);
          group = group.copyWith(driveFolderId: folderId);
        }
      } catch (_) {
        // Offline-first: group works locally and gets Drive folder on next sync.
      }
    }

    await localDb.runInTransaction((txn) async {
      await localDb.upsertGroupLww(group, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: group.id,
          authorId: normalizedCreator,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.upsertGroup,
          payload: group.toJson(),
        ),
        txn,
      );
    });
    return group;
  }

  /// Creates or returns an existing canonical 1-on-1 direct friend ledger (ADR-002).
  Future<ExpenseGroup> createDirectFriendLedger({
    required String creatorId,
    required String friendEmail,
    String? friendDisplayName,
    String currency = 'USD',
    String? authorDisplayName,
  }) async {
    final normalizedCreator = creatorId.trim().toLowerCase();
    final normalizedFriend = friendEmail.trim().toLowerCase();
    if (!_isValidEmail(normalizedFriend)) {
      throw FormatException('Invalid friend email: $friendEmail');
    }
    if (normalizedFriend == normalizedCreator) {
      throw ArgumentError('Cannot create a 1-on-1 ledger with yourself');
    }

    final existingGroups = await localDb.getGroups();
    for (final g in existingGroups) {
      if (g.isDirect &&
          g.memberIds.length == 2 &&
          g.memberIds.contains(normalizedCreator) &&
          g.memberIds.contains(normalizedFriend)) {
        return g;
      }
    }

    if (friendDisplayName != null && friendDisplayName.trim().isNotEmpty) {
      final existingUser = await localDb.getUserById(normalizedFriend);
      if (existingUser == null) {
        await localDb.upsertUser(
          AppUser(
            id: normalizedFriend,
            email: normalizedFriend,
            displayName: friendDisplayName.trim(),
            defaultCurrency: currency.toUpperCase(),
          ),
        );
      }
    }

    final isLocalMode =
        normalizedCreator == LocalDatabase.localFallbackUserId ||
            normalizedFriend == LocalDatabase.localFallbackUserId;
    final groupId = isLocalMode
        ? _uuid.v4()
        : canonicalDirectGroupId(normalizedCreator, normalizedFriend);
    final members = _normalizeMembers([normalizedCreator, normalizedFriend]);
    final hlc = await _nextHlc(normalizedCreator);

    var group = ExpenseGroup(
      id: groupId,
      name: (friendDisplayName != null && friendDisplayName.trim().isNotEmpty)
          ? friendDisplayName.trim()
          : normalizedFriend,
      category: GroupCategory.friends,
      defaultCurrency: currency.toUpperCase(),
      memberIds: members,
      createdAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      hlcTimestamp: hlc,
      simplifyDebts: true,
      isDirect: true,
    );

    // ADR-002 canonical folder creator: lexicographically smaller member creates Drive folder.
    if (!isLocalMode && members.first == normalizedCreator) {
      try {
        final user = await syncRepo.currentUser();
        if (user != null) {
          final existingFolderId = group.driveFolderId;
      final folderId = (existingFolderId != null && existingFolderId.isNotEmpty)
          ? existingFolderId
          : await syncRepo.ensureGroupContainer(group);
          group = group.copyWith(driveFolderId: folderId);
        }
      } catch (_) {
        // Offline-first: folder provisioned on next sync.
      }
    }

    await localDb.runInTransaction((txn) async {
      await localDb.upsertGroupLww(group, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: group.id,
          authorId: normalizedCreator,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.upsertGroup,
          payload: group.toJson(),
        ),
        txn,
      );
    });

    return group;
  }

  Future<ExpenseGroup> updateGroup({
    required ExpenseGroup updatedGroup,
    required String authorId,
    String? authorDisplayName,
  }) async {
    final trimmedName = updatedGroup.name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Group name cannot be empty');
    }

    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final normalizedMembers = _normalizeMembers(updatedGroup.memberIds);

    final group = updatedGroup.copyWith(
      name: trimmedName,
      defaultCurrency: updatedGroup.defaultCurrency.toUpperCase(),
      memberIds: normalizedMembers,
      hlcTimestamp: hlc,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertGroupLww(group, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: group.id,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.upsertGroup,
          payload: group.toJson(),
        ),
        txn,
      );
    });
    return group;
  }

  void _validateExpenseAmounts({
    required int amountMinor,
    required List<ExpensePayer> payers,
    required List<ExpenseSplit> splits,
  }) {
    if (amountMinor <= 0) {
      throw ArgumentError('Expense amount must be positive');
    }
    if (payers.isEmpty || splits.isEmpty) {
      throw ArgumentError('Expense must have at least one payer and split');
    }
    if (payers.any((p) => p.paidMinor < 0) ||
        splits.any((s) => s.owedMinor < 0)) {
      throw ArgumentError('Payer and split amounts cannot be negative');
    }
    final paidSum = payers.fold<int>(0, (sum, p) => sum + p.paidMinor);
    final splitSum = splits.fold<int>(0, (sum, s) => sum + s.owedMinor);
    if (paidSum != amountMinor || splitSum != amountMinor) {
      throw ArgumentError(
        'Invariant violation: paid ($paidSum) and splits ($splitSum) must equal total ($amountMinor)',
      );
    }
  }

  String? _normalizeOptionalCurrency(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim().toUpperCase();
    return trimmed.isEmpty ? null : trimmed;
  }

  String? _normalizeOptionalText(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Compresses and caches a receipt photo locally on-device for offline access.
  Future<StoredReceipt> attachReceiptToCache(
    String sourcePath, {
    String? receiptLocalId,
  }) {
    return receiptService.prepareAndCacheReceipt(
      sourcePath,
      receiptLocalId: receiptLocalId,
    );
  }

  Future<String?> _resolvePendingReceiptPath({
    required String? receiptLocalId,
    required String? receiptLocalPath,
  }) async {
    final normalizedId = _normalizeOptionalText(receiptLocalId);
    if (normalizedId == null) return null;
    final normalizedPath = _normalizeOptionalText(receiptLocalPath);
    if (normalizedPath != null) return normalizedPath;
    return receiptService.getCachedReceiptPath(normalizedId);
  }

  Future<void> _enqueueReceiptIfNeeded({
    required Expense expense,
    required String? resolvedReceiptPath,
    required DatabaseExecutor executor,
  }) async {
    final receiptId = _normalizeOptionalText(expense.receiptLocalId);
    if (receiptId == null || expense.isDeleted) return;
    if (_normalizeOptionalText(expense.receiptDriveFileId) != null) return;
    if (resolvedReceiptPath == null || resolvedReceiptPath.isEmpty) return;

    final existing = await localDb.getReceiptUploadRecord(
      receiptId,
      executor: executor,
    );
    if (existing != null &&
        existing.status == 'uploaded' &&
        existing.localPath == resolvedReceiptPath) {
      return;
    }

    await localDb.enqueueReceiptUpload(
      ReceiptUploadRecord(
        receiptId: receiptId,
        expenseId: expense.id,
        groupId: expense.groupId,
        localPath: resolvedReceiptPath,
        status: 'pending',
        retryCount: existing?.retryCount ?? 0,
        driveFileId: null,
        createdAtMillis: existing?.createdAtMillis ??
            DateTime.now().toUtc().millisecondsSinceEpoch,
      ),
      executor: executor,
    );
  }

  Future<Expense> recordExpense({
    required String groupId,
    required String title,
    required int amountMinor,
    required String currency,
    required String category,
    required SplitMode splitMode,
    required List<ExpensePayer> payers,
    required List<ExpenseSplit> splits,
    required String authorId,
    int? expenseDateMillis,
    String? notes,
    String? authorDisplayName,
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
    _validateExpenseAmounts(
      amountMinor: amountMinor,
      payers: payers,
      splits: splits,
    );
    if (fxRateMicros != null && fxRateMicros <= 0) {
      throw ArgumentError.value(
        fxRateMicros,
        'fxRateMicros',
        'FX rate micros must be positive',
      );
    }

    final normalizedAuthor = authorId.trim().toLowerCase();
    final normalizedReceiptId = _normalizeOptionalText(receiptLocalId);
    final resolvedReceiptPath = await _resolvePendingReceiptPath(
      receiptLocalId: normalizedReceiptId,
      receiptLocalPath: receiptLocalPath,
    );
    final hlc = await _nextHlc(normalizedAuthor);
    final expense = Expense(
      id: _uuid.v4(),
      groupId: groupId,
      title: title.trim(),
      amountMinor: amountMinor,
      currency: currency.toUpperCase(),
      category: category,
      expenseDateMillis:
          expenseDateMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch,
      splitMode: splitMode,
      payers: payers,
      splits: splits,
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
      notes: notes,
      receiptDriveFileId: _normalizeOptionalText(receiptDriveFileId),
      fxBaseCurrency: _normalizeOptionalCurrency(fxBaseCurrency),
      fxQuoteCurrency: _normalizeOptionalCurrency(fxQuoteCurrency),
      fxRateMicros: fxRateMicros,
      fxRateDate: _normalizeOptionalText(fxRateDate),
      receiptLocalId: normalizedReceiptId,
      itemizedPayload: itemizedPayload,
      recurringRuleId: recurringRuleId,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertExpenseLww(expense, executor: txn);
      await _enqueueReceiptIfNeeded(
        expense: expense,
        resolvedReceiptPath: resolvedReceiptPath,
        executor: txn,
      );
      await _enqueueLocalOp(
        SyncOperation(
          schemaVersion: SyncOperation.schemaVersionForExpense(expense),
          opId: _uuid.v4(),
          groupId: groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.upsertExpense,
          payload: expense.toJson(),
        ),
        txn,
      );
    });
    return expense;
  }

  Future<Expense> updateExpense({
    required Expense updatedExpense,
    required String authorId,
    String? authorDisplayName,
    String? receiptLocalPath,
  }) async {
    _validateExpenseAmounts(
      amountMinor: updatedExpense.amountMinor,
      payers: updatedExpense.payers,
      splits: updatedExpense.splits,
    );
    if (updatedExpense.fxRateMicros != null &&
        updatedExpense.fxRateMicros! <= 0) {
      throw ArgumentError.value(
        updatedExpense.fxRateMicros,
        'fxRateMicros',
        'FX rate micros must be positive',
      );
    }

    final normalizedAuthor = authorId.trim().toLowerCase();
    final resolvedReceiptPath = await _resolvePendingReceiptPath(
      receiptLocalId: updatedExpense.receiptLocalId,
      receiptLocalPath: receiptLocalPath,
    );
    final hlc = await _nextHlc(normalizedAuthor);
    final expense = updatedExpense.copyWith(
      title: updatedExpense.title.trim(),
      currency: updatedExpense.currency.toUpperCase(),
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
      fxBaseCurrency: _normalizeOptionalCurrency(updatedExpense.fxBaseCurrency),
      fxQuoteCurrency:
          _normalizeOptionalCurrency(updatedExpense.fxQuoteCurrency),
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertExpenseLww(expense, executor: txn);
      await _enqueueReceiptIfNeeded(
        expense: expense,
        resolvedReceiptPath: resolvedReceiptPath,
        executor: txn,
      );
      await _enqueueLocalOp(
        SyncOperation(
          schemaVersion: SyncOperation.schemaVersionForExpense(expense),
          opId: _uuid.v4(),
          groupId: expense.groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: expense.isDeleted
              ? SyncOpType.deleteExpense
              : SyncOpType.upsertExpense,
          payload: expense.toJson(),
        ),
        txn,
      );
    });
    return expense;
  }

  Future<Expense> deleteExpense({
    required Expense expense,
    required String authorId,
    String? authorDisplayName,
  }) async {
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final tombstone = expense.copyWith(
      isDeleted: true,
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertExpenseLww(tombstone, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          schemaVersion: SyncOperation.schemaVersionForExpense(tombstone),
          opId: _uuid.v4(),
          groupId: tombstone.groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.deleteExpense,
          payload: tombstone.toJson(),
        ),
        txn,
      );
    });
    return tombstone;
  }

  Future<Settlement> recordSettlement({
    required String groupId,
    required String fromUserId,
    required String toUserId,
    required int amountMinor,
    required String currency,
    required String authorId,
    int? settledAtMillis,
    String method = 'Cash',
    String? note,
    String? authorDisplayName,
  }) async {
    if (amountMinor <= 0) {
      throw ArgumentError('Settlement amount must be positive');
    }
    if (fromUserId == toUserId) {
      throw ArgumentError('Settlement payer and recipient must differ');
    }
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final settlement = Settlement(
      id: _uuid.v4(),
      groupId: groupId,
      fromUserId: fromUserId,
      toUserId: toUserId,
      amountMinor: amountMinor,
      currency: currency.toUpperCase(),
      settledAtMillis:
          settledAtMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch,
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
      method: method,
      note: note,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertSettlementLww(settlement, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.upsertSettlement,
          payload: settlement.toJson(),
        ),
        txn,
      );
    });
    return settlement;
  }

  Future<Settlement> updateSettlement({
    required Settlement updatedSettlement,
    required String authorId,
    String? authorDisplayName,
  }) async {
    if (updatedSettlement.amountMinor <= 0) {
      throw ArgumentError('Settlement amount must be positive');
    }
    if (updatedSettlement.fromUserId == updatedSettlement.toUserId) {
      throw ArgumentError('Settlement payer and recipient must differ');
    }
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final settlement = updatedSettlement.copyWith(
      currency: updatedSettlement.currency.toUpperCase(),
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertSettlementLww(settlement, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: settlement.groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: settlement.isDeleted
              ? SyncOpType.deleteSettlement
              : SyncOpType.upsertSettlement,
          payload: settlement.toJson(),
        ),
        txn,
      );
    });
    return settlement;
  }

  Future<Settlement> deleteSettlement({
    required Settlement settlement,
    required String authorId,
    String? authorDisplayName,
  }) async {
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final tombstone = settlement.copyWith(
      isDeleted: true,
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertSettlementLww(tombstone, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: tombstone.groupId,
          authorId: normalizedAuthor,
          authorDisplayName: authorDisplayName,
          hlcTimestamp: hlc,
          type: SyncOpType.deleteSettlement,
          payload: tombstone.toJson(),
        ),
        txn,
      );
    });
    return tombstone;
  }

  /// Validates/normalizes [email], updates `group.memberIds` immediately
  /// offline, provisions Drive permissions/op-file when online, and returns
  /// a shareable invite link/code if a Drive folder is known.
  Future<String> inviteMember({
    required ExpenseGroup group,
    required String email,
    required String authorId,
    String? authorDisplayName,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    if (!_isValidEmail(normalizedEmail)) {
      throw FormatException('Please enter a valid email address: $email');
    }

    final updatedMembers = _normalizeMembers([...group.memberIds, normalizedEmail]);
    var updated = await updateGroup(
      updatedGroup: group.copyWith(memberIds: updatedMembers),
      authorId: authorId,
      authorDisplayName: authorDisplayName,
    );

    String? inviteLink;
    if (authorId != LocalDatabase.localFallbackUserId) {
      try {
        final user = await syncRepo.currentUser();
        if (user != null) {
          var folderId = updated.driveFolderId;
          if (folderId == null || folderId.isEmpty) {
            folderId = await syncRepo.ensureGroupContainer(updated);
            updated = updated.copyWith(
              driveFolderId: folderId,
              hlcTimestamp: await _nextHlc(user.id),
            );
            await localDb.upsertGroupLww(updated);
          }

          final opFileId = await syncRepo.ensureMemberOpFile(
            remoteContainerId: folderId,
            groupId: updated.id,
            memberEmail: normalizedEmail,
          );
          inviteLink = await syncRepo.inviteMemberByEmail(
            remoteContainerId: folderId,
            email: normalizedEmail,
          );
          final memberKey =
              GoogleDriveSyncRepository.memberKeyFor(normalizedEmail);
          final cursors = await localDb.getSyncCursors(updated.id);
          if (!cursors.any((c) => c.authorKey == memberKey)) {
            await localDb.upsertSyncCursor(
              SyncCursorRecord(
                groupId: updated.id,
                fileId: opFileId,
                authorKey: memberKey,
              ),
            );
          }
        }
      } catch (_) {
        // Offline-first: member is added locally and reconciled on next syncAll().
      }
    }

    if (inviteLink != null && inviteLink.isNotEmpty) {
      return inviteLink;
    }
    if (updated.driveFolderId != null && updated.driveFolderId!.isNotEmpty) {
      return GoogleDriveSyncRepository.buildInviteUri(
        driveFolderId: updated.driveFolderId!,
        groupId: updated.id,
        groupName: updated.name,
      );
    }
    return '';
  }

  /// Joins a shared remote group from a `fairledger://join` link, invite code,
  /// or Drive folder ID, pulling its operations into local SQLite.
  Future<ExpenseGroup?> joinSharedGroup({
    required String invitePayloadOrFolderId,
  }) async {
    final user = await syncRepo.currentUser();
    if (user == null) {
      throw StateError('Sign in with Google to join a shared group');
    }
    await _ensureClockSeeded(user.id);

    final joinedGroup = await syncRepo.joinGroupContainer(
      invitePayloadOrFolderId: invitePayloadOrFolderId,
    );
    final parsed =
        GoogleDriveSyncRepository.parseInvitePayload(invitePayloadOrFolderId);
    final folderId = joinedGroup?.driveFolderId ?? parsed.folderId;

    String? groupIdHint = joinedGroup?.id ?? parsed.groupId;
    if (joinedGroup != null && joinedGroup.hlcTimestamp.isNotEmpty) {
      await _upsertDiscoveredGroupWithDirectReconciliation(
        joinedGroup,
        user.id,
      );
    }

    await _pullAndApplyContainer(
      folderId: folderId,
      groupIdHint: groupIdHint,
      localUserId: user.id,
    );

    if (groupIdHint != null) {
      return localDb.getGroupById(groupIdHint);
    }
    final allGroups = await localDb.getGroups();
    for (final g in allGroups) {
      if (g.driveFolderId == folderId) return g;
    }
    return joinedGroup;
  }

  Future<void> migrateLocalIdentity(AppUser user) async {
    await localDb.migrateLocalIdentity(
      user.id,
      displayName: user.displayName,
      email: user.email,
      avatarUrl: user.avatarUrl,
      defaultCurrency: user.defaultCurrency,
      seedClock: _clock,
    );
    _clockSeeded = false;
    _clock = null;
    await _ensureClockSeeded(user.id);
  }

  RecurringExpenseTemplate _normalizeAndValidateRecurringTemplate(
    RecurringExpenseTemplate template,
  ) {
    final trimmedTitle = template.title.trim();
    if (trimmedTitle.isEmpty) {
      throw ArgumentError('Recurring expense title cannot be empty');
    }
    _validateExpenseAmounts(
      amountMinor: template.amountMinor,
      payers: template.payers,
      splits: template.splits,
    );
    if (template.fxRateMicros != null && template.fxRateMicros! <= 0) {
      throw ArgumentError.value(
        template.fxRateMicros,
        'fxRateMicros',
        'FX rate micros must be positive',
      );
    }
    return template.copyWith(
      title: trimmedTitle,
      currency: template.currency.trim().toUpperCase(),
      notes: _normalizeOptionalText(template.notes),
      clearNotes: _normalizeOptionalText(template.notes) == null,
      fxBaseCurrency: _normalizeOptionalCurrency(template.fxBaseCurrency),
      clearFxBaseCurrency:
          _normalizeOptionalCurrency(template.fxBaseCurrency) == null,
      fxQuoteCurrency: _normalizeOptionalCurrency(template.fxQuoteCurrency),
      clearFxQuoteCurrency:
          _normalizeOptionalCurrency(template.fxQuoteCurrency) == null,
      fxRateDate: _normalizeOptionalText(template.fxRateDate),
      clearFxRateDate: _normalizeOptionalText(template.fxRateDate) == null,
    );
  }

  /// Creates a recurring schedule rule (`FEAT-P2-05`) and optionally records
  /// its initial occurrence (`occurrenceIndex = 0`) atomically.
  Future<RecurringRule> createRecurringRule({
    required String groupId,
    required String ownerUserId,
    required RecurrenceFrequency frequency,
    required RecurringExpenseTemplate template,
    int? anchorDay,
    int? nextDueMillis,
    int? endMillis,
    bool createInitialExpense = false,
    int? initialDateMillis,
    String? authorDisplayName,
  }) async {
    final normalizedOwner = ownerUserId.trim().toLowerCase();
    final normalizedTemplate = _normalizeAndValidateRecurringTemplate(template);
    final ruleId = _uuid.v4();
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;

    if (createInitialExpense) {
      final firstMillis = initialDateMillis ?? nextDueMillis ?? now;
      final firstUtc =
          DateTime.fromMillisecondsSinceEpoch(firstMillis, isUtc: true);
      final resolvedAnchorDay = (anchorDay ?? firstUtc.day).clamp(1, 31);
      final computedNextDue = RecurringExpenseEngine.advanceDueMillis(
        currentDueMillis: firstMillis,
        frequency: frequency,
        anchorDay: resolvedAnchorDay,
      );
      final expHlc = await _nextHlc(normalizedOwner);
      final ruleHlc = await _nextHlc(normalizedOwner);
      final initialExpense = Expense(
        id: RecurringExpenseEngine.deterministicExpenseId(
          ruleId,
          0,
          uuid: _uuid,
        ),
        groupId: groupId,
        title: normalizedTemplate.title,
        amountMinor: normalizedTemplate.amountMinor,
        currency: normalizedTemplate.currency,
        category: normalizedTemplate.category,
        expenseDateMillis: firstMillis,
        splitMode: normalizedTemplate.splitMode,
        payers: normalizedTemplate.payers,
        splits: normalizedTemplate.splits,
        updatedBy: normalizedOwner,
        hlcTimestamp: expHlc,
        notes: normalizedTemplate.notes,
        fxBaseCurrency: normalizedTemplate.fxBaseCurrency,
        fxQuoteCurrency: normalizedTemplate.fxQuoteCurrency,
        fxRateMicros: normalizedTemplate.fxRateMicros,
        fxRateDate: normalizedTemplate.fxRateDate,
        itemizedPayload: normalizedTemplate.itemizedPayload,
        recurringRuleId: ruleId,
      );
      final isPastEnd = endMillis != null && computedNextDue > endMillis;
      final rule = RecurringRule(
        id: ruleId,
        groupId: groupId,
        ownerUserId: normalizedOwner,
        frequency: frequency,
        anchorDay: resolvedAnchorDay,
        nextDueMillis: computedNextDue,
        endMillis: endMillis,
        occurrenceIndex: 1,
        template: normalizedTemplate,
        isPaused: isPastEnd,
        hlcTimestamp: ruleHlc,
      );

      await localDb.runInTransaction((txn) async {
        await localDb.upsertRecurringRuleLww(rule, executor: txn);
        await localDb.upsertExpenseLww(initialExpense, executor: txn);
        await _enqueueLocalOp(
          SyncOperation(
            schemaVersion:
                SyncOperation.schemaVersionForExpense(initialExpense),
            opId: _uuid.v4(),
            groupId: groupId,
            authorId: normalizedOwner,
            authorDisplayName: authorDisplayName,
            hlcTimestamp: expHlc,
            type: SyncOpType.upsertExpense,
            payload: initialExpense.toJson(),
          ),
          txn,
        );
      });
      return rule;
    }

    final resolvedNextDue = nextDueMillis ?? initialDateMillis ?? now;
    final dueUtc =
        DateTime.fromMillisecondsSinceEpoch(resolvedNextDue, isUtc: true);
    final resolvedAnchorDay = (anchorDay ?? dueUtc.day).clamp(1, 31);
    final ruleHlc = await _nextHlc(normalizedOwner);
    final rule = RecurringRule(
      id: ruleId,
      groupId: groupId,
      ownerUserId: normalizedOwner,
      frequency: frequency,
      anchorDay: resolvedAnchorDay,
      nextDueMillis: resolvedNextDue,
      endMillis: endMillis,
      occurrenceIndex: 0,
      template: normalizedTemplate,
      hlcTimestamp: ruleHlc,
    );
    await localDb.upsertRecurringRuleLww(rule);
    return rule;
  }

  /// Updates an existing [RecurringRule] template/schedule via LWW.
  Future<RecurringRule> updateRecurringRule({
    required RecurringRule updatedRule,
    required String authorId,
  }) async {
    final normalizedAuthor = authorId.trim().toLowerCase();
    final normalizedTemplate =
        _normalizeAndValidateRecurringTemplate(updatedRule.template);
    final hlc = await _nextHlc(normalizedAuthor);
    final nextRule = updatedRule.copyWith(
      anchorDay: updatedRule.anchorDay.clamp(1, 31),
      template: normalizedTemplate,
      hlcTimestamp: hlc,
    );
    await localDb.upsertRecurringRuleLww(nextRule);
    return nextRule;
  }

  /// Pauses or resumes a [RecurringRule] without modifying past generated expenses.
  Future<RecurringRule> setRecurringRulePaused({
    required RecurringRule rule,
    required bool isPaused,
    required String authorId,
  }) async {
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final nextRule = rule.copyWith(
      isPaused: isPaused,
      hlcTimestamp: hlc,
    );
    await localDb.upsertRecurringRuleLww(nextRule);
    return nextRule;
  }

  /// Soft-deletes a [RecurringRule], halting future occurrences while preserving
  /// all previously generated expenses.
  Future<RecurringRule> deleteRecurringRule({
    required RecurringRule rule,
    required String authorId,
  }) async {
    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final tombstone = rule.copyWith(
      isDeleted: true,
      hlcTimestamp: hlc,
    );
    await localDb.upsertRecurringRuleLww(tombstone);
    return tombstone;
  }

  /// Evaluates active due recurring rules and creates deterministic UUID v5
  /// expenses (`schemaVersion: 2`) for missed/due occurrences.
  Future<List<Expense>> generateDueRecurringExpenses({
    int? nowMillis,
    String? activeUserId,
    bool ownerOnly = true,
    String? authorDisplayName,
  }) async {
    String resolvedUserId;
    if (activeUserId != null && activeUserId.trim().isNotEmpty) {
      resolvedUserId = activeUserId.trim().toLowerCase();
    } else {
      final user = await syncRepo.currentUser();
      resolvedUserId = user?.id ?? LocalDatabase.localFallbackUserId;
    }
    return _recurringEngine.generateDueExpenses(
      activeUserId: resolvedUserId,
      nowMillis: nowMillis,
      ownerOnly: ownerOnly,
      authorDisplayName: authorDisplayName,
      nextHlc: _nextHlc,
    );
  }

  /// Pushes queued local operations and pulls + merges remote group operations.
  /// Concurrent calls coalesce onto the active [_inFlightSync] future.
  Future<SyncReport> syncAll() {
    final existing = _inFlightSync;
    if (existing != null) return existing;

    late final Future<SyncReport> future;
    future = _runSyncAll().whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    });
    _inFlightSync = future;
    return future;
  }

  Future<SyncReport> _runSyncAll() async {
    final user = await syncRepo.currentUser();
    if (user == null) {
      throw StateError('Sign in with Google to sync to your Google Drive');
    }
    await _ensureClockSeeded(user.id);

    var uploaded = 0;
    var downloaded = 0;
    final syncedFolderIds = <String>{};
    final missingKeyGroupIds = <String>{};

    // 1. Reconcile local groups, provision offline invites, push outbox, and pull incrementally.
    final groups = await localDb.getGroups();
    for (var group in groups) {
      // ADR-003: Never leak unmerged 'local_me' groups to Google Drive.
      if (group.memberIds.contains(LocalDatabase.localFallbackUserId)) {
        continue;
      }

      // ADR-002: Only memberIds.first automatically creates a Drive folder for 1-on-1 direct ledgers.
      if (group.isDirect &&
          (group.driveFolderId == null || group.driveFolderId!.isEmpty)) {
        final sortedMembers = _normalizeMembers(group.memberIds);
        if (sortedMembers.isNotEmpty &&
            sortedMembers.first != user.id.toLowerCase()) {
          continue;
        }
      }

      final existingFolderId = group.driveFolderId;
      final folderId = (existingFolderId != null && existingFolderId.isNotEmpty)
          ? existingFolderId
          : await syncRepo.ensureGroupContainer(group);
      if (group.driveFolderId != folderId) {
        group = group.copyWith(
          driveFolderId: folderId,
          hlcTimestamp: await _nextHlc(user.id),
        );
        await localDb.upsertGroupLww(group);
      }

      try {
        await _reconcileOfflineInvites(
          group: group,
          folderId: folderId,
          currentUserId: user.id,
        );

        final allPending = await localDb.getPendingOutbox(groupId: group.id);
        final pending = allPending
            .where((op) => op.authorId != LocalDatabase.localFallbackUserId)
            .toList();
        if (pending.isNotEmpty) {
          await syncRepo.pushOperations(
            remoteContainerId: folderId,
            authorId: user.id,
            operations: pending,
          );
          await localDb.clearOutboxIds(pending.map((o) => o.opId).toList());
          uploaded += pending.length;
        }

        if (syncedFolderIds.add(folderId)) {
          downloaded += await _pullAndApplyContainer(
            folderId: folderId,
            groupIdHint: group.id,
            localUserId: user.id,
          );
        }
      } on MissingGroupEncryptionKeyException catch (e) {
        missingKeyGroupIds.add(e.groupId);
      }
    }

    // 2. Discover any newly shared group folders not already synced above.
    final sharedFolderIds = await syncRepo.discoverSharedGroupContainers();
    for (final folderId in sharedFolderIds) {
      if (!syncedFolderIds.add(folderId)) continue;
      try {
        downloaded += await _pullAndApplyContainer(
          folderId: folderId,
          groupIdHint: null,
          localUserId: user.id,
        );
      } on MissingGroupEncryptionKeyException catch (e) {
        missingKeyGroupIds.add(e.groupId);
      }
    }

    // 3. Flush pending offline receipt uploads and emit updated expense ops.
    uploaded += await _flushPendingReceiptUploads(
      user,
      missingKeyGroupIds: missingKeyGroupIds,
    );

    return SyncReport(
      uploadedOps: uploaded,
      downloadedOps: downloaded,
      syncedAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
      missingEncryptionKeyGroupIds: missingKeyGroupIds.toList()..sort(),
    );
  }

  /// Ensures a receipt image for [expense] is cached locally, downloading from
  /// remote Drive storage on demand when missing locally.
  Future<String?> ensureReceiptDownloaded(Expense expense) async {
    final localId = _normalizeOptionalText(expense.receiptLocalId);
    final remoteFileId = _normalizeOptionalText(expense.receiptDriveFileId);

    if (localId != null) {
      final cachedPath = await receiptService.getCachedReceiptPath(localId);
      if (cachedPath != null) return cachedPath;

      final queued = await localDb.getReceiptUploadRecord(localId);
      if (queued != null && queued.localPath.isNotEmpty) {
        final queuedFile = File(queued.localPath);
        if (await queuedFile.exists() && await queuedFile.length() > 0) {
          return queuedFile.path;
        }
      }
    }

    if (remoteFileId != null) {
      final cachedByRemote =
          await receiptService.getCachedReceiptPath(remoteFileId);
      if (cachedByRemote != null) return cachedByRemote;
    } else {
      return null;
    }

    final bytes = await syncRepo.downloadReceipt(remoteFileId: remoteFileId);
    if (bytes.isEmpty) return null;

    final cacheKey = localId ?? remoteFileId;
    final stored = await receiptService.cacheDownloadedReceipt(cacheKey, bytes);
    return stored.localPath;
  }

  Future<int> _flushPendingReceiptUploads(
    AppUser user, {
    Set<String>? missingKeyGroupIds,
  }) async {
    final pending = await localDb.getPendingReceiptUploads();
    if (pending.isEmpty) return 0;

    final normalizedUserId = user.id.trim().toLowerCase();
    final groupCache = <String, ExpenseGroup?>{};
    final expensesByGroupCache = <String, Map<String, Expense>>{};
    var uploadedOps = 0;

    for (final record in pending) {
      final group = groupCache.containsKey(record.groupId)
          ? groupCache[record.groupId]
          : groupCache[record.groupId] =
              await localDb.getGroupById(record.groupId);
      if (group == null ||
          group.memberIds.contains(LocalDatabase.localFallbackUserId) ||
          group.driveFolderId == null ||
          group.driveFolderId!.isEmpty) {
        continue;
      }

      final file = File(record.localPath);
      if (!await file.exists()) {
        continue;
      }
      final jpegBytes = await file.readAsBytes();
      if (jpegBytes.isEmpty) {
        continue;
      }

      final groupExpenses = expensesByGroupCache.putIfAbsent(
        record.groupId,
        () => <String, Expense>{},
      );
      if (groupExpenses.isEmpty) {
        final list = await localDb.getExpenses(groupId: record.groupId);
        for (final exp in list) {
          groupExpenses[exp.id] = exp;
        }
      }
      final expense = groupExpenses[record.expenseId];
      if (expense == null ||
          expense.isDeleted ||
          expense.receiptLocalId != record.receiptId) {
        continue;
      }

      final existingDriveId = _normalizeOptionalText(expense.receiptDriveFileId);
      if (existingDriveId != null) {
        await localDb.markReceiptUploaded(
          receiptId: record.receiptId,
          driveFileId: existingDriveId,
        );
        continue;
      }

      final String driveFileId;
      try {
        driveFileId = await syncRepo.uploadReceipt(
          remoteContainerId: group.driveFolderId!,
          receiptId: record.receiptId,
          jpegBytes: jpegBytes,
        );
      } on MissingGroupEncryptionKeyException catch (e) {
        missingKeyGroupIds?.add(e.groupId);
        continue;
      } catch (_) {
        await localDb.markReceiptUploadFailed(
          receiptId: record.receiptId,
          retryCount: record.retryCount + 1,
        );
        continue;
      }

      final hlc = await _nextHlc(normalizedUserId);
      final updatedExpense = expense.copyWith(
        receiptDriveFileId: driveFileId,
        receiptLocalId: expense.receiptLocalId ?? record.receiptId,
        updatedBy: normalizedUserId,
        hlcTimestamp: hlc,
      );
      final op = SyncOperation(
        schemaVersion: SyncOperation.schemaVersionForExpense(updatedExpense),
        opId: _uuid.v4(),
        groupId: updatedExpense.groupId,
        authorId: normalizedUserId,
        authorDisplayName: user.displayName,
        hlcTimestamp: hlc,
        type: SyncOpType.upsertExpense,
        payload: updatedExpense.toJson(),
      );

      await localDb.runInTransaction((txn) async {
        await localDb.markReceiptUploaded(
          receiptId: record.receiptId,
          driveFileId: driveFileId,
          executor: txn,
        );
        await localDb.upsertExpenseLww(updatedExpense, executor: txn);
        await _enqueueLocalOp(op, txn);
      });
      groupExpenses[updatedExpense.id] = updatedExpense;

      try {
        await syncRepo.pushOperations(
          remoteContainerId: group.driveFolderId!,
          authorId: user.id,
          operations: [op],
        );
        await localDb.clearOutboxIds([op.opId]);
        uploadedOps++;
      } catch (_) {
        // Op remains in sync_outbox for retry on the next syncAll() pass.
      }
    }

    return uploadedOps;
  }

  Future<void> _reconcileOfflineInvites({
    required ExpenseGroup group,
    required String folderId,
    required String currentUserId,
  }) async {
    final existingCursors = await localDb.getSyncCursors(group.id);
    final knownAuthorKeys = existingCursors.map((c) => c.authorKey).toSet();

    for (final memberEmail in group.memberIds) {
      if (memberEmail == LocalDatabase.localFallbackUserId) continue;
      final normalized = memberEmail.trim().toLowerCase();
      final memberKey = GoogleDriveSyncRepository.memberKeyFor(normalized);
      if (knownAuthorKeys.contains(memberKey)) continue;

      final opFileId = await syncRepo.ensureMemberOpFile(
        remoteContainerId: folderId,
        groupId: group.id,
        memberEmail: normalized,
      );
      if (normalized != currentUserId.trim().toLowerCase()) {
        await syncRepo.inviteMemberByEmail(
          remoteContainerId: folderId,
          email: normalized,
        );
      }
      await localDb.upsertSyncCursor(
        SyncCursorRecord(
          groupId: group.id,
          fileId: opFileId,
          authorKey: memberKey,
        ),
      );
      knownAuthorKeys.add(memberKey);
    }
  }

  Future<int> _pullAndApplyContainer({
    required String folderId,
    required String? groupIdHint,
    required String localUserId,
  }) async {
    final knownCursors = groupIdHint != null
        ? await localDb.getRemoteCursorMap(groupIdHint)
        : <String, RemoteCursorState>{};

    final pullResult = await syncRepo.pullOperationsIncremental(
      remoteContainerId: folderId,
      knownCursors: knownCursors,
    );

    var appliedCount = 0;
    String? resolvedGroupId = groupIdHint;

    for (final op in pullResult.operations) {
      if (resolvedGroupId == null && op.groupId.isNotEmpty) {
        resolvedGroupId = op.groupId;
      }
      final applied = await _applyRemoteOp(op, localUserId);
      if (applied) appliedCount++;
    }

    resolvedGroupId ??= pullResult.discoveredGroup?.id;
    if (resolvedGroupId != null && pullResult.updatedCursors.isNotEmpty) {
      final nowMillis = DateTime.now().toUtc().millisecondsSinceEpoch;
      for (final cursor in pullResult.updatedCursors) {
        await localDb.upsertSyncCursor(
          SyncCursorRecord(
            groupId: resolvedGroupId,
            fileId: cursor.fileId,
            authorKey: cursor.authorKey,
            lastRevisionId: cursor.headRevisionId,
            lastMd5: cursor.md5Checksum,
            lastHlc: cursor.lastHlc,
            lastCompactionEpoch: cursor.compactionEpoch,
            lastSyncedMillis: nowMillis,
          ),
        );
      }
    }

    return appliedCount;
  }

  Future<void> _upsertDiscoveredGroupWithDirectReconciliation(
    ExpenseGroup incoming,
    String localNodeId,
  ) async {
    await localDb.runInTransaction((txn) async {
      final existing = await localDb.getGroupById(incoming.id, executor: txn);
      if (existing != null &&
          existing.isDirect &&
          existing.driveFolderId != null &&
          existing.driveFolderId!.isNotEmpty &&
          incoming.driveFolderId != null &&
          incoming.driveFolderId!.isNotEmpty &&
          existing.driveFolderId != incoming.driveFolderId) {
        final canonicalFolderId = _pickCanonicalDirectFolderId(
          existing: existing,
          incoming: incoming,
          incomingAuthorId: localNodeId,
        );
        if (canonicalFolderId != existing.driveFolderId) {
          await _requeueGroupRecordsAfterFolderSwitch(
            groupId: incoming.id,
            localNodeId: localNodeId,
            executor: txn,
          );
        }
        final reconciledHlc = HlcTimestamp.nextLocal(
          HlcTimestamp.parse(existing.hlcTimestamp),
          localNodeId,
        ).toString();
        await localDb.upsertGroupLww(
          incoming.copyWith(
            driveFolderId: canonicalFolderId,
            hlcTimestamp: reconciledHlc,
          ),
          executor: txn,
        );
        return;
      }
      await localDb.upsertGroupLww(incoming, executor: txn);
    });
  }

  String _pickCanonicalDirectFolderId({
    required ExpenseGroup existing,
    required ExpenseGroup incoming,
    required String incomingAuthorId,
  }) {
    final f1 = existing.driveFolderId!;
    final f2 = incoming.driveFolderId!;
    if (f1 == f2) return f1;

    final members = _normalizeMembers([
      ...existing.memberIds,
      ...incoming.memberIds,
    ]);
    if (members.isNotEmpty) {
      final canonicalOwner = members.first;
      if (incomingAuthorId.trim().toLowerCase() == canonicalOwner) {
        return f2;
      }
    }

    if (existing.createdAtMillis != incoming.createdAtMillis) {
      return existing.createdAtMillis < incoming.createdAtMillis ? f1 : f2;
    }
    return f1.compareTo(f2) <= 0 ? f1 : f2;
  }

  Future<void> _requeueGroupRecordsAfterFolderSwitch({
    required String groupId,
    required String localNodeId,
    required DatabaseExecutor executor,
  }) async {
    await localDb.deleteSyncCursorsForGroup(groupId, executor: executor);
    final expenses =
        await localDb.getExpenses(groupId: groupId, executor: executor);
    for (final exp in expenses) {
      await localDb.enqueueOutbox(
        SyncOperation(
          schemaVersion: SyncOperation.schemaVersionForExpense(exp),
          opId: _uuid.v4(),
          groupId: groupId,
          authorId: localNodeId,
          hlcTimestamp: exp.hlcTimestamp,
          type: exp.isDeleted
              ? SyncOpType.deleteExpense
              : SyncOpType.upsertExpense,
          payload: exp.toJson(),
        ),
        executor: executor,
      );
    }
    final settlements =
        await localDb.getSettlements(groupId: groupId, executor: executor);
    for (final s in settlements) {
      await localDb.enqueueOutbox(
        SyncOperation(
          opId: _uuid.v4(),
          groupId: groupId,
          authorId: localNodeId,
          hlcTimestamp: s.hlcTimestamp,
          type: s.isDeleted
              ? SyncOpType.deleteSettlement
              : SyncOpType.upsertSettlement,
          payload: s.toJson(),
        ),
        executor: executor,
      );
    }
  }

  Future<bool> _applyRemoteOp(SyncOperation op, String localNodeId) async {
    if (!op.isSupportedSchemaVersion) {
      return false;
    }
    if (op.opId.trim().isEmpty ||
        op.groupId.trim().isEmpty ||
        op.authorId.trim().isEmpty) {
      return false;
    }

    final HlcTimestamp remoteHlc;
    try {
      remoteHlc = HlcTimestamp.parse(op.hlcTimestamp);
    } on FormatException {
      return false;
    }

    return localDb.runInTransaction((txn) async {
      if (await localDb.hasAppliedOp(op.opId, executor: txn)) {
        return false;
      }

      try {
        switch (op.type) {
          case SyncOpType.upsertGroup:
            var group = ExpenseGroup.fromJson(op.payload);
            if (group.id != op.groupId || group.name.trim().isEmpty) {
              return false;
            }
            HlcTimestamp.parse(group.hlcTimestamp);

            final existing =
                await localDb.getGroupById(group.id, executor: txn);
            if (existing != null &&
                existing.isDirect &&
                existing.driveFolderId != null &&
                existing.driveFolderId!.isNotEmpty &&
                group.driveFolderId != null &&
                group.driveFolderId!.isNotEmpty &&
                existing.driveFolderId != group.driveFolderId) {
              final canonicalFolderId = _pickCanonicalDirectFolderId(
                existing: existing,
                incoming: group,
                incomingAuthorId: op.authorId,
              );
              if (canonicalFolderId != existing.driveFolderId) {
                await _requeueGroupRecordsAfterFolderSwitch(
                  groupId: group.id,
                  localNodeId: localNodeId,
                  executor: txn,
                );
                group = group.copyWith(
                  driveFolderId: canonicalFolderId,
                  hlcTimestamp: HlcTimestamp.mergeRemote(
                    HlcTimestamp.parse(existing.hlcTimestamp),
                    remoteHlc,
                    localNodeId,
                  ).toString(),
                );
              } else {
                group = group.copyWith(driveFolderId: canonicalFolderId);
              }
            }
            await localDb.upsertGroupLww(group, executor: txn);
            break;

          case SyncOpType.upsertExpense:
          case SyncOpType.deleteExpense:
            final expense = Expense.fromJson(op.payload);
            if (expense.groupId != op.groupId ||
                expense.id.trim().isEmpty ||
                expense.title.trim().isEmpty) {
              return false;
            }
            HlcTimestamp.parse(expense.hlcTimestamp);
            if (expense.amountMinor <= 0 ||
                expense.payers.isEmpty ||
                expense.splits.isEmpty) {
              return false;
            }
            if (expense.payers.any((p) => p.paidMinor < 0) ||
                expense.splits.any((s) => s.owedMinor < 0)) {
              return false;
            }
            final paidSum =
                expense.payers.fold<int>(0, (sum, p) => sum + p.paidMinor);
            final splitSum =
                expense.splits.fold<int>(0, (sum, s) => sum + s.owedMinor);
            if (paidSum != expense.amountMinor ||
                splitSum != expense.amountMinor) {
              return false;
            }
            if (op.type == SyncOpType.deleteExpense && !expense.isDeleted) {
              return false;
            }
            if (expense.fxRateMicros != null && expense.fxRateMicros! <= 0) {
              return false;
            }
            await localDb.upsertExpenseLww(expense, executor: txn);
            break;

          case SyncOpType.upsertSettlement:
          case SyncOpType.deleteSettlement:
            final settlement = Settlement.fromJson(op.payload);
            if (settlement.groupId != op.groupId ||
                settlement.id.trim().isEmpty) {
              return false;
            }
            HlcTimestamp.parse(settlement.hlcTimestamp);
            if (settlement.amountMinor <= 0 ||
                settlement.fromUserId == settlement.toUserId) {
              return false;
            }
            if (op.type == SyncOpType.deleteSettlement &&
                !settlement.isDeleted) {
              return false;
            }
            await localDb.upsertSettlementLww(settlement, executor: txn);
            break;
        }
      } on FormatException {
        return false;
      } on TypeError {
        return false;
      } on ArgumentError {
        return false;
      }

      final authorDisplayName = op.authorDisplayName?.trim();
      final normalizedAuthor = op.authorId.trim().toLowerCase();
      if (authorDisplayName != null &&
          authorDisplayName.isNotEmpty &&
          normalizedAuthor != LocalDatabase.localFallbackUserId &&
          normalizedAuthor != 'snapshot') {
        final existingUser =
            await localDb.getUserById(normalizedAuthor, executor: txn);
        if (existingUser == null ||
            existingUser.displayName == normalizedAuthor.split('@').first) {
          await localDb.upsertUser(
            AppUser(
              id: normalizedAuthor,
              email: normalizedAuthor,
              displayName: authorDisplayName,
              avatarUrl: existingUser?.avatarUrl,
              defaultCurrency: existingUser?.defaultCurrency ?? 'USD',
            ),
            executor: txn,
          );
        }
      }

      await localDb.markOpApplied(op.opId, op.groupId, executor: txn);
      _clock = HlcTimestamp.mergeRemote(_clock, remoteHlc, localNodeId);
      return true;
    });
  }
}
