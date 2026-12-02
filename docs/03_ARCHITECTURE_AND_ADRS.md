# FairLedger — System Architecture, Gap Audit & ADRs

**Document Status:** Approved Architecture Baseline (Sprint 0)  
**Owner:** Software Architect (`architect`)  
**Codebase Baseline:** `fairledger` v`0.1.0+1` (`pubspec.yaml`, `lib/`, `test/`)  
**Companion Docs:** `01_PRODUCT_PLAN.md`, `02_FEATURE_SPECIFICATIONS.md`, `04_TECHNICAL_DEVELOPMENT_GUIDE.md`

---

## 1. Codebase Baseline & Symbol-by-Symbol Gap Audit

The existing `fairledger` repository contains a clean-room Dart/Flutter foundation across `lib/domain/`, `lib/data/`, `lib/state/`, `lib/ui/`, and `test/` (21 non-doc source/test/config files: 15 `lib/`, 3 `test/`, `pubspec.yaml`, `analysis_options.yaml`, `README.md`, plus BA docs). Before Sprint 1 implementation begins, every file was audited against `01_PRODUCT_PLAN.md` and `02_FEATURE_SPECIFICATIONS.md`.

### 1.1 Domain Layer (`lib/domain/`)

| File & Symbols | Current State | Identified Defects & Gaps | Target Ticket |
| :--- | :--- | :--- | :--- |
| `lib/domain/money.dart` (`CurrencySpec`, `Money`) | `CurrencySpec.supported` defines 8 currencies (`USD`, `EUR`, `GBP`, `INR`, `JPY`, `CAD`, `AUD`, `SGD`). `Money.parseMajor` splits on `.` and multiplies integer parts. | 1. **Silent precision truncation**: `Money.parseMajor` (lines 68–70) truncates `fracStr` to `spec.minorDigits` instead of throwing `FormatException` (`"12.345"` USD becomes `1234`; `"10.5"` JPY becomes `10`).<br>2. **Digit regex gap**: `int.parse(parts[0])` / `int.parse(fracStr)` accepts `+`/`-` inside `fracStr` or leading spaces.<br>3. **Incomplete ISO-4217 table**: Phase 2 (`FEAT-P2-01`) needs full ISO-4217 `minorDigits` (e.g., `KRW`/`VND` = `0`, `KWD`/`BHD`/`OMR` = `3`). | `DOM-106`, `CORE-302` |
| `lib/domain/split_calculator.dart` (`SplitCalculator`) | Implements all 5 modes (`splitEqual`, `splitExact`, `splitPercentage`, `splitShares`, `splitAdjustment`) with sorted-ID deterministic penny allocation and Hamilton largest-remainder method. | 1. **`NaN` / `Infinity` bypass**: `splitPercentage` (line 77) and `splitShares` (line 104) only check `< 0`; in IEEE-754 Dart, `double.nan < 0` and `(double.nan - 100.0).abs() > 0.01` both evaluate `false`, letting `NaN` reach `exact.floor()` and throw an unhandled `UnsupportedError`.<br>2. **`splitAdjustment` zero-remainder crash**: Line 132 calls `splitEqual(totalMinor: remaining, ...)` which throws `ArgumentError` when `adjustmentSum == totalMinor` (`remaining == 0`), blocking valid all-adjustment bills. | `DOM-106` |
| `lib/domain/debt_simplifier.dart` (`SuggestedTransfer`, `DebtSimplifier`) | `computeNetBalances` and `simplify` work cleanly per currency and exclude `isDeleted` records. | 1. **Missing non-simplified pairwise calculator**: No `computeDirectPairwiseBalances(...)` method exists when `group.simplifyDebts == false` (`FEAT-P1-05`).<br>2. No cross-group per-friend pairwise helper for `Friends` tab (`FEAT-P1-07`). | `CORE-103` |
| `lib/domain/hlc.dart` (`HlcTimestamp`) | `<13-digit-wallMillis>-<4-digit-logical>-<nodeId>`, `nextLocal`, `mergeRemote`, `parse`, `compareTo`. | 1. `parse` does not reject negative `wallMillis`/`logical` or empty `nodeId`.<br>2. `logical > 9999` exceeds 4-digit zero-padding (affecting SQL text `ORDER BY hlc_timestamp ASC` in `sync_outbox` if burst > 10,000 ops/ms). | `ARCH-102` |
| `lib/domain/models.dart` (`SplitMode`, `GroupCategory`, `SyncOpType`, `AppUser`, `ExpenseGroup`, `ExpensePayer`, `ExpenseSplit`, `Expense`, `Settlement`, `SyncOperation`) | Immutable JSON-serializable models. `ExpenseGroup` has `copyWith`. | 1. `Expense` and `Settlement` lack `copyWith` (needed for edit/tombstone flows).<br>2. `ExpenseGroup` lacks `isDirect` flag (`ADR-002`).<br>3. `SyncOperation.toJson()` hardcodes `'schemaVersion': 1` and `fromJson()` does not read/validate `schemaVersion`.<br>4. Phase 2 models (`fx*`, `itemizedItems`, `recurringRuleId`) not yet defined (`ADR-005`, `ADR-006`). | `CORE-103`, `ARCH-301` |

### 1.2 Data Layer (`lib/data/`)

| File & Symbols | Current State | Identified Defects & Gaps | Target Ticket |
| :--- | :--- | :--- | :--- |
| `lib/data/local_database.dart` (`LocalDatabase`) | SQLite v1 via `sqflite` (`users`, `groups`, `expenses`, `settlements`, `sync_outbox`, `applied_ops`), LWW checks via `HlcTimestamp.parse`. | 1. **No `onUpgrade` migration path** (`version: 1` only).<br>2. **Missing indexes** on `expenses(group_id)`, `expenses(expense_date_millis)`, `settlements(group_id)`, `sync_outbox(group_id)`, `applied_ops(group_id)`.<br>3. **Missing `sync_cursors` table** (`ADR-001`) and `groups.is_direct` column (`ADR-002`).<br>4. **No `getMaxHlcTimestamp()`** for startup clock seeding.<br>5. **No `migrateLocalIdentity(...)`** atomic SQLite transaction (`ADR-003`).<br>6. **No exposed `transaction`** wrapper combining LWW upsert + `markOpApplied`. | `ARCH-101`, `ARCH-102`, `CORE-103` |
| `lib/data/sync_repository.dart` (`SyncReport`, `SyncRepository`) | Abstract contract for auth, container ensure/discover/invite, `pushOperations`, `pullOperations`, `uploadReceipt`. | 1. `pullOperations` lacks cursor/revision state (cannot skip unchanged files or return updated `sync_cursors`).<br>2. No `joinGroupContainer` / `openSharedFilesWithPicker` / invite-payload contract for `drive.file` (`ADR-001`).<br>3. Missing `downloadReceipt` (`FEAT-P2-02`) and `registerMemberOpFile` methods. | `ARCH-101`, `CORE-303` |
| `lib/data/google_drive_sync_repository.dart` (`GoogleDriveSyncRepository`) | Uses `drive.file` scope; creates `FairLedger_Groups/group_<id>/` and new `ops_<author>_<hlc>.json` per push. | 1. **P0 `drive.file` shared-folder blocker**: Creating a *new* `ops_<author>_<hlc>.json` file per push means other members' `drive.file` tokens cannot list/read newly created op files, and `discoverSharedGroupContainers()` (`sharedWithMe = true`) returns empty under `drive.file` until explicitly opened by the user (`ADR-001`).<br>2. **No pagination**: `pullOperations` sets `pageSize: 1000` and ignores `nextPageToken`.<br>3. **Full re-download**: Re-downloads every `ops_*` file on every sync without cursor/ETag/revision filtering.<br>4. **No `schemaVersion` check** or retry/backoff on HTTP 429/403 rate limits. | `ARCH-101` |
| `lib/data/ledger_coordinator.dart` (`LedgerCoordinator`) | Orchestrates `createGroup`, `recordExpense`, `recordSettlement`, `syncAll`, `_applyRemoteOp`. | 1. **Unseeded `_clock`**: `_clock` starts `null` on every restart, violating HLC monotonicity if device clock skews backward.<br>2. **Duplicate `pullOperations` pass**: `syncAll()` pulls all `sharedFolderIds` (lines 181–188) and then loops over `groups` calling `pullOperations` again on the same `folderId`s (lines 192–215).<br>3. **No sync mutex**: Concurrent `syncAll()` calls can upload duplicate batches or race `_clock`.<br>4. **Missing CRUD**: No `updateGroup`, `updateExpense`, `deleteExpense`, `updateSettlement`, `deleteSettlement`.<br>5. **Unvalidated `_applyRemoteOp`**: No payload invariant checks (`sum(payers) == sum(splits) == amountMinor`, `isDeleted == true` on deletes, `groupId` match, `schemaVersion`), and upsert + `markOpApplied` are non-atomic. | `ARCH-101`, `ARCH-102`, `CORE-103` |

### 1.3 State & UI Layers (`lib/state/`, `lib/ui/`, `test/`)

| File & Symbols | Current State | Identified Defects & Gaps | Target Ticket |
| :--- | :--- | :--- | :--- |
| `lib/state/ledger_providers.dart` (`LedgerState`, `LedgerNotifier`, `ledgerProvider`) | Holds `currentUser`, `groups`, `expenses`, `settlements`, `pendingOutboxCount`, `isSyncing`, `lastSyncReport`, `errorMessage`. | 1. Missing `users` list in `LedgerState` (blocks friendly display-name lookup).<br>2. Missing methods: `updateGroup`, `updateExpense`, `deleteExpense`, `updateSettlement`, `deleteSettlement`, `inviteMember`, `joinSharedGroup`, `migrateLocalIdentity`, `createDirectFriendLedger`.<br>3. `signOut()` does not warn when `pendingOutboxCount > 0`.<br>4. Constructor calls `refresh()` unawaited without catching DB init errors. | `ARCH-102`, `CORE-103`, `UI-105`, `CORE-201` |
| `lib/ui/home_shell.dart` (`HomeShell`, `_GroupsTab`, `_ActivityTab`, `_CloudTab`) | 3-tab Material 3 shell with sync badge and Create Group dialog. | 1. Only 3 tabs — missing `Friends` tab (`FEAT-P1-07`).<br>2. `_GroupsTab` does not exclude `isDirect` ledgers, show per-group balances, search, or `"Join Shared Group"`.<br>3. `_ActivityTab` excludes `settlements` and `isDeleted` tombstones, and prints raw `exp.updatedBy` (`'local_me'`).<br>4. `_CloudTab` lacks last-synced time, pending outbox details, and `'local_me'` migration dialog.<br>5. Missing Settings entry point (`FEAT-P1-10`). | `UI-105`, `UI-202`, `UI-203` |
| `lib/ui/group_detail_screen.dart` (`GroupDetailScreen`) | Displays simplified transfers, expense list, settle dialog, invite dialog. | 1. **Ignores `group.simplifyDebts`** (line 28 always calls `DebtSimplifier.simplify`).<br>2. **Stale `widget.group` snapshot**: Reads `group` from constructor instead of watching live `state.groups`, so edits/invites don't update UI until navigation pop.<br>3. **`exp.category[0]` RangeError** (line 108) if `category` is empty string.<br>4. **No expense tap/detail/edit/delete**, no Settlement History section.<br>5. **`_showInviteDialog` broken** (lines 186–195): Never updates `group.memberIds`, silently no-ops when `driveFolderId == null`, lacks email validation, lacks error/success `SnackBar`.<br>6. Raw `userId` shown everywhere instead of friendly names. | `CORE-103`, `UI-104`, `UI-105`, `UI-204` |
| `lib/ui/add_expense_sheet.dart` (`AddExpenseSheet`) | Create-only modal sheet with 5 `SplitMode` segments. | 1. No edit mode (`expenseToEdit`) or delete button.<br>2. Single-payer dropdown only (no multi-payer UI).<br>3. No participant checkboxes.<br>4. **`_notesController` orphaned**: initialized (line 24) & submitted (line 148), **never rendered in `build()`**.<br>5. No Date Picker UI.<br>6. No live remaining-amount validation.<br>7. Raw `member` IDs rendered in dropdowns/labels. | `UI-104` |
| `lib/ui/theme.dart` (`FairLedgerTheme`) | Material 3 indigo/slate light & dark themes (`seedColor = 0xFF3F51B5`). | Compliant with clean-room IP; needs `ThemeMode` wiring from `settingsProvider` in `lib/main.dart` (`FEAT-P1-10`). | `UI-203` |
| `test/*` | `debt_simplifier_test.dart`, `hlc_test.dart`, `split_calculator_test.dart`. | Missing `money_test.dart`, `local_database_test.dart`, `ledger_coordinator_test.dart`, and `widget_test.dart`. | `QA-107`, `QA-108` |

---

## 2. End-to-End System Architecture & Data Flow

FairLedger uses a **Local-First Event-Sourced Architecture** where SQLite (`sqflite`) is the single source of truth for UI reads/writes, and remote backends sit behind the `SyncRepository` port.

### 2.1 Component & Backend Topology

```mermaid
flowchart TB
    subgraph UI["Presentation Layer (lib/ui/)"]
        Home["HomeShell (Groups / Friends / Activity / Cloud)"]
        Group["GroupDetailScreen & FriendDetailScreen"]
        Sheets["AddExpenseSheet / SettleUpSheet / ItemizedSplitSheet"]
        Settings["SettingsScreen / AnalyticsScreen / Export"]
    end

    subgraph State["State Layer (lib/state/)"]
        LedgerN["LedgerNotifier (ledgerProvider)"]
        SettingsP["SettingsNotifier (settingsProvider)"]
    end

    subgraph Domain["Pure Domain Layer (lib/domain/)"]
        Models["Immutable Models + SyncOperation"]
        Math["Money + SplitCalculator + DebtSimplifier"]
        HLC["HlcTimestamp (Causal Ordering)"]
    end

    subgraph Data["Data & Sync Layer (lib/data/)"]
        Coord["LedgerCoordinator (Single-Flight Mutex + Validator)"]
        DB["LocalDatabase (SQLite v1..v4 + Outbox + Cursors)"]
        OCR["On-Device ML Kit OCR & Image Compressor"]
        FX["Frankfurter/ECB FX Client (Zero-PII)"]
        Port["<<interface>> SyncRepository"]
        Drive["GoogleDriveSyncRepository (Default $0, drive.file)"]
        Enc["EncryptedSyncRepository Decorator (Phase 3 E2EE)"]
        GCP["GcpFirestoreSyncRepository (Phase 3 Opt-In BYO-GCP)"]
    end

    UI --> State
    State --> Coord
    State --> Math
    Coord --> Domain
    Coord --> DB
    Coord --> Port
    Port --> Enc
    Enc --> Drive
    Enc --> GCP
    UI --> OCR
    Coord --> FX
```

### 2.2 Write & Sync Data Flow (Local-First + HLC + `drive.file`)

```mermaid
sequenceDiagram
    autonumber
    actor U as User (Device A)
    participant UI as Flutter UI
    participant Coord as LedgerCoordinator
    participant DB as LocalDatabase (SQLite)
    participant Drive as Google Drive (drive.file)

    U->>UI: Create / Edit / Soft-Delete Expense
    UI->>Coord: recordExpense / updateExpense / deleteExpense
    Coord->>Coord: Validate integer math & advance HlcTimestamp
    Coord->>DB: Single Transaction: upsertExpenseLww + enqueueOutbox
    DB-->>UI: Refresh LedgerState (instant offline feedback)

    Note over Coord,Drive: Triggered on Sync tap / resume / workmanager
    U->>Coord: syncAll() [acquires single-flight mutex]
    Coord->>DB: Read pending sync_outbox + sync_cursors per group
    Coord->>Drive: Ensure group container & member fixed-ID ops file
    Drive-->>Coord: Return current fileId + headRevisionId
    Coord->>Drive: Pull unseen ops from other members' fixed-ID files (If-None-Match / cursor)
    Coord->>Coord: Validate schemaVersion, math invariants, tombstones
    Coord->>DB: Atomic Transaction per batch: upsert*Lww + markOpApplied + update sync_cursors
    Coord->>Drive: Update local member's fixed-ID ops_<memberKey>.json (If-Match headRevisionId)
    alt 412 Precondition Failed (another device of same user updated simultaneously)
        Drive-->>Coord: 412 Conflict
        Coord->>Drive: Re-pull own ops file, merge unseen ops, retry update with new revision
    end
    Coord->>DB: clearOutboxIds(uploaded)
    Coord-->>UI: SyncReport + refresh balances & badge
```

---

## 3. Formal Architectural Decision Records (ADRs)

---

### ADR-001: Multi-User Google Drive Sync under `drive.file` Scope

- **Status:** Accepted (Resolves `R2` Item 1 & `FEAT-P1-09`)
- **Context:**
  - `GoogleDriveSyncRepository` currently requests `https://www.googleapis.com/auth/drive.file` and creates a brand-new `ops_${safeAuthor}_$lastHlc.json` file on every `pushOperations()` call, while `discoverSharedGroupContainers()` queries `sharedWithMe = true`.
  - **Root Platform Constraint**: Under Google Drive's `drive.file` scope, an authenticated user's token can **only** access:
    1. Files/folders created **by that user** using this app's OAuth client, OR
    2. Files/folders **explicitly opened/selected by that user** via Google Picker / Drive open-file intent.
  - Consequently, Member B's new `ops_memberB_<hlc>.json` files are invisible to Member A's `drive.file` token, and `sharedWithMe = true` returns empty for Member B unless Member B explicitly opens the shared container/files.
- **Options Evaluated:**
  1. **Option A — Fixed-ID Appendable Per-Member Op File + Pre-Provisioned Slots + Picker/Invite Handshake**:
     - Each group has one shared folder (`FairLedger_Groups/group_<groupId>/`), **one pre-provisioned fixed-ID snapshot file** (`snapshot.json`), **one group manifest** (`group_manifest.json`), and **one fixed-ID op file per member** (`ops_<memberKey>.json`, where `<memberKey>` is a URL-safe SHA-256 prefix of normalized email, e.g., 16 hex chars).
     - When Creator (Member A) creates a group or invites Member B, Member A's app creates `snapshot.json`, `group_manifest.json`, and `ops_<memberBKey>.json` inside the group folder (if not yet present), grants `writer` permission to Member B on the folder and those fixed-ID files, and generates an **Invite Payload / Deep Link** (`fairledger://join?v=1&g=<groupId>&f=<driveFolderId>&s=<snapshotFileId>&n=<base64Name>`).
     - **Why Pre-Provisioned Fixed-ID Files Solve `drive.file`**:
       - Because Member A *created* `snapshot.json` and `ops_<memberBKey>.json` (and every member's op file they invite), Member A's `drive.file` token permanently retains read access to all of them without repeated Picker prompts.
       - When Member B taps `"Join Shared Group"` (or opens the invite link), Member B opens the shared folder and its fixed-ID files (`snapshot.json` + `ops_<memberKey>.json`) **once** via Google Picker (`webview_flutter` Google Picker OAuth flow) -> Google binds Member B's `drive.file` grant to those fixed-ID resources.
       - On every subsequent sync or compaction, members update **the exact same `fileId`s** (`files.update` via raw byte-level `readMemberLog` / `writeMemberLog` with `headRevisionId` CAS) instead of creating new files, so peers never receive `404` errors on newly compacted snapshots or new ops!
       - Cost: **$0/month**, zero central servers, **no CASA Tier 2/3 security audit** required.
  2. **Option B — BYO-GCP Firestore Primary + Drive Receipts/Backup**:
     - Excellent real-time UX, but requires every group creator to provision a GCP/Firebase project, enable Firestore, and deploy security rules—an unacceptable barrier for 99% of non-technical mobile users in Phase 1.
  3. **Option C — Broad `https://www.googleapis.com/auth/drive` Scope**:
     - Eliminates Picker handshake, **but** triggers Google's Restricted Scope verification requiring an annual paid third-party **CASA Tier 2/3 security assessment** (violating the $0 forever charter) and requests invasive read/write access to all of a user's unrelated Drive files.
- **Decision:** Adopt **Option A** as the **default $0 zero-setup sync protocol (`GoogleDriveSyncRepository`)**, and support **Option B** as an **opt-in Phase 3 adapter (`GcpFirestoreSyncRepository` via ADR-008)**. Strictly reject Option C.
- **Detailed Protocol Specification:**
  1. **Drive File Naming & `appProperties`**:
     - Root folder: `FairLedger_Groups` (`mimeType: application/vnd.google-apps.folder`).
     - Group folder: `group_<groupId>` with `appProperties: {'flType': 'groupFolder', 'flGroupId': groupId}`.
     - Per-member op file: `ops_<memberKey>.json` with `appProperties: {'flType': 'memberOps', 'flGroupId': groupId, 'flAuthorHash': memberKey, 'flCompactionEpoch': '0'}`.
     - Fixed-ID compacted snapshot file (pre-provisioned at group creation): `snapshot.json` with `appProperties: {'flType': 'snapshot', 'flGroupId': groupId, 'flCompactionEpoch': '0'}`.
     - Group manifest: `group_manifest.json` storing `groupId`, `name`, `snapshotFileId`, `memberFileMap: {memberKey: fileId}`, and optional `memberDisplayNames: {email: displayName}` for friendly remote names (`FEAT-P1-07`).
  2. **Invite, Offline Reconciliation & Join Handshake**:
     - **Invite**: `_showInviteDialog` validates/normalizes email, adds email to `group.memberIds` locally immediately (even offline), calls `ensureMemberOpFile(groupId, email)` + `permissions.create(role: 'writer', emailAddress: email)` when online, and generates a copyable Invite Code/URI (`fairledger://join?...` via `app_links` or manual Invite Code paste).
     - **Offline Invite Reconciliation (`syncAll()`)**: During every `syncAll()`, `LedgerCoordinator` inspects each synced group's `memberIds` (excluding `'local_me'`) against `sync_cursors` / `group_manifest.json` `memberFileMap`. For any member lacking a provisioned `ops_<memberKey>.json`, `syncAll()` automatically calls `ensureMemberOpFile` + `inviteMemberByEmail` before pushing/pulling, ensuring offline invites receive Drive permissions and op files on reconnect.
     - **Join**: Member B uses `"Join Shared Group"` (paste Invite Code or open `fairledger://join` deep link) -> launches Google Picker (`webview_flutter` authenticated with `google_sign_in` access token + free Google Picker API Key) for the shared folder, `snapshot.json`, and member op files -> records `driveFolderId` and `sync_cursors` rows -> pulls `snapshot.json` (if epoch > 0) and member ops into local SQLite.
     - **Edge Case — Non-Creator Adds Member C**: If Member B adds Member C while Member A originally created the folder, Member B creates `ops_<memberCKey>.json` and updates `group_manifest.json`. When Member A detects an unseen `fileId` referenced in `group_manifest.json` or `upsertGroup` payload that returns HTTP 404 under `drive.file`, the UI surfaces a one-tap `"Authorize new member file in Google Drive"` prompt opening Picker filtered to that file.
  3. **Incremental Pull & `sync_cursors`**:
     - `sync_cursors` table tracks `(group_id, file_id)` -> `author_key`, `last_revision_id`, `last_md5`, `last_hlc`, `last_compaction_epoch` (`INTEGER NOT NULL DEFAULT 0`), `last_synced_millis`.
     - Pull fetches file metadata (`files.list` with `nextPageToken` pagination loop, `fields: 'nextPageToken, files(id, name, headRevisionId, md5Checksum, modifiedTime, appProperties)'`).
     - If `headRevisionId == cursor.last_revision_id`, `md5Checksum == cursor.last_md5`, and `flCompactionEpoch == cursor.last_compaction_epoch`, skip downloading the file completely (0 bytes transferred).
     - Otherwise read raw bytes (`readMemberLog`), decode/decrypt via active `SyncRepository` layer, validate `schemaVersion` & ops, apply unseen ops (`!hasAppliedOp(opId)`) inside a single SQLite transaction, and update `sync_cursors`.
  4. **Concurrent Push Handling & Byte-Level CAS Boundary (`readMemberLog` / `writeMemberLog`)**:
     - `GoogleDriveSyncRepository` implements raw byte-level `readMemberLog` (`files.get` + `headRevisionId`) and `writeMemberLog` (`files.update` with `If-Match: expectedRevisionId`, throwing `RemoteRevisionConflictException` on HTTP 412).
     - For plaintext groups, `GoogleDriveSyncRepository.pushOperations` decodes `{"schemaVersion": 2, "operations": [...]}` from `readMemberLog`, appends deduplicated `sync_outbox` ops, and writes via `writeMemberLog` (retrying up to 3 times on 412 with pull-merge-retry).
     - For E2EE-enabled groups (Phase 3, `ADR-008`), `EncryptedSyncRepository` owns the read-decrypt-merge-encrypt cycle using `readMemberLog` / `writeMemberLog`, so `GoogleDriveSyncRepository` **never** inspects or JSON-parses encrypted op payloads and zero PII/metadata ever reaches Drive in plaintext.
  5. **Snapshot Compaction (Fixed-ID `snapshot.json`)**:
     - When any `ops_<memberKey>.json` exceeds **500 operations** or **1.5 MB**, `LedgerCoordinator` updates the **pre-provisioned fixed-ID `snapshot.json`** (using `writeMemberLog` + `headRevisionId` CAS) with the latest LWW group/expense/settlement state and incremented `compactionEpoch = currentEpoch + 1`, then resets `ops_<memberKey>.json` to `[]` with `flCompactionEpoch = compactionEpoch`.
     - Because `snapshot.json` keeps the same `fileId` created at group setup, peers never hit 404. If a peer observes `remoteEpoch > cursor.last_compaction_epoch`, it downloads `snapshot.json` first, merges LWW state + `applied_ops`, and resets its cursor epoch cleanly.
  6. **Rate-Limit & Failure Modes**:
     - HTTP `429` / `403 userRateLimitExceeded` / `5xx`: retry with exponential backoff + jitter (`1s, 2s, 4s`, max 3 attempts) per sync run; abort remaining remote calls gracefully while keeping all local SQLite data and `sync_outbox` intact.
     - Single-flight mutex (`Future<SyncReport>? _inFlightSync`) ensures concurrent UI taps and background triggers coalesce without duplicate uploads.

---

### ADR-002: 1-on-1 Friend Ledgers Data Model

- **Status:** Accepted (Resolves `R2` Item 2 & `FEAT-P1-02`, `FEAT-P1-07`)
- **Context:** Users need quick 1-on-1 expenses with a friend without cluttering the `Groups` tab, while preserving seamless `SyncRepository` replication and cross-group balance aggregation on the `Friends` tab.
- **Options Evaluated:**
  1. **Option A — Canonical 2-Member Direct `ExpenseGroup` (`isDirect = true`)**:
     - Add `is_direct INTEGER NOT NULL DEFAULT 0` to `groups` (and `bool isDirect` to `ExpenseGroup`).
     - A 1-on-1 ledger is simply an `ExpenseGroup` with `category = GroupCategory.friends`, `isDirect = true`, and `memberIds.length == 2`.
     - Canonical ID generation: when both emails are known (signed in), `groupId = Uuid().v5(fairledgerDirectNamespace, sortedEmails.join('|'))` so both Alice and Bob derive the exact same deterministic `groupId` even if created offline simultaneously!
  2. **Option B — Nullable `group_id` on `expenses` & `settlements`**:
     - Requires changing `expenses.group_id` and `settlements.group_id` to nullable, writing separate null-group sync container logic, special-casing `applied_ops`/`sync_outbox`/`sync_cursors` (`group_id` nullable), and rewriting `DebtSimplifier` grouping logic.
- **Decision:** Adopt **Option A (Canonical 2-Member Direct `ExpenseGroup`)**.
- **Consequences & Invariants:**
  - `expenses.group_id` and `settlements.group_id` remain `NOT NULL` across all SQLite versions and `SyncOperation` payloads.
  - `_GroupsTab` filters `state.groups.where((g) => !g.isDirect)`.
  - `_FriendsTab` aggregates pairwise net balances per friend across **all** `state.groups` (both group and direct ledgers), and `FriendDetailScreen` launches `AddExpenseSheet` / `SettleUpSheet` against the canonical 1-on-1 `ExpenseGroup` (creating it lazily on first expense if it doesn't exist yet).
  - **Offline `'local_me'` Collision Rule**: If created while signed out (`'local_me'` + `'bob@gmail.com'`), it gets a temporary `isDirect = true` group; during `'local_me'` migration (`ADR-003`), if a canonical `v5(alice, bob)` direct group already exists (e.g., pulled from Drive), its expenses/settlements/outbox/cursors/applied ops are deterministically re-keyed into the canonical group inside the migration transaction.
  - **Canonical Drive-Container Ownership & Dual-Folder Split-Brain Reconciliation (`C3`)**:
    1. *Canonical Folder Creator Rule*: For a 2-member direct ledger `[emailA, emailB]` (sorted lexicographically), `emailA` (`memberIds.first`) is the designated canonical Drive folder creator when online. If `emailB` creates offline direct expenses first and syncs before joining `emailA`'s invite, `emailB` creates a temporary folder `F2`.
    2. *Deterministic Conflict Tie-Break*: Whenever `upsertGroupLww` or `joinGroupContainer` sees two distinct non-null `driveFolderId`s (`F1` vs `F2`) for the same `isDirect == true` `groupId`, the folder owned by the **lexicographically smaller `memberIds.first`** (or, if equal/unknown, earliest `createdAtMillis`, tie-broken lexicographically by `driveFolderId`) wins as `canonicalFolderId`.
    3. *Lossless Merge*: On reconciliation, the non-canonical device updates `group.driveFolderId = canonicalFolderId`, pulls any remote ops from the losing folder (if accessible), clears stale `sync_cursors` for the losing folder, and re-enqueues all local active + tombstone expenses/settlements for that `groupId` to `sync_outbox` so zero offline expenses are lost across `F1` vs `F2`.

---

### ADR-003: Offline `'local_me'` Identity Migration on First Google Sign-In

- **Status:** Accepted (Resolves `R2` Item 3 & `FEAT-P1-01`)
- **Context:** Users can use 100% of FairLedger offline before signing in, under `LedgerState.activeUserId == 'local_me'`. On first Google Sign-In, their local records must smoothly merge into their Google email without data loss, duplicate members, or broken math invariants.
- **Decision & Exact Atomic Flow:**
  1. **Detection Trigger**:
     - Immediately after `_sync.signIn()` returns a non-null `AppUser`, `LedgerNotifier.signInWithGoogle()` upserts `user` in `users` and queries `LocalDatabase.countLocalMeRecords()` (counting distinct groups, expenses, settlements, and outbox ops referencing `'local_me'`).
     - If all counts are `0`, complete sign-in silently with zero prompt.
     - If any count `> 0`, set `LedgerState.pendingMigrationSummary` (or return migration prompt metadata to UI) to display the modal `"Merge Offline Records?"` dialog before invoking `syncAll()`.
  2. **User Confirmation Paths**:
     - **`"Merge & Continue"`**: Calls `LedgerCoordinator.migrateLocalIdentity(user)`.
     - **`"Not Now"`**: Keeps `'local_me'` untouched (no partial mutations) and keeps the user signed in (`currentUser = user`). **Crucial Sync & UI Isolation Rules**:
       - `LedgerCoordinator.syncAll()` **must skip** all groups where `group.memberIds.contains('local_me')` and all `sync_outbox` rows where `authorId == 'local_me'`, guaranteeing `'local_me'` never leaks to Google Drive.
       - `_GroupsTab` and `_CloudTab` surface a persistent `"Unmerged Offline Data (N groups, M expenses) — Merge Now"` banner/action, and `_FriendsTab` excludes `'local_me'` as a friend entry until merged.
     - **`"Cancel Sign-In"`**: Aborts sign-in cleanly and leaves `activeUserId == 'local_me'`.
  3. **Atomic Single-Transaction SQLite Rewrite (`LocalDatabase.migrateLocalIdentity(String newUserId)`)**:
     Executed inside `database.transaction((txn) async { ... })`:
     - **Step 1 (`users`)**: Delete row where `id = 'local_me'` (after ensuring `newUserId` exists in `users`).
     - **Step 2 (`groups` + Direct-Group Re-Keying)**: For every group whose `member_ids_json` contains `'local_me'`, replace `'local_me'` with `newUserId`, deduplicate (`toSet()`), sort alphabetically, advance `hlc_timestamp` via `HlcTimestamp.nextLocal`, and update row. If `is_direct == 1` and canonical v5 `(newUserId, otherEmail)` differs from `tempGroupId`:
       - Re-home child rows to `canonicalGroupId` across `expenses.group_id`, `settlements.group_id`, `applied_ops.group_id`, and `sync_cursors.group_id` (dropping duplicate cursor rows on conflict).
       - Update `sync_outbox.group_id = canonicalGroupId` and rewrite `op_json` (`op.groupId` AND `payload['groupId']`), **deleting** any obsolete temporary `upsertGroup` outbox ops referencing `tempGroupId` and enqueuing one clean `upsertGroup` for `canonicalGroupId` (with canonical `driveFolderId` reconciliation per `ADR-002`).
     - **Step 3 (`expenses`)**: For every expense where `updated_by == 'local_me'` OR `payers_json` contains `'local_me'` OR `splits_json` contains `'local_me'`:
       - Replace `'local_me'` with `newUserId` in `payers_json` — **aggregating `paidMinor`** if `newUserId` already existed in `payers` so no duplicate `(userId)` entries occur and `sum(payers) == amountMinor` remains invariant.
       - Replace `'local_me'` with `newUserId` in `splits_json` — **aggregating `owedMinor`** if `newUserId` already existed in `splits` so `sum(splits) == amountMinor` remains invariant.
       - Replace `updated_by = newUserId`, advance `hlc_timestamp`.
     - **Step 4 (`settlements` + Self-Settlement Collision)**: Replace `from_user_id`, `to_user_id`, and `updated_by` `'local_me'` -> `newUserId`, advance `hlc_timestamp`. If a pre-existing offline settlement between `'local_me'` and `newUserId` produces `from_user_id == to_user_id == newUserId` after rewrite, **automatically soft-delete it** (`is_deleted = 1`, `to_user_id = 'self_merged_${settlement.id}'`, append `'[Auto-archived self-settlement during identity merge]'` to `note`) and **exclude** it from `sync_outbox` so `countLocalMeRecords() == 0` holds, `fromUserId != toUserId` never breaks remote validation, and net balances remain unaffected (`0`).
     - **Step 5 (`sync_outbox`)**: For every remaining queued op, rewrite `authorId` and recursive payload references `'local_me'` -> `newUserId`, update `op_json`, and update `hlc_timestamp`.
     - **Step 6 (Ensure Outbox Coverage for Migrated Groups)**: For migrated non-deleted/tombstone records not already queued, enqueue `upsertGroup` / `upsertExpense` / `upsertSettlement` so they sync to Drive on next `syncAll()`.
     - **Step 7 (Clock Re-Seed)**: Re-seed `LedgerCoordinator._clock` from `getMaxHlcTimestamp()`.
  4. **Idempotency & Account-Switch Safety**:
     - Because all `'local_me'` tokens are rewritten inside one atomic transaction, `countLocalMeRecords()` becomes `0` immediately upon commit. Re-signing in never prompts again.
     - Migration **exclusively** matches literal `'local_me'`. If User A signs out and User B signs in on the same device, User A's records (`userA@gmail.com`) are **never** auto-merged into User B (`userB@gmail.com`). Settings provides an explicit `"Clear Local Data"` option if switching accounts.

---

### ADR-004: Local Persistence Engine (`sqflite` vs Drift Reconciliation)

- **Status:** Accepted
- **Context:** `split_app_plan.md` originally suggested Drift, whereas the existing workspace (`pubspec.yaml` and `lib/data/local_database.dart`) uses `sqflite: ^2.3.3+1`.
- **Decision:** **Retain `sqflite`** as the local SQLite engine (paired with `sqflite_common_ffi` in `dev_dependencies` for fast, deterministic Dart VM unit/migration tests).
- **Rationale:**
  1. `sqflite` (BSD-3-Clause) is already implemented, tested in `LocalDatabase`, and carries zero `build_runner` code-generation overhead.
  2. Rewriting `LocalDatabase` to Drift provides no user-facing benefit in Phase 1 and would delay Sprint 1 sync and editing deliverables.
  3. All schema evolution (`v1 -> v2 -> v3 -> v4`), indexing, and atomic transaction invariants are cleanly enforced via explicit `onCreate` / `onUpgrade` DDL and DAO unit tests.

---

### ADR-005: Phase 2 Multi-Currency FX Cache & Snapshot Schema

- **Status:** Accepted (`FEAT-P2-01`)
- **Decision:**
  1. **Free Zero-PII FX Source**: Fetch daily reference rates from Frankfurter / European Central Bank (`https://api.frankfurter.app/latest?from=<BASE>`) using `http` (sending zero user identifiers, emails, or ledger data).
  2. **Local Cache Table (`fx_rates`, SQLite v3)**: Primary key `(base_currency, quote_currency, rate_date)` storing `rate_micros INTEGER NOT NULL` (`rate * 1_000_000`, e.g., `1.0850` -> `1085000`), `source TEXT NOT NULL`, `fetched_at_millis INTEGER NOT NULL`.
  3. **Immutable Expense Snapshot**: Add nullable `fx_base_currency TEXT`, `fx_quote_currency TEXT`, `fx_rate_micros INTEGER`, and `fx_rate_date TEXT` on `expenses` (and `Expense` model). Conversion from `sourceCurrency` (`amountMinor`, `sourceMinorDigits`) to `fxQuoteCurrency` (`targetMinorDigits`) uses pure integer rational scaling with half-up rounding (zero floating-point arithmetic, works for any `sourceMinorDigits` vs `targetMinorDigits`, e.g., `USD <-> JPY <-> KWD`):
     `numerator = amountMinor * fxRateMicros * pow10(targetMinorDigits)`
     `denominator = 1000000 * pow10(sourceMinorDigits)`
     `convertedMinor = (numerator + denominator ~/ 2) ~/ denominator`
  4. **Sync Compatibility**: `SyncOperation` bumps to `schemaVersion: 2` when Phase 2 fields are present; `fromJson` accepts both `schemaVersion: 1` and `2` seamlessly.

---

### ADR-006: Phase 2 Offline Receipt Queue & Itemized Line-Item Persistence

- **Status:** Accepted (`FEAT-P2-02`, `FEAT-P2-04`)
- **Decision:**
  1. **Receipt Queue Decoupling (`receipt_upload_queue`, SQLite v3)**:
     - Expenses save offline with `receiptLocalId` (UUID) and local compressed JPEG path (`<= 500 KB` via `flutter_image_compress`), while `sync_outbox` syncs the expense immediately without waiting for binary image upload.
     - `receipt_upload_queue` uploads `receipt_<receiptLocalId>.jpg` to the group's Drive folder when online, obtains `receiptDriveFileId`, updates the local `Expense`, and enqueues an updated `upsertExpense` sync op (LWW updates `receiptDriveFileId` on peers).
     - Peers download receipts on demand via `SyncRepository.downloadReceipt` (under `drive.file`, using `receipt_<receiptLocalId>.jpg` or `receiptDriveFileId` + Picker fallback if non-creator uploaded).
  2. **Itemized Line-Item Storage (`expenses.itemized_json`, SQLite v3 + `itemizedPayload` JSON)**:
     - Store `items` (`id`, `name`, `amountMinor`, `assignedMemberIds`) plus `taxMinor`, `tipMinor`, `discountMinor`, `splitExtrasProportionally` in `expenses.itemized_json` (SQLite v3 column) mapped 1-to-1 to `itemizedPayload` inside `Expense.toJson()` (`schemaVersion: 2`).
     - `Expense.splits` **always** holds the compiled exact integer `owedMinor` totals summing to `Expense.amountMinor`, guaranteeing backward compatibility with `DebtSimplifier` and Phase 1 math invariants.

---

### ADR-007: Phase 2 Recurring Expenses & Multi-Device Deduplication

- **Status:** Accepted (`FEAT-P2-05`)
- **Decision:**
  1. **Schema (`recurring_rules`, SQLite v3)**: Stores `id`, `group_id`, `owner_user_id`, `frequency` (`weekly`, `biweekly`, `monthly`, `yearly`), `anchor_day`, `next_due_millis`, `end_millis`, `occurrence_index`, `template_json`, `is_paused`, `is_deleted`, `hlc_timestamp`.
  2. **Deterministic Occurrence ID**: Each generated expense uses deterministic UUID v5:
     `expenseId = Uuid().v5(fairledgerRecurringNamespace, '${rule.id}:$occurrenceIndex')`.
  3. **Multi-Device Duplicate Prevention**: By default, only `rule.owner_user_id` auto-generates due occurrences on app open/foreground. Even if another device triggers catch-up generation offline, the deterministic `expenseId` ensures both devices produce the exact same `Expense.id` and converge cleanly via HLC LWW without duplicate charges.
  4. **Calendar Clamping**: Monthly generation preserves `anchor_day` (e.g., `31`) and clamps to `DateUtils.getDaysInMonth(year, month)` (`Jan 31 -> Feb 28/29 -> Mar 31 -> Apr 30`).

---

### ADR-008: Phase 3 Optional E2E Encryption & BYO-GCP Firestore Adapter

- **Status:** Accepted (`FEAT-P3-03`, `FEAT-P3-04`)
- **Decision:**
  1. **E2E Group Encryption (`EncryptedSyncRepository` Decorator)**:
     - Wraps any `SyncRepository` (`GoogleDriveSyncRepository` or `GcpFirestoreSyncRepository`) using the raw byte-level `readMemberLog` / `writeMemberLog` abstraction from `ADR-001` (`C1` boundary).
     - Cipher: **AES-256-GCM** (256-bit key, random 96-bit nonce per payload, 128-bit authentication tag) via `cryptography` (Apache-2.0).
     - Associated Authenticated Data (AAD): UTF-8 `"fairledger-v1|$groupId|$fileIdOrReceiptId"` to prevent cross-group ciphertext replay.
     - Wire envelope: For E2EE groups, `EncryptedSyncRepository` encrypts the **entire member op-log JSON** (and `snapshot.json`) into `{"encVersion": 1, "groupId": "...", "keyId": "...", "nonceB64": "...", "ciphertextB64": "...", "macB64": "..."}` via `writeMemberLog` (handling decrypt -> opId merge -> re-encrypt -> 412 revision retry inside `EncryptedSyncRepository`, so `GoogleDriveSyncRepository` never inspects plaintext fields and zero op metadata/PII leaks to Drive); receipts use binary header `FLENC1` + nonce + tag + ciphertext.
     - Local key storage: `flutter_secure_storage` (BSD-3-Clause) indexed by `groupId`.
     - Out-of-band exchange: QR code / secret URI fragment (`fairledger://key?g=<groupId>&k=<base64urlKey>`), never uploaded to Drive. Missing key blocks ingestion of encrypted ops with an actionable `"Scan or Enter Group Key"` prompt instead of JSON decode failure.
  2. **BYO-GCP Firestore Adapter (`GcpFirestoreSyncRepository`)**:
     - Implements `SyncRepository` using Firestore REST / official SDK against user-supplied runtime config (`projectId`, `apiKey`, `appId`, `databaseId`) stored in `sync_adapter_config`.
     - Firestore document model: `groups/{groupId}` (metadata + `memberIds`), `groups/{groupId}/ops/{opId}` (immutable `SyncOperation` docs), `groups/{groupId}/receipts/{receiptId}` (Drive or user GCS bucket).
     - Provides a copy-pasteable `firestore.rules` template restricting read/write to `request.auth != null && request.auth.token.email in get(/databases/$(database)/documents/groups/$(groupId)).data.memberIds`.
     - Swapped dynamically via Riverpod `syncRepoProvider` with zero changes to `lib/domain/` or expense entry UI.
