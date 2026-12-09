# FairLedger — Complete Engineering Ticket Backlog

**Document Status:** Approved Complete Backlog (Sprints 0–6)  
**Owner:** Software Architect (`architect`) & BA/Client (`ba_client`)  
**Traceability Rule:** Every `FEAT-P1-01`..`10`, `FEAT-P2-01`..`07`, and `FEAT-P3-01`..`05` maps to numbered tickets below, and every ticket is assigned to a Sprint (`0`–`6`), a Role Owner, Target Files/Symbols, Dependencies, and Objective Testable Acceptance Criteria.

---

## Summary Index by Sprint

| Sprint | Phase | Ticket IDs |
| :--- | :--- | :--- |
| **Sprint 0** | Planning & Architecture *(Completed)* | `BA-001`, `BA-002`, `ARCH-001`, `ARCH-002`, `ARCH-003`, `QA-001` |
| **Sprint 1** | Phase 1 MVP Core Part 1 *(Code & CI Done; `QA-109` physical 2-device E2E pending)* | `ARCH-101`, `ARCH-102`, `CORE-103`, `DOM-106`, `UI-104`, `UI-105`, `QA-107`, `QA-108`, `QA-109` |
| **Sprint 2** | Phase 1 MVP Core Part 2 *(Completed — CI Verified `d01b563`)* | `CORE-201`, `UI-202`, `UI-203`, `UI-204`, `QA-205` |
| **Sprint 3** | Phase 2 Pro Part 1 (FX, Receipts, OCR) *(Completed — CI Verified `db4e591`)* | `ARCH-301`, `CORE-302`, `CORE-303`, `CORE-304`, `UI-305`, `QA-306` |
| **Sprint 4** | Phase 2 Pro Part 2 (Itemized, Recurring, Charts, Export) *(Completed — CI Verified `62926bd`)* | `DOM-401`, `CORE-402`, `CORE-403`, `UI-404`, `UI-405`, `QA-406` |
| **Sprint 5** | Phase 3 Polish Part 1 (Widgets, Reminders/UPI, E2EE) *(Completed — CI Verified `b524dc4`)* | `ARCH-501`, `CORE-502`, `UI-503`, `QA-504` |
| **Sprint 6** | Phase 3 Polish Part 2 (BYO-GCP, Background Sync, i18n, Release) *(Completed — CI Verified `edbf86e`)* | `ARCH-601`, `CORE-602`, `UI-603`, `BA-604`, `QA-605` |

---

## Sprint 0: Planning, Architecture & Technical Confirmation *(Completed)*

### `BA-001` — Product Plan, Clean-Room & Zero-Limit Charter
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** All (`FEAT-P1-01`..`FEAT-P3-05`)
- **Role Owner:** `ba_client`
- **Target Files:** `docs/01_PRODUCT_PLAN.md`
- **Dependencies:** None
- **Objective Acceptance Criteria:**
  1. Documents target personas, clean-room IP/trademark rules (no Splitwise branding/palette/assets), permissive OSS license policy, zero-limit/zero-paywall charter, Google OAuth `drive.file` plan, and measurable NFRs. *(Verified Done)*

### `BA-002` — Complete 22-Feature Functional Specifications
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** `FEAT-P1-01`..`FEAT-P1-10`, `FEAT-P2-01`..`FEAT-P2-07`, `FEAT-P3-01`..`FEAT-P3-05`
- **Role Owner:** `ba_client`
- **Target Files:** `docs/02_FEATURE_SPECIFICATIONS.md`
- **Dependencies:** `BA-001`
- **Objective Acceptance Criteria:**
  1. Every feature has user story, functional rules, edge cases, UI/UX copy guidelines, and objective acceptance criteria aligned with `lib/` symbols. *(Verified Done)*

### `ARCH-001` — Codebase Gap Audit, System Architecture & ADRs 001–008
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** `FEAT-P1-01`, `FEAT-P1-02`, `FEAT-P1-09`, `FEAT-P2-01`, `FEAT-P2-02`, `FEAT-P2-04`, `FEAT-P2-05`, `FEAT-P3-03`, `FEAT-P3-04`
- **Role Owner:** `architect`
- **Target Files:** `docs/03_ARCHITECTURE_AND_ADRS.md`
- **Dependencies:** `BA-002`
- **Objective Acceptance Criteria:**
  1. Audits every existing file/symbol in `lib/` and `test/`.
  2. Resolves `drive.file` multi-user sync (ADR-001), 1-on-1 friend ledgers (ADR-002), `'local_me'` migration (ADR-003), `sqflite` vs Drift (ADR-004), and Phase 2/3 schemas (ADR-005..008). *(Verified Done)*

### `ARCH-002` — Confirmed Technical Development Guide & SQLite v1–v4 DDL
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** All (`FEAT-P1-01`..`FEAT-P3-05`)
- **Role Owner:** `architect`
- **Target Files:** `docs/04_TECHNICAL_DEVELOPMENT_GUIDE.md`
- **Dependencies:** `ARCH-001`
- **Objective Acceptance Criteria:**
  1. Confirms all dependencies + permissive OSS licenses, layer boundaries, complete v1–v4 SQLite DDL, Riverpod/Sync contracts, Android/iOS/OAuth prerequisites, and testing matrix. *(Verified Done)*

### `ARCH-003` — Complete Ticket Backlog, Sprint Plans & Documentation Index
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** All (`FEAT-P1-01`..`FEAT-P3-05`)
- **Role Owner:** `architect`
- **Target Files:** `docs/05_TICKET_BACKLOG.md`, `docs/06_SPRINT_PLANS.md`, `docs/README.md`
- **Dependencies:** `ARCH-002`
- **Objective Acceptance Criteria:**
  1. Breaks all 22 features into numbered tickets with zero orphans, sequences Sprints 0–6, preserves Sprint 1 kickoff ticket IDs, and builds an end-to-end traceability matrix. *(Verified Done)*

### `QA-001` — Cross-Document Completeness, Consistency & Traceability Audit
- **Phase / Sprint:** Pre-Dev / Sprint 0
- **Feature IDs:** All (`FEAT-P1-01`..`FEAT-P3-05`)
- **Role Owner:** `qa_tester`
- **Target Files:** `docs/01_*`..`06_*` (review only)
- **Dependencies:** `BA-001`, `BA-002`, `ARCH-001`, `ARCH-002`, `ARCH-003`
- **Objective Acceptance Criteria:**
  1. Zero orphaned `FEAT-*` IDs, zero unscheduled tickets, zero contradictions across BA/Architect docs, and 100% symbol alignment with `lib/`.

---

## Sprint 1: Phase 1 MVP Core Part 1 — Sync Resolution, Data Integrity, Editing & Friends *(Code & CI Done; `QA-109` Physical E2E Pending)*

### `ARCH-101` — Fixed-ID `drive.file` Multi-User Sync, SQLite v1->v2 Foundation, Cursors, Pagination & Sync Mutex
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-02`, `FEAT-P1-09`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`crypto`, `webview_flutter`, `app_links`), `lib/domain/models.dart` (`ExpenseGroup.isDirect`, `SyncOperation.schemaVersion`, optional `authorDisplayName`), `lib/data/local_database.dart` (`version: 2`, `onUpgrade` adding `groups.is_direct`, `sync_cursors`, `app_settings`, and 4 indexes, plus `sync_cursors` CRUD), `lib/data/sync_repository.dart` (`RemoteCursorState`, `RemoteMemberLog`, `RemoteRevisionConflictException`, `SyncPullResult`, `SyncRepository`), `lib/data/google_drive_sync_repository.dart` (`GoogleDriveSyncRepository`), `lib/data/ledger_coordinator.dart` (`LedgerCoordinator.syncAll`, `_inFlightSync` mutex)
- **Dependencies:** `ARCH-001`, `ARCH-002`
- **Objective Acceptance Criteria:**
  1. SQLite upgrades cleanly from v1 to v2 (`groups.is_direct`, `sync_cursors`, `app_settings`, and 4 indexes: `idx_expenses_group_date`, `idx_settlements_group_date`, `idx_sync_outbox_group_hlc`, `idx_applied_ops_group`) with zero data loss; `SyncOperation` exposes `schemaVersion` and optional `authorDisplayName`.
  2. Implements ADR-001 fixed-ID per-member op file (`ops_<memberKey>.json`), pre-provisioned fixed-ID `snapshot.json` (compacted in place with `compactionEpoch`—never creating unpredictable new snapshot files), `readMemberLog` / `writeMemberLog` byte-level Drive CAS (`headRevisionId` + 412 merge-retry), and Google Picker (`webview_flutter`) + `fairledger://join` (`app_links`) / Invite Code `joinGroupContainer` flow.
  3. `pullOperationsIncremental` loops `nextPageToken` until null and skips downloading files whose `headRevisionId`, `md5Checksum`, and `compactionEpoch` match `sync_cursors`.
  4. `LedgerCoordinator.syncAll()` removes the duplicate `pullOperations` pass, reconciles offline-invited `group.memberIds` against `sync_cursors`/`memberFileMap` (calling `ensureMemberOpFile` + `inviteMemberByEmail`), enforces `isDirect` canonical folder tie-breaking (`ADR-002`), and coalesces overlapping calls via `_inFlightSync` mutex.
  5. Adds exponential backoff retry (max 3 attempts) on HTTP 429/403 rate-limit responses.

### `ARCH-102` — HLC Startup Seeding, Strict Remote Op Validation & Atomic `'local_me'` Migration
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-01`, `FEAT-P1-09`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/domain/hlc.dart` (`HlcTimestamp.parse`), `lib/data/local_database.dart` (`getMaxHlcTimestamp`, `countLocalMeRecords`, `migrateLocalIdentity`, `runInTransaction`), `lib/data/ledger_coordinator.dart` (`_ensureClockSeeded`, `_applyRemoteOp`, `migrateLocalIdentity`, unmerged `'local_me'` `syncAll` skip), `lib/state/ledger_providers.dart` (`LocalMigrationPrompt`, `LedgerNotifier.signInWithGoogle`, `confirmLocalMigration`)
- **Dependencies:** `ARCH-101`
- **Objective Acceptance Criteria:**
  1. `LedgerCoordinator` seeds `_clock` from `LocalDatabase.getMaxHlcTimestamp()` before minting any HLC timestamp after app restart.
  2. `_applyRemoteOp` executes inside a single SQLite transaction (`upsert*Lww` + `markOpApplied` + cursor update) and rejects invalid `schemaVersion`, invalid HLC, mismatched `groupId`, `amountMinor <= 0`, `sum(payers) != amountMinor`, `sum(splits) != amountMinor`, `fromUserId == toUserId`, or delete ops with `isDeleted != true`.
  3. `LocalDatabase.migrateLocalIdentity(newUserId)` atomically rewrites `'local_me'` across `users`, `groups.member_ids_json`, `expenses` (`payers_json`, `splits_json`, `updated_by`—aggregating duplicate member splits/payers), `settlements` (soft-deleting + archiving any self-settlement collision without pushing invalid `from == to` to `sync_outbox`), `sync_outbox` (`group_id` + `op_json`), `applied_ops`, and `sync_cursors` (including canonical v5 direct-group re-keying), leaving zero `'local_me'` rows.
  4. `LedgerNotifier.signInWithGoogle()` populates `pendingLocalMigration` when `countLocalMeRecords() > 0`; if `"Not Now"` is chosen, `syncAll()` skips `'local_me'` groups/ops so `'local_me'` never leaks to Drive, and Account A records are never merged into Account B on account switch.

### `CORE-103` — Models `copyWith`, Direct 1-on-1 Ledgers, Edit/Soft-Delete APIs & `simplifyDebts` Enforcement
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-02`, `FEAT-P1-04`, `FEAT-P1-05`, `FEAT-P1-06`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/domain/models.dart` (`Expense.copyWith`, `Settlement.copyWith`), `lib/domain/debt_simplifier.dart` (`DebtSimplifier.computeDirectPairwiseBalances`), `lib/data/ledger_coordinator.dart` (`createDirectFriendLedger`, `updateGroup`, `updateExpense`, `deleteExpense`, `updateSettlement`, `deleteSettlement`), `lib/state/ledger_providers.dart` (`LedgerState.users`, `LedgerState.visibleGroups`, corresponding `LedgerNotifier` methods)
- **Dependencies:** `ARCH-102`
- **Objective Acceptance Criteria:**
  1. `Expense.copyWith` and `Settlement.copyWith` preserve all fields accurately; `ExpenseGroup.isDirect` (`ARCH-101`) is surfaced cleanly via `LedgerState.visibleGroups`.
  2. `createDirectFriendLedger` creates deterministic UUID v5 `isDirect` groups for signed-in pairs and enforces `ADR-002` canonical folder ownership/reconciliation.
  3. `updateExpense`, `deleteExpense` (`isDeleted = true`), `updateSettlement`, `deleteSettlement` (`isDeleted = true`), and `updateGroup` advance HLC, persist via LWW, and enqueue corresponding `SyncOperation`s.
  4. `DebtSimplifier.computeDirectPairwiseBalances` computes unsimplified pairwise transfers when `group.simplifyDebts == false`.
  5. `LedgerNotifier` exposes `users` list (populated from local cache + optional `authorDisplayName` sync metadata) and all CRUD/invite/join methods cleanly.

### `DOM-106` — Harden `SplitCalculator` (`NaN`/`Infinity`, Zero-Remainder) & `Money.parseMajor` Precision
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-03`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/domain/money.dart` (`Money.parseMajor`), `lib/domain/split_calculator.dart` (`SplitCalculator.splitPercentage`, `splitShares`, `splitAdjustment`)
- **Dependencies:** `ARCH-002`
- **Objective Acceptance Criteria:**
  1. `Money.parseMajor` rejects inputs with non-digit characters or more fractional digits than `spec.minorDigits` (e.g., `"12.345"` USD, `"10.5"` JPY) by throwing `FormatException` instead of silently truncating.
  2. `SplitCalculator.splitPercentage` and `splitShares` explicitly reject `isNaN` and `isInfinite` weights with `ArgumentError`.
  3. `SplitCalculator.splitAdjustment` handles `remaining == 0` (when adjustments equal `totalMinor`) without throwing `Total amount must be positive`, while preserving `sum(splits.owedMinor) == totalMinor`.

### `UI-104` — Expense Detail, Edit/Delete Mode, Multi-Payer, Participant Checkboxes, Notes & Date Picker in `AddExpenseSheet`
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-03`, `FEAT-P1-04`, `FEAT-P1-05`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/display_name_helper.dart` (new shared resolver), `lib/ui/add_expense_sheet.dart` (`AddExpenseSheet`), `lib/ui/expense_detail_sheet.dart` (new), `lib/ui/group_detail_screen.dart` (expense tap, live `group` watch, `exp.category` empty guard, `simplifyDebts` toggle rendering)
- **Dependencies:** `CORE-103`, `DOM-106`
- **Objective Acceptance Criteria:**
  1. Tapping an expense in `GroupDetailScreen` opens `ExpenseDetailSheet` showing all payers, splits, date, notes, friendly display names, Edit, and Delete (confirmation dialog -> soft-delete tombstone).
  2. `AddExpenseSheet` supports `expenseToEdit` pre-population (including original `splitMode` & `shareValue`, formatting `shareValue.round()` via `Money` into major decimal strings for `SplitMode.exact` and `SplitMode.adjustment` rather than raw `shareValue.toString()`), `"Update Expense"` CTA, `"Multiple people paid"` multi-payer inputs, participant checkboxes (affecting `Equal`/`Adjustment`), rendered multiline Notes field, interactive Date Picker, and live remaining-amount validation banner.
  3. `GroupDetailScreen` watches live `state.groups` (instead of stale `widget.group`), enforces `group.simplifyDebts` (`DebtSimplifier.simplify` vs `computeDirectPairwiseBalances`), and renders `exp.category.isEmpty ? '?' : exp.category[0]` without throwing `RangeError`.

### `UI-105` — 4-Tab `HomeShell` (`Friends`), Direct 1-on-1 Ledgers, `SettleUpSheet`, Fixed Invite/Join UX, Migration Prompt & Unified `_ActivityTab`
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-01`, `FEAT-P1-02`, `FEAT-P1-06`, `FEAT-P1-07`, `FEAT-P1-08`, `FEAT-P1-09`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/home_shell.dart` (`HomeShell`, `_GroupsTab`, `_FriendsTab`, `_ActivityTab`, `_CloudTab`), `lib/ui/drive_picker_sheet.dart` (new `webview_flutter` Google Picker flow), `lib/ui/friend_detail_screen.dart` (new), `lib/ui/settle_up_sheet.dart` (new), `lib/ui/group_detail_screen.dart` (`_showInviteDialog`, Settlement History section)
- **Dependencies:** `ARCH-101`, `ARCH-102`, `CORE-103`, `UI-104`
- **Objective Acceptance Criteria:**
  1. `HomeShell` renders 4 `NavigationBar` tabs (`Groups`, `Friends`, `Activity`, `Google Cloud`); `_GroupsTab` hides `isDirect == true` ledgers and shows `"Join Shared Group"` (supporting `fairledger://join` via `app_links`, Invite Code paste, and `DrivePickerSheet` `drive.file` authorization).
  2. `_FriendsTab` aggregates cross-group + 1-on-1 net balances per friend using friendly display names (never raw `'local_me'`, excluding unmerged `'local_me'` from friend entries); tapping a friend opens `FriendDetailScreen` with group breakdown and `"Add 1-on-1 Expense"` / `"Settle Up"`.
  3. `SettleUpSheet` allows editing payer, recipient (`from != to`), partial/custom amount, method (`Cash`/`UPI`/`Bank`/`Other`), date, and note; `GroupDetailScreen` shows Settlement History with tap-to-delete tombstone support.
  4. `_showInviteDialog` validates/normalizes email, updates `group.memberIds` immediately, generates copyable Invite Code/Link, and shows success/error `SnackBar`s.
  5. `_CloudTab` / `HomeShell` displays `"Merge Offline Records?"` modal on first sign-in when `pendingLocalMigration != null` and surfaces an unmerged offline data `"Merge Now"` banner if deferred (`"Not Now"`).
  6. `_ActivityTab` displays expenses, settlements, and `isDeleted == true` tombstones chronologically with friendly display names.

### `QA-107` — Domain, SQLite v1->v2 Persistence & Coordinator Sync/Conflict Test Suite
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-01`, `FEAT-P1-02`, `FEAT-P1-03`, `FEAT-P1-04`, `FEAT-P1-05`, `FEAT-P1-06`, `FEAT-P1-09`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `pubspec.yaml` (`sqflite_common_ffi` in `dev_dependencies`), `test/money_test.dart` (new), `test/split_calculator_test.dart` (extend), `test/debt_simplifier_test.dart` (extend), `test/local_database_test.dart` (new), `test/ledger_coordinator_test.dart` (new)
- **Dependencies:** `ARCH-101`, `ARCH-102`, `CORE-103`, `DOM-106`
- **Objective Acceptance Criteria:**
  1. `money_test.dart` & `split_calculator_test.dart` verify over-precision `FormatException`, `NaN`/`Infinity` rejection, and `remaining == 0` adjustment splits.
  2. `local_database_test.dart` (`sqflite_common_ffi`) verifies v1->v2 migration with existing rows, indexes, LWW HLC rules, and atomic `'local_me'` migration (including duplicate member/payer/split consolidation).
  3. `ledger_coordinator_test.dart` (with in-memory Fake `SyncRepository`) verifies HLC restart clock seeding, single-flight sync mutex, zero duplicate `pullOperations` calls, cursor skipping, tombstone conflict convergence, and rejection of malformed remote ops.

### `QA-108` — Phase 1 Core Widget Test Suite
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-03`, `FEAT-P1-04`, `FEAT-P1-05`, `FEAT-P1-06`, `FEAT-P1-07`, `FEAT-P1-08`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/widget_test.dart` (new)
- **Dependencies:** `UI-104`, `UI-105`
- **Objective Acceptance Criteria:**
  1. Verifies 4-tab navigation in `HomeShell`, exclusion of `isDirect` groups from `_GroupsTab`, and cross-group balance on `_FriendsTab`.
  2. Verifies `GroupDetailScreen` `simplifyDebts` toggle rendering, empty `exp.category` safety, and Settlement History display.
  3. Verifies `AddExpenseSheet` create/edit modes, multi-payer validation, participant checkboxes, rendered Notes field, and `SettleUpSheet` validation.

### `QA-109` — Platform Scaffolding & 2-Account `drive.file` E2E Verification Matrix
- **Phase / Sprint:** Phase 1 / Sprint 1
- **Feature IDs:** `FEAT-P1-09`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `docs/QA_DRIVE_E2E_MATRIX.md` (or test report), `android/`, `ios/` (once generated in Flutter environment)
- **Dependencies:** `UI-105`, `QA-107`, `QA-108`
- **Objective Acceptance Criteria:**
  1. Documents and executes `flutter create . --org dev.fairledger --project-name fairledger` + OAuth SHA-1/URL scheme setup on a Flutter-equipped host.
  2. Executes 2-Google-Account manual matrix (Create Group -> Invite -> Picker Join -> Offline edits on both devices -> Bidirectional Sync -> Verify identical balances & 0 duplicate downloads on re-sync).

---

## Sprint 2: Phase 1 MVP Completion — Search, Settings, Group Editing & MVP Gate *(Completed — CI Verified `d01b563`)*

### `CORE-201` — Settings Persistence (`app_settings`) & Riverpod `settingsProvider`
- **Phase / Sprint:** Phase 1 / Sprint 2
- **Feature IDs:** `FEAT-P1-10`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/data/local_database.dart` (`getSetting`, `setSetting`), `lib/state/settings_provider.dart` (new `SettingsState`, `SettingsNotifier`, `settingsProvider`), `lib/main.dart` (wire `themeMode`)
- **Dependencies:** `CORE-103`
- **Objective Acceptance Criteria:**
  1. Persists `themeMode` (`system`/`light`/`dark`), `defaultCurrency`, and user profile `displayName` in SQLite `app_settings` & `users` across restarts.
  2. `FairLedgerApp` in `lib/main.dart` reacts immediately to `settingsProvider.themeMode`.

### `UI-202` — Search Bars & Filter Chips (`Groups`, `GroupDetail`, `Activity`)
- **Phase / Sprint:** Phase 1 / Sprint 2
- **Feature IDs:** `FEAT-P1-10`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/home_shell.dart` (`_GroupsTab`, `_ActivityTab`), `lib/ui/group_detail_screen.dart`
- **Dependencies:** `UI-105`
- **Objective Acceptance Criteria:**
  1. `_GroupsTab` supports live name search and `"Hide settled groups"` toggle without altering actual balances.
  2. `GroupDetailScreen` and `_ActivityTab` support substring search (title/notes) plus category and date-range (`All`, `This Month`, `Last Month`) filter chips.

### `UI-203` — `SettingsScreen`, Theme Switcher, Sign-Out Guard & `_CloudTab` Sync Status Polish
- **Phase / Sprint:** Phase 1 / Sprint 2
- **Feature IDs:** `FEAT-P1-01`, `FEAT-P1-10`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/settings_screen.dart` (new), `lib/ui/home_shell.dart` (AppBar gear icon, `_CloudTab` last-synced relative time, pending outbox summary, deferred `'local_me'` merge banner)
- **Dependencies:** `CORE-201`, `UI-105`
- **Objective Acceptance Criteria:**
  1. `SettingsScreen` allows editing display name, default currency, theme mode (`System`/`Light`/`Dark`), viewing clean-room Privacy & Zero-Limit Charter, and triggering deferred `'local_me'` merge if declined earlier.
  2. Tapping Sign Out when `pendingOutboxCount > 0` shows a confirmation warning before signing out.
  3. `_CloudTab` displays accurate last-synced timestamp and pending upload count.

### `UI-204` — Group Edit Dialog, Per-Group Balance Cards & `simplifyDebts` Toggle UI
- **Phase / Sprint:** Phase 1 / Sprint 2
- **Feature IDs:** `FEAT-P1-02`, `FEAT-P1-05`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/home_shell.dart` (`_GroupsTab` per-group net balance badge, Create Group email validation & normalization), `lib/ui/group_detail_screen.dart` (Group Settings edit modal with `simplifyDebts` switch)
- **Dependencies:** `CORE-103`, `UI-104`, `UI-105`
- **Objective Acceptance Criteria:**
  1. Create Group dialog validates email format, normalizes lowercase, deduplicates creator, and blocks empty group names with inline error.
  2. `_GroupsTab` group cards show active user's net standing in that group per currency.
  3. Group Settings modal in `GroupDetailScreen` lets users edit name, category, default currency, and toggle `simplifyDebts` with immediate UI update & sync op emission.

### `QA-205` — Phase 1 MVP Regression, Airplane-Mode Soak & Release Gate Audit
- **Phase / Sprint:** Phase 1 / Sprint 2
- **Feature IDs:** `FEAT-P1-01`..`FEAT-P1-10`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/widget_test.dart` (extend for Search/Settings/GroupEdit), `test/ledger_coordinator_test.dart`
- **Dependencies:** `UI-202`, `UI-203`, `UI-204`
- **Objective Acceptance Criteria:**
  1. `flutter analyze` passes with 0 errors/warnings and `flutter test` passes 100%.
  2. Verifies > 25 groups and > 60 expenses created offline in one session with zero limits/throttling, plus clean-room branding check (zero Splitwise references).

---

## Sprint 3: Phase 2 Pro Part 1 — Multi-Currency FX, Receipt Drive Upload & On-Device OCR *(Completed — CI Verified `db4e591`)*

### `ARCH-301` — SQLite v2->v3 Migration & `SyncOperation` `schemaVersion: 2` Codec
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-01`, `FEAT-P2-02`, `FEAT-P2-04`, `FEAT-P2-05`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/domain/models.dart` (`Expense` `fxBaseCurrency`, `fxQuoteCurrency`, `fxRateMicros`, `fxRateDate`, `receiptLocalId`, `itemizedPayload`, `recurringRuleId`; `SyncOperation` v2 codec), `lib/data/local_database.dart` (`version: 3`, `onUpgrade` adding `fx_rates`, `receipt_upload_queue`, `recurring_rules`, and new `expenses` columns including `fx_quote_currency` & `itemized_json` mapped 1-to-1 to JSON `itemizedPayload`), `lib/data/ledger_coordinator.dart` (v1/v2 validation)
- **Dependencies:** `QA-205`
- **Objective Acceptance Criteria:**
  1. v2->v3 migration preserves all existing Phase 1 data and creates `fx_rates`, `receipt_upload_queue`, `recurring_rules`, and `expenses` columns (`fx_base_currency`, `fx_quote_currency`, `fx_rate_micros`, `fx_rate_date`, `receipt_local_id`, `itemized_json`, `recurring_rule_id`) idempotently, mapping `itemized_json` <-> `itemizedPayload`.
  2. `SyncOperation` seamlessly decodes both `schemaVersion: 1` and `schemaVersion: 2` payloads.

### `CORE-302` — Full ISO-4217 Catalog & Free ECB/Frankfurter `FxRateService`
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-01`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/domain/money.dart` (full ISO-4217 `CurrencySpec`, `convertWithMicros` integer helper), `lib/data/fx_rate_service.dart` (new `FxRateService`), `lib/state/ledger_providers.dart` (`fxRateServiceProvider`)
- **Dependencies:** `ARCH-301`
- **Objective Acceptance Criteria:**
  1. `CurrencySpec` supports all standard ISO-4217 currencies with exact `minorDigits` (`0`, `2`, `3`).
  2. `FxRateService` fetches daily rates from Frankfurter/ECB with zero PII, caches in `fx_rates`, falls back to most recent cached rate or manual rate offline, and never mutates historical expense snapshots.
  3. Integer rational conversion handles cross-decimal currencies (e.g., `JPY` <-> `USD` <-> `KWD`) deterministically.

### `CORE-303` — On-Device Receipt Compression, `receipt_upload_queue` & Drive Download
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-02`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`flutter_image_compress`), `lib/data/receipt_service.dart` (new), `lib/data/sync_repository.dart` (`downloadReceipt`), `lib/data/google_drive_sync_repository.dart`, `lib/data/ledger_coordinator.dart` (flush receipt queue during `syncAll`)
- **Dependencies:** `ARCH-301`
- **Objective Acceptance Criteria:**
  1. Compresses captured images on-device to `<= 500 KB` JPEG (max 1600px) and stores in local cache immediately offline.
  2. `syncAll()` uploads pending queue items to the group's Drive container, records `receiptDriveFileId`, and emits an updated LWW `upsertExpense` op.
  3. `downloadReceipt` fetches and locally caches remote Drive receipts for group members.

### `CORE-304` — Free 100% On-Device Receipt OCR Service (ML Kit)
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-03`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`google_mlkit_text_recognition`), `lib/data/receipt_ocr_service.dart` (new `OcrReceiptDraft`, `OcrLineItem`, `ReceiptOcrService`)
- **Dependencies:** `CORE-303`
- **Objective Acceptance Criteria:**
  1. Runs `TextRecognizer` 100% on-device with zero network calls and zero scan limits.
  2. Parses candidate merchant, date, subtotal, tax, tip, grand total (minor units), and line items; degrades gracefully on blank/blurry images without throwing unhandled exceptions.

### `UI-305` — Multi-Currency Chip, Receipt Attach/Viewer & OCR Review UI
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-01`, `FEAT-P2-02`, `FEAT-P2-03`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/add_expense_sheet.dart` (currency picker, FX rate/override chip, `"Attach Receipt"`, `"Scan Receipt (On-Device)"`), `lib/ui/ocr_review_sheet.dart` (new), `lib/ui/receipt_viewer_screen.dart` (new pinch-zoom viewer), `lib/ui/expense_detail_sheet.dart`, `lib/ui/group_detail_screen.dart` (optional converted base-currency summary toggle + receipt icon)
- **Dependencies:** `CORE-302`, `CORE-303`, `CORE-304`
- **Objective Acceptance Criteria:**
  1. Users can override expense currency, edit/confirm FX snapshot rate, attach unlimited receipts offline, and launch full-screen pinch-to-zoom receipt viewer.
  2. `"Scan Receipt"` opens `OcrReviewSheet` for human confirmation before populating `AddExpenseSheet` fields.

### `QA-306` — Phase 2 Part 1 Tests (v2->v3 Migration, FX Snapshot, Receipt Queue & Offline OCR)
- **Phase / Sprint:** Phase 2 / Sprint 3
- **Feature IDs:** `FEAT-P2-01`, `FEAT-P2-02`, `FEAT-P2-03`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/local_database_test.dart`, `test/fx_rate_service_test.dart` (new), `test/receipt_ocr_parser_test.dart` (new), `test/ledger_coordinator_test.dart`
- **Dependencies:** `UI-305`
- **Objective Acceptance Criteria:**
  1. Verifies v2->v3 migration, FX snapshot immutability when cache updates, integer rounding across `JPY`/`USD`/`KWD`, offline receipt queue upload-then-LWW-sync, and OCR text-line parser edge cases.

---

## Sprint 4: Phase 2 Pro Part 2 — Itemized Splits, Recurring Bills, Charts & Export/Backup *(Completed — CI Verified `62926bd`)*

### `DOM-401` — `ItemizedSplitCalculator` & Line-Item Persistence
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-04`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/domain/itemized_split_calculator.dart` (new `ReceiptItemInput`, `ItemizedSplitCalculator`), `lib/domain/models.dart` (`ItemizedReceiptPayload`)
- **Dependencies:** `ARCH-301`
- **Objective Acceptance Criteria:**
  1. Splits shared items equally among assignees and distributes tax, tip, and discount proportionally (or equally if toggled) via Hamilton largest-remainder method.
  2. Guarantees `sum(splits.owedMinor) == grandTotalMinor` for 100% of inputs and compiles into `Expense.splits` + `itemizedPayload`.

### `CORE-402` — `RecurringExpenseEngine` & Multi-Device Deterministic Deduplication
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-05`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/data/recurring_expense_engine.dart` (new), `lib/data/local_database.dart` (`recurring_rules` CRUD), `lib/data/ledger_coordinator.dart` (`generateDueRecurringExpenses`), `lib/state/ledger_providers.dart`
- **Dependencies:** `ARCH-301`
- **Objective Acceptance Criteria:**
  1. Computes monthly dates clamping `anchor_day` (e.g., Jan 31 -> Feb 28/29 -> Mar 31 -> Apr 30).
  2. Generates deterministic UUID v5 `expenseId = v5(namespace, '${rule.id}:$occurrenceIndex')` on due check so multiple devices never create duplicate bills.
  3. Supports pause, resume, edit, and soft-delete of rules without deleting past generated expenses.

### `CORE-403` — `ExportService` (RFC-4180 CSV, Multi-Page PDF & Lossless JSON Backup/Restore)
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-07`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`csv`, `pdf`, `printing`, `share_plus`, `file_picker`), `lib/data/export_service.dart` (new), `lib/data/local_database.dart` (backup import merge transaction)
- **Dependencies:** `ARCH-301`
- **Objective Acceptance Criteria:**
  1. Exports exact integer-derived decimal currency strings to RFC-4180 UTF-8 CSV with spreadsheet formula-injection neutralization.
  2. Generates clean multi-page A4/Letter PDF summary (balances, settlement plan, itemized expenses/settlements).
  3. Exports lossless schema-versioned JSON and imports JSON backups on a fresh DB via HLC LWW merge with pre-import preview counts.

### `UI-404` — `ItemizedSplitSheet` & Recurring Schedule Management UI
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-04`, `FEAT-P2-05`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `lib/ui/itemized_split_sheet.dart` (new), `lib/ui/recurring_rules_sheet.dart` (new), `lib/ui/add_expense_sheet.dart` (`"Itemize Receipt"`, `"Repeat"` selector), `lib/ui/group_detail_screen.dart` (`"Recurring (N)"` chip)
- **Dependencies:** `DOM-401`, `CORE-402`, `UI-305`
- **Objective Acceptance Criteria:**
  1. `ItemizedSplitSheet` accepts manual or OCR-extracted items, allows assigning 1+ members per item, previews per-person subtotal + proportional tax/tip, and blocks unassigned items.
  2. `AddExpenseSheet` `"Repeat"` selector (`Never`, `Weekly`, `Every 2 Weeks`, `Monthly`, `Yearly`, optional end date) creates rules visible/manageable in `RecurringRulesSheet`.

### `UI-405` — `AnalyticsScreen` (`fl_chart`) & Export / Restore UI
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-06`, `FEAT-P2-07`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`fl_chart`), `lib/ui/analytics_screen.dart` (new), `lib/ui/group_detail_screen.dart` (Analytics & Export menu actions), `lib/ui/settings_screen.dart` (`"Export & Backup"` section)
- **Dependencies:** `CORE-403`, `UI-203`
- **Objective Acceptance Criteria:**
  1. `AnalyticsScreen` renders category donut, 6–12 month trend bar chart, and member summary excluding `isDeleted` expenses and `Settlement` transfers, with light/dark legible labels and clean empty state.
  2. Users can trigger CSV, PDF, Full JSON Export, and Restore JSON Backup via OS share sheet / file picker.

### `QA-406` — Phase 2 Part 2 Tests & Feature-Complete Free Parity Gate
- **Phase / Sprint:** Phase 2 / Sprint 4
- **Feature IDs:** `FEAT-P2-04`, `FEAT-P2-05`, `FEAT-P2-06`, `FEAT-P2-07`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/itemized_split_calculator_test.dart` (new), `test/recurring_expense_engine_test.dart` (new), `test/export_service_test.dart` (new), `test/widget_test.dart`
- **Dependencies:** `UI-404`, `UI-405`
- **Objective Acceptance Criteria:**
  1. Property tests verify `sum(splits) == grandTotalMinor` across randomized items/tax/tip/discounts.
  2. Tests verify Jan 31 monthly recurrence clamping, multi-device deterministic UUID v5 dedup, CSV formula escaping, valid PDF generation, and full JSON export -> fresh-DB import identical balance round-trip.

---

## Sprint 5: Phase 3 Polish Part 1 — Quick-Add Widgets, Reminders/UPI & E2E Encryption *(Completed — CI Verified `b524dc4`)*

### `ARCH-501` — SQLite v3->v4 Migration & `EncryptedSyncRepository` (AES-256-GCM + QR Key Wrap)
- **Phase / Sprint:** Phase 3 / Sprint 5
- **Feature IDs:** `FEAT-P3-02`, `FEAT-P3-03`, `FEAT-P3-04`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`cryptography`, `flutter_secure_storage`), `lib/data/local_database.dart` (`version: 4`: `group_keys`, `reminder_prefs`, `sync_adapter_config`), `lib/data/encrypted_sync_repository.dart` (new decorator), `lib/data/key_vault_service.dart` (new)
- **Dependencies:** `QA-406`
- **Objective Acceptance Criteria:**
  1. SQLite upgrades v3->v4 idempotently with `group_keys`, `reminder_prefs`, and `sync_adapter_config`.
  2. `EncryptedSyncRepository` uses the byte-level `readMemberLog` / `writeMemberLog` CAS boundary (`ARCH-101`) to encrypt entire op logs (`encVersion: 1`, AES-256-GCM + AAD) and receipt bytes (`FLENC1`) before delegating to the underlying `SyncRepository` (so zero op metadata/PII leaks to Drive), storing keys exclusively in `flutter_secure_storage`.
  3. Missing `GroupKey` raises a typed `MissingGroupEncryptionKeyException` without corrupting SQLite or crashing JSON decode.

### `CORE-502` — Home Widget Data Bridge, Local Reminders & Payment Deep-Link Builder
- **Phase / Sprint:** Phase 3 / Sprint 5
- **Feature IDs:** `FEAT-P3-01`, `FEAT-P3-02`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`home_widget`, `flutter_local_notifications`, `url_launcher`), `lib/data/widget_bridge_service.dart` (new), `lib/data/reminder_service.dart` (new), `lib/domain/payment_link_builder.dart` (new)
- **Dependencies:** `ARCH-501`
- **Objective Acceptance Criteria:**
  1. `WidgetBridgeService` updates shared AppGroup/SharedPreferences summary on every ledger change and respects `"Hide amounts on home screen widget"` privacy setting.
  2. `ReminderService` schedules opt-in local notifications for due recurring bills and unsettled balance digests offline with zero push servers, degrading cleanly if OS permission is denied.
  3. `PaymentLinkBuilder` constructs valid `upi://pay?pa=...&pn=...&am=...&cu=INR&tn=FairLedger` URIs with exact 2-decimal major formatting.

### `UI-503` — Native Quick-Add Widgets, UPI Settle Flow & E2EE Group Key QR UI
- **Phase / Sprint:** Phase 3 / Sprint 5
- **Feature IDs:** `FEAT-P3-01`, `FEAT-P3-02`, `FEAT-P3-03`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`qr_flutter`, `mobile_scanner`), `android/` & `ios/` widget extensions, `lib/main.dart` (deep-link route for Quick Add / Settle Up), `lib/ui/settle_up_sheet.dart` (Pay via UPI + return-to-app `"Mark as Paid?"` confirmation), `lib/ui/e2ee_key_sheet.dart` (new QR display/scan), `lib/ui/settings_screen.dart` (widget privacy, reminders, payment handle)
- **Dependencies:** `CORE-502`
- **Objective Acceptance Criteria:**
  1. Tapping widget `"Quick Add"` or launcher shortcut opens `AddExpenseSheet` from cold start; privacy toggle masks amounts immediately.
  2. Returning from external UPI/payment app prompts confirmation before writing any `Settlement` (never auto-records).
  3. Group E2EE switch + `"Show Key QR"` / `"Scan Key QR"` wraps/unwraps `fairledger://key?...` cleanly and prompts when opening an encrypted group without a key.

### `QA-504` — Phase 3 Part 1 Tests (E2EE Ciphertext Verification, Key Errors, UPI & Widget Privacy)
- **Phase / Sprint:** Phase 3 / Sprint 5
- **Feature IDs:** `FEAT-P3-01`, `FEAT-P3-02`, `FEAT-P3-03`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/encrypted_sync_repository_test.dart` (new), `test/payment_link_builder_test.dart` (new), `test/widget_test.dart`
- **Dependencies:** `UI-503`
- **Objective Acceptance Criteria:**
  1. Inspects mock Drive payload bytes for E2EE groups and asserts plaintext titles, amounts, and emails are absent.
  2. Verifies Member B importing QR key decrypts ops/receipts, and missing key triggers recovery prompt without SQLite corruption.
  3. Verifies UPI URI formatting and non-auto-settlement guard.

---

## Sprint 6: Phase 3 BYO-GCP Adapter, Background Sync, i18n/a11y & Release Polish *(Completed — CI Verified `edbf86e`)*

### `ARCH-601` — `GcpFirestoreSyncRepository` (BYO-GCP Adapter) & Security Rules Template
- **Phase / Sprint:** Phase 3 / Sprint 6
- **Feature IDs:** `FEAT-P3-04`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `lib/data/gcp_firestore_sync_repository.dart` (new — Firestore v1 REST + Firebase IdentityToolkit REST per `ADR-008`, avoiding native gRPC bloat & `google-services.json` lock-in), `lib/state/ledger_providers.dart` (`syncRepoProvider` dynamic backend switch), `docs/BYO_GCP_FIRESTORE_RULES.md` (new template)
- **Dependencies:** `ARCH-501`
- **Objective Acceptance Criteria:**
  1. Implements `SyncRepository` against user-provided runtime Firebase/Firestore project config without breaking zero-setup Drive default.
  2. Switching `syncRepoProvider` requires zero changes to `lib/domain/` or expense entry UI.
  3. Invalid/incomplete BYO-GCP config fails gracefully with validation errors and supports one-tap revert to Google Drive.

### `CORE-602` — `workmanager` Background Outbox Sync Hardening
- **Phase / Sprint:** Phase 3 / Sprint 6
- **Feature IDs:** `FEAT-P3-05`
- **Role Owner:** `senior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`workmanager`), `lib/data/background_sync_worker.dart` (new), `lib/main.dart`
- **Dependencies:** `ARCH-601`
- **Objective Acceptance Criteria:**
  1. Periodic background task flushes `sync_outbox` only when signed in, network is available, and `pendingOutboxCount > 0`.
  2. Coordinates safely with foreground `LedgerCoordinator` sync mutex and never crashes when signed out.

### `UI-603` — BYO-GCP Advanced Settings UI, ARB Localization (i18n/RTL) & WCAG 2.1 AA Polish
- **Phase / Sprint:** Phase 3 / Sprint 6
- **Feature IDs:** `FEAT-P3-04`, `FEAT-P3-05`
- **Role Owner:** `junior_developer`
- **Target Files/Symbols:** `pubspec.yaml` (`flutter_localizations`), `l10n.yaml`, `lib/l10n/app_en.arb`, `lib/l10n/app_ar.arb`, `lib/ui/byo_gcp_settings_screen.dart` (new), `lib/ui/*` (extract strings, `Semantics` labels, 48x48dp touch targets, 200% text scaling overflow fixes)
- **Dependencies:** `ARCH-601`, `CORE-602`
- **Objective Acceptance Criteria:**
  1. Advanced Cloud Settings allows configuring/testing/reverting BYO-GCP project config.
  2. All user-visible strings use ARB localization; English and RTL Arabic (`ar`) render without clipping or overflow at 200% system font scale.
  3. All balance/sync/action controls include explicit `Semantics` labels and 48x48dp minimum touch targets.

### `BA-604` — Store Listings, Privacy Policy, Trademark Clearance & OAuth Verification Package
- **Phase / Sprint:** Phase 3 / Sprint 6
- **Feature IDs:** `FEAT-P3-05`
- **Role Owner:** `ba_client`
- **Target Files/Symbols:** `docs/STORE_AND_OAUTH_RELEASE_KIT.md` (new)
- **Dependencies:** `QA-504`
- **Objective Acceptance Criteria:**
  1. Prepares clean-room Play Store & App Store metadata, Privacy Policy, Data Safety / App Privacy answers, USPTO/WIPO trademark clearance checklist, and Google OAuth `drive.file` consent video script.

### `QA-605` — Final WCAG AA / RTL / BYO-GCP / Clean-Room IP & Production Release Gate
- **Phase / Sprint:** Phase 3 / Sprint 6
- **Feature IDs:** `FEAT-P3-04`, `FEAT-P3-05`
- **Role Owner:** `qa_tester`
- **Target Files/Symbols:** `test/a11y_l10n_test.dart` (new), `test/gcp_firestore_sync_test.dart` (new)
- **Dependencies:** `UI-603`, `BA-604`
- **Objective Acceptance Criteria:**
  1. `flutter analyze` and full `flutter test` pass with zero errors/warnings.
  2. Accessibility semantics, contrast (light & dark), 200% font scale, and RTL layout tests pass.
  3. 2-device BYO-GCP Firestore sync and final zero-limit / clean-room IP audit pass for Store & OAuth submission.
