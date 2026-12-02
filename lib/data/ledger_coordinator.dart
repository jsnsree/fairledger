import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../domain/hlc.dart';
import '../domain/models.dart';
import 'google_drive_sync_repository.dart';
import 'local_database.dart';
import 'sync_repository.dart';

/// Coordinates local-first writes, HLC ordering, validation, and remote sync.
class LedgerCoordinator {
  LedgerCoordinator({
    required this.localDb,
    required this.syncRepo,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  final LocalDatabase localDb;
  final SyncRepository syncRepo;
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
  }) async {
    _validateExpenseAmounts(
      amountMinor: amountMinor,
      payers: payers,
      splits: splits,
    );

    final normalizedAuthor = authorId.trim().toLowerCase();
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
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertExpenseLww(expense, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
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
  }) async {
    _validateExpenseAmounts(
      amountMinor: updatedExpense.amountMinor,
      payers: updatedExpense.payers,
      splits: updatedExpense.splits,
    );

    final normalizedAuthor = authorId.trim().toLowerCase();
    final hlc = await _nextHlc(normalizedAuthor);
    final expense = updatedExpense.copyWith(
      title: updatedExpense.title.trim(),
      currency: updatedExpense.currency.toUpperCase(),
      updatedBy: normalizedAuthor,
      hlcTimestamp: hlc,
    );

    await localDb.runInTransaction((txn) async {
      await localDb.upsertExpenseLww(expense, executor: txn);
      await _enqueueLocalOp(
        SyncOperation(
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
    }

    // 2. Discover any newly shared group folders not already synced above.
    final sharedFolderIds = await syncRepo.discoverSharedGroupContainers();
    for (final folderId in sharedFolderIds) {
      if (!syncedFolderIds.add(folderId)) continue;
      downloaded += await _pullAndApplyContainer(
        folderId: folderId,
        groupIdHint: null,
        localUserId: user.id,
      );
    }

    return SyncReport(
      uploadedOps: uploaded,
      downloadedOps: downloaded,
      syncedAtMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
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
    if (op.schemaVersion != 1 && op.schemaVersion != 2) {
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
