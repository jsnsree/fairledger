# FairLedger — Confirmed Technical Development Guide

**Document Status:** Confirmed for Sprint 1+ Execution  
**Owner:** Software Architect (`architect`)  
**SDK Baseline:** Dart `>=3.3.0 <4.0.0`, Flutter `3.19+` (`pubspec.yaml`)  
**Policy:** 100% Free Forever, Zero Daily Limits, Permissive OSS Licenses Only (MIT / BSD / Apache-2.0)

---

## 1. Confirmed Tech Stack & Permissive OSS License Matrix

### 1.1 Existing `pubspec.yaml` Dependencies (Phase 1 Baseline)

| Package | Constraint | Role | License | $0 / Clean-Room Status |
| :--- | :--- | :--- | :--- | :--- |
| `flutter` | `sdk: flutter` | Cross-platform UI & runtime | BSD-3-Clause | Approved |
| `flutter_riverpod` | `^2.5.1` | DI, reactive state, `SyncRepository` swap | MIT | Approved |
| `sqflite` | `^2.3.3+1` | Offline-first SQLite persistence | BSD-2-Clause | Approved (retained per ADR-004) |
| `path` | `^1.9.0` | Cross-platform DB file path construction | BSD-3-Clause | Approved |
| `path_provider` | `^2.1.3` | App documents/cache directories for receipts/exports | BSD-3-Clause | Approved |
| `google_sign_in` | `^6.2.1` | Google OAuth 2.0 (`email`, `profile`, `drive.file`) | BSD-3-Clause | Approved |
| `googleapis` | `^13.1.0` | Google Drive API v3 (`drive.DriveApi`) | BSD-3-Clause | Approved |
| `extension_google_sign_in_as_googleapis_auth` | `^2.0.12` | Bridges `GoogleSignIn` -> `AuthClient` | BSD-3-Clause | Approved |
| `http` | `^1.2.1` | HTTP client (auth transport & Phase 2 Frankfurter FX) | BSD-3-Clause | Approved |
| `uuid` | `^4.4.0` | UUID v4 IDs & deterministic UUID v5 (ADR-002/007) | MIT | Approved |
| `intl` | `^0.19.0` | Locale number/date formatting & i18n | BSD-3-Clause | Approved |
| `image_picker` | `^1.1.2` | Camera / gallery receipt capture | Apache-2.0 | Approved |
| `flutter_lints` *(dev)* | `^4.0.0` | Static analysis rules (`analysis_options.yaml`) | BSD-3-Clause | Approved |

### 1.2 Confirmed Phase 1 Test & Phase 2/3 Package Additions

| Package | Target Phase / Sprint | Role | License | $0 / Clean-Room Notes |
| :--- | :--- | :--- | :--- | :--- |
| `sqflite_common_ffi` *(dev)* | Phase 1 (Sprint 1) | In-memory/FFI SQLite unit & migration tests on VM/CI | BSD-2-Clause | Zero mobile runtime impact (`dev_dependencies`) |
| `crypto` | Phase 1 (Sprint 1) | SHA-256 member key hashing for `ops_<memberKey>.json` | BSD-3-Clause | Pure Dart |
| `webview_flutter` | Phase 1 (Sprint 1) | In-app Google Picker OAuth flow for `drive.file` folder/file join (`ADR-001`) | BSD-3-Clause | Uses existing `google_sign_in` token + `$0` Picker API key |
| `app_links` | Phase 1 (Sprint 1) | `fairledger://join` & `fairledger://key` deep-link handling | MIT | Approved (with manual Invite Code paste fallback) |
| `flutter_image_compress` | Phase 2 (Sprint 3) | On-device JPEG receipt compression (`<= 500 KB`) | MIT | Zero cloud API |
| `google_mlkit_text_recognition` | Phase 2 (Sprint 3) | 100% on-device receipt OCR (`FEAT-P2-03`) | Apache-2.0 / Google ML Kit ToS (free on-device) | Runs offline, zero per-scan fee |
| `fl_chart` | Phase 2 (Sprint 4) | Category donut, monthly bar, member spending charts | MIT | Approved |
| `csv` | Phase 2 (Sprint 4) | RFC-4180 CSV export (`FEAT-P2-07`) | MIT | Approved |
| `pdf` | Phase 2 (Sprint 4) | Multi-page A4/Letter PDF summary reports | Apache-2.0 | Approved |
| `printing` | Phase 2 (Sprint 4) | Native PDF preview & print/share | Apache-2.0 | Approved |
| `share_plus` | Phase 2 (Sprint 4) | OS Share Sheet for CSV/PDF/JSON/Invite links | BSD-3-Clause | Approved |
| `file_picker` | Phase 2 (Sprint 4) | JSON backup file selection for restore | MIT | Approved |
| `home_widget` | Phase 3 (Sprint 5) | Shared storage bridge for Android AppWidget & iOS WidgetKit | BSD-3-Clause | Approved |
| `flutter_local_notifications` | Phase 3 (Sprint 5) | Local-only bill/balance reminders (zero push server) | BSD-3-Clause | Approved |
| `url_launcher` | Phase 3 (Sprint 5) | UPI (`upi://pay`) & payment app deep links | BSD-3-Clause | Approved |
| `cryptography` | Phase 3 (Sprint 5) | Pure Dart / native AES-256-GCM E2EE (`FEAT-P3-03`) | Apache-2.0 | Approved |
| `flutter_secure_storage` | Phase 3 (Sprint 5) | Keychain / Android Keystore storage for E2EE `GroupKey` | BSD-3-Clause | Approved |
| `qr_flutter` / `mobile_scanner` | Phase 3 (Sprint 5) | E2EE group key QR display & camera scan | BSD-3-Clause (`qr_flutter`: BSD-3-Clause; `mobile_scanner`: BSD-3-Clause) | Approved |
| `cloud_firestore` + `firebase_core` *(or Firestore REST via `http`)* | Phase 3 (Sprint 6) | Optional BYO-GCP real-time sync (`FEAT-P3-04`) | BSD-3-Clause | Dynamic runtime `FirebaseOptions` init; zero mandatory config |
| `workmanager` | Phase 3 (Sprint 6) | Periodic background `sync_outbox` flush (`FEAT-P3-05`) | MIT | Respects single-flight mutex |
| `flutter_localizations` | Phase 3 (Sprint 6) | ARB localization & RTL layout support | BSD-3-Clause | Flutter SDK |

> **Reconciliation Note (`sqflite` vs Drift):** Per **ADR-004**, `sqflite` (`^2.3.3+1`, already in `pubspec.yaml` and `lib/data/local_database.dart`) is **confirmed** as the local SQLite engine over Drift. `split_app_plan.md` mentions of Drift are superseded by this decision.

---

## 2. Layer & Module Boundaries

Strict unidirectional dependency rules (`UI -> State -> Data -> Domain` and `UI -> Domain` read-only formatting/models):

1. **`lib/domain/` (Pure Dart Domain Kernel)**:
   - **Allowed imports**: `dart:*`, `package:intl/intl.dart`, `package:uuid/uuid.dart` (for deterministic v5 helpers if needed), `package:crypto/crypto.dart`.
   - **Forbidden imports**: `package:flutter/*`, `package:sqflite/*`, `package:googleapis/*`, `dart:io`.
   - **Files**: `money.dart`, `split_calculator.dart`, `debt_simplifier.dart`, `hlc.dart`, `models.dart`, plus Phase 2 `itemized_split_calculator.dart`.
2. **`lib/data/` (Persistence, Sync Ports & Device Services)**:
   - Owns SQLite (`LocalDatabase`), `SyncRepository` interface, `GoogleDriveSyncRepository`, `EncryptedSyncRepository` (Phase 3), `GcpFirestoreSyncRepository` (Phase 3), `LedgerCoordinator`, `FxRateService` (Phase 2), `ReceiptOcrService` (Phase 2), `RecurringExpenseEngine` (Phase 2), `ExportService` (Phase 2).
   - **Forbidden**: Never import `package:flutter/material.dart` or `BuildContext`.
3. **`lib/state/` (Riverpod Providers & Application State)**:
   - Owns `LedgerState`, `LedgerNotifier`, `SettingsState`, `SettingsNotifier`, and provider bindings (`localDbProvider`, `syncRepoProvider`, `coordinatorProvider`, `ledgerProvider`, `settingsProvider`).
   - Acts as the sole mutation gateway for `lib/ui/`.
4. **`lib/ui/` (Clean-Room Material 3 Presentation)**:
   - Uses `FairLedgerTheme` (`seedColor: 0xFF3F51B5`), `DisplayNameResolver` helper (mapping `activeUserId` -> `"You"` and resolving cached `users` display names), and reactive `ref.watch(...)` state.
   - Zero raw SQLite or Drive API calls from widgets.

---

## 3. Complete SQLite Schema & Migration Strategy

Database file: `fairledger.db` (opened via `LocalDatabase.db`). Every migration inside `onUpgrade(db, oldVersion, newVersion)` executes sequentially (`if (oldVersion < 2) ...`, `if (oldVersion < 3) ...`, `if (oldVersion < 4) ...`) inside sqflite's automatic upgrade transaction, and `onCreate` creates the latest schema cleanly.

### 3.1 Schema v1 (Baseline — Matches `lib/data/local_database.dart` Verbatim)

```sql
CREATE TABLE users (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  display_name TEXT NOT NULL,
  avatar_url TEXT,
  default_currency TEXT NOT NULL DEFAULT 'USD'
);

CREATE TABLE groups (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  category TEXT NOT NULL,
  default_currency TEXT NOT NULL,
  member_ids_json TEXT NOT NULL,
  created_at_millis INTEGER NOT NULL,
  hlc_timestamp TEXT NOT NULL,
  drive_folder_id TEXT,
  simplify_debts INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE expenses (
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
  is_deleted INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE settlements (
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
);

CREATE TABLE sync_outbox (
  op_id TEXT PRIMARY KEY,
  group_id TEXT NOT NULL,
  hlc_timestamp TEXT NOT NULL,
  op_json TEXT NOT NULL
);

CREATE TABLE applied_ops (
  op_id TEXT PRIMARY KEY,
  group_id TEXT NOT NULL,
  applied_at_millis INTEGER NOT NULL
);
```

### 3.2 Schema v2 (Sprint 1 — `ADR-001`, `ADR-002`, `CORE-103`, `CORE-201`)

```sql
-- 1. Direct 1-on-1 ledger flag (ADR-002)
ALTER TABLE groups ADD COLUMN is_direct INTEGER NOT NULL DEFAULT 0;

-- 2. Incremental Drive sync cursors per remote file (ADR-001)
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
);

-- 3. Local app settings key-value store (Sprint 2 FEAT-P1-10)
CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

-- 4. Performance indexes (NFR-4: < 100ms for 10,000+ expenses)
CREATE INDEX IF NOT EXISTS idx_expenses_group_date
  ON expenses(group_id, is_deleted, expense_date_millis DESC);
CREATE INDEX IF NOT EXISTS idx_settlements_group_date
  ON settlements(group_id, is_deleted, settled_at_millis DESC);
CREATE INDEX IF NOT EXISTS idx_sync_outbox_group_hlc
  ON sync_outbox(group_id, hlc_timestamp ASC);
CREATE INDEX IF NOT EXISTS idx_applied_ops_group
  ON applied_ops(group_id);
```

### 3.3 Schema v3 (Phase 2 — Sprint 3 & 4, `ADR-005`, `ADR-006`, `ADR-007`)

```sql
-- 1. Immutable FX snapshot & itemized/recurring metadata on expenses
ALTER TABLE expenses ADD COLUMN fx_base_currency TEXT;
ALTER TABLE expenses ADD COLUMN fx_quote_currency TEXT;
ALTER TABLE expenses ADD COLUMN fx_rate_micros INTEGER;
ALTER TABLE expenses ADD COLUMN fx_rate_date TEXT;
ALTER TABLE expenses ADD COLUMN receipt_local_id TEXT;
ALTER TABLE expenses ADD COLUMN itemized_json TEXT;
ALTER TABLE expenses ADD COLUMN recurring_rule_id TEXT;

-- 2. Free ECB/Frankfurter FX rate cache
CREATE TABLE IF NOT EXISTS fx_rates (
  base_currency TEXT NOT NULL,
  quote_currency TEXT NOT NULL,
  rate_date TEXT NOT NULL,
  rate_micros INTEGER NOT NULL,
  source TEXT NOT NULL,
  fetched_at_millis INTEGER NOT NULL,
  PRIMARY KEY (base_currency, quote_currency, rate_date)
);

-- 3. Offline receipt upload queue
CREATE TABLE IF NOT EXISTS receipt_upload_queue (
  receipt_id TEXT PRIMARY KEY,
  expense_id TEXT NOT NULL,
  group_id TEXT NOT NULL,
  local_path TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending', -- pending | uploaded | failed
  retry_count INTEGER NOT NULL DEFAULT 0,
  drive_file_id TEXT,
  created_at_millis INTEGER NOT NULL
);

-- 4. Recurring expense rules
CREATE TABLE IF NOT EXISTS recurring_rules (
  id TEXT PRIMARY KEY,
  group_id TEXT NOT NULL,
  owner_user_id TEXT NOT NULL,
  frequency TEXT NOT NULL, -- weekly | biweekly | monthly | yearly
  anchor_day INTEGER NOT NULL,
  next_due_millis INTEGER NOT NULL,
  end_millis INTEGER,
  occurrence_index INTEGER NOT NULL DEFAULT 0,
  template_json TEXT NOT NULL,
  is_paused INTEGER NOT NULL DEFAULT 0,
  is_deleted INTEGER NOT NULL DEFAULT 0,
  hlc_timestamp TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_recurring_next_due
  ON recurring_rules(is_deleted, is_paused, next_due_millis ASC);
```

### 3.4 Schema v4 (Phase 3 — Sprint 5 & 6, `ADR-008`, `FEAT-P3-02`)

```sql
-- 1. E2EE group key metadata (actual key secret lives in flutter_secure_storage)
CREATE TABLE IF NOT EXISTS group_keys (
  group_id TEXT PRIMARY KEY,
  key_id TEXT NOT NULL,
  is_e2ee_enabled INTEGER NOT NULL DEFAULT 0,
  created_at_millis INTEGER NOT NULL
);

-- 2. Local reminder & payment handle preferences
CREATE TABLE IF NOT EXISTS reminder_prefs (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL, -- recurring | balance_digest
  enabled INTEGER NOT NULL DEFAULT 0,
  cadence_days INTEGER NOT NULL DEFAULT 7,
  last_notified_millis INTEGER
);

-- 3. BYO-GCP runtime adapter config (never contains central developer secrets)
CREATE TABLE IF NOT EXISTS sync_adapter_config (
  id TEXT PRIMARY KEY, -- 'active'
  backend_type TEXT NOT NULL DEFAULT 'google_drive', -- google_drive | byo_gcp_firestore
  config_json TEXT,
  updated_at_millis INTEGER NOT NULL
);
```

### 3.5 Migration Idempotency Rules
- Every `CREATE TABLE` and `CREATE INDEX` uses `IF NOT EXISTS`.
- Every `ALTER TABLE ... ADD COLUMN` is guarded by a `PRAGMA table_info(<table>)` column-existence check helper `_addColumnIfMissing(db, table, column, definition)` so interrupted/retried migrations never fail with `duplicate column name`.
- All migrations MUST have automated tests in `test/local_database_test.dart` creating a raw v1 database with sample rows and opening it at v2/v3/v4 to assert zero data loss.

---

## 4. State Management & Sync / API Contracts

### 4.1 Riverpod Provider Graph (`lib/state/ledger_providers.dart`)

```text
localDbProvider (LocalDatabase)
syncRepoProvider (SyncRepository: GoogleDriveSyncRepository | EncryptedSyncRepository | GcpFirestoreSyncRepository)
coordinatorProvider (LedgerCoordinator <- localDbProvider, syncRepoProvider)
settingsProvider (SettingsNotifier <- localDbProvider)
ledgerProvider (LedgerNotifier <- coordinatorProvider, localDbProvider, syncRepoProvider)
```

`LedgerState` adds:
- `List<AppUser> users` (for O(1) display-name lookup map in UI).
- `LocalMigrationPrompt? pendingLocalMigration` (`groupCount`, `expenseCount`, `settlementCount`, `outboxCount` when `'local_me'` records are detected on sign-in).
- `List<ExpenseGroup> get visibleGroups => groups.where((g) => !g.isDirect).toList();`

### 4.2 Extended `SyncRepository` Contract (`lib/data/sync_repository.dart`)

```dart
class RemoteCursorState {
  const RemoteCursorState({
    required this.fileId,
    required this.authorKey,
    this.headRevisionId,
    this.md5Checksum,
    this.compactionEpoch = 0,
  });
  final String fileId;
  final String authorKey;
  final String? headRevisionId;
  final String? md5Checksum;
  final int compactionEpoch;
}

class RemoteMemberLog {
  const RemoteMemberLog({
    required this.fileId,
    required this.rawBytes,
    this.headRevisionId,
    this.md5Checksum,
    this.compactionEpoch = 0,
  });
  final String fileId;
  final Uint8List rawBytes;
  final String? headRevisionId;
  final String? md5Checksum;
  final int compactionEpoch;
}

class RemoteRevisionConflictException implements Exception {
  const RemoteRevisionConflictException(this.fileId);
  final String fileId;
}

class SyncPullResult {
  const SyncPullResult({
    required this.operations,
    required this.updatedCursors,
    this.missingAuthorizedFileIds = const [],
  });
  final List<SyncOperation> operations;
  final List<RemoteCursorState> updatedCursors;
  final List<String> missingAuthorizedFileIds; // triggers 1-tap Picker grant if needed
}
```

Key methods added/updated on `SyncRepository`:
1. `Future<String> ensureMemberOpFile({required String remoteContainerId, required String groupId, required String memberEmail})` — creates or returns fixed-ID `ops_<memberKey>.json` (plus fixed-ID `snapshot.json` at container creation) and grants `writer` if inviting.
2. `Future<RemoteMemberLog?> readMemberLog({required String remoteContainerId, required String fileId})` & `Future<RemoteCursorState> writeMemberLog({required String remoteContainerId, required String fileId, required Uint8List rawBytes, String? expectedRevisionId, int compactionEpoch = 0})` — byte-level Drive CAS primitive enabling `EncryptedSyncRepository` (`ADR-008`) to decrypt/merge/re-encrypt whole op-log blobs without `GoogleDriveSyncRepository` inspecting ciphertext (`C1`).
3. `Future<SyncPullResult> pullOperationsIncremental({required String remoteContainerId, required Map<String, RemoteCursorState> knownCursors})` — uses `nextPageToken` pagination and skips files whose `headRevisionId`, `md5Checksum`, and `compactionEpoch` match `knownCursors`.
4. `Future<ExpenseGroup?> joinGroupContainer({required String invitePayloadOrFolderId})` — executes `drive.file` Picker (`webview_flutter`) / open-file authorization and returns discovered group metadata.
5. `Future<Uint8List> downloadReceipt({required String remoteFileId})` *(Phase 2)*.

### 4.3 `LedgerCoordinator` Concurrency, Clock Seeding & Validation

1. **Single-Flight Sync Mutex & Offline Reconciliation**:
   - Store `Future<SyncReport>? _inFlightSync;` on `LedgerCoordinator`.
   - Calling `syncAll()` while `_inFlightSync != null` returns the existing `Future<SyncReport>` (coalescing duplicate triggers cleanly) and resets `_inFlightSync = null` in `finally`.
   - **Unmerged `'local_me'` Guard (`ADR-003`)**: `syncAll()` skips any group containing `'local_me'` and any outbox op authored by `'local_me'` so unmerged offline data never leaks to Drive.
   - **Offline Invite Reconciliation (`ADR-001`)**: For each synced group, `syncAll()` checks `group.memberIds` against `sync_cursors` / `memberFileMap` and automatically invokes `ensureMemberOpFile` + `inviteMemberByEmail` for any unprovisioned member added while offline.
   - **Direct-Ledger Split-Brain Guard (`ADR-002`)**: For `isDirect == true`, only `memberIds.first` creates a new Drive folder automatically; if conflicting `driveFolderId`s are encountered, reconcile deterministically to the canonical folder and re-enqueue local expenses.
2. **HLC Startup Seeding (`ARCH-102`)**:
   - Before generating any HLC timestamp (`_ensureClockSeeded(nodeId)`), query `LocalDatabase.getMaxHlcTimestamp()` across `groups`, `expenses`, `settlements`, and `sync_outbox`.
   - Seed `_clock = HlcTimestamp.mergeRemote(_clock, persistedMax, nodeId)` so app restarts never move the HLC backward even if device wall-clock drifted.
3. **Strict `_applyRemoteOp` Validation (`ARCH-102`)**:
   Inside a single `LocalDatabase.runInTransaction((txn) async { ... })`:
   - Verify `op.schemaVersion` is in `{1, 2}` (unknown versions throw/skip with logged warning without corrupting state).
   - Parse `op.hlcTimestamp` via `HlcTimestamp.parse` (reject negative wall/logical or empty nodeId).
   - Verify `payload['groupId'] == op.groupId` (or `payload['id'] == op.groupId` for `upsertGroup`).
   - For `upsertExpense` / `deleteExpense`:
     - Verify `amountMinor > 0`, `payers.isNotEmpty`, `splits.isNotEmpty`.
     - Verify `sum(payers.paidMinor) == amountMinor` and `sum(splits.owedMinor) == amountMinor` with all `paidMinor >= 0` and `owedMinor >= 0`.
     - If `op.type == SyncOpType.deleteExpense`, verify `expense.isDeleted == true`.
   - For `upsertSettlement` / `deleteSettlement`:
     - Verify `amountMinor > 0` and `fromUserId != toUserId`.
     - If `op.type == SyncOpType.deleteSettlement`, verify `settlement.isDeleted == true`.
   - Apply LWW upsert + `markOpApplied` atomically inside the same SQLite transaction.

### 4.4 `SyncOperation` Versioned JSON Schema

```json
{
  "schemaVersion": 2,
  "opId": "uuid-v4",
  "groupId": "uuid-v4-or-v5",
  "authorId": "alice@gmail.com",
  "authorDisplayName": "Alice",
  "hlcTimestamp": "0001733097600000-0001-alice@gmail.com",
  "type": "upsertExpense",
  "payload": {
    "id": "uuid-v4",
    "groupId": "...",
    "title": "Dinner",
    "amountMinor": 3900,
    "currency": "USD",
    "category": "Food & Drink",
    "expenseDateMillis": 1733097600000,
    "splitMode": "equal",
    "payers": [{"userId": "alice@gmail.com", "paidMinor": 3900}],
    "splits": [{"userId": "alice@gmail.com", "owedMinor": 1950, "shareValue": 1.0}],
    "updatedBy": "alice@gmail.com",
    "hlcTimestamp": "0001733097600000-0001-alice@gmail.com",
    "notes": "Tip included",
    "receiptDriveFileId": null,
    "isDeleted": false,
    "fxBaseCurrency": "EUR",
    "fxQuoteCurrency": "USD",
    "fxRateMicros": 1085000,
    "fxRateDate": "2026-12-01",
    "receiptLocalId": "uuid-v4",
    "itemizedPayload": null,
    "recurringRuleId": null
  }
}
```
*Backward Compatibility*: `schemaVersion: 1` ops omit the optional trailing Phase 2 fields (`fx*`, `receiptLocalId`, `itemizedPayload`, `recurringRuleId`) and decode cleanly to `null`; optional `authorDisplayName` (when present) updates local `users.display_name` cache for remote friends (`FEAT-P1-07`).

---

## 5. Platform, OAuth 2.0 & Build Prerequisites

> **Environment Constraint Note:** `flutter` and `dart` SDKs are **not installed** on the current Windows host (`C:\Users\ASUS\.gemini\antigravity\scratch\fairledger`). All source edits can be authored cleanly, while `flutter create .`, `flutter pub get`, `flutter analyze`, `flutter test`, and device builds must run in a Flutter-equipped CI or developer workstation.

### 5.1 Platform Folder Generation
Run once at repo root (preserving existing `lib/`, `test/`, `pubspec.yaml`, `docs/`):
```bash
flutter create . --org dev.fairledger --project-name fairledger --platforms=android,ios
```

### 5.2 Android Prerequisites (`android/app/build.gradle` & `AndroidManifest.xml`)
- `applicationId "dev.fairledger.fairledger"`, `minSdkVersion 24` (required by ML Kit, `webview_flutter`, & `flutter_secure_storage`), `targetSdkVersion 34` / `35`.
- Add `<intent-filter>` on `MainActivity` in `AndroidManifest.xml` for deep links (`android:scheme="fairledger"`, hosts `join` and `key`) to support `app_links` invite/key links from Sprint 1 onward.
- Add ProGuard keep rules for `google_mlkit_text_recognition` and Play Services Auth in `android/app/proguard-rules.pro`.
- Register **debug and release SHA-1** fingerprints in Google Cloud Console for the Android OAuth 2.0 Client ID.

### 5.3 iOS Prerequisites (`ios/Runner/Info.plist`)
- Minimum deployment target: **iOS 14.0** (ML Kit / `webview_flutter` / WidgetKit compatibility).
- Add Google Sign-In reversed client ID URL scheme AND `fairledger` custom URL scheme (`CFBundleURLTypes` -> `com.googleusercontent.apps.<CLIENT_ID>` and `fairledger`) from Sprint 1 onward.
- Add usage descriptions: `NSCameraUsageDescription` & `NSPhotoLibraryUsageDescription` (receipt capture / QR scan).
- Add `LSApplicationQueriesSchemes`: `upi`, `tez`, `phonepe`, `paytmmp` (for Phase 3 UPI links).

### 5.4 Google Cloud Console `$0` OAuth Configuration
1. Create a free Google Cloud project (`fairledger-oauth`) — **no billing account needed**.
2. Enable **Google Drive API** and **Google Picker API** (if using Web/Picker flow).
3. Configure OAuth Consent Screen (External) with **non-sensitive/sensitive `drive.file` scope only**:
   - `email`
   - `profile`
   - `https://www.googleapis.com/auth/drive.file`
4. **Never** request `https://www.googleapis.com/auth/drive` (avoids CASA audit cost).

---

## 6. Testing & Verification Strategy

| Layer | Test Runner / Tooling | Scope & Mandatory Coverage | Target Ticket(s) |
| :--- | :--- | :--- | :--- |
| **Static Analysis** | `flutter analyze` (`analysis_options.yaml`) | Zero errors, zero warnings, `prefer_const_constructors`, `avoid_print` | All Sprint Gates |
| **Domain Unit Tests** | `flutter test test/money_test.dart test/split_calculator_test.dart test/debt_simplifier_test.dart test/hlc_test.dart` | Over-precision rejection (`FormatException`), `NaN`/`Infinity` guards, `remaining == 0` adjustment splits, pairwise vs simplified debts, HLC monotonicity, Phase 2 FX integer rounding & Hamilton proportional tax/tip | `QA-107`, `QA-406` |
| **Persistence & Migration Tests** | `flutter test test/local_database_test.dart` (`sqflite_common_ffi`) | v1->v2->v3->v4 schema upgrades with sample rows, index presence, LWW HLC tie-breaking, atomic `'local_me'` migration (including duplicate payer/split aggregation) | `QA-107`, `QA-306` |
| **Sync & Conflict Matrix** | `flutter test test/ledger_coordinator_test.dart` (Fake `SyncRepository`) | Single-flight mutex concurrency, zero duplicate `pullOperations` passes, cursor skipping, restart `_clock` seeding, malformed remote op rejection, E2EE ciphertext-only verification, recurring deterministic dedup | `QA-107`, `QA-406`, `QA-504` |
| **Widget & a11y Tests** | `flutter test test/widget_test.dart` | 4-tab `HomeShell`, `Friends` cross-group balances, `GroupDetailScreen` (`simplifyDebts` toggle, empty category guard), `AddExpenseSheet` (edit/delete, 5 modes, multi-payer, notes/date), `SettleUpSheet`, 200% font scale & RTL (`ar`) layout tests | `QA-108`, `QA-205`, `QA-605` |
| **2-Account Live E2E Matrix** | Physical Android/iOS devices or emulators (`QA-109`, `QA-605`) | Two real Google accounts under `drive.file`: Group create -> Invite -> Picker Join -> Concurrent offline edits -> Sync convergence -> Receipt upload/view -> BYO-GCP Firestore swap | `QA-109`, `QA-605` |
