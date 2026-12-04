import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fairledger/data/encrypted_sync_repository.dart';
import 'package:fairledger/data/export_service.dart';
import 'package:fairledger/data/fx_rate_service.dart';
import 'package:fairledger/data/google_drive_sync_repository.dart';
import 'package:fairledger/data/key_vault_service.dart';
import 'package:fairledger/data/local_database.dart';
import 'package:fairledger/data/receipt_ocr_service.dart';
import 'package:fairledger/data/receipt_service.dart';
import 'package:fairledger/data/recurring_expense_engine.dart';
import 'package:fairledger/data/reminder_service.dart';
import 'package:fairledger/data/sync_repository.dart';
import 'package:fairledger/data/widget_bridge_service.dart';
import 'package:fairledger/domain/hlc.dart';
import 'package:fairledger/domain/models.dart';
import 'package:fairledger/main.dart';
import 'package:fairledger/state/ledger_providers.dart';
import 'package:fairledger/state/settings_provider.dart';
import 'package:fairledger/ui/add_expense_sheet.dart';
import 'package:fairledger/ui/analytics_screen.dart';
import 'package:fairledger/ui/e2ee_key_sheet.dart';
import 'package:fairledger/ui/expense_detail_sheet.dart';
import 'package:fairledger/ui/group_detail_screen.dart';
import 'package:fairledger/ui/home_shell.dart';
import 'package:fairledger/ui/itemized_split_sheet.dart';
import 'package:fairledger/ui/ocr_review_sheet.dart';
import 'package:fairledger/ui/receipt_viewer_screen.dart';
import 'package:fairledger/ui/recurring_rules_sheet.dart';
import 'package:fairledger/ui/settle_up_sheet.dart';
import 'package:fairledger/ui/settings_screen.dart';
import 'package:fairledger/ui/theme.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:sqflite/sqflite.dart';

class _FakeRemoteFile {
  _FakeRemoteFile({
    required this.fileId,
    required this.authorKey,
    required this.revisionId,
    required this.bytes,
    this.compactionEpoch = 0,
  });

  final String fileId;
  final String authorKey;
  String revisionId;
  Uint8List bytes;
  int compactionEpoch;

  String get md5Checksum => md5.convert(bytes).toString();
}

class _FakeWidgetSyncRepository implements SyncRepository {
  _FakeWidgetSyncRepository({AppUser? user}) : _user = user;

  AppUser? _user;
  int _revSeq = 0;
  int _fileSeq = 0;

  final Map<String, String> folderByGroupId = {};
  final Map<String, ExpenseGroup> groupMetadataByFolder = {};
  final Map<String, Map<String, _FakeRemoteFile>> filesByFolder = {};
  final Map<String, Uint8List> receiptBytesByFileId = {};

  String _nextRev() => 'rev-${++_revSeq}';

  @override
  Future<AppUser?> signIn() async => _user;

  @override
  Future<AppUser?> currentUser() async => _user;

  @override
  Future<void> signOut() async {
    _user = null;
  }

  @override
  Future<String> ensureGroupContainer(ExpenseGroup group) async {
    final folderId =
        (group.driveFolderId != null && group.driveFolderId!.isNotEmpty)
            ? group.driveFolderId!
            : folderByGroupId.putIfAbsent(group.id, () => 'folder-${group.id}');
    folderByGroupId[group.id] = folderId;
    groupMetadataByFolder[folderId] = group.copyWith(driveFolderId: folderId);
    filesByFolder.putIfAbsent(folderId, () => {});
    return folderId;
  }

  @override
  Future<String> ensureMemberOpFile({
    required String remoteContainerId,
    required String groupId,
    required String memberEmail,
  }) async {
    final normalized = memberEmail.trim().toLowerCase();
    final authorKey = GoogleDriveSyncRepository.memberKeyFor(normalized);
    final folder = filesByFolder.putIfAbsent(remoteContainerId, () => {});
    for (final existing in folder.values) {
      if (existing.authorKey == authorKey) {
        return existing.fileId;
      }
    }
    final fileId = 'file-${++_fileSeq}-$authorKey';
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schemaVersion': 2,
          'authorId': normalized,
          'compactionEpoch': 0,
          'operations': const <Map<String, dynamic>>[],
        }),
      ),
    );
    folder[fileId] = _FakeRemoteFile(
      fileId: fileId,
      authorKey: authorKey,
      revisionId: _nextRev(),
      bytes: bytes,
    );
    return fileId;
  }

  @override
  Future<String?> inviteMemberByEmail({
    required String remoteContainerId,
    required String email,
  }) async {
    final group = groupMetadataByFolder[remoteContainerId];
    return GoogleDriveSyncRepository.buildInviteUri(
      driveFolderId: remoteContainerId,
      groupId: group?.id,
      groupName: group?.name,
    );
  }

  @override
  Future<List<String>> discoverSharedGroupContainers() async => const [];

  @override
  Future<RemoteMemberLog?> readMemberLog({
    required String remoteContainerId,
    required String fileId,
  }) async {
    final file = filesByFolder[remoteContainerId]?[fileId];
    if (file == null) return null;
    return RemoteMemberLog(
      fileId: file.fileId,
      rawBytes: Uint8List.fromList(file.bytes),
      headRevisionId: file.revisionId,
      md5Checksum: file.md5Checksum,
      compactionEpoch: file.compactionEpoch,
    );
  }

  @override
  Future<RemoteCursorState> writeMemberLog({
    required String remoteContainerId,
    required String fileId,
    required Uint8List rawBytes,
    String? expectedRevisionId,
    int compactionEpoch = 0,
  }) async {
    final folder = filesByFolder.putIfAbsent(remoteContainerId, () => {});
    final existing = folder[fileId];
    if (expectedRevisionId != null &&
        existing != null &&
        existing.revisionId != expectedRevisionId) {
      throw RemoteRevisionConflictException(fileId);
    }
    final updated = _FakeRemoteFile(
      fileId: fileId,
      authorKey: existing?.authorKey ?? fileId,
      revisionId: _nextRev(),
      bytes: Uint8List.fromList(rawBytes),
      compactionEpoch: compactionEpoch,
    );
    folder[fileId] = updated;
    return RemoteCursorState(
      fileId: updated.fileId,
      authorKey: updated.authorKey,
      headRevisionId: updated.revisionId,
      md5Checksum: updated.md5Checksum,
      compactionEpoch: updated.compactionEpoch,
    );
  }

  @override
  Future<void> pushOperations({
    required String remoteContainerId,
    required String authorId,
    required List<SyncOperation> operations,
  }) async {}

  @override
  Future<SyncPullResult> pullOperationsIncremental({
    required String remoteContainerId,
    required Map<String, RemoteCursorState> knownCursors,
  }) async {
    final folder = filesByFolder[remoteContainerId] ?? const {};
    final allOps = <SyncOperation>[];
    final updatedCursors = <RemoteCursorState>[];
    final encryptedLogs = <RemoteEncryptedLog>[];

    for (final file in folder.values) {
      final cursor = knownCursors[file.fileId];
      if (cursor != null &&
          cursor.headRevisionId == file.revisionId &&
          cursor.md5Checksum == file.md5Checksum &&
          cursor.compactionEpoch == file.compactionEpoch) {
        continue;
      }
      if (file.bytes.isNotEmpty) {
        try {
          final decoded = jsonDecode(utf8.decode(file.bytes));
          if (decoded is Map && decoded['encVersion'] == 1) {
            encryptedLogs.add(
              RemoteEncryptedLog(
                fileId: file.fileId,
                authorKey: file.authorKey,
                rawBytes: Uint8List.fromList(file.bytes),
                headRevisionId: file.revisionId,
                md5Checksum: file.md5Checksum,
                compactionEpoch: file.compactionEpoch,
              ),
            );
            continue;
          }
          if (decoded is Map) {
            final rawOps = decoded['operations'] as List<dynamic>? ?? const [];
            final ops = rawOps
                .map((r) => SyncOperation.fromJson(r as Map<String, dynamic>))
                .toList();
            allOps.addAll(ops);
            updatedCursors.add(
              RemoteCursorState(
                fileId: file.fileId,
                authorKey: file.authorKey,
                headRevisionId: file.revisionId,
                md5Checksum: file.md5Checksum,
                compactionEpoch: file.compactionEpoch,
                lastHlc: ops.isNotEmpty ? ops.last.hlcTimestamp : cursor?.lastHlc,
              ),
            );
          }
        } on FormatException {
          // Ignore non-JSON files in fake container.
        }
      }
    }

    return SyncPullResult(
      operations: allOps,
      updatedCursors: updatedCursors,
      discoveredGroup: groupMetadataByFolder[remoteContainerId],
      encryptedLogs: encryptedLogs,
    );
  }

  @override
  Future<List<SyncOperation>> pullOperations({
    required String remoteContainerId,
  }) async =>
      const [];

  @override
  Future<ExpenseGroup?> joinGroupContainer({
    required String invitePayloadOrFolderId,
  }) async {
    final parsed =
        GoogleDriveSyncRepository.parseInvitePayload(invitePayloadOrFolderId);
    return groupMetadataByFolder[parsed.folderId];
  }

  @override
  Future<String> uploadReceipt({
    required String remoteContainerId,
    required String receiptId,
    required Uint8List jpegBytes,
  }) async {
    final fileId = 'receipt-$receiptId';
    receiptBytesByFileId[fileId] = Uint8List.fromList(jpegBytes);
    return fileId;
  }

  @override
  Future<Uint8List> downloadReceipt({
    required String remoteFileId,
  }) async {
    final bytes = receiptBytesByFileId[remoteFileId];
    if (bytes == null) {
      throw StateError('Receipt not found: $remoteFileId');
    }
    return Uint8List.fromList(bytes);
  }
}

class _FakeTransaction implements Transaction {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Pure Dart in-memory [LocalDatabase] for deterministic widget tests inside
/// `FakeAsync` without spawning `sqflite_common_ffi` background isolates.
class _InMemoryLocalDatabase extends LocalDatabase {
  final Map<String, AppUser> _users = {};
  final Map<String, ExpenseGroup> _groups = {};
  final Map<String, Expense> _expenses = {};
  final Map<String, Settlement> _settlements = {};
  final Map<String, SyncOperation> _outbox = {};
  final Set<String> _appliedOps = {};
  final Map<(String, String), SyncCursorRecord> _cursors = {};
  final Map<String, String> _settings = {};
  final Map<(String, String, String), FxRateRecord> _fxRates = {};
  final Map<String, ReceiptUploadRecord> _receiptUploads = {};
  final Map<String, RecurringRule> _recurringRules = {};
  final Map<String, GroupKeyMetadata> _groupKeys = {};
  final Map<String, ReminderPrefRecord> _reminderPrefs = {};
  final Map<String, SyncAdapterConfigRecord> _syncAdapterConfigs = {};

  @override
  Future<T> runInTransaction<T>(
    Future<T> Function(Transaction txn) action,
  ) async {
    return action(_FakeTransaction());
  }

  @override
  Future<void> upsertUser(AppUser user, {DatabaseExecutor? executor}) async {
    _users[user.id] = user;
  }

  @override
  Future<List<AppUser>> getUsers({DatabaseExecutor? executor}) async {
    final list = _users.values.toList()
      ..sort((a, b) => a.displayName.compareTo(b.displayName));
    return list;
  }

  @override
  Future<AppUser?> getUserById(
    String userId, {
    DatabaseExecutor? executor,
  }) async =>
      _users[userId];

  @override
  Future<bool> upsertGroupLww(
    ExpenseGroup group, {
    DatabaseExecutor? executor,
  }) async {
    final existing = _groups[group.id];
    if (existing != null) {
      final currentHlc = HlcTimestamp.parse(existing.hlcTimestamp);
      final incomingHlc = HlcTimestamp.parse(group.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }
    _groups[group.id] = group;
    return true;
  }

  @override
  Future<List<ExpenseGroup>> getGroups({DatabaseExecutor? executor}) async {
    final list = _groups.values.toList()
      ..sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
    return list;
  }

  @override
  Future<ExpenseGroup?> getGroupById(
    String groupId, {
    DatabaseExecutor? executor,
  }) async =>
      _groups[groupId];

  @override
  Future<ExpenseGroup?> getGroupByDriveFolderId(
    String driveFolderId, {
    DatabaseExecutor? executor,
  }) async {
    final trimmed = driveFolderId.trim();
    if (trimmed.isEmpty) return null;
    for (final g in _groups.values) {
      if (g.driveFolderId == trimmed) return g;
    }
    return null;
  }

  @override
  Future<bool> upsertExpenseLww(
    Expense expense, {
    DatabaseExecutor? executor,
  }) async {
    final existing = _expenses[expense.id];
    if (existing != null) {
      final currentHlc = HlcTimestamp.parse(existing.hlcTimestamp);
      final incomingHlc = HlcTimestamp.parse(expense.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }
    _expenses[expense.id] = expense;
    return true;
  }

  @override
  Future<List<Expense>> getExpenses({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final list = _expenses.values
        .where((e) => groupId == null || e.groupId == groupId)
        .toList()
      ..sort((a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis));
    return list;
  }

  @override
  Future<Expense?> getExpenseById(
    String expenseId, {
    DatabaseExecutor? executor,
  }) async =>
      _expenses[expenseId];

  @override
  Future<bool> upsertSettlementLww(
    Settlement settlement, {
    DatabaseExecutor? executor,
  }) async {
    final existing = _settlements[settlement.id];
    if (existing != null) {
      final currentHlc = HlcTimestamp.parse(existing.hlcTimestamp);
      final incomingHlc = HlcTimestamp.parse(settlement.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }
    _settlements[settlement.id] = settlement;
    return true;
  }

  @override
  Future<List<Settlement>> getSettlements({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final list = _settlements.values
        .where((s) => groupId == null || s.groupId == groupId)
        .toList()
      ..sort((a, b) => b.settledAtMillis.compareTo(a.settledAtMillis));
    return list;
  }

  @override
  Future<void> enqueueOutbox(
    SyncOperation op, {
    DatabaseExecutor? executor,
  }) async {
    _outbox[op.opId] = op;
  }

  @override
  Future<List<SyncOperation>> getPendingOutbox({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final list = _outbox.values
        .where((op) => groupId == null || op.groupId == groupId)
        .toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    return list;
  }

  @override
  Future<void> clearOutboxIds(
    List<String> opIds, {
    DatabaseExecutor? executor,
  }) async {
    for (final id in opIds) {
      _outbox.remove(id);
    }
  }

  @override
  Future<bool> hasAppliedOp(
    String opId, {
    DatabaseExecutor? executor,
  }) async =>
      _appliedOps.contains(opId);

  @override
  Future<void> markOpApplied(
    String opId,
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    _appliedOps.add(opId);
  }

  @override
  Future<void> upsertSyncCursor(
    SyncCursorRecord cursor, {
    DatabaseExecutor? executor,
  }) async {
    _cursors[(cursor.groupId, cursor.fileId)] = cursor;
  }

  @override
  Future<List<SyncCursorRecord>> getSyncCursors(
    String groupId, {
    DatabaseExecutor? executor,
  }) async =>
      _cursors.values.where((c) => c.groupId == groupId).toList();

  @override
  Future<Map<String, RemoteCursorState>> getRemoteCursorMap(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final records = await getSyncCursors(groupId, executor: executor);
    return {for (final r in records) r.fileId: r.toRemoteCursorState()};
  }

  @override
  Future<void> deleteSyncCursor(
    String groupId,
    String fileId, {
    DatabaseExecutor? executor,
  }) async {
    _cursors.remove((groupId, fileId));
  }

  @override
  Future<void> deleteSyncCursorsForGroup(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    _cursors.removeWhere((k, _) => k.$1 == groupId);
  }

  @override
  Future<String?> getSetting(
    String key, {
    DatabaseExecutor? executor,
  }) async =>
      _settings[key];

  @override
  Future<void> setSetting(
    String key,
    String value, {
    DatabaseExecutor? executor,
  }) async {
    _settings[key] = value;
  }

  @override
  Future<void> deleteSetting(
    String key, {
    DatabaseExecutor? executor,
  }) async {
    _settings.remove(key);
  }

  @override
  Future<void> upsertFxRate(
    FxRateRecord rate, {
    bool overwriteExisting = true,
    DatabaseExecutor? executor,
  }) async {
    final key = (
      rate.baseCurrency.trim().toUpperCase(),
      rate.quoteCurrency.trim().toUpperCase(),
      rate.rateDate.trim(),
    );
    if (!overwriteExisting && _fxRates.containsKey(key)) return;
    _fxRates[key] = FxRateRecord(
      baseCurrency: key.$1,
      quoteCurrency: key.$2,
      rateDate: key.$3,
      rateMicros: rate.rateMicros,
      source: rate.source,
      fetchedAtMillis: rate.fetchedAtMillis,
    );
  }

  @override
  Future<void> upsertFxRates(
    List<FxRateRecord> rates, {
    bool overwriteExisting = true,
    DatabaseExecutor? executor,
  }) async {
    for (final rate in rates) {
      await upsertFxRate(
        rate,
        overwriteExisting: overwriteExisting,
        executor: executor,
      );
    }
  }

  @override
  Future<FxRateRecord?> getFxRate(
    String baseCurrency,
    String quoteCurrency,
    String rateDate, {
    DatabaseExecutor? executor,
  }) async {
    return _fxRates[(
      baseCurrency.trim().toUpperCase(),
      quoteCurrency.trim().toUpperCase(),
      rateDate.trim(),
    )];
  }

  @override
  Future<FxRateRecord?> getLatestFxRate(
    String baseCurrency,
    String quoteCurrency, {
    DatabaseExecutor? executor,
  }) async {
    final base = baseCurrency.trim().toUpperCase();
    final quote = quoteCurrency.trim().toUpperCase();
    final matches = _fxRates.values
        .where((r) => r.baseCurrency == base && r.quoteCurrency == quote)
        .toList()
      ..sort((a, b) {
        final dateCmp = b.rateDate.compareTo(a.rateDate);
        if (dateCmp != 0) return dateCmp;
        return b.fetchedAtMillis.compareTo(a.fetchedAtMillis);
      });
    return matches.isEmpty ? null : matches.first;
  }

  @override
  Future<void> enqueueReceiptUpload(
    ReceiptUploadRecord record, {
    DatabaseExecutor? executor,
  }) async {
    _receiptUploads[record.receiptId] = record;
  }

  @override
  Future<List<ReceiptUploadRecord>> getPendingReceiptUploads({
    String? groupId,
    DatabaseExecutor? executor,
  }) async {
    final list = _receiptUploads.values
        .where(
          (r) =>
              r.status == 'pending' &&
              (groupId == null || r.groupId == groupId),
        )
        .toList()
      ..sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
    return list;
  }

  @override
  Future<void> markReceiptUploaded({
    required String receiptId,
    required String driveFileId,
    DatabaseExecutor? executor,
  }) async {
    final existing = _receiptUploads[receiptId];
    if (existing == null) return;
    _receiptUploads[receiptId] = ReceiptUploadRecord(
      receiptId: existing.receiptId,
      expenseId: existing.expenseId,
      groupId: existing.groupId,
      localPath: existing.localPath,
      status: 'uploaded',
      retryCount: existing.retryCount,
      driveFileId: driveFileId,
      createdAtMillis: existing.createdAtMillis,
    );
  }

  @override
  Future<void> markReceiptUploadFailed({
    required String receiptId,
    required int retryCount,
    DatabaseExecutor? executor,
  }) async {
    final existing = _receiptUploads[receiptId];
    if (existing == null) return;
    _receiptUploads[receiptId] = ReceiptUploadRecord(
      receiptId: existing.receiptId,
      expenseId: existing.expenseId,
      groupId: existing.groupId,
      localPath: existing.localPath,
      status: 'failed',
      retryCount: retryCount,
      driveFileId: existing.driveFileId,
      createdAtMillis: existing.createdAtMillis,
    );
  }

  @override
  Future<ReceiptUploadRecord?> getReceiptUploadRecord(
    String receiptId, {
    DatabaseExecutor? executor,
  }) async =>
      _receiptUploads[receiptId];

  @override
  Future<bool> upsertRecurringRuleLww(
    RecurringRule rule, {
    DatabaseExecutor? executor,
  }) async {
    final existing = _recurringRules[rule.id];
    if (existing != null) {
      final currentHlc = HlcTimestamp.parse(existing.hlcTimestamp);
      final incomingHlc = HlcTimestamp.parse(rule.hlcTimestamp);
      if (incomingHlc.compareTo(currentHlc) <= 0) return false;
    }
    _recurringRules[rule.id] = rule;
    return true;
  }

  @override
  Future<List<RecurringRule>> getRecurringRules({
    String? groupId,
    bool includeDeleted = false,
    DatabaseExecutor? executor,
  }) async {
    final list = _recurringRules.values
        .where(
          (r) =>
              (groupId == null || r.groupId == groupId) &&
              (includeDeleted || !r.isDeleted),
        )
        .toList()
      ..sort((a, b) => a.nextDueMillis.compareTo(b.nextDueMillis));
    return list;
  }

  @override
  Future<RecurringRule?> getRecurringRuleById(
    String id, {
    DatabaseExecutor? executor,
  }) async =>
      _recurringRules[id];

  @override
  Future<List<RecurringRule>> getDueRecurringRules(
    int nowMillis, {
    String? ownerUserId,
    DatabaseExecutor? executor,
  }) async {
    final normalizedOwner = ownerUserId?.trim().toLowerCase();
    final list = _recurringRules.values
        .where(
          (r) =>
              !r.isDeleted &&
              !r.isPaused &&
              r.nextDueMillis <= nowMillis &&
              (normalizedOwner == null ||
                  normalizedOwner.isEmpty ||
                  r.ownerUserId == normalizedOwner),
        )
        .toList()
      ..sort((a, b) => a.nextDueMillis.compareTo(b.nextDueMillis));
    return list;
  }

  @override
  Future<BackupImportCounts> importBackupMerge({
    required List<AppUser> users,
    required List<ExpenseGroup> groups,
    required List<Expense> expenses,
    required List<Settlement> settlements,
    List<RecurringRule> recurringRules = const [],
    bool replaceExisting = false,
  }) async {
    if (replaceExisting) {
      _recurringRules.clear();
      _receiptUploads.clear();
      _cursors.clear();
      _outbox.clear();
      _appliedOps.clear();
      _settlements.clear();
      _expenses.clear();
      _groups.clear();
      _users.clear();
    }

    var usersApplied = 0;
    for (final u in users) {
      await upsertUser(u);
      usersApplied += 1;
    }
    var groupsApplied = 0;
    for (final g in groups) {
      if (await upsertGroupLww(g)) groupsApplied += 1;
    }
    var expensesApplied = 0;
    for (final e in expenses) {
      if (await upsertExpenseLww(e)) expensesApplied += 1;
    }
    var settlementsApplied = 0;
    for (final s in settlements) {
      if (await upsertSettlementLww(s)) settlementsApplied += 1;
    }
    var rulesApplied = 0;
    for (final r in recurringRules) {
      if (await upsertRecurringRuleLww(r)) rulesApplied += 1;
    }

    return BackupImportCounts(
      usersApplied: usersApplied,
      groupsApplied: groupsApplied,
      expensesApplied: expensesApplied,
      settlementsApplied: settlementsApplied,
      recurringRulesApplied: rulesApplied,
    );
  }

  @override
  Future<HlcTimestamp?> getMaxHlcTimestamp({DatabaseExecutor? executor}) async {
    HlcTimestamp? maxHlc;
    void consider(String raw) {
      final parsed = HlcTimestamp.parse(raw);
      if (maxHlc == null || parsed.compareTo(maxHlc!) > 0) {
        maxHlc = parsed;
      }
    }

    for (final g in _groups.values) {
      consider(g.hlcTimestamp);
    }
    for (final e in _expenses.values) {
      consider(e.hlcTimestamp);
    }
    for (final s in _settlements.values) {
      consider(s.hlcTimestamp);
    }
    for (final o in _outbox.values) {
      consider(o.hlcTimestamp);
    }
    for (final r in _recurringRules.values) {
      consider(r.hlcTimestamp);
    }
    return maxHlc;
  }

  @override
  Future<LocalMeRecordCounts> countLocalMeRecords({
    DatabaseExecutor? executor,
  }) async {
    const localId = LocalDatabase.localFallbackUserId;
    final groupCount =
        _groups.values.where((g) => g.memberIds.contains(localId)).length;
    final expenseCount = _expenses.values.where((e) {
      return e.updatedBy == localId ||
          e.payers.any((p) => p.userId == localId) ||
          e.splits.any((s) => s.userId == localId);
    }).length;
    final settlementCount = _settlements.values.where((s) {
      return s.fromUserId == localId ||
          s.toUserId == localId ||
          s.updatedBy == localId;
    }).length;
    final outboxCount = _outbox.values.where((op) {
      return op.authorId == localId ||
          jsonEncode(op.toJson()).contains('"$localId"');
    }).length;
    return LocalMeRecordCounts(
      groupCount: groupCount,
      expenseCount: expenseCount,
      settlementCount: settlementCount,
      outboxCount: outboxCount,
    );
  }

  @override
  Future<void> upsertGroupKeyMetadata(
    GroupKeyMetadata metadata, {
    DatabaseExecutor? executor,
  }) async {
    _groupKeys[metadata.groupId] = metadata;
  }

  @override
  Future<GroupKeyMetadata?> getGroupKeyMetadata(
    String groupId, {
    DatabaseExecutor? executor,
  }) async =>
      _groupKeys[groupId];

  @override
  Future<List<GroupKeyMetadata>> getAllGroupKeyMetadata({
    DatabaseExecutor? executor,
  }) async {
    final list = _groupKeys.values.toList()
      ..sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
    return list;
  }

  @override
  Future<void> upsertReminderPref(
    ReminderPrefRecord pref, {
    DatabaseExecutor? executor,
  }) async {
    _reminderPrefs[pref.id] = pref;
  }

  @override
  Future<ReminderPrefRecord?> getReminderPref(
    String id, {
    DatabaseExecutor? executor,
  }) async =>
      _reminderPrefs[id];

  @override
  Future<List<ReminderPrefRecord>> getAllReminderPrefs({
    DatabaseExecutor? executor,
  }) async {
    final list = _reminderPrefs.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return list;
  }

  @override
  Future<void> upsertSyncAdapterConfig(
    SyncAdapterConfigRecord config, {
    DatabaseExecutor? executor,
  }) async {
    _syncAdapterConfigs[config.id] = config;
  }

  @override
  Future<SyncAdapterConfigRecord?> getSyncAdapterConfig({
    String id = 'active',
    DatabaseExecutor? executor,
  }) async =>
      _syncAdapterConfigs[id];
}

Future<void> _settleFfi(
  WidgetTester tester, {
  FutureOr<bool> Function()? until,
}) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump();
    if (until == null || await until()) break;
  }
  await tester.pumpAndSettle();
}

Future<void> settleWithIo(
  WidgetTester tester, {
  FutureOr<bool> Function()? until,
}) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (until != null && await until()) break;
    if (until == null && i >= 4) break;
  }
  await tester.pumpAndSettle();
}

Finder _textFieldWithLabel(String label) {
  return find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const appLinksMessagesChannel = MethodChannel('com.llfbandit.app_links/messages');
  const appLinksEventsChannel = MethodChannel('com.llfbandit.app_links/events');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(appLinksMessagesChannel, (call) async => null);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(appLinksEventsChannel, (call) async => null);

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
  const charlie = AppUser(
    id: 'charlie@example.com',
    email: 'charlie@example.com',
    displayName: 'Charlie',
  );

  Future<
      ({
        LocalDatabase localDb,
        _FakeWidgetSyncRepository sync,
        InMemorySecureSecretStore secretStore,
        InMemoryWidgetStorageAdapter widgetAdapter,
        InMemoryLocalNotificationAdapter notificationAdapter,
      })>
      createHarness(
    WidgetTester tester, {
    AppUser? currentUser = alice,
    Future<void> Function(LocalDatabase db)? seed,
  }) async {
    final localDb = _InMemoryLocalDatabase();
    await localDb.upsertUser(alice);
    await localDb.upsertUser(bob);
    await localDb.upsertUser(charlie);
    if (seed != null) {
      await seed(localDb);
    }
    final sync = _FakeWidgetSyncRepository(user: currentUser);
    final secretStore = InMemorySecureSecretStore();
    final widgetAdapter = InMemoryWidgetStorageAdapter();
    addTearDown(widgetAdapter.dispose);
    final notificationAdapter = InMemoryLocalNotificationAdapter();
    return (
      localDb: localDb,
      sync: sync,
      secretStore: secretStore,
      widgetAdapter: widgetAdapter,
      notificationAdapter: notificationAdapter,
    );
  }

  void setLargeViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('HomeShell 4-tab navigation, isDirect filtering & Friends balances', () {
    testWidgets(
      'navigates 4 tabs, excludes isDirect groups from Groups tab, and aggregates cross-group balances on Friends tab',
      (tester) async {
        setLargeViewport(tester);

        const groupTrip = ExpenseGroup(
          id: 'g-trip',
          name: 'Alpine Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 3000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );
        const groupEuro = ExpenseGroup(
          id: 'g-euro',
          name: 'Euro Weekend',
          category: GroupCategory.trip,
          defaultCurrency: 'EUR',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 2000,
          hlcTimestamp: '0001733097600000-0002-alice@example.com',
        );
        const directBob = ExpenseGroup(
          id: 'g-direct-bob',
          name: 'Direct Bob Ledger',
          category: GroupCategory.friends,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0003-alice@example.com',
          isDirect: true,
        );
        const groupLunch = ExpenseGroup(
          id: 'g-lunch',
          name: 'Lunch Club',
          category: GroupCategory.other,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'charlie@example.com'],
          createdAtMillis: 500,
          hlcTimestamp: '0001733097600000-0004-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(groupTrip);
            await db.upsertGroupLww(groupEuro);
            await db.upsertGroupLww(directBob);
            await db.upsertGroupLww(groupLunch);

            // Alpine Trip (USD): Alice paid $30 -> Bob owes Alice $15.00
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-trip',
                groupId: 'g-trip',
                title: 'Cable Car',
                amountMinor: 3000,
                currency: 'USD',
                category: 'Travel',
                expenseDateMillis: 1733097600000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 3000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1500),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1500),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0005-alice@example.com',
              ),
            );

            // Direct Bob (USD): Bob paid $5 -> Alice owes Bob $2.50 (Net Bob USD = +$12.50)
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-direct',
                groupId: 'g-direct-bob',
                title: 'Coffee',
                amountMinor: 500,
                currency: 'USD',
                category: 'Food & Drink',
                expenseDateMillis: 1733097601000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 500)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 250),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 250),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0006-bob@example.com',
              ),
            );

            // Euro Weekend (EUR): Alice paid €20 -> Bob owes Alice €10.00
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-euro',
                groupId: 'g-euro',
                title: 'Train Tickets',
                amountMinor: 2000,
                currency: 'EUR',
                category: 'Travel',
                expenseDateMillis: 1733097602000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 2000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0007-alice@example.com',
              ),
            );

            // Deleted tombstone in Alpine Trip to verify Activity feed rendering
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-deleted',
                groupId: 'g-trip',
                title: 'Canceled Tour',
                amountMinor: 4000,
                currency: 'USD',
                category: 'Entertainment',
                expenseDateMillis: 1733097605000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 4000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 2000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 2000),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0008-bob@example.com',
                isDeleted: true,
              ),
            );

            // Lunch Club (USD): Charlie paid $15 -> Alice owes $7.50, then settled $2.50 -> Net -$5.00
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-lunch',
                groupId: 'g-lunch',
                title: 'Ramen',
                amountMinor: 1500,
                currency: 'USD',
                category: 'Food & Drink',
                expenseDateMillis: 1733097603000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'charlie@example.com', paidMinor: 1500)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 750),
                  ExpenseSplit(userId: 'charlie@example.com', owedMinor: 750),
                ],
                updatedBy: 'charlie@example.com',
                hlcTimestamp: '0001733097600000-0009-charlie@example.com',
              ),
            );
            await db.upsertSettlementLww(
              const Settlement(
                id: 's-lunch',
                groupId: 'g-lunch',
                fromUserId: 'alice@example.com',
                toUserId: 'charlie@example.com',
                amountMinor: 250,
                currency: 'USD',
                settledAtMillis: 1733097604000,
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0010-alice@example.com',
                method: 'Cash',
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const HomeShell(),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(HomeShell)),
            );
            return container.read(ledgerProvider).groups.length == 4;
          },
        );

        // Verify all 4 NavigationBar destinations exist.
        expect(find.byType(NavigationDestination), findsNWidgets(4));
        expect(find.text('Groups'), findsOneWidget);
        expect(find.text('Friends'), findsOneWidget);
        expect(find.text('Activity'), findsOneWidget);
        expect(find.text('Google Cloud'), findsOneWidget);

        // Tab 0 (Groups): non-direct groups visible, isDirect excluded.
        expect(find.text('Alpine Trip'), findsOneWidget);
        expect(find.text('Euro Weekend'), findsOneWidget);
        expect(find.text('Lunch Club'), findsOneWidget);
        expect(find.text('Direct Bob Ledger'), findsNothing);
        expect(find.text('New Group'), findsOneWidget);

        // Tab 1 (Friends): cross-group net balances rendered per friend.
        await tester.tap(find.text('Friends'));
        await tester.pumpAndSettle();

        expect(find.text('Add Friend'), findsOneWidget);
        expect(find.text('Bob'), findsOneWidget);
        expect(find.text('Charlie'), findsOneWidget);
        expect(find.text(r'Owes you $12.50 • Owes you €10.00'), findsOneWidget);
        expect(find.text(r'You owe $5.00'), findsOneWidget);

        // Tap Bob to verify FriendDetailScreen cross-group + 1-on-1 breakdown.
        await tester.tap(find.text('Bob'));
        await tester.pumpAndSettle();
        expect(find.text('1-on-1 Ledger (Bob)'), findsOneWidget);
        expect(find.text(r'Bob owes you $12.50'), findsOneWidget);
        expect(find.text('Bob owes you €10.00'), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();

        // Tab 2 (Activity): displays tombstones and settlements.
        await tester.tap(find.text('Activity'));
        await tester.pumpAndSettle();

        expect(find.text('Canceled Tour (Deleted)'), findsOneWidget);
        expect(find.text('You paid Charlie'), findsOneWidget);
        expect(find.textContaining('Updated by Bob'), findsNWidgets(2));

        // Tab 3 (Google Cloud): displays signed-in user & outbox summary.
        await tester.tap(find.text('Google Cloud'));
        await tester.pumpAndSettle();

        expect(find.text('Your Own Google Cloud Storage'), findsOneWidget);
        expect(find.text('Alice'), findsOneWidget);
        expect(find.text('alice@example.com'), findsOneWidget);
        expect(
          find.text('All changes backed up (0 pending uploads)'),
          findsOneWidget,
        );
      },
    );
  });

  group('GroupDetailScreen simplifyDebts, empty category & Settlement History', () {
    testWidgets(
      'renders simplified vs pairwise balances, handles empty category with ?, and displays Settlement History',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-detail',
          name: 'Road Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: [
            'alice@example.com',
            'bob@example.com',
            'charlie@example.com',
          ],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
          simplifyDebts: true,
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(group);
            await db.upsertExpenseLww(
              const Expense(
                id: 'e1',
                groupId: 'g-detail',
                title: 'Mystery Dinner',
                amountMinor: 3000,
                currency: 'USD',
                category: '', // Empty category must safely fall back to '?'
                expenseDateMillis: 1733097600000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 3000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'charlie@example.com', owedMinor: 1000),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0002-alice@example.com',
              ),
            );
            await db.upsertExpenseLww(
              const Expense(
                id: 'e2',
                groupId: 'g-detail',
                title: 'Taxi',
                amountMinor: 2000,
                currency: 'USD',
                category: 'Travel',
                expenseDateMillis: 1733097601000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 2000)],
                splits: [
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'charlie@example.com', owedMinor: 1000),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0003-bob@example.com',
              ),
            );
            await db.upsertSettlementLww(
              const Settlement(
                id: 's1',
                groupId: 'g-detail',
                fromUserId: 'charlie@example.com',
                toUserId: 'alice@example.com',
                amountMinor: 500,
                currency: 'USD',
                settledAtMillis: 1733097602000,
                updatedBy: 'charlie@example.com',
                hlcTimestamp: '0001733097600000-0004-charlie@example.com',
                method: 'UPI',
                note: 'Partial payback',
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const GroupDetailScreen(group: group),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(GroupDetailScreen)),
            );
            return container.read(ledgerProvider).expenses.length == 2;
          },
        );

        // Simplified mode: Charlie -> You $15.00
        expect(find.text('Simplified Settlement Plan'), findsOneWidget);
        expect(find.text('Simplified'), findsOneWidget);
        expect(find.text('Charlie → You'), findsOneWidget);
        expect(find.text(r'Settle $15.00'), findsOneWidget);
        expect(find.text('Bob → You'), findsNothing);

        // Empty category safely renders '?' without throwing RangeError.
        expect(find.text('Mystery Dinner'), findsOneWidget);
        expect(find.text('?'), findsOneWidget);
        expect(find.text('T'), findsOneWidget);

        // Settlement History section displays active settlement.
        await tester.scrollUntilVisible(
          find.text('Settlement History (1)'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Settlement History (1)'), findsOneWidget);
        expect(find.text('Charlie paid You'), findsOneWidget);
        expect(find.textContaining('UPI'), findsOneWidget);
        expect(find.textContaining('Partial payback'), findsOneWidget);
        expect(find.text(r'$5.00'), findsOneWidget);

        // Toggle simplifyDebts -> false and verify live pairwise balance rendering.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(GroupDetailScreen)),
        );
        await container
            .read(ledgerProvider.notifier)
            .updateGroup(group.copyWith(simplifyDebts: false));
        await _settleFfi(tester);

        expect(find.text('Direct Pairwise Balances'), findsOneWidget);
        expect(find.text('Direct'), findsOneWidget);
        expect(find.text('Bob → You'), findsOneWidget);
        expect(find.text('Charlie → Bob'), findsOneWidget);
        expect(find.text('Charlie → You'), findsOneWidget);
        expect(find.text(r'Settle $10.00'), findsNWidgets(2));
        expect(find.text(r'Settle $5.00'), findsOneWidget);
      },
    );
  });

  group('AddExpenseSheet & SettleUpSheet', () {
    testWidgets(
      'AddExpenseSheet create mode validates multi-payer sum, participant checkboxes, and persists Notes',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-add',
          name: 'Housemates',
          category: GroupCategory.home,
          defaultCurrency: 'USD',
          memberIds: [
            'alice@example.com',
            'bob@example.com',
            'charlie@example.com',
          ],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) => db.upsertGroupLww(group),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => const AddExpenseSheet(group: group),
                        );
                      },
                      child: const Text('Open Add Sheet'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.text('Open Add Sheet')),
            );
            return container.read(ledgerProvider).groups.length == 1;
          },
        );

        await tester.tap(find.text('Open Add Sheet'));
        await tester.pumpAndSettle();

        expect(find.text('Add Expense — Housemates'), findsOneWidget);
        expect(find.text('Save Expense'), findsOneWidget);
        expect(_textFieldWithLabel('Notes (optional)'), findsOneWidget);

        // Participant checkboxes: uncheck Charlie, verify 0-participant guard, then re-check You & Bob.
        expect(find.text('Split among (3/3)'), findsOneWidget);
        await tester.ensureVisible(find.widgetWithText(CheckboxListTile, 'Charlie'));
        await tester.tap(find.widgetWithText(CheckboxListTile, 'Charlie'));
        await tester.pumpAndSettle();
        expect(find.text('Split among (2/3)'), findsOneWidget);

        await tester.tap(find.widgetWithText(CheckboxListTile, 'You'));
        await tester.tap(find.widgetWithText(CheckboxListTile, 'Bob'));
        await tester.pumpAndSettle();
        expect(find.text('Split among (0/3)'), findsOneWidget);
        expect(
          find.text('Select at least one participant to split this expense.'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(CheckboxListTile, 'You'));
        await tester.tap(find.widgetWithText(CheckboxListTile, 'Bob'));
        await tester.pumpAndSettle();
        expect(find.text('Split among (2/3)'), findsOneWidget);

        // Fill Description & Amount.
        await tester.enterText(_textFieldWithLabel('Description'), 'Groceries');
        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '30.00');
        await tester.pumpAndSettle();

        // Enable "Multiple people paid" and test live + submit validation.
        await tester.ensureVisible(
          find.widgetWithText(SwitchListTile, 'Multiple people paid'),
        );
        await tester.tap(
          find.widgetWithText(SwitchListTile, 'Multiple people paid'),
        );
        await tester.pumpAndSettle();

        await tester.enterText(_textFieldWithLabel('You paid (USD)'), '10.00');
        await tester.enterText(_textFieldWithLabel('Bob paid (USD)'), '10.00');
        await tester.pumpAndSettle();

        expect(find.text(r'Payers remaining: $10.00'), findsOneWidget);

        await tester.ensureVisible(find.text('Save Expense'));
        await tester.tap(find.text('Save Expense'));
        await tester.pumpAndSettle();

        expect(
          find.text(r'Payers sum ($20.00) must equal $30.00'),
          findsOneWidget,
        );
        final beforeSave =
            await harness.localDb.getExpenses(groupId: group.id);
        expect(beforeSave, isEmpty);

        // Test overpaid live warning, then fix to exact $30.00 and add Notes.
        await tester.enterText(_textFieldWithLabel('Bob paid (USD)'), '25.00');
        await tester.pumpAndSettle();
        expect(find.text(r'Payers overpaid by $5.00'), findsOneWidget);

        await tester.enterText(_textFieldWithLabel('Bob paid (USD)'), '20.00');
        await tester.ensureVisible(_textFieldWithLabel('Notes (optional)'));
        await tester.enterText(
          _textFieldWithLabel('Notes (optional)'),
          'Organic produce',
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Save Expense'));
        await tester.tap(find.text('Save Expense'));

        await _settleFfi(
          tester,
          until: () async {
            final saved = await harness.localDb.getExpenses(groupId: group.id);
            return saved.length == 1;
          },
        );

        final saved = await harness.localDb.getExpenses(groupId: group.id);
        expect(saved.single.title, 'Groceries');
        expect(saved.single.amountMinor, 3000);
        expect(saved.single.notes, 'Organic produce');
        expect(saved.single.payers.length, 2);
        expect(saved.single.splits.map((s) => s.userId).toList(), [
          'alice@example.com',
          'bob@example.com',
        ]);
      },
    );

    testWidgets(
      'AddExpenseSheet edit mode pre-populates fields and updates existing expense',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-edit',
          name: 'Weekend Cabin',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );
        const existingExpense = Expense(
          id: 'exp-edit-1',
          groupId: 'g-edit',
          title: 'Old Cabin',
          amountMinor: 5000,
          currency: 'USD',
          category: 'Lodging',
          expenseDateMillis: 1733097600000,
          splitMode: SplitMode.equal,
          payers: [
            ExpensePayer(userId: 'alice@example.com', paidMinor: 3000),
            ExpensePayer(userId: 'bob@example.com', paidMinor: 2000),
          ],
          splits: [
            ExpenseSplit(userId: 'alice@example.com', owedMinor: 2500),
            ExpenseSplit(userId: 'bob@example.com', owedMinor: 2500),
          ],
          updatedBy: 'alice@example.com',
          hlcTimestamp: '0001733097600000-0002-alice@example.com',
          notes: 'Check-in at 3pm',
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(group);
            await db.upsertExpenseLww(existingExpense);
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => const ExpenseDetailSheet(
                            group: group,
                            expense: existingExpense,
                          ),
                        );
                      },
                      child: const Text('Open Detail'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.text('Open Detail')),
            );
            return container.read(ledgerProvider).expenses.length == 1;
          },
        );

        await tester.tap(find.text('Open Detail'));
        await tester.pumpAndSettle();

        expect(find.text('Check-in at 3pm'), findsOneWidget);
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();

        expect(find.text('Edit Expense — Weekend Cabin'), findsOneWidget);
        expect(find.text('Update Expense'), findsOneWidget);
        expect(find.text('Old Cabin'), findsOneWidget);
        expect(find.text('50.00'), findsOneWidget);
        expect(find.text('30.00'), findsOneWidget);
        expect(find.text('20.00'), findsOneWidget);
        expect(find.text('Check-in at 3pm'), findsOneWidget);

        await tester.enterText(
          _textFieldWithLabel('Description'),
          'Updated Cabin',
        );
        await tester.ensureVisible(_textFieldWithLabel('Notes (optional)'));
        await tester.enterText(
          _textFieldWithLabel('Notes (optional)'),
          'Late checkout',
        );
        await tester.ensureVisible(find.text('Update Expense'));
        await tester.tap(find.text('Update Expense'));

        await _settleFfi(
          tester,
          until: () async {
            final list = await harness.localDb.getExpenses(groupId: group.id);
            return list.single.title == 'Updated Cabin';
          },
        );

        final updated = await harness.localDb.getExpenses(groupId: group.id);
        expect(updated.single.id, existingExpense.id);
        expect(updated.single.title, 'Updated Cabin');
        expect(updated.single.notes, 'Late checkout');
        expect(updated.single.amountMinor, 5000);
      },
    );

    testWidgets(
      'SettleUpSheet rejects same payer/recipient and non-positive amounts, then saves valid settlement',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-settle',
          name: 'Coffee Club',
          category: GroupCategory.other,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) => db.upsertGroupLww(group),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => const SettleUpSheet(group: group),
                        );
                      },
                      child: const Text('Open Settle Sheet'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.text('Open Settle Sheet')),
            );
            return container.read(ledgerProvider).groups.length == 1;
          },
        );

        await tester.tap(find.text('Open Settle Sheet'));
        await tester.pumpAndSettle();

        expect(find.text('Record Settlement'), findsOneWidget);

        // Select 'You' as Paid to so from == to ('alice@example.com' == 'alice@example.com').
        await tester.tap(find.text('Bob'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('You').last);
        await tester.pumpAndSettle();

        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '10.00');
        await tester.tap(find.text('Save Settlement'));
        await tester.pumpAndSettle();

        expect(
          find.text('Payer and recipient must be different people.'),
          findsOneWidget,
        );

        // Restore Paid to = 'Bob', then validate zero and negative amounts.
        await tester.tap(
          find.byType(DropdownButtonFormField<String>).at(1),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bob').last);
        await tester.pumpAndSettle();

        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '0');
        await tester.tap(find.text('Save Settlement'));
        await tester.pumpAndSettle();
        expect(find.text('Amount must be greater than zero'), findsOneWidget);

        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '-5');
        await tester.tap(find.text('Save Settlement'));
        await tester.pumpAndSettle();
        expect(find.text('Amount must be greater than zero'), findsOneWidget);

        final noneSaved =
            await harness.localDb.getSettlements(groupId: group.id);
        expect(noneSaved, isEmpty);

        // Valid settlement succeeds and persists.
        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '12.50');
        await tester.enterText(
          _textFieldWithLabel('Note (optional)'),
          'Paid via cash',
        );
        await tester.tap(find.text('Save Settlement'));

        await _settleFfi(
          tester,
          until: () async {
            final list = await harness.localDb.getSettlements(groupId: group.id);
            return list.length == 1;
          },
        );

        final saved = await harness.localDb.getSettlements(groupId: group.id);
        expect(saved.single.fromUserId, 'alice@example.com');
        expect(saved.single.toUserId, 'bob@example.com');
        expect(saved.single.amountMinor, 1250);
        expect(saved.single.note, 'Paid via cash');
      },
    );
  });

  group('Sprint 2 MVP regression: Search, Filters, Group Settings & SettingsScreen', () {
    testWidgets(
      '_GroupsTab renders per-group balance badges, filters by search & Hide settled groups, and validates Create Group emails',
      (tester) async {
        setLargeViewport(tester);

        const g1 = ExpenseGroup(
          id: 'g-s2-1',
          name: 'Alpine Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 3000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );
        const g2 = ExpenseGroup(
          id: 'g-s2-2',
          name: 'City Rent',
          category: GroupCategory.home,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 2000,
          hlcTimestamp: '0001733097600000-0002-alice@example.com',
        );
        const g3 = ExpenseGroup(
          id: 'g-s2-3',
          name: 'Settled Club',
          category: GroupCategory.other,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0003-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(g1);
            await db.upsertGroupLww(g2);
            await db.upsertGroupLww(g3);
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-s2-1',
                groupId: 'g-s2-1',
                title: 'Ski Pass',
                amountMinor: 2000,
                currency: 'USD',
                category: 'Travel',
                expenseDateMillis: 1733097600000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'alice@example.com', paidMinor: 2000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0004-alice@example.com',
              ),
            );
            await db.upsertExpenseLww(
              const Expense(
                id: 'e-s2-2',
                groupId: 'g-s2-2',
                title: 'Utilities',
                amountMinor: 3000,
                currency: 'USD',
                category: 'Utilities',
                expenseDateMillis: 1733097601000,
                splitMode: SplitMode.equal,
                payers: [ExpensePayer(userId: 'bob@example.com', paidMinor: 3000)],
                splits: [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1500),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1500),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0005-bob@example.com',
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const HomeShell(),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(HomeShell)),
            );
            return container.read(ledgerProvider).groups.length == 3;
          },
        );

        // Per-group standing badges render accurately.
        expect(find.text(r'+$10.00'), findsOneWidget);
        expect(find.text(r'-$15.00'), findsOneWidget);
        expect(find.text('settled up'), findsOneWidget);

        // Hide settled groups toggle hides Settled Club only.
        await tester.tap(find.widgetWithText(FilterChip, 'Hide settled groups'));
        await tester.pumpAndSettle();
        expect(find.text('Settled Club'), findsNothing);
        expect(find.text('Alpine Trip'), findsOneWidget);
        expect(find.text('City Rent'), findsOneWidget);

        // Search groups filters live by name.
        await tester.enterText(_textFieldWithLabel('Search groups'), 'Alpine');
        await tester.pumpAndSettle();
        expect(find.text('Alpine Trip'), findsOneWidget);
        expect(find.text('City Rent'), findsNothing);

        // Clear search and uncheck Hide settled groups.
        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'Hide settled groups'));
        await tester.pumpAndSettle();
        expect(find.text('Settled Club'), findsOneWidget);

        // Create Group validates invalid email inline before allowing submit.
        await tester.tap(find.text('New Group'));
        await tester.pumpAndSettle();

        await tester.enterText(_textFieldWithLabel('Group Name'), 'Beach House');
        await tester.enterText(
          _textFieldWithLabel('Other Member Emails (comma separated)'),
          'not-an-email, ok@example.com',
        );
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();

        expect(find.text('Invalid email(s): not-an-email'), findsOneWidget);
        expect(find.text('Create Group'), findsOneWidget);

        await tester.enterText(
          _textFieldWithLabel('Other Member Emails (comma separated)'),
          'dave@example.com',
        );
        await tester.tap(find.text('Create'));

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(HomeShell)),
            );
            return container.read(ledgerProvider).groups.length == 4;
          },
        );

        expect(find.text('Create Group'), findsNothing);
        expect(find.text('Beach House'), findsOneWidget);
      },
    );

    testWidgets(
      'GroupDetailScreen filters expenses by search/category/date without altering balances and edits via Group Settings',
      (tester) async {
        setLargeViewport(tester);

        final now = DateTime.now();
        final thisMonthMillis =
            DateTime(now.year, now.month, 1, 12).millisecondsSinceEpoch;
        final lastMonthYear = now.month == 1 ? now.year - 1 : now.year;
        final lastMonth = now.month == 1 ? 12 : now.month - 1;
        final lastMonthMillis =
            DateTime(lastMonthYear, lastMonth, 15, 12).millisecondsSinceEpoch;

        const group = ExpenseGroup(
          id: 'g-s2-detail',
          name: 'Road Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: [
            'alice@example.com',
            'bob@example.com',
            'charlie@example.com',
          ],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
          simplifyDebts: true,
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(group);
            await db.upsertExpenseLww(
              Expense(
                id: 'e-gd-1',
                groupId: 'g-s2-detail',
                title: 'Airport Taxi',
                amountMinor: 3000,
                currency: 'USD',
                category: 'Travel',
                expenseDateMillis: thisMonthMillis,
                splitMode: SplitMode.equal,
                payers: const [
                  ExpensePayer(userId: 'alice@example.com', paidMinor: 3000),
                ],
                splits: const [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'charlie@example.com', owedMinor: 1000),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0002-alice@example.com',
                notes: 'Terminal 2 pickup',
              ),
            );
            await db.upsertExpenseLww(
              Expense(
                id: 'e-gd-2',
                groupId: 'g-s2-detail',
                title: 'Mountain Lodge',
                amountMinor: 2000,
                currency: 'USD',
                category: 'Lodging',
                expenseDateMillis: lastMonthMillis,
                splitMode: SplitMode.equal,
                payers: const [
                  ExpensePayer(userId: 'bob@example.com', paidMinor: 2000),
                ],
                splits: const [
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
                  ExpenseSplit(userId: 'charlie@example.com', owedMinor: 1000),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0003-bob@example.com',
                notes: 'Late check-in',
              ),
            );
            await db.upsertExpenseLww(
              Expense(
                id: 'e-gd-3',
                groupId: 'g-s2-detail',
                title: 'Trail Snacks',
                amountMinor: 1000,
                currency: 'USD',
                category: 'Food & Drink',
                expenseDateMillis: thisMonthMillis,
                splitMode: SplitMode.equal,
                payers: const [
                  ExpensePayer(userId: 'alice@example.com', paidMinor: 1000),
                ],
                splits: const [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 500),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 500),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0004-alice@example.com',
                notes: 'Granola bars',
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const GroupDetailScreen(group: group),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(GroupDetailScreen)),
            );
            return container.read(ledgerProvider).expenses.length == 3;
          },
        );

        void expectBalancesUnchanged() {
          expect(find.text('Charlie → You'), findsOneWidget);
          expect(find.text(r'Settle $20.00'), findsOneWidget);
          expect(find.text('Bob → You'), findsOneWidget);
          expect(find.text(r'Settle $5.00'), findsOneWidget);
        }

        expect(find.text('Expenses (3)'), findsOneWidget);
        expectBalancesUnchanged();

        // Search by title.
        await tester.enterText(_textFieldWithLabel('Search expenses'), 'Airport');
        await tester.pumpAndSettle();
        expect(find.text('Expenses (1 of 3)'), findsOneWidget);
        expect(find.text('Airport Taxi'), findsOneWidget);
        expect(find.text('Mountain Lodge'), findsNothing);
        expect(find.text('Trail Snacks'), findsNothing);
        expectBalancesUnchanged();

        // Search by notes.
        await tester.enterText(_textFieldWithLabel('Search expenses'), 'Granola');
        await tester.pumpAndSettle();
        expect(find.text('Expenses (1 of 3)'), findsOneWidget);
        expect(find.text('Trail Snacks'), findsOneWidget);
        expect(find.text('Airport Taxi'), findsNothing);
        expectBalancesUnchanged();

        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();

        // Category filter chip.
        await tester.ensureVisible(find.widgetWithText(FilterChip, 'Lodging'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'Lodging'));
        await tester.pumpAndSettle();
        expect(find.text('Expenses (1 of 3)'), findsOneWidget);
        expect(find.text('Mountain Lodge'), findsOneWidget);
        expect(find.text('Airport Taxi'), findsNothing);
        expectBalancesUnchanged();

        await tester.ensureVisible(find.widgetWithText(FilterChip, 'All'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'All'));
        await tester.pumpAndSettle();

        // Date filter chips (using current DateTime.now() month boundaries).
        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'This Month'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'This Month'));
        await tester.pumpAndSettle();
        expect(find.text('Expenses (2 of 3)'), findsOneWidget);
        expect(find.text('Airport Taxi'), findsOneWidget);
        expect(find.text('Trail Snacks'), findsOneWidget);
        expect(find.text('Mountain Lodge'), findsNothing);
        expectBalancesUnchanged();

        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Last Month'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Last Month'));
        await tester.pumpAndSettle();
        expect(find.text('Expenses (1 of 3)'), findsOneWidget);
        expect(find.text('Mountain Lodge'), findsOneWidget);
        expect(find.text('Airport Taxi'), findsNothing);
        expectBalancesUnchanged();

        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'All'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
        await tester.pumpAndSettle();
        expect(find.text('Expenses (3)'), findsOneWidget);

        // Open Group Settings modal, rename group, and toggle simplifyDebts off.
        await tester.tap(find.byTooltip('Group Settings'));
        await tester.pumpAndSettle();

        expect(find.text('Group Settings'), findsOneWidget);
        await tester.enterText(
          _textFieldWithLabel('Group Name'),
          'Summer Road Trip',
        );
        await tester.tap(
          find.widgetWithText(SwitchListTile, 'Simplify group debts'),
        );
        await tester.tap(find.text('Save'));

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(GroupDetailScreen)),
            );
            final g = container.read(ledgerProvider).groups.single;
            return g.name == 'Summer Road Trip' && !g.simplifyDebts;
          },
        );

        expect(find.text('Summer Road Trip'), findsOneWidget);
        expect(find.text('Direct Pairwise Balances'), findsOneWidget);
        expect(find.text('Direct'), findsOneWidget);
      },
    );

    testWidgets(
      '_ActivityTab filters by search (notes/group), category, Settlements, and date chips',
      (tester) async {
        setLargeViewport(tester);

        final now = DateTime.now();
        final thisMonthMillis =
            DateTime(now.year, now.month, 1, 12).millisecondsSinceEpoch;
        final lastMonthYear = now.month == 1 ? now.year - 1 : now.year;
        final lastMonth = now.month == 1 ? 12 : now.month - 1;
        final lastMonthMillis =
            DateTime(lastMonthYear, lastMonth, 15, 12).millisecondsSinceEpoch;

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(
              const ExpenseGroup(
                id: 'g-act-1',
                name: 'Alpine Trip',
                category: GroupCategory.trip,
                defaultCurrency: 'USD',
                memberIds: ['alice@example.com', 'bob@example.com'],
                createdAtMillis: 2000,
                hlcTimestamp: '0001733097600000-0001-alice@example.com',
              ),
            );
            await db.upsertGroupLww(
              const ExpenseGroup(
                id: 'g-act-2',
                name: 'City Rent',
                category: GroupCategory.home,
                defaultCurrency: 'USD',
                memberIds: ['alice@example.com', 'bob@example.com'],
                createdAtMillis: 1000,
                hlcTimestamp: '0001733097600000-0002-alice@example.com',
              ),
            );
            await db.upsertExpenseLww(
              Expense(
                id: 'e-act-1',
                groupId: 'g-act-1',
                title: 'Train Pass',
                amountMinor: 4000,
                currency: 'USD',
                category: 'Travel',
                expenseDateMillis: thisMonthMillis,
                splitMode: SplitMode.equal,
                payers: const [
                  ExpensePayer(userId: 'alice@example.com', paidMinor: 4000),
                ],
                splits: const [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 2000),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 2000),
                ],
                updatedBy: 'alice@example.com',
                hlcTimestamp: '0001733097600000-0003-alice@example.com',
                notes: 'Bullet train',
              ),
            );
            await db.upsertExpenseLww(
              Expense(
                id: 'e-act-2',
                groupId: 'g-act-2',
                title: 'Bistro Dinner',
                amountMinor: 2400,
                currency: 'USD',
                category: 'Food & Drink',
                expenseDateMillis: lastMonthMillis,
                splitMode: SplitMode.equal,
                payers: const [
                  ExpensePayer(userId: 'bob@example.com', paidMinor: 2400),
                ],
                splits: const [
                  ExpenseSplit(userId: 'alice@example.com', owedMinor: 1200),
                  ExpenseSplit(userId: 'bob@example.com', owedMinor: 1200),
                ],
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0004-bob@example.com',
              ),
            );
            await db.upsertSettlementLww(
              Settlement(
                id: 's-act-1',
                groupId: 'g-act-2',
                fromUserId: 'bob@example.com',
                toUserId: 'alice@example.com',
                amountMinor: 1000,
                currency: 'USD',
                settledAtMillis: thisMonthMillis,
                updatedBy: 'bob@example.com',
                hlcTimestamp: '0001733097600000-0005-bob@example.com',
                method: 'UPI',
                note: 'Split rent',
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const HomeShell(),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(HomeShell)),
            );
            return container.read(ledgerProvider).expenses.length == 2;
          },
        );

        await tester.tap(find.text('Activity'));
        await tester.pumpAndSettle();

        expect(find.text('Train Pass'), findsOneWidget);
        expect(find.text('Bistro Dinner'), findsOneWidget);
        expect(find.text('Bob paid You'), findsOneWidget);

        // Settlements category chip.
        await tester.ensureVisible(
          find.widgetWithText(FilterChip, 'Settlements'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'Settlements'));
        await tester.pumpAndSettle();
        expect(find.text('Bob paid You'), findsOneWidget);
        expect(find.text('Train Pass'), findsNothing);
        expect(find.text('Bistro Dinner'), findsNothing);

        // Travel category chip.
        await tester.ensureVisible(find.widgetWithText(FilterChip, 'Travel'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'Travel'));
        await tester.pumpAndSettle();
        expect(find.text('Train Pass'), findsOneWidget);
        expect(find.text('Bob paid You'), findsNothing);
        expect(find.text('Bistro Dinner'), findsNothing);

        await tester.ensureVisible(find.widgetWithText(FilterChip, 'All'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, 'All'));
        await tester.pumpAndSettle();

        // Date chip: Last Month.
        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Last Month'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Last Month'));
        await tester.pumpAndSettle();
        expect(find.text('Bistro Dinner'), findsOneWidget);
        expect(find.text('Train Pass'), findsNothing);
        expect(find.text('Bob paid You'), findsNothing);

        await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'All'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
        await tester.pumpAndSettle();

        // Search by expense notes.
        await tester.enterText(_textFieldWithLabel('Search activity'), 'Bullet');
        await tester.pumpAndSettle();
        expect(find.text('Train Pass'), findsOneWidget);
        expect(find.text('Bistro Dinner'), findsNothing);
        expect(find.text('Bob paid You'), findsNothing);

        // Search by group name.
        await tester.enterText(
          _textFieldWithLabel('Search activity'),
          'City Rent',
        );
        await tester.pumpAndSettle();
        expect(find.text('Bistro Dinner'), findsOneWidget);
        expect(find.text('Bob paid You'), findsOneWidget);
        expect(find.text('Train Pass'), findsNothing);
      },
    );

    testWidgets(
      'SettingsScreen edits display name, updates default currency (pre-selected in Create Group), switches FairLedgerApp theme, and guards Sign Out when outbox is non-empty',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-settings',
          name: 'Weekend Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) async {
            await db.upsertGroupLww(group);
            await db.enqueueOutbox(
              SyncOperation(
                schemaVersion: 2,
                opId: 'op-pending-1',
                groupId: group.id,
                authorId: 'alice@example.com',
                hlcTimestamp: group.hlcTimestamp,
                type: SyncOpType.upsertGroup,
                payload: group.toJson(),
              ),
            );
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
            ],
            child: const FairLedgerApp(),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(HomeShell)),
            );
            return container.read(ledgerProvider).pendingOutboxCount == 1 &&
                container.read(settingsProvider).isLoaded;
          },
        );

        // Navigate to SettingsScreen via HomeShell AppBar gear icon.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('Privacy & Zero-Limit Promise'), findsOneWidget);

        // Edit display name.
        await tester.enterText(
          _textFieldWithLabel('Display Name'),
          'Alice Prime',
        );
        await tester.tap(find.text('Save Name'));

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(SettingsScreen)),
            );
            return container.read(settingsProvider).displayName == 'Alice Prime';
          },
        );

        final savedAlice = await harness.localDb.getUserById('alice@example.com');
        expect(savedAlice?.displayName, 'Alice Prime');

        // Change default currency to EUR.
        await tester.tap(find.text(r'USD ($)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('EUR (€)').last);
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SettingsScreen)),
        );
        expect(container.read(settingsProvider).defaultCurrency, 'EUR');

        // Switch FairLedgerApp theme to Dark then Light.
        await tester.tap(find.text('Dark'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark,
        );
        expect(
          Theme.of(tester.element(find.byType(SettingsScreen))).brightness,
          Brightness.dark,
        );

        await tester.tap(find.text('Light'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.light,
        );
        expect(
          Theme.of(tester.element(find.byType(SettingsScreen))).brightness,
          Brightness.light,
        );

        // Go back to HomeShell and verify Create Group pre-selects EUR.
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.tap(find.text('New Group'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('EUR'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Return to SettingsScreen and test Sign Out guard with pending outbox.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Sign Out'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();

        expect(find.text('Unsynced Changes'), findsOneWidget);
        expect(
          find.textContaining('1 unsynced local change(s)'),
          findsOneWidget,
        );

        // Cancel keeps user signed in.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(container.read(ledgerProvider).currentUser, isNotNull);

        // Confirm Sign Out signs the user out.
        await tester.tap(find.text('Sign Out'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Sign Out'));

        await _settleFfi(
          tester,
          until: () => container.read(ledgerProvider).currentUser == null,
        );
        expect(container.read(ledgerProvider).currentUser, isNull);
      },
    );
  });

  group('Sprint 3 Pro Part 1 regression: Multi-currency FX, Receipts, OCR & Viewer', () {
    final valid1x1JpegBytes = Uint8List.fromList(const [
      255, 216, 255, 224, 0, 16, 74, 70, 73, 70, 0, 1, 1, 1, 0, 96, 0, 96, 0,
      0, 255, 219, 0, 67, 0, 8, 6, 6, 7, 6, 5, 8, 7, 7, 7, 9, 9, 8, 10, 12, 20,
      13, 12, 11, 11, 12, 25, 18, 19, 15, 20, 29, 26, 31, 30, 29, 26, 28, 28,
      32, 36, 46, 39, 32, 34, 44, 35, 28, 28, 40, 55, 41, 44, 48, 49, 52, 52,
      52, 31, 39, 57, 61, 56, 50, 60, 46, 51, 52, 50, 255, 219, 0, 67, 1, 9, 9,
      9, 12, 11, 12, 24, 13, 13, 24, 50, 33, 28, 33, 50, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50,
      50, 50, 50, 50, 50, 50, 50, 255, 192, 0, 17, 8, 0, 1, 0, 1, 3, 1, 34, 0,
      2, 17, 1, 3, 17, 1, 255, 196, 0, 31, 0, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0,
      0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 255, 196, 0, 181,
      16, 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125, 1, 2, 3, 0, 4, 17,
      5, 18, 33, 49, 65, 6, 19, 81, 97, 7, 34, 113, 20, 50, 129, 145, 161, 8,
      35, 66, 177, 193, 21, 82, 209, 240, 36, 51, 98, 114, 130, 9, 10, 22, 23,
      24, 25, 26, 37, 38, 39, 40, 41, 42, 52, 53, 54, 55, 56, 57, 58, 67, 68,
      69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102,
      103, 104, 105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 131, 132, 133,
      134, 135, 136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162,
      163, 164, 165, 166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184,
      185, 186, 194, 195, 196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213,
      214, 215, 216, 217, 218, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234,
      241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 255, 196, 0, 31, 1, 0,
      3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,
      10, 11, 255, 196, 0, 181, 17, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2,
      119, 0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, 7, 97, 113, 19, 34, 50,
      129, 8, 20, 66, 145, 161, 177, 193, 9, 35, 51, 82, 240, 21, 98, 114, 209,
      10, 22, 36, 52, 225, 37, 241, 23, 24, 25, 26, 38, 39, 40, 41, 42, 53, 54,
      55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88,
      89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, 119,
      120, 121, 122, 130, 131, 132, 133, 134, 135, 136, 137, 138, 146, 147, 148,
      149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167, 168, 169, 170,
      178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197, 198, 199,
      200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 226, 227, 228,
      229, 230, 231, 232, 233, 234, 242, 243, 244, 245, 246, 247, 248, 249, 250,
      255, 218, 0, 12, 3, 1, 0, 2, 17, 3, 17, 0, 63, 0, 247, 250, 40, 162, 128,
      63, 255, 217,
    ]);

    testWidgets(
      'Multi-currency & FX snapshot in AddExpenseSheet, GroupDetailScreen toggle, and ExpenseDetailSheet',
      (tester) async {
        setLargeViewport(tester);

        const group = ExpenseGroup(
          id: 'g-s3-fx',
          name: 'Rome Trip',
          category: GroupCategory.trip,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) => db.upsertGroupLww(group),
        );

        final fxService = FxRateService(
          localDb: harness.localDb,
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'amount': 1.0,
                'base': 'EUR',
                'date': '2026-12-04',
                'rates': {'USD': 1.085},
              }),
              200,
            ),
          ),
          nowProvider: () => DateTime.utc(2026, 12, 4, 12),
        );
        addTearDown(fxService.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
              fxRateServiceProvider.overrideWithValue(fxService),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: const GroupDetailScreen(group: group),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.byType(GroupDetailScreen)),
            );
            return container.read(ledgerProvider).groups.length == 1;
          },
        );

        await tester.tap(find.text('Add Expense'));
        await tester.pumpAndSettle();

        await tester.enterText(
          _textFieldWithLabel('Description'),
          'Rome Dinner',
        );
        await tester.enterText(
          _textFieldWithLabel('Amount (USD)'),
          '20.00',
        );
        await tester.pumpAndSettle();

        // Switch currency from USD to EUR -> loads ECB FX snapshot.
        await tester.tap(find.text('USD').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('EUR').last);

        await _settleFfi(
          tester,
          until: () =>
              find.text('1 EUR = 1.085 USD (2026-12-04)').evaluate().isNotEmpty,
        );

        expect(
          find.text('Exchange Rate Snapshot (Free • ECB)'),
          findsOneWidget,
        );
        expect(find.text(r'Converted summary: $21.70'), findsOneWidget);

        // Override rate manually via "Edit rate".
        await tester.tap(find.text('Edit rate'));
        await tester.pumpAndSettle();
        await tester.enterText(
          _textFieldWithLabel('Custom rate (1 EUR in USD)'),
          '1.25',
        );
        await tester.pumpAndSettle();
        expect(find.text(r'Converted summary: $25.00'), findsOneWidget);

        await tester.ensureVisible(find.text('Save Expense'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Expense'));

        await _settleFfi(
          tester,
          until: () async {
            final list = await harness.localDb.getExpenses(groupId: group.id);
            return list.length == 1;
          },
        );

        final saved = (await harness.localDb.getExpenses(groupId: group.id)).single;
        expect(saved.currency, 'EUR');
        expect(saved.amountMinor, 2000);
        expect(saved.fxBaseCurrency, 'EUR');
        expect(saved.fxQuoteCurrency, 'USD');
        expect(saved.fxRateMicros, 1250000);

        // GroupDetailScreen renders native EUR balance by default.
        expect(find.text('Bob → You'), findsOneWidget);
        expect(find.text('Settle €10.00'), findsOneWidget);
        expect(find.text('€20.00'), findsOneWidget);

        // Toggling "Convert to USD" converts using the locked 1.25 snapshot.
        await tester.tap(find.widgetWithText(FilterChip, 'Convert to USD'));
        await tester.pumpAndSettle();
        expect(find.text(r'Settle $12.50'), findsOneWidget);
        expect(find.text('Settle €10.00'), findsNothing);

        // Opening ExpenseDetailSheet displays locked FX snapshot info.
        await tester.tap(find.text('Rome Dinner'));
        await tester.pumpAndSettle();
        expect(find.text(r'Converted: $25.00'), findsOneWidget);
        expect(find.textContaining('1 EUR = 1.25 USD'), findsOneWidget);
      },
    );

    testWidgets(
      'Scan Receipt (On-Device) -> OcrReviewSheet Cancel/Apply, GroupDetailScreen badge, ExpenseDetailSheet & ReceiptViewerScreen',
      (tester) async {
        setLargeViewport(tester);

        final tempDir =
            Directory.systemTemp.createTempSync('fairledger_widget_rcpt_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final sourceFile = File(p.join(tempDir.path, 'cafe_receipt.jpg'));
        await tester.runAsync(
          () => sourceFile.writeAsBytes(valid1x1JpegBytes, flush: true),
        );

        final receiptService = ReceiptService(
          cacheDirectory: Directory(p.join(tempDir.path, 'cache')),
          compressor: (
            _, {
            required minWidth,
            required minHeight,
            required quality,
            required autoCorrectionAngle,
          }) async =>
              valid1x1JpegBytes,
        );

        final ocrService = ReceiptOcrService(
          textExtractor: (_) async => '''
SUNRISE CAFE
2026-12-03
Latte \$5.40
Avocado Toast \$12.00
Tax \$1.00
GRAND TOTAL \$18.40
VISA ****4321 \$18.40
''',
        );
        addTearDown(ocrService.dispose);

        const group = ExpenseGroup(
          id: 'g-s3-rcpt',
          name: 'Brunch Club',
          category: GroupCategory.friends,
          defaultCurrency: 'USD',
          memberIds: ['alice@example.com', 'bob@example.com'],
          createdAtMillis: 1000,
          hlcTimestamp: '0001733097600000-0001-alice@example.com',
        );

        final harness = await createHarness(
          tester,
          seed: (db) => db.upsertGroupLww(group),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(harness.localDb),
              syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
              receiptServiceProvider.overrideWithValue(receiptService),
              receiptOcrServiceProvider.overrideWithValue(ocrService),
            ],
            child: MaterialApp(
              theme: FairLedgerTheme.light(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ElevatedButton(
                          onPressed: () {
                            showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              builder: (_) => AddExpenseSheet(
                                group: group,
                                pickImagePath: (_) async => sourceFile.path,
                              ),
                            );
                          },
                          child: const Text('Open Add Sheet'),
                        ),
                        ElevatedButton(
                          onPressed: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    const GroupDetailScreen(group: group),
                              ),
                            );
                          },
                          child: const Text('Open Group'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await _settleFfi(
          tester,
          until: () {
            final container = ProviderScope.containerOf(
              tester.element(find.text('Open Add Sheet')),
            );
            return container.read(ledgerProvider).groups.length == 1;
          },
        );

        await tester.tap(find.text('Open Add Sheet'));
        await tester.pumpAndSettle();

        await tester.enterText(
          _textFieldWithLabel('Description'),
          'Existing Title',
        );
        await tester.enterText(_textFieldWithLabel('Amount (USD)'), '9.99');
        await tester.pumpAndSettle();

        // Scan Receipt (On-Device) -> Photo Library -> OcrReviewSheet Cancel preserves fields.
        await tester.ensureVisible(find.text('Scan Receipt (On-Device)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan Receipt (On-Device)'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Photo Library'));
        await settleWithIo(
          tester,
          until: () => find.byType(OcrReviewSheet).evaluate().isNotEmpty,
        );

        expect(find.text('Review Scanned Receipt'), findsOneWidget);
        expect(find.text('No data leaves your phone for OCR.'), findsOneWidget);
        expect(find.text('SUNRISE CAFE'), findsOneWidget);
        expect(find.text('18.40'), findsOneWidget);

        await tester.ensureVisible(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(find.text('Existing Title'), findsOneWidget);
        expect(find.text('9.99'), findsOneWidget);
        expect(find.text('Receipt Attached'), findsOneWidget);

        // Re-scan attached receipt and tap "Apply to Expense".
        await tester.ensureVisible(find.text('Scan Receipt (On-Device)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan Receipt (On-Device)'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Scan Attached Receipt'));
        await settleWithIo(
          tester,
          until: () => find.byType(OcrReviewSheet).evaluate().isNotEmpty,
        );

        await tester.ensureVisible(find.text('Apply to Expense'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apply to Expense'));
        await tester.pumpAndSettle();

        expect(find.text('SUNRISE CAFE'), findsOneWidget);
        expect(find.text('18.40'), findsOneWidget);
        expect(find.text('Receipt Attached'), findsOneWidget);

        await tester.ensureVisible(find.text('Save Expense'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Expense'));

        await settleWithIo(
          tester,
          until: () async {
            final list = await harness.localDb.getExpenses(groupId: group.id);
            return list.length == 1;
          },
        );

        final saved = (await harness.localDb.getExpenses(groupId: group.id)).single;
        expect(saved.title, 'SUNRISE CAFE');
        expect(saved.amountMinor, 1840);
        expect(saved.receiptLocalId, isNotNull);
        expect(saved.receiptDriveFileId, isNull);
        expect(
          (await harness.localDb.getPendingReceiptUploads(groupId: group.id))
              .length,
          1,
        );

        // Navigate to GroupDetailScreen -> verify receipt icon, ExpenseDetailSheet & ReceiptViewerScreen.
        await tester.tap(find.text('Open Group'));
        await tester.pumpAndSettle();

        expect(find.text('SUNRISE CAFE'), findsOneWidget);
        expect(find.byIcon(Icons.receipt_long), findsOneWidget);

        await tester.tap(find.text('SUNRISE CAFE'));
        await settleWithIo(tester);

        expect(
          find.text('Pending upload — will sync when online'),
          findsOneWidget,
        );
        expect(find.text('View'), findsOneWidget);

        await tester.ensureVisible(find.text('View'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('View'));
        await settleWithIo(
          tester,
          until: () =>
              find.byType(ReceiptViewerScreen).evaluate().isNotEmpty &&
              find.byType(InteractiveViewer).evaluate().isNotEmpty &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty,
        );

        expect(
          find.text('Pinch to zoom • Pending Drive upload'),
          findsOneWidget,
        );
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);

        // Return to GroupDetailScreen, sync receipt to Drive, clear local cache, and verify Drive download path.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(GroupDetailScreen)),
        );
        await tester.runAsync(
          () => container.read(ledgerProvider.notifier).syncNow(),
        );
        await settleWithIo(
          tester,
          until: () =>
              container
                  .read(ledgerProvider)
                  .expenses
                  .single
                  .receiptDriveFileId !=
              null,
        );

        await tester.runAsync(
          () => receiptService.deleteCachedReceipt(saved.receiptLocalId!),
        );

        await tester.tap(find.text('SUNRISE CAFE'));
        await settleWithIo(tester);

        expect(find.text('Stored in your Drive'), findsOneWidget);
        await tester.ensureVisible(find.text('View'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('View'));
        await settleWithIo(
          tester,
          until: () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byType(InteractiveViewer).evaluate().isNotEmpty &&
              find.byType(ReceiptViewerScreen).evaluate().isNotEmpty &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty,
        );

        expect(
          find.text('Pinch to zoom • Stored in your Drive'),
          findsOneWidget,
        );
        expect(find.byType(Image), findsOneWidget);
      },
    );
  });

  group(
    'Sprint 4 Pro Part 2 regression: Itemized Splits, Recurring, Analytics & Export/Restore',
    () {
      testWidgets(
        'ItemizedSplitSheet validation, calculation & AddExpenseSheet persistence (FEAT-P2-04)',
        (tester) async {
          setLargeViewport(tester);

          const group = ExpenseGroup(
            id: 'g-s4-itemized',
            name: 'Dinner Club',
            category: GroupCategory.friends,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) => db.upsertGroupLww(group),
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const GroupDetailScreen(group: group),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(GroupDetailScreen)),
              );
              return container.read(ledgerProvider).groups.length == 1;
            },
          );

          await tester.tap(find.text('Add Expense'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('Itemize Receipt'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Itemize Receipt'));
          await tester.pumpAndSettle();

          expect(find.byType(ItemizedSplitSheet), findsOneWidget);

          // Enter Item A ($20.00) without assignees -> verify unassigned error and apply guard.
          await tester.enterText(_textFieldWithLabel('Item #1'), 'Item A');
          await tester.enterText(_textFieldWithLabel('Price (USD)'), '20.00');
          await tester.pumpAndSettle();

          expect(
            find.text("Assign 'Item A' to at least one person"),
            findsAtLeastNWidgets(1),
          );

          await tester.ensureVisible(find.text('Apply Itemized Split'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Apply Itemized Split'));
          await tester.pumpAndSettle();
          expect(find.byType(ItemizedSplitSheet), findsOneWidget);

          // Assign Item A to Alice (You).
          final item1Card = find
              .descendant(
                of: find.byType(ItemizedSplitSheet),
                matching: find.byType(Card),
              )
              .at(0);
          final item1YouChip = find.descendant(
            of: item1Card,
            matching: find.widgetWithText(FilterChip, 'You'),
          );
          await tester.ensureVisible(item1YouChip);
          await tester.pumpAndSettle();
          await tester.tap(item1YouChip);
          await tester.pumpAndSettle();

          // Add Item B ($10.00) and assign to Bob.
          await tester.ensureVisible(find.text('Add Item'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add Item'));
          await tester.pumpAndSettle();

          final item2Card = find
              .descendant(
                of: find.byType(ItemizedSplitSheet),
                matching: find.byType(Card),
              )
              .at(1);
          await tester.ensureVisible(_textFieldWithLabel('Item #2'));
          await tester.pumpAndSettle();
          await tester.enterText(_textFieldWithLabel('Item #2'), 'Item B');
          await tester.enterText(
            find.descendant(
              of: item2Card,
              matching: _textFieldWithLabel('Price (USD)'),
            ),
            '10.00',
          );
          await tester.pumpAndSettle();

          final item2BobChip = find.descendant(
            of: item2Card,
            matching: find.widgetWithText(FilterChip, 'Bob'),
          );
          await tester.ensureVisible(item2BobChip);
          await tester.pumpAndSettle();
          await tester.tap(item2BobChip);
          await tester.pumpAndSettle();

          // Enter Tax $3.00 and Tip $6.00 -> verify $39.00 total.
          await tester.ensureVisible(_textFieldWithLabel('Tax (USD)'));
          await tester.pumpAndSettle();
          await tester.enterText(_textFieldWithLabel('Tax (USD)'), '3.00');
          await tester.enterText(_textFieldWithLabel('Tip (USD)'), '6.00');
          await tester.pumpAndSettle();

          expect(find.text(r'$39.00'), findsOneWidget);

          await tester.ensureVisible(find.text('Apply Itemized Split'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Apply Itemized Split'));
          await tester.pumpAndSettle();

          expect(
            find.text('Itemized Receipt Applied (2 items)'),
            findsOneWidget,
          );
          expect(find.text('39.00'), findsOneWidget);

          await tester.ensureVisible(_textFieldWithLabel('Description'));
          await tester.pumpAndSettle();
          await tester.enterText(
            _textFieldWithLabel('Description'),
            'Team Brunch',
          );
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('Save Expense'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save Expense'));

          await _settleFfi(
            tester,
            until: () async {
              final list = await harness.localDb.getExpenses(groupId: group.id);
              return list.length == 1;
            },
          );

          final saved =
              (await harness.localDb.getExpenses(groupId: group.id)).single;
          final splitsByUser = {
            for (final s in saved.splits) s.userId: s.owedMinor,
          };
          expect(saved.title, 'Team Brunch');
          expect(saved.amountMinor, 3900);
          expect(splitsByUser['alice@example.com'], 2600);
          expect(splitsByUser['bob@example.com'], 1300);
          expect(saved.itemizedPayload, isNotNull);
          expect(saved.itemizedPayload!.items.length, 2);
          expect(saved.itemizedPayload!.taxMinor, 300);
          expect(saved.itemizedPayload!.tipMinor, 600);
        },
      );

      testWidgets(
        'AddExpenseSheet Repeat=Monthly & RecurringRulesSheet Pause/Resume/Delete (FEAT-P2-05)',
        (tester) async {
          setLargeViewport(tester);

          const group = ExpenseGroup(
            id: 'g-s4-recur',
            name: 'House Bills',
            category: GroupCategory.home,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) => db.upsertGroupLww(group),
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const GroupDetailScreen(group: group),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(GroupDetailScreen)),
              );
              return container.read(ledgerProvider).groups.length == 1;
            },
          );

          await tester.tap(find.text('Add Expense'));
          await tester.pumpAndSettle();

          await tester.enterText(
            _textFieldWithLabel('Description'),
            'Internet Bill',
          );
          await tester.enterText(_textFieldWithLabel('Amount (USD)'), '60.00');
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('Never'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Never'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Monthly').last);
          await tester.pumpAndSettle();

          expect(find.textContaining('Repeats Monthly'), findsOneWidget);

          await tester.ensureVisible(find.text('Save Expense'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save Expense'));

          await _settleFfi(
            tester,
            until: () async {
              final exps = await harness.localDb.getExpenses(groupId: group.id);
              final rules =
                  await harness.localDb.getRecurringRules(groupId: group.id);
              return exps.length == 1 && rules.length == 1;
            },
          );

          final savedExpense =
              (await harness.localDb.getExpenses(groupId: group.id)).single;
          final savedRule =
              (await harness.localDb.getRecurringRules(groupId: group.id))
                  .single;
          expect(savedRule.frequency, RecurrenceFrequency.monthly);
          expect(savedRule.template.title, 'Internet Bill');
          expect(savedRule.template.amountMinor, 6000);
          expect(savedExpense.recurringRuleId, savedRule.id);

          // GroupDetailScreen shows "Recurring (1)" chip -> open RecurringRulesSheet.
          expect(find.text('Recurring (1)'), findsOneWidget);
          await tester.ensureVisible(find.text('Recurring (1)'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Recurring (1)'));
          await tester.pumpAndSettle();

          expect(find.byType(RecurringRulesSheet), findsOneWidget);
          expect(find.text('Internet Bill'), findsAtLeastNWidgets(1));

          // Pause -> Resume -> Delete.
          await tester.ensureVisible(find.text('Pause'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Pause'));
          await _settleFfi(
            tester,
            until: () async {
              final rules =
                  await harness.localDb.getRecurringRules(groupId: group.id);
              return rules.length == 1 && rules.single.isPaused;
            },
          );

          expect(find.text('Paused'), findsOneWidget);
          expect(find.text('Resume'), findsOneWidget);

          await tester.ensureVisible(find.text('Resume'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Resume'));
          await _settleFfi(
            tester,
            until: () async {
              final rules =
                  await harness.localDb.getRecurringRules(groupId: group.id);
              return rules.length == 1 && !rules.single.isPaused;
            },
          );

          expect(find.text('Paused'), findsNothing);
          expect(find.text('Pause'), findsOneWidget);

          await tester.ensureVisible(find.text('Delete'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Delete'));
          await tester.pumpAndSettle();

          expect(find.text('Delete Recurring Schedule?'), findsOneWidget);
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Delete'),
            ),
          );

          await _settleFfi(
            tester,
            until: () async {
              final rules =
                  await harness.localDb.getRecurringRules(groupId: group.id);
              return rules.isEmpty;
            },
          );

          final rulesWithDeleted = await harness.localDb.getRecurringRules(
            groupId: group.id,
            includeDeleted: true,
          );
          expect(rulesWithDeleted.single.isDeleted, isTrue);
          expect(
            find.text('No recurring schedules in this group.'),
            findsOneWidget,
          );

          await tester.tap(
            find.descendant(
              of: find.byType(RecurringRulesSheet),
              matching: find.byTooltip('Close'),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Recurring (1)'), findsNothing);
          expect(find.text('Internet Bill'), findsOneWidget);
          final remainingExpenses =
              await harness.localDb.getExpenses(groupId: group.id);
          expect(remainingExpenses.length, 1);
          expect(remainingExpenses.single.isDeleted, isFalse);
        },
      );

      test(
        'AnalyticsSummary.compute excludes deleted expenses and settlements while matching category totals',
        () {
          final refNow = DateTime(2026, 12, 4, 12);
          final thisMonthMillis = DateTime(2026, 12, 2, 12).millisecondsSinceEpoch;
          final expenses = <Expense>[
            Expense(
              id: 'e-ana-1',
              groupId: 'g1',
              title: 'Lunch',
              amountMinor: 3000,
              currency: 'USD',
              category: 'Food & Drink',
              expenseDateMillis: thisMonthMillis,
              splitMode: SplitMode.equal,
              payers: const [
                ExpensePayer(userId: 'alice@example.com', paidMinor: 3000),
              ],
              splits: const [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 1500),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 1500),
              ],
              updatedBy: 'alice@example.com',
              hlcTimestamp: '0001733097600000-0001-alice@example.com',
            ),
            Expense(
              id: 'e-ana-2',
              groupId: 'g1',
              title: 'Coffee',
              amountMinor: 1000,
              currency: 'USD',
              category: 'Food & Drink',
              expenseDateMillis: thisMonthMillis,
              splitMode: SplitMode.equal,
              payers: const [
                ExpensePayer(userId: 'bob@example.com', paidMinor: 1000),
              ],
              splits: const [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 500),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 500),
              ],
              updatedBy: 'bob@example.com',
              hlcTimestamp: '0001733097600000-0002-bob@example.com',
            ),
            Expense(
              id: 'e-ana-3',
              groupId: 'g1',
              title: 'Train',
              amountMinor: 6000,
              currency: 'USD',
              category: 'Travel',
              expenseDateMillis: thisMonthMillis,
              splitMode: SplitMode.equal,
              payers: const [
                ExpensePayer(userId: 'alice@example.com', paidMinor: 6000),
              ],
              splits: const [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 3000),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 3000),
              ],
              updatedBy: 'alice@example.com',
              hlcTimestamp: '0001733097600000-0003-alice@example.com',
            ),
            Expense(
              id: 'e-ana-del',
              groupId: 'g1',
              title: 'Deleted Hotel',
              amountMinor: 50000,
              currency: 'USD',
              category: 'Lodging',
              expenseDateMillis: thisMonthMillis,
              splitMode: SplitMode.equal,
              payers: const [
                ExpensePayer(userId: 'bob@example.com', paidMinor: 50000),
              ],
              splits: const [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 25000),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 25000),
              ],
              updatedBy: 'bob@example.com',
              hlcTimestamp: '0001733097600000-0004-bob@example.com',
              isDeleted: true,
            ),
            Expense(
              id: 'e-ana-other',
              groupId: 'g2',
              title: 'Other Group Utility',
              amountMinor: 9000,
              currency: 'USD',
              category: 'Utilities',
              expenseDateMillis: thisMonthMillis,
              splitMode: SplitMode.equal,
              payers: const [
                ExpensePayer(userId: 'alice@example.com', paidMinor: 9000),
              ],
              splits: const [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 4500),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 4500),
              ],
              updatedBy: 'alice@example.com',
              hlcTimestamp: '0001733097600000-0005-alice@example.com',
            ),
          ];

          // Settlement transfers are separate domain records never included in
          // AnalyticsSummary.compute spending totals.
          const ignoredSettlement = Settlement(
            id: 's-ana-1',
            groupId: 'g1',
            fromUserId: 'bob@example.com',
            toUserId: 'alice@example.com',
            amountMinor: 4000,
            currency: 'USD',
            settledAtMillis: 1733097600000,
            updatedBy: 'bob@example.com',
            hlcTimestamp: '0001733097600000-0006-bob@example.com',
          );
          expect(ignoredSettlement.amountMinor, 4000);

          final summary = AnalyticsSummary.compute(
            expenses: expenses,
            activeUserId: 'alice@example.com',
            groupId: 'g1',
            targetCurrency: 'USD',
            dateRange: AnalyticsDateRange.thisMonth,
            now: refNow,
          );

          expect(summary.totalSpendMinor, 10000);
          expect(summary.activeUserShareMinor, 5000);
          expect(summary.expenseCount, 3);
          expect(summary.categories.length, 2);
          expect(summary.categories[0].category, 'Travel');
          expect(summary.categories[0].amountMinor, 6000);
          expect(summary.categories[0].shareFraction, closeTo(0.6, 1e-9));
          expect(summary.categories[1].category, 'Food & Drink');
          expect(summary.categories[1].amountMinor, 4000);
          expect(summary.categories[1].shareFraction, closeTo(0.4, 1e-9));
          expect(summary.memberSummaries.length, 2);
          expect(summary.memberSummaries[0].userId, 'alice@example.com');
          expect(summary.memberSummaries[0].paidMinor, 9000);
          expect(summary.memberSummaries[0].owedMinor, 5000);
          expect(summary.memberSummaries[1].userId, 'bob@example.com');
          expect(summary.memberSummaries[1].paidMinor, 1000);
          expect(summary.memberSummaries[1].owedMinor, 5000);
        },
      );

      testWidgets(
        'AnalyticsScreen renders Light/Dark themes, category legend & range chips, and empty state (FEAT-P2-06)',
        (tester) async {
          setLargeViewport(tester);

          final now = DateTime.now();
          final thisMonthMillis =
              DateTime(now.year, now.month, 1, 12).millisecondsSinceEpoch;
          final fourMonthsAgoMillis =
              DateTime(now.year, now.month - 4, 15, 12).millisecondsSinceEpoch;

          const seededGroup = ExpenseGroup(
            id: 'g-s4-ana',
            name: 'Analytics Trip',
            category: GroupCategory.trip,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 2000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );
          const emptyGroup = ExpenseGroup(
            id: 'g-s4-ana-empty',
            name: 'Empty Group',
            category: GroupCategory.other,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0002-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) async {
              await db.upsertGroupLww(seededGroup);
              await db.upsertGroupLww(emptyGroup);
              await db.upsertExpenseLww(
                Expense(
                  id: 'e-s4-ana-1',
                  groupId: seededGroup.id,
                  title: 'Bistro',
                  amountMinor: 4000,
                  currency: 'USD',
                  category: 'Food & Drink',
                  expenseDateMillis: thisMonthMillis,
                  splitMode: SplitMode.equal,
                  payers: const [
                    ExpensePayer(userId: 'alice@example.com', paidMinor: 4000),
                  ],
                  splits: const [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 2000),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 2000),
                  ],
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0003-alice@example.com',
                ),
              );
              await db.upsertExpenseLww(
                Expense(
                  id: 'e-s4-ana-2',
                  groupId: seededGroup.id,
                  title: 'Flights',
                  amountMinor: 6000,
                  currency: 'USD',
                  category: 'Travel',
                  expenseDateMillis: fourMonthsAgoMillis,
                  splitMode: SplitMode.equal,
                  payers: const [
                    ExpensePayer(userId: 'bob@example.com', paidMinor: 6000),
                  ],
                  splits: const [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 3000),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 3000),
                  ],
                  updatedBy: 'bob@example.com',
                  hlcTimestamp: '0001733097600000-0004-bob@example.com',
                ),
              );
              await db.upsertExpenseLww(
                Expense(
                  id: 'e-s4-ana-del',
                  groupId: seededGroup.id,
                  title: 'Deleted Show',
                  amountMinor: 9900,
                  currency: 'USD',
                  category: 'Entertainment',
                  expenseDateMillis: thisMonthMillis,
                  splitMode: SplitMode.equal,
                  payers: const [
                    ExpensePayer(userId: 'alice@example.com', paidMinor: 9900),
                  ],
                  splits: const [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 4950),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 4950),
                  ],
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0005-alice@example.com',
                  isDeleted: true,
                ),
              );
              await db.upsertSettlementLww(
                Settlement(
                  id: 's-s4-ana-1',
                  groupId: seededGroup.id,
                  fromUserId: 'alice@example.com',
                  toUserId: 'bob@example.com',
                  amountMinor: 1000,
                  currency: 'USD',
                  settledAtMillis: thisMonthMillis,
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0006-alice@example.com',
                ),
              );
            },
          );

          final themeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.light);
          addTearDown(themeModeNotifier.dispose);

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
              ],
              child: ValueListenableBuilder<ThemeMode>(
                valueListenable: themeModeNotifier,
                builder: (_, mode, __) => MaterialApp(
                  theme: FairLedgerTheme.light(),
                  darkTheme: FairLedgerTheme.dark(),
                  themeMode: mode,
                  home: Builder(
                    builder: (context) => Scaffold(
                      body: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ElevatedButton(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const AnalyticsScreen(
                                      group: seededGroup,
                                    ),
                                  ),
                                );
                              },
                              child: const Text('Open Seeded Analytics'),
                            ),
                            ElevatedButton(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const AnalyticsScreen(
                                      group: emptyGroup,
                                    ),
                                  ),
                                );
                              },
                              child: const Text('Open Empty Analytics'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.text('Open Seeded Analytics')),
              );
              return container.read(ledgerProvider).groups.length == 2;
            },
          );

          // Open seeded group AnalyticsScreen in Light theme.
          await tester.tap(find.text('Open Seeded Analytics'));
          await tester.pumpAndSettle();

          expect(find.text('Analytics Trip Analytics'), findsOneWidget);
          expect(find.byType(PieChart), findsOneWidget);
          expect(find.byType(BarChart), findsOneWidget);
          expect(find.text(r'$100.00'), findsOneWidget);
          expect(find.text(r'$50.00'), findsOneWidget);
          expect(
            Theme.of(tester.element(find.byType(AnalyticsScreen))).brightness,
            Brightness.light,
          );

          // Tap category legend item -> displays exact amount & percentage share.
          final travelLegend = find.descendant(
            of: find.byType(InkWell),
            matching: find.text('Travel'),
          );
          await tester.ensureVisible(travelLegend);
          await tester.pumpAndSettle();
          await tester.tap(travelLegend);
          await tester.pumpAndSettle();
          expect(find.text(r'$60.00 (60.0%)'), findsOneWidget);

          // Switch to Dark theme and verify charts render cleanly.
          themeModeNotifier.value = ThemeMode.dark;
          await tester.pumpAndSettle();
          expect(
            Theme.of(tester.element(find.byType(AnalyticsScreen))).brightness,
            Brightness.dark,
          );
          expect(find.byType(PieChart), findsOneWidget);
          expect(find.byType(BarChart), findsOneWidget);

          // Switch back to Light and tap "This Month" range chip.
          themeModeNotifier.value = ThemeMode.light;
          await tester.pumpAndSettle();

          final thisMonthChip = find.widgetWithText(ChoiceChip, 'This Month');
          await tester.ensureVisible(thisMonthChip);
          await tester.pumpAndSettle();
          await tester.tap(thisMonthChip);
          await tester.pumpAndSettle();

          expect(find.text(r'$40.00'), findsAtLeastNWidgets(1));
          expect(find.text('Travel'), findsNothing);

          // Navigate to empty group AnalyticsScreen and verify empty state.
          await tester.pageBack();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Open Empty Analytics'));
          await tester.pumpAndSettle();

          expect(
            find.text('No spending data matches the selected filter.'),
            findsOneWidget,
          );
          expect(find.byType(PieChart), findsNothing);
          expect(find.byType(BarChart), findsNothing);
        },
      );

      testWidgets(
        'GroupDetailScreen Export menu shares formula-safe CSV and PDF bytes (FEAT-P2-07)',
        (tester) async {
          setLargeViewport(tester);

          final tempDir =
              Directory.systemTemp.createTempSync('fairledger_widget_exp_');
          addTearDown(() {
            if (tempDir.existsSync()) {
              tempDir.deleteSync(recursive: true);
            }
          });

          final sharedCalls =
              <({String filename, Uint8List bytes, String mimeType})>[];

          const group = ExpenseGroup(
            id: 'g-s4-export',
            name: 'Alpine Export',
            category: GroupCategory.trip,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) async {
              await db.upsertGroupLww(group);
              await db.upsertExpenseLww(
                const Expense(
                  id: 'e-s4-exp-1',
                  groupId: 'g-s4-export',
                  title: '=SUM(A1:A2)',
                  amountMinor: 2500,
                  currency: 'USD',
                  category: 'Food & Drink',
                  expenseDateMillis: 1733097600000,
                  splitMode: SplitMode.equal,
                  payers: [
                    ExpensePayer(userId: 'alice@example.com', paidMinor: 2500),
                  ],
                  splits: [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 1250),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 1250),
                  ],
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0002-alice@example.com',
                ),
              );
            },
          );

          final exportService = ExportService(
            localDb: harness.localDb,
            exportDirectoryProvider: () async => tempDir,
            fileSharer: (filePath, mimeType, {subject, text}) async {
              final bytes = await File(filePath).readAsBytes();
              sharedCalls.add((
                filename: p.basename(filePath),
                bytes: bytes,
                mimeType: mimeType,
              ));
            },
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
                exportServiceProvider.overrideWithValue(exportService),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const GroupDetailScreen(group: group),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(GroupDetailScreen)),
              );
              return container.read(ledgerProvider).expenses.length == 1;
            },
          );

          // Export Group CSV.
          await tester.tap(find.byTooltip('Export'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Export Group CSV'));
          await settleWithIo(
            tester,
            until: () => sharedCalls.length == 1,
          );

          final csvCall = sharedCalls[0];
          expect(csvCall.filename.endsWith('.csv'), isTrue);
          expect(csvCall.mimeType, 'text/csv');
          final csvText = utf8.decode(csvCall.bytes);
          expect(csvText, contains('Date,Group,Title,Category'));
          expect(csvText, contains("'=SUM(A1:A2)"));

          // Export Group PDF.
          await tester.tap(find.byTooltip('Export'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Export Group PDF'));
          await settleWithIo(
            tester,
            until: () => sharedCalls.length == 2,
          );

          final pdfCall = sharedCalls[1];
          expect(pdfCall.filename.endsWith('.pdf'), isTrue);
          expect(pdfCall.mimeType, 'application/pdf');
          expect(pdfCall.bytes.length, greaterThan(100));
          expect(ascii.decode(pdfCall.bytes.take(5).toList()), '%PDF-');
        },
      );

      testWidgets(
        'SettingsScreen Export & Backup exports CSV/JSON, previews backup counts, and restores into UI (FEAT-P2-07)',
        (tester) async {
          setLargeViewport(tester);

          final tempDir =
              Directory.systemTemp.createTempSync('fairledger_widget_bak_');
          addTearDown(() {
            if (tempDir.existsSync()) {
              tempDir.deleteSync(recursive: true);
            }
          });

          final sharedCalls =
              <({String filename, Uint8List bytes, String mimeType})>[];

          const initialGroup = ExpenseGroup(
            id: 'g-s4-init',
            name: 'Initial Group',
            category: GroupCategory.other,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          const restoredGroup = ExpenseGroup(
            id: 'g-s4-restored',
            name: 'Restored Ski Trip',
            category: GroupCategory.trip,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 2000,
            hlcTimestamp: '0001733097600000-0010-alice@example.com',
          );
          const restoredExpense = Expense(
            id: 'e-s4-restored',
            groupId: 'g-s4-restored',
            title: 'Ski Pass',
            amountMinor: 4500,
            currency: 'USD',
            category: 'Travel',
            expenseDateMillis: 1733097600000,
            splitMode: SplitMode.equal,
            payers: [
              ExpensePayer(userId: 'alice@example.com', paidMinor: 4500),
            ],
            splits: [
              ExpenseSplit(userId: 'alice@example.com', owedMinor: 2250),
              ExpenseSplit(userId: 'bob@example.com', owedMinor: 2250),
            ],
            updatedBy: 'alice@example.com',
            hlcTimestamp: '0001733097600000-0011-alice@example.com',
          );
          const restoredSettlement = Settlement(
            id: 's-s4-restored',
            groupId: 'g-s4-restored',
            fromUserId: 'bob@example.com',
            toUserId: 'alice@example.com',
            amountMinor: 1000,
            currency: 'USD',
            settledAtMillis: 1733097601000,
            updatedBy: 'bob@example.com',
            hlcTimestamp: '0001733097600000-0012-bob@example.com',
          );
          const restoredRule = RecurringRule(
            id: 'r-s4-restored',
            groupId: 'g-s4-restored',
            ownerUserId: 'alice@example.com',
            frequency: RecurrenceFrequency.monthly,
            anchorDay: 1,
            nextDueMillis: 4102444800000,
            template: RecurringExpenseTemplate(
              title: 'Locker Rental',
              amountMinor: 1200,
              currency: 'USD',
              category: 'Travel',
              splitMode: SplitMode.equal,
              payers: [
                ExpensePayer(userId: 'alice@example.com', paidMinor: 1200),
              ],
              splits: [
                ExpenseSplit(userId: 'alice@example.com', owedMinor: 600),
                ExpenseSplit(userId: 'bob@example.com', owedMinor: 600),
              ],
            ),
            hlcTimestamp: '0001733097600000-0013-alice@example.com',
          );

          final validBackupJson = ExportService().generateFullBackupJson(
            users: const [alice, bob],
            groups: const [restoredGroup],
            expenses: const [restoredExpense],
            settlements: const [restoredSettlement],
            recurringRules: const [restoredRule],
            exportedAtMillis: 1733097602000,
          );

          final harness = await createHarness(
            tester,
            seed: (db) async {
              await db.upsertGroupLww(initialGroup);
              await db.upsertExpenseLww(
                const Expense(
                  id: 'e-s4-init',
                  groupId: 'g-s4-init',
                  title: 'Initial Coffee',
                  amountMinor: 500,
                  currency: 'USD',
                  category: 'Food & Drink',
                  expenseDateMillis: 1733097600000,
                  splitMode: SplitMode.equal,
                  payers: [
                    ExpensePayer(userId: 'alice@example.com', paidMinor: 500),
                  ],
                  splits: [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 250),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 250),
                  ],
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0002-alice@example.com',
                ),
              );
            },
          );

          final exportService = ExportService(
            localDb: harness.localDb,
            exportDirectoryProvider: () async => tempDir,
            fileSharer: (filePath, mimeType, {subject, text}) async {
              final bytes = await File(filePath).readAsBytes();
              sharedCalls.add((
                filename: p.basename(filePath),
                bytes: bytes,
                mimeType: mimeType,
              ));
            },
          );

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                syncRepoProvider.overrideWithValue(harness.sync),
              secureSecretStoreProvider.overrideWithValue(harness.secretStore),
              widgetBridgeServiceProvider.overrideWithValue(
                WidgetBridgeService(adapter: harness.widgetAdapter),
              ),
              reminderServiceProvider.overrideWithValue(
                ReminderService(
                  localDb: harness.localDb,
                  adapter: harness.notificationAdapter,
                ),
              ),
                exportServiceProvider.overrideWithValue(exportService),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const HomeShell(),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              return container.read(ledgerProvider).groups.length == 1 &&
                  container.read(settingsProvider).isLoaded;
            },
          );

          Navigator.of(tester.element(find.byType(HomeShell))).push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsScreen(
                pickBackupJsonForTest: () async => validBackupJson,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(SettingsScreen), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('Export & Backup'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();

          // Export All Expenses (CSV).
          await tester.ensureVisible(find.text('Export All Expenses (CSV)'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Export All Expenses (CSV)'));
          await settleWithIo(
            tester,
            until: () => sharedCalls.length == 1,
          );

          expect(sharedCalls[0].filename, 'fairledger_all_expenses.csv');
          expect(sharedCalls[0].mimeType, 'text/csv');
          expect(utf8.decode(sharedCalls[0].bytes), contains('Initial Coffee'));

          // Export Full JSON Backup.
          await tester.ensureVisible(find.text('Export Full JSON Backup'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Export Full JSON Backup'));
          await settleWithIo(
            tester,
            until: () => sharedCalls.length == 2,
          );

          expect(sharedCalls[1].filename.endsWith('.json'), isTrue);
          expect(sharedCalls[1].mimeType, 'application/json');
          final exportedBackup =
              jsonDecode(utf8.decode(sharedCalls[1].bytes)) as Map<String, dynamic>;
          expect(exportedBackup['app'], 'FairLedger');

          // Restore JSON Backup -> preview dialog -> confirm restore -> UI updates.
          ScaffoldMessenger.of(
            tester.element(find.byType(SettingsScreen)),
          ).clearSnackBars();
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Restore JSON Backup'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Restore JSON Backup'));
          await tester.pumpAndSettle();

          expect(find.text('Restore JSON Backup?'), findsOneWidget);
          expect(
            find.text(
              'Backup contains 1 groups, 1 expenses, 1 settlements, 1 recurring rules.',
            ),
            findsOneWidget,
          );

          await tester.tap(find.text('Merge & Restore'));
          await _settleFfi(
            tester,
            until: () async {
              final restored =
                  await harness.localDb.getGroupById('g-s4-restored');
              return restored != null;
            },
          );

          expect(
            find.text('Restored 1 groups, 1 expenses, 1 settlements.'),
            findsOneWidget,
          );

          await tester.pageBack();
          await tester.pumpAndSettle();

          expect(find.text('Restored Ski Trip'), findsOneWidget);
          await tester.tap(find.text('Restored Ski Trip'));
          await tester.pumpAndSettle();

          expect(find.text('Ski Pass'), findsOneWidget);
          expect(find.text(r'$45.00'), findsOneWidget);
        },
      );
    },
  );

  group(
    'Sprint 5 Phase 3 Part 1 regression: E2EE QR, UPI Confirm Guard, Widget Privacy & Quick-Add',
    () {
      testWidgets(
        'SettleUpSheet Pay via UPI enforces non-auto-settlement confirm guard and handles missing UPI app',
        (tester) async {
          setLargeViewport(tester);

          const groupInr = ExpenseGroup(
            id: 'g-s5-inr',
            name: 'Goa Trip',
            category: GroupCategory.trip,
            defaultCurrency: 'INR',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) => db.upsertGroupLww(groupInr),
          );
          final secretStore = InMemorySecureSecretStore();
          final widgetAdapter = InMemoryWidgetStorageAdapter();
          addTearDown(widgetAdapter.dispose);
          final notificationAdapter = InMemoryLocalNotificationAdapter();

          final launchedUris = <Uri>[];
          var shouldLaunch = true;

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                rawSyncRepoProvider.overrideWithValue(harness.sync),
                secureSecretStoreProvider.overrideWithValue(secretStore),
                widgetBridgeServiceProvider.overrideWithValue(
                  WidgetBridgeService(adapter: widgetAdapter),
                ),
                reminderServiceProvider.overrideWithValue(
                  ReminderService(
                    localDb: harness.localDb,
                    adapter: notificationAdapter,
                  ),
                ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        onPressed: () {
                          showModalBottomSheet<void>(
                            context: context,
                            isScrollControlled: true,
                            builder: (_) => SettleUpSheet(
                              group: groupInr,
                              initialAmountMinor: 25050,
                              launchPaymentUri: (uri) async {
                                launchedUris.add(uri);
                                return shouldLaunch;
                              },
                            ),
                          );
                        },
                        child: const Text('Open Settle Sheet'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.text('Open Settle Sheet')),
              );
              return container.read(ledgerProvider).groups.length == 1;
            },
          );

          await tester.tap(find.text('Open Settle Sheet'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(
            _textFieldWithLabel('Recipient UPI ID (optional)'),
          );
          await tester.enterText(
            _textFieldWithLabel('Recipient UPI ID (optional)'),
            'alice@okaxis',
          );
          await tester.ensureVisible(find.text('Pay via UPI'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Pay via UPI'));
          await tester.pumpAndSettle();

          expect(launchedUris.length, 1);
          final uri = launchedUris.single;
          expect(uri.scheme, 'upi');
          expect(uri.host, 'pay');
          expect(uri.queryParameters['pa'], 'alice@okaxis');
          expect(uri.queryParameters['am'], '250.50');
          expect(uri.queryParameters['cu'], 'INR');

          // Non-auto-settlement confirm guard: zero settlements persisted yet.
          expect(
            await harness.localDb.getSettlements(groupId: groupInr.id),
            isEmpty,
          );
          expect(
            find.text(
              'Did your payment complete? Tap Confirm to record this settlement in FairLedger.',
            ),
            findsOneWidget,
          );

          // Cancel leaves DB empty.
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(
            await harness.localDb.getSettlements(groupId: groupInr.id),
            isEmpty,
          );

          // Pay via UPI again and confirm -> saves exact UPI Settlement.
          await tester.ensureVisible(find.text('Pay via UPI'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Pay via UPI'));
          await tester.pumpAndSettle();

          expect(launchedUris.length, 2);
          expect(
            find.text(
              'Did your payment complete? Tap Confirm to record this settlement in FairLedger.',
            ),
            findsOneWidget,
          );

          await tester.tap(find.text('Mark as Paid in FairLedger'));
          await _settleFfi(
            tester,
            until: () async =>
                (await harness.localDb.getSettlements(groupId: groupInr.id))
                    .length ==
                1,
          );

          final saved =
              await harness.localDb.getSettlements(groupId: groupInr.id);
          expect(saved.single.amountMinor, 25050);
          expect(saved.single.currency, 'INR');
          expect(saved.single.method, 'UPI');

          // Failed UPI launch shows "No UPI app found" SnackBar and does not open confirm dialog.
          shouldLaunch = false;
          ScaffoldMessenger.of(
            tester.element(find.text('Open Settle Sheet')),
          ).clearSnackBars();
          await tester.tap(find.text('Open Settle Sheet'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(
            _textFieldWithLabel('Recipient UPI ID (optional)'),
          );
          await tester.enterText(
            _textFieldWithLabel('Recipient UPI ID (optional)'),
            'alice@okaxis',
          );
          await tester.ensureVisible(find.text('Pay via UPI'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Pay via UPI'));
          await tester.pumpAndSettle();

          expect(find.text('No UPI app found'), findsOneWidget);
          expect(
            find.text(
              'Did your payment complete? Tap Confirm to record this settlement in FairLedger.',
            ),
            findsNothing,
          );
          expect(
            (await harness.localDb.getSettlements(groupId: groupInr.id)).length,
            1,
          );
        },
      );

      testWidgets(
        'SettingsScreen masks widget balances, degrades cleanly when notification permission is denied, and validates UPI handle',
        (tester) async {
          setLargeViewport(tester);

          const group = ExpenseGroup(
            id: 'g-s5-settings',
            name: 'House Expenses',
            category: GroupCategory.home,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) async {
              await db.upsertGroupLww(group);
              await db.upsertExpenseLww(
                const Expense(
                  id: 'e-s5-net',
                  groupId: 'g-s5-settings',
                  title: 'Groceries',
                  amountMinor: 5000,
                  currency: 'USD',
                  category: 'Food & Drink',
                  expenseDateMillis: 1733097600000,
                  splitMode: SplitMode.equal,
                  payers: [
                    ExpensePayer(userId: 'alice@example.com', paidMinor: 5000),
                  ],
                  splits: [
                    ExpenseSplit(userId: 'alice@example.com', owedMinor: 2500),
                    ExpenseSplit(userId: 'bob@example.com', owedMinor: 2500),
                  ],
                  updatedBy: 'alice@example.com',
                  hlcTimestamp: '0001733097600000-0002-alice@example.com',
                ),
              );
            },
          );
          final secretStore = InMemorySecureSecretStore();
          final widgetAdapter = InMemoryWidgetStorageAdapter();
          addTearDown(widgetAdapter.dispose);
          final notificationAdapter = InMemoryLocalNotificationAdapter();

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                rawSyncRepoProvider.overrideWithValue(harness.sync),
                secureSecretStoreProvider.overrideWithValue(secretStore),
                widgetBridgeServiceProvider.overrideWithValue(
                  WidgetBridgeService(adapter: widgetAdapter),
                ),
                reminderServiceProvider.overrideWithValue(
                  ReminderService(
                    localDb: harness.localDb,
                    adapter: notificationAdapter,
                  ),
                ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const HomeShell(),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              return container.read(ledgerProvider).expenses.length == 1 &&
                  container.read(settingsProvider).isLoaded &&
                  widgetAdapter.data[WidgetBridgeService.summaryTextKey] ==
                      r'+$25.00 owed to you';
            },
          );

          expect(
            widgetAdapter.data[WidgetBridgeService.hideAmountsKey],
            isFalse,
          );

          await tester.tap(find.byTooltip('Settings'));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsScreen), findsOneWidget);

          // Toggle "Hide amounts on home screen widget" ON.
          await tester.scrollUntilVisible(
            find.text('Hide amounts on home screen widget'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(
            find.text('Hide amounts on home screen widget'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Hide amounts on home screen widget'));
          await _settleFfi(
            tester,
            until: () =>
                widgetAdapter.data[WidgetBridgeService.hideAmountsKey] == true,
          );

          expect(
            widgetAdapter.data[WidgetBridgeService.summaryTextKey],
            'Balances hidden',
          );
          expect(widgetAdapter.data[WidgetBridgeService.netMinorKey], 0);
          expect(
            widgetAdapter.data[WidgetBridgeService.hideAmountsKey],
            isTrue,
          );

          // Toggle "Recurring bill reminders" ON with denied OS permission.
          notificationAdapter.permissionGranted = false;
          await tester.scrollUntilVisible(
            find.text('Recurring bill reminders'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(find.text('Recurring bill reminders'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Recurring bill reminders'));
          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(SettingsScreen)),
              );
              return container
                      .read(ledgerProvider)
                      .lastReminderSyncStatus
                      ?.permissionGranted ==
                  false;
            },
          );

          await tester.ensureVisible(
            find.text(
              'Notification permission is currently disabled on this device. Reminders will activate once permission is granted in system settings.',
            ),
          );
          expect(
            find.text(
              'Notification permission is currently disabled on this device. Reminders will activate once permission is granted in system settings.',
            ),
            findsOneWidget,
          );

          // Invalid UPI handle shows inline error; valid handle saves cleanly.
          await tester.scrollUntilVisible(
            _textFieldWithLabel('Payment handle / UPI ID (optional)'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(
            _textFieldWithLabel('Payment handle / UPI ID (optional)'),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            _textFieldWithLabel('Payment handle / UPI ID (optional)'),
            'bad vpa@',
          );
          await tester.ensureVisible(find.text('Save Handle'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save Handle'));
          await tester.pumpAndSettle();

          expect(find.textContaining('Invalid UPI VPA'), findsOneWidget);

          ScaffoldMessenger.of(
            tester.element(find.byType(SettingsScreen)),
          ).clearSnackBars();
          await tester.ensureVisible(
            _textFieldWithLabel('Payment handle / UPI ID (optional)'),
          );
          await tester.enterText(
            _textFieldWithLabel('Payment handle / UPI ID (optional)'),
            'me@okhdfc',
          );
          await tester.ensureVisible(find.text('Save Handle'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save Handle'));
          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(SettingsScreen)),
              );
              return container.read(settingsProvider).paymentHandle ==
                  'me@okhdfc';
            },
          );

          expect(find.text('Payment handle saved'), findsOneWidget);
          expect(find.textContaining('Invalid UPI VPA'), findsNothing);
        },
      );

      testWidgets(
        'E2EE create toggle shows Share QR and missing-key recovery banner imports URI to decrypt remote expense',
        (tester) async {
          setLargeViewport(tester);

          const remoteGroup = ExpenseGroup(
            id: 'g-s5-remote-e2ee',
            name: 'Encrypted Alps',
            category: GroupCategory.trip,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-bob@example.com',
            driveFolderId: 'folder-s5-remote-e2ee',
          );
          const localExpense = Expense(
            id: 'e-s5-local-intact',
            groupId: 'g-s5-remote-e2ee',
            title: 'Airport Shuttle',
            amountMinor: 2000,
            currency: 'USD',
            category: 'Travel',
            expenseDateMillis: 1733097600000,
            splitMode: SplitMode.equal,
            payers: [
              ExpensePayer(userId: 'alice@example.com', paidMinor: 2000),
            ],
            splits: [
              ExpenseSplit(userId: 'alice@example.com', owedMinor: 1000),
              ExpenseSplit(userId: 'bob@example.com', owedMinor: 1000),
            ],
            updatedBy: 'alice@example.com',
            hlcTimestamp: '0001733097600000-0002-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) async {
              await db.upsertGroupLww(remoteGroup);
              await db.upsertExpenseLww(localExpense);
            },
          );

          // Remote member (Bob) creates E2EE key and pushes an encrypted expense op.
          final bobDb = _InMemoryLocalDatabase();
          await bobDb.upsertGroupLww(remoteGroup);
          final bobSecrets = InMemorySecureSecretStore();
          final bobVault = KeyVaultService(
            localDb: bobDb,
            secretStore: bobSecrets,
          );
          final bobBundle =
              await bobVault.generateAndEnableGroupKey(remoteGroup.id);
          final bobShareUri = bobVault.buildShareUri(bobBundle);
          final bobEncSync = EncryptedSyncRepository(
            inner: harness.sync,
            localDb: bobDb,
            keyVault: bobVault,
          );
          await harness.sync.ensureGroupContainer(remoteGroup);

          const remoteExpense = Expense(
            id: 'e-s5-remote-secret',
            groupId: 'g-s5-remote-e2ee',
            title: 'Secret Chalet Stay',
            amountMinor: 16000,
            currency: 'USD',
            category: 'Travel',
            expenseDateMillis: 1733097605000,
            splitMode: SplitMode.equal,
            payers: [
              ExpensePayer(userId: 'bob@example.com', paidMinor: 16000),
            ],
            splits: [
              ExpenseSplit(userId: 'alice@example.com', owedMinor: 8000),
              ExpenseSplit(userId: 'bob@example.com', owedMinor: 8000),
            ],
            updatedBy: 'bob@example.com',
            hlcTimestamp: '0001733097605000-0001-bob@example.com',
          );
          await bobEncSync.pushOperations(
            remoteContainerId: remoteGroup.driveFolderId!,
            authorId: bob.id,
            operations: [
              SyncOperation(
                opId: 'op-s5-remote-secret',
                groupId: remoteGroup.id,
                authorId: bob.id,
                authorDisplayName: bob.displayName,
                hlcTimestamp: remoteExpense.hlcTimestamp,
                type: SyncOpType.upsertExpense,
                payload: remoteExpense.toJson(),
              ),
            ],
          );

          final aliceSecrets = InMemorySecureSecretStore();
          final widgetAdapter = InMemoryWidgetStorageAdapter();
          addTearDown(widgetAdapter.dispose);
          final notificationAdapter = InMemoryLocalNotificationAdapter();

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                rawSyncRepoProvider.overrideWithValue(harness.sync),
                secureSecretStoreProvider.overrideWithValue(aliceSecrets),
                widgetBridgeServiceProvider.overrideWithValue(
                  WidgetBridgeService(adapter: widgetAdapter),
                ),
                reminderServiceProvider.overrideWithValue(
                  ReminderService(
                    localDb: harness.localDb,
                    adapter: notificationAdapter,
                  ),
                ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const HomeShell(),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              return container.read(ledgerProvider).groups.length == 1 &&
                  container.read(settingsProvider).isLoaded;
            },
          );

          // Part 1: Create new E2EE group and verify zero-knowledge warning + Share QR sheet.
          await tester.tap(find.text('New Group'));
          await tester.pumpAndSettle();

          await tester.enterText(
            _textFieldWithLabel('Group Name'),
            'Vault Trip',
          );
          await tester.ensureVisible(
            find.text('End-to-End Encryption (E2EE)'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('End-to-End Encryption (E2EE)'));
          await tester.pumpAndSettle();

          expect(
            find.text(
              'Zero-knowledge encryption: FairLedger has no servers and cannot recover lost group keys.',
            ),
            findsOneWidget,
          );

          await tester.ensureVisible(find.text('Create'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Create'));
          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              return container.read(ledgerProvider).groups.length == 2;
            },
          );

          await tester.ensureVisible(find.text('Vault Trip'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Vault Trip'));
          await tester.pumpAndSettle();

          expect(find.text('E2EE Active'), findsOneWidget);
          await tester.tap(find.text('E2EE Active'));
          await tester.pumpAndSettle();

          expect(find.byType(E2eeKeySheet), findsOneWidget);
          expect(find.byType(QrImageView), findsOneWidget);
          expect(find.text('Copy Key Link'), findsOneWidget);

          await tester.ensureVisible(find.text('Done'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Done'));
          await tester.pumpAndSettle();

          await tester.pageBack();
          await tester.pumpAndSettle();

          // Part 2: Sync remote E2EE group without key -> banner appears without corrupting local data.
          await tester.tap(find.byTooltip('Sync to Google Drive'));
          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              final st = container.read(ledgerProvider);
              return !st.isSyncing &&
                  st.missingEncryptionKeyGroupIds.contains(remoteGroup.id);
            },
          );

          await tester.ensureVisible(find.text('Encrypted Alps'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Encrypted Alps'));
          await tester.pumpAndSettle();

          expect(find.text('Group Encryption Key Required'), findsOneWidget);
          expect(
            find.text('Enter or Scan Group Encryption Key'),
            findsOneWidget,
          );
          expect(find.text('Airport Shuttle'), findsOneWidget);
          expect(find.text('Secret Chalet Stay'), findsNothing);

          // Tap banner, paste Bob's fairledger://key URI, import, and verify auto-sync decrypts expense.
          await tester.ensureVisible(
            find.text('Enter or Scan Group Encryption Key'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Enter or Scan Group Encryption Key'));
          await tester.pumpAndSettle();

          expect(find.byType(E2eeKeySheet), findsOneWidget);
          await tester.ensureVisible(
            _textFieldWithLabel('Group Encryption Key URI or Secret'),
          );
          await tester.enterText(
            _textFieldWithLabel('Group Encryption Key URI or Secret'),
            bobShareUri,
          );
          await tester.ensureVisible(find.text('Import Key'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Import Key'));

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(GroupDetailScreen)),
              );
              final st = container.read(ledgerProvider);
              return !st.isSyncing &&
                  st.missingEncryptionKeyGroupIds.isEmpty &&
                  st.expenses.any((e) => e.id == 'e-s5-remote-secret');
            },
          );

          expect(
            find.text('Enter or Scan Group Encryption Key'),
            findsNothing,
          );
          expect(find.text('E2EE Active'), findsOneWidget);
          expect(find.text('Secret Chalet Stay'), findsOneWidget);
          expect(find.text(r'$160.00'), findsOneWidget);
          expect(find.text('Airport Shuttle'), findsOneWidget);
        },
      );

      testWidgets(
        'HomeShell Quick-Add widget deep link opens AddExpenseSheet automatically',
        (tester) async {
          setLargeViewport(tester);

          const group = ExpenseGroup(
            id: 'g-s5-quick',
            name: 'Quick Dinner',
            category: GroupCategory.friends,
            defaultCurrency: 'USD',
            memberIds: ['alice@example.com', 'bob@example.com'],
            createdAtMillis: 1000,
            hlcTimestamp: '0001733097600000-0001-alice@example.com',
          );

          final harness = await createHarness(
            tester,
            seed: (db) => db.upsertGroupLww(group),
          );
          final secretStore = InMemorySecureSecretStore();
          final widgetAdapter = InMemoryWidgetStorageAdapter();
          addTearDown(widgetAdapter.dispose);
          final notificationAdapter = InMemoryLocalNotificationAdapter();

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                localDbProvider.overrideWithValue(harness.localDb),
                rawSyncRepoProvider.overrideWithValue(harness.sync),
                secureSecretStoreProvider.overrideWithValue(secretStore),
                widgetBridgeServiceProvider.overrideWithValue(
                  WidgetBridgeService(adapter: widgetAdapter),
                ),
                reminderServiceProvider.overrideWithValue(
                  ReminderService(
                    localDb: harness.localDb,
                    adapter: notificationAdapter,
                  ),
                ),
              ],
              child: MaterialApp(
                theme: FairLedgerTheme.light(),
                home: const HomeShell(),
              ),
            ),
          );

          await _settleFfi(
            tester,
            until: () {
              final container = ProviderScope.containerOf(
                tester.element(find.byType(HomeShell)),
              );
              return container.read(ledgerProvider).groups.length == 1 &&
                  container.read(settingsProvider).isLoaded;
            },
          );

          expect(find.byType(AddExpenseSheet), findsNothing);

          widgetAdapter.emitWidgetClick(
            Uri.parse('fairledger://quick-add?groupId=${group.id}'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          expect(find.byType(AddExpenseSheet), findsOneWidget);
          expect(find.text('Add Expense — Quick Dinner'), findsOneWidget);
        },
      );
    },
  );
}
