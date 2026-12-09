# FairLedger — Sequenced Sprint Plans & End-to-End Traceability Matrix

**Document Status:** Approved Release Roadmap (Sprints 0–6)  
**Owner:** Software Architect (`architect`) & BA/Client (`ba_client`)  
**Scope:** Complete execution plan covering Phase 1 (Sprints 1–2), Phase 2 (Sprints 3–4), and Phase 3 (Sprints 5–6), anchored on Sprint 0 planning & architecture completion.

---

## 1. Roadmap Overview

| Sprint | Phase | Theme & Milestone | Tickets | Release Gate |
| :--- | :--- | :--- | :--- | :--- |
| **Sprint 0** | Pre-Dev | Product Plan, Feature Specs, ADRs, Tech Confirmation, Backlog & Audit *(Completed)* | `BA-001`, `BA-002`, `ARCH-001`, `ARCH-002`, `ARCH-003`, `QA-001` | Architecture & Planning Gate |
| **Sprint 1** | Phase 1 | Core Sync Resolution (`drive.file`), Integrity, Edit/Delete & Friends Tab *(Code & CI Done; `QA-109` physical E2E pending)* | `ARCH-101`, `ARCH-102`, `CORE-103`, `DOM-106`, `UI-104`, `UI-105`, `QA-107`, `QA-108`, `QA-109` | Core Sync & Editing Gate |
| **Sprint 2** | Phase 1 | Search, Filtering, App Settings, Group Editing & MVP Soak *(Completed — CI Run `47018401663`)* | `CORE-201`, `UI-202`, `UI-203`, `UI-204`, `QA-205` | **Phase 1 MVP Release Gate** *(Automated CI Passed)* |
| **Sprint 3** | Phase 2 | Multi-Currency FX, Receipt Drive Upload & Free On-Device OCR *(Completed — CI Run `47183812860`)* | `ARCH-301`, `CORE-302`, `CORE-303`, `CORE-304`, `UI-305`, `QA-306` | FX/OCR Gate *(Passed)* |
| **Sprint 4** | Phase 2 | Itemized Splits, Recurring Bills, Charts & CSV/PDF/JSON Export *(Completed — CI Run `47193866174`)* | `DOM-401`, `CORE-402`, `CORE-403`, `UI-404`, `UI-405`, `QA-406` | **Phase 2 Feature-Complete Free Gate** *(Passed)* |
| **Sprint 5** | Phase 3 | Quick-Add Widgets, Local Reminders, UPI Deep Links & E2EE *(Completed — CI Run `47252889277`)* | `ARCH-501`, `CORE-502`, `UI-503`, `QA-504` | Privacy & Ecosystem Gate *(Passed)* |
| **Sprint 6** | Phase 3 | BYO-GCP Firestore Adapter, Background Sync, a11y/i18n & Store Release *(Completed — CI Run `47275755184`)* | `ARCH-601`, `CORE-602`, `UI-603`, `BA-604`, `QA-605` | **Production Store & OAuth Gate** *(Passed)* |

---

## 2. Detailed Sprint Plans

---

### Sprint 0: Planning, Architecture & Technical Confirmation *(Completed)*
- **Sprint Goal:** Produce complete clean-room product plan, 22-feature catalog, symbol-level codebase audit, formal ADRs (`ADR-001`..`008`), confirmed technical guide, full ticket backlog, and sequenced sprint plans before writing code.
- **Prerequisites / Entry Criteria:** Access to `fairledger` repository, `split_app_plan.md`, and `sprint_1_backlog.md`.
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `ba_client` | `BA-001`, `BA-002` |
  | `architect` | `ARCH-001`, `ARCH-002`, `ARCH-003` |
  | `qa_tester` | `QA-001` |
- **Critical Path:** `BA-001` -> `BA-002` -> `ARCH-001` -> `ARCH-002` -> `ARCH-003` -> `QA-001`.
- **Risk & Mitigation:** *Risk:* Missing local `flutter`/`dart` toolchain blocks runtime compilation on this host. *Mitigation:* Document exact Flutter SDK / platform prerequisites in `04_TECHNICAL_DEVELOPMENT_GUIDE.md` and stage Sprint 1 cleanly for a Flutter-equipped runner.
- **Exit Criteria / DoD:** Zero orphaned `FEAT-*` IDs, zero unscheduled tickets, all 3 R2 architectural questions formally resolved, and `QA-001` cross-document audit passed.

---

### Sprint 1: Phase 1 MVP Core Part 1 — Sync Resolution, Data Integrity, Editing & Friends *(Code & CI Done; `QA-109` Physical E2E Pending)*
- **Sprint Goal:** Resolve the `drive.file` multi-user sync blocker, harden financial math & HLC clock seeding, implement `'local_me'` atomic migration, add 1-on-1 friend ledgers + `Friends` tab, and ship Expense Edit/Delete + Flexible Settle Up.
- **Prerequisites / Entry Criteria:** Sprint 0 Exit Gate passed; Flutter SDK `3.19+` / Dart `3.3+` available on execution runner (`flutter pub get` succeeds).
- **Ticket Allocation by Role:**
  | Role | Tickets | Disjoint File Focus |
  | :--- | :--- | :--- |
  | `senior_developer` | `ARCH-101`, `ARCH-102`, `CORE-103` | `lib/domain/models.dart`, `hlc.dart`, `debt_simplifier.dart`, `lib/data/*`, `lib/state/ledger_providers.dart` |
  | `junior_developer` | `DOM-106`, `UI-104`, `UI-105` | `lib/domain/money.dart`, `split_calculator.dart`, `lib/ui/*` |
  | `qa_tester` | `QA-107`, `QA-108`, `QA-109` | `test/*`, `docs/QA_DRIVE_E2E_MATRIX.md` |
- **Dependency Critical Path:** `ARCH-101` (SQLite `v1->v2` + `drive.file` protocol + `sync_cursors` + `SyncOperation.schemaVersion`) -> `ARCH-102` (HLC seeding + validation + `'local_me'` migration) -> `CORE-103` (`copyWith`, CRUD + `isDirect` + `simplifyDebts`) -> `UI-104` -> `UI-105` -> `QA-107` / `QA-108` -> `QA-109`. (`DOM-106` runs in parallel with `ARCH-101`).
- **Risks & Mitigations:**
  - *Risk:* Google Picker `drive.file` UX differs between Android/iOS platforms. *Mitigation:* Abstract Picker/join behind `SyncRepository.joinGroupContainer`, test protocol thoroughly with fake `SyncRepository` in `QA-107`, and verify on physical devices in `QA-109`.
  - *Risk:* Duplicate member entries during `'local_me'` migration. *Mitigation:* Aggregate `payers` and `splits` by `userId` inside `LocalDatabase.migrateLocalIdentity` atomic transaction.
- **Exit Criteria / DoD:** `flutter analyze` = 0 warnings; `flutter test` (`money_test`, `split_calculator_test`, `debt_simplifier_test`, `hlc_test`, `local_database_test`, `ledger_coordinator_test`, `widget_test`) = 100% pass; 2-account E2E matrix documented/verified (`QA-109`).

---

### Sprint 2: Phase 1 MVP Completion — Search, Settings, Group Editing & MVP Gate *(Completed — CI Verified `d01b563`)*
- **Sprint Goal:** Complete all remaining Phase 1 features (`FEAT-P1-10` search/filtering/settings, group editing UI, per-group balance cards, `_CloudTab` status polish) and clear the Phase 1 MVP Release Gate.
- **Prerequisites / Entry Criteria:** Sprint 1 DoD met; `LedgerState` & SQLite v2 stable.
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `senior_developer` | `CORE-201` |
  | `junior_developer` | `UI-202`, `UI-203`, `UI-204` |
  | `qa_tester` | `QA-205` |
- **Dependency Critical Path:** `CORE-201` (`app_settings` + `settingsProvider`) -> `UI-203` (`SettingsScreen` + `ThemeMode`) -> `QA-205`. (`UI-202`, `UI-203`, and `UI-204` execute **sequentially** under `junior_developer` to avoid merge conflicts on `home_shell.dart` and `group_detail_screen.dart`).
- **Risks & Mitigations:** *Risk:* Search/filter queries lag on large datasets. *Mitigation:* Use indexed queries/in-memory memoized filters keeping render < 16ms.
- **Exit Criteria / DoD:** All `FEAT-P1-01`..`FEAT-P1-10` verified; > 25 groups & > 60 expenses offline test passes with zero limits; zero Splitwise references across code/UI.

---

### Sprint 3: Phase 2 Pro Part 1 — Multi-Currency FX, Receipt Drive Upload & On-Device OCR *(Completed — CI Verified `db4e591`)*
- **Sprint Goal:** Upgrade SQLite to v3 (`SyncOperation` v2), deliver free multi-currency ECB/Frankfurter FX snapshots, offline compressed receipt Drive sync, and 100% on-device ML Kit OCR.
- **Prerequisites / Entry Criteria:** Phase 1 MVP Release Gate (`QA-205`) passed; Android `minSdkVersion 24` & iOS `14.0` configured.
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `senior_developer` | `ARCH-301`, `CORE-302`, `CORE-303`, `CORE-304` |
  | `junior_developer` | `UI-305` |
  | `qa_tester` | `QA-306` |
- **Dependency Critical Path:** `ARCH-301` (v2->v3 migration + v2 sync codec) -> `CORE-302` / `CORE-303` -> `CORE-304` -> `UI-305` -> `QA-306`.
- **Risks & Mitigations:**
  - *Risk:* Frankfurter API unavailable or user offline. *Mitigation:* Fall back cleanly to latest cached `fx_rates` row or manual user FX rate input.
  - *Risk:* Receipt upload fails on flaky mobile network. *Mitigation:* `receipt_upload_queue` retries independently of `sync_outbox` without blocking expense sync.
- **Exit Criteria / DoD:** `v2 -> v3` migration tests pass; receipt JPEG `<= 500 KB`; ML Kit OCR runs 100% offline with zero network calls; FX snapshots remain immutable when rates update.

---

### Sprint 4: Phase 2 Pro Part 2 — Itemized Splits, Recurring Bills, Charts & Export/Backup *(Completed — CI Verified `62926bd`)*
- **Sprint Goal:** Deliver itemized receipt splitting with proportional tax/tip, deterministic recurring expenses, spending analytics charts, and CSV/PDF/JSON export & restore—all included free.
- **Prerequisites / Entry Criteria:** Sprint 3 DoD met (`ARCH-301` & OCR line-item draft stable).
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `senior_developer` | `DOM-401`, `CORE-402`, `CORE-403` |
  | `junior_developer` | `UI-404`, `UI-405` |
  | `qa_tester` | `QA-406` |
- **Dependency Critical Path:** `DOM-401` & `CORE-402` & `CORE-403` (parallel) -> `UI-404` & `UI-405` -> `QA-406`.
- **Risks & Mitigations:**
  - *Risk:* Two devices generate duplicate monthly bills offline. *Mitigation:* Deterministic UUID v5 `expenseId` from `(ruleId, occurrenceIndex)` + owner-first guard (ADR-007).
  - *Risk:* CSV formula injection from malicious expense titles. *Mitigation:* Prefix-escape `=`, `+`, `-`, `@` cells in `ExportService`.
- **Exit Criteria / DoD:** **Phase 2 Feature-Complete Gate** passed — 100% conservation on itemized proportional tax/tip, Jan-31 monthly clamping verified, lossless JSON export/restore round-trip passes.

---

### Sprint 5: Phase 3 Polish Part 1 — Quick-Add Widgets, Reminders/UPI & E2E Encryption *(Completed — CI Verified `b524dc4`)*
- **Sprint Goal:** Upgrade SQLite to v4, add Android/iOS quick-add home screen widgets, opt-in local reminders & UPI payment deep links, and optional AES-256-GCM E2E group encryption with QR key exchange.
- **Prerequisites / Entry Criteria:** Phase 2 Gate (`QA-406`) passed.
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `senior_developer` | `ARCH-501`, `CORE-502` |
  | `junior_developer` | `UI-503` |
  | `qa_tester` | `QA-504` |
- **Dependency Critical Path:** `ARCH-501` (v3->v4 + `EncryptedSyncRepository`) -> `CORE-502` -> `UI-503` -> `QA-504`.
- **Risks & Mitigations:**
  - *Risk:* User forgets/loses E2EE `GroupKey`. *Mitigation:* Explicit zero-knowledge warning on setup + QR re-export from existing members + graceful recovery prompt if key missing.
  - *Risk:* False settlement logged if user cancels inside UPI app. *Mitigation:* Never auto-record; always require explicit `"Mark as Paid?"` confirmation upon app resume.
- **Exit Criteria / DoD:** Encrypted Drive payloads contain zero plaintext fields; widget privacy mask works; UPI deep links format exact 2-decimal `am=` values.

---

### Sprint 6: Phase 3 BYO-GCP Adapter, Background Sync, i18n/a11y & Store Release *(Completed — CI Verified `edbf86e`)*
- **Sprint Goal:** Deliver optional BYO-GCP Firestore real-time adapter, `workmanager` background sync, WCAG 2.1 AA accessibility & RTL localization, and finalize Store/OAuth release readiness.
- **Prerequisites / Entry Criteria:** Sprint 5 DoD met (`ARCH-501` v4 schema stable).
- **Ticket Allocation by Role:**
  | Role | Tickets |
  | :--- | :--- |
  | `senior_developer` | `ARCH-601`, `CORE-602` |
  | `junior_developer` | `UI-603` |
  | `ba_client` | `BA-604` |
  | `qa_tester` | `QA-605` |
- **Dependency Critical Path:** `ARCH-601` -> `CORE-602` -> `UI-603` -> `QA-605` (with `BA-604` running in parallel).
- **Risks & Mitigations:** *Risk:* Google OAuth verification delay. *Mitigation:* `drive.file`-only demo video & clean-room Privacy Policy prepared under `BA-604` ahead of submission.
- **Exit Criteria / DoD:** **Production Store & OAuth Gate** passed — `flutter analyze` = 0, `flutter test` = 100%, WCAG AA contrast/200% font/RTL tests pass, 2-device BYO-GCP sync verified, zero-limit & trademark audit signed off.

---

## 3. End-to-End Traceability Matrix (`FEAT-*` -> Tickets -> Sprint -> Verification)

| Feature ID | Feature Title | Phase | Ticket IDs | Sprint(s) | Primary Verification Method |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `FEAT-P1-01` | Google Auth, Offline Workspace & `'local_me'` Migration | P1 | `ARCH-102`, `UI-105`, `UI-203`, `QA-107`, `QA-205` | 1, 2 | SQLite transaction unit test + sign-in dialog widget test |
| `FEAT-P1-02` | Unlimited Groups & 1-on-1 Friend Ledgers | P1 | `CORE-103`, `UI-105`, `UI-204`, `QA-107`, `QA-205` | 1, 2 | `isDirect` persistence test + >25 groups soak + widget test |
| `FEAT-P1-03` | 5 Split Modes, Multi-Payer, Checkboxes, Notes & Date | P1 | `DOM-106`, `UI-104`, `QA-107`, `QA-108`, `QA-205` | 1, 2 | `money_test` + `split_calculator_test` + `AddExpenseSheet` widget test |
| `FEAT-P1-04` | Expense Detail, Edit Mode & Soft-Delete Tombstones | P1 | `CORE-103`, `UI-104`, `QA-107`, `QA-108`, `QA-205` | 1, 2 | HLC LWW tombstone convergence test + UI edit/delete test |
| `FEAT-P1-05` | Net Balances & Group Debt Simplification Toggle | P1 | `CORE-103`, `UI-104`, `UI-204`, `QA-107`, `QA-108`, `QA-205` | 1, 2 | `debt_simplifier_test` (pairwise vs simplified) + widget test |
| `FEAT-P1-06` | Flexible Settle Up & Settlement History | P1 | `CORE-103`, `UI-105`, `QA-107`, `QA-108`, `QA-205` | 1, 2 | Partial settle + tombstone unit/widget tests |
| `FEAT-P1-07` | Friends Tab, Cross-Group Balances & Display Names | P1 | `UI-105`, `QA-108`, `QA-205` | 1, 2 | Cross-group balance & zero `'local_me'` UI assertion |
| `FEAT-P1-08` | Unified Activity Feed (Expenses, Settlements, Tombstones) | P1 | `UI-105`, `QA-108`, `QA-205` | 1, 2 | Reverse-chronological unified list widget test |
| `FEAT-P1-09` | Offline-First Sync & `drive.file` Invite / Join UX | P1 | `ARCH-101`, `ARCH-102`, `UI-105`, `QA-107`, `QA-109`, `QA-205` | 1, 2 | Fake `SyncRepository` conflict suite + 2-account Drive E2E matrix |
| `FEAT-P1-10` | Search, Filtering & Basic App Settings | P1 | `CORE-201`, `UI-202`, `UI-203`, `QA-205` | 2 | Persistence + theme switching + search filter widget tests |
| `FEAT-P2-01` | Multi-Currency Expenses & Free FX Snapshots | P2 | `ARCH-301`, `CORE-302`, `UI-305`, `QA-306` | 3 | `fx_rate_service_test` + snapshot immutability + integer rounding |
| `FEAT-P2-02` | Unlimited Receipt Photo Attachments to Drive | P2 | `ARCH-301`, `CORE-303`, `UI-305`, `QA-306` | 3 | Image <= 500 KB check + offline queue sync integration test |
| `FEAT-P2-03` | Free On-Device Receipt OCR (ML Kit) | P2 | `CORE-304`, `UI-305`, `QA-306` | 3 | Offline parser unit tests + manual Airplane-mode scan check |
| `FEAT-P2-04` | Itemized Receipt Splitting with Tax & Tip | P2 | `ARCH-301`, `DOM-401`, `UI-404`, `QA-406` | 3, 4 | Property tests proving `sum(splits) == grandTotalMinor` |
| `FEAT-P2-05` | Recurring Expenses & Local Auto-Generation | P2 | `ARCH-301`, `CORE-402`, `UI-404`, `QA-406` | 3, 4 | Jan-31 clamping + UUID v5 multi-device dedup unit tests |
| `FEAT-P2-06` | Spending Charts & Category Analytics | P2 | `UI-405`, `QA-406` | 4 | Aggregation math (no settlements/deleted) + dark/light widget test |
| `FEAT-P2-07` | Full CSV, PDF & JSON Export and Backup/Import | P2 | `CORE-403`, `UI-405`, `QA-406` | 4 | Formula-safe CSV + PDF bytes + lossless JSON restore round-trip |
| `FEAT-P3-01` | Home Screen Quick-Add Widgets & App Shortcuts | P3 | `CORE-502`, `UI-503`, `QA-504` | 5 | Cold-start deep link & privacy-hide toggle test |
| `FEAT-P3-02` | Smart Local Reminders & Payment Deep Links | P3 | `ARCH-501`, `CORE-502`, `UI-503`, `QA-504` | 5 | `upi://pay` URI builder test + explicit confirm guard test |
| `FEAT-P3-03` | Optional End-to-End Group Encryption (QR / Key Wrap) | P3 | `ARCH-501`, `UI-503`, `QA-504` | 5 | Ciphertext byte inspection + missing-key error handling test |
| `FEAT-P3-04` | Optional BYO-GCP Firestore Real-Time Sync Adapter | P3 | `ARCH-501`, `ARCH-601`, `UI-603`, `QA-605` | 5, 6 | `SyncRepository` swap test + 2-device BYO-GCP sync test |
| `FEAT-P3-05` | Accessibility, Localization (i18n) & Store Release | P3 | `CORE-602`, `UI-603`, `BA-604`, `QA-605` | 6 | WCAG AA semantics/contrast + 200% font + RTL (`ar`) + OAuth kit |

---

## 4. Fast-Track / Accelerated Execution Schedule (Phase 1 + Phase 2)

If the goal is to get **Phase 1 (MVP)** and **Phase 2 (Pro Features)** working on real phones **as fast as engineeringly possible** (days instead of weeks), Sprints 1–4 can be compressed by running independent tracks in parallel and deferring public store/OAuth review to run asynchronously while using the app in OAuth Testing mode.

### 4.1 Summary Timeline Comparison

| Milestone | Parallel AI-Agent / 3-Track Fast-Track | Focused Solo/Pair Human Dev Fast-Track | Standard Sprint Cadence |
| :--- | :--- | :--- | :--- |
| **Gate 0: Local SDK & OAuth Test Setup** | **1–2 hours** *(one-time human/machine setup)* | **1–2 hours** | Day 1 of Sprint 1 |
| **Phase 1 (MVP: Sprints 1 + 2)** | **1–2 days** *(~4–8h coding/tests + ~2h 2-device Drive test)* | **4–6 days** | 3–4 weeks |
| **Phase 2 (Pro: Sprints 3 + 4)** | **1.5–3 days** *(~6–10h coding/tests + ~2–4h OCR/camera test)* | **5–8 days** | 3–4 weeks |
| **Combined Phase 1 + Phase 2 (Usable on Phones)** | **~3–5 days total** | **~9–14 days (~1.5–2 weeks)** | **6–8 weeks** |

### 4.2 Gate 0 — Mandatory Local Prerequisites (1–2 Hours, Zero Review Wait)

Because `flutter` and `dart` are **not currently installed** on this Windows host, Gate 0 must happen once on a Flutter-equipped workstation or CI runner before any Sprint 1 build/test runs:
1. **Toolchain & Platform Scaffolding (~30–45 min)**:
   - Install Flutter SDK (`3.19+` / Dart `3.3+`), Android Studio / Android SDK (or Xcode on macOS for iOS).
   - Run `flutter create . --org dev.fairledger --project-name fairledger --platforms=android,ios` and `flutter pub get`.
2. **`$0` Google Cloud OAuth "Testing" Setup (~30–45 min)**:
   - Create a free Google Cloud project, enable **Google Drive API**, configure OAuth Client IDs (Android `dev.fairledger.fairledger` + SHA-1; iOS Bundle ID).
   - Leave the OAuth Consent Screen in **"Testing" mode** and add your Google emails (up to **100 test users**). This works **immediately with zero Google verification wait**, allowing real multi-user `drive.file` sync across phones via sideloaded APK or TestFlight from Day 1.

### 4.3 Phase 1 Fast-Track Execution Graph (Sprints 1 + 2 Compressed)

Once Gate 0 is complete, Phase 1 collapses into **3 parallel waves** instead of sequential 2-week sprints:

- **Wave 1A — Critical-Path Sync/Data + Parallel Math Hardening**:
  - *Senior Dev Track*: `ARCH-101` (SQLite `v1→v2`, `SyncOperation.schemaVersion`, fixed-ID `drive.file` sync, `sync_cursors`, pagination, mutex, remove duplicate pull) → `ARCH-102` (HLC startup seeding, strict `_applyRemoteOp` validation, atomic `'local_me'` migration) → `CORE-103` (`copyWith`, `isDirect`, CRUD, `simplifyDebts` pairwise math).
  - *Junior Dev Track (Parallel, Zero Blockers)*: `DOM-106` (`Money.parseMajor` & `SplitCalculator` hardening) immediately, plus scaffolding `SettleUpSheet`, `ExpenseDetailSheet`, and `DisplayNameHelper`.
  - *QA Track (Parallel)*: `QA-107` part 1 (`money_test.dart`, `split_calculator_test.dart`, `sqflite_common_ffi` + Fake `SyncRepository` harness).
- **Wave 1B — UI Integration + Sprint 2 Settings/Search**:
  - *Senior Dev Track*: `CORE-201` (`app_settings` + `settingsProvider` + `ThemeMode`).
  - *Junior Dev Track (Sequential on `lib/ui/*`)*: `UI-104` (Edit/Delete, Multi-Payer, Checkboxes, Notes/Date) → `UI-105` (4-tab `HomeShell`, `Friends`, `FriendDetailScreen`, Invite/Join, Migration dialog, Activity) → `UI-202` → `UI-203` → `UI-204` (Search/Filters, `SettingsScreen`, Group Edit).
- **Wave 1C — Automated Suite & 2-Account Device Check**:
  - *QA Track*: `QA-107` + `QA-108` (`flutter analyze` + `flutter test`) → `QA-205` (offline soak) + `QA-109` (1–2h manual 2-Google-account Drive `drive.file` sync verification).

### 4.4 Phase 2 Fast-Track Execution Graph (Sprints 3 + 4 Compressed)

Phase 2 has **one shared bottleneck** (`ARCH-301`), after which all 7 Pro features fan out into parallel tracks:

- **Wave 2A — Foundation (~2–4 hours)**:
  - *Senior Dev Track*: `ARCH-301` (SQLite `v2 → v3` migration for `fx_rates`, `receipt_upload_queue`, `recurring_rules`, and `SyncOperation` `schemaVersion: 2` codec).
- **Wave 2B — Maximum Feature Parallelism**:
  - *Track A (FX)*: `CORE-302` (ISO-4217 + Frankfurter/ECB `FxRateService`).
  - *Track B (Receipts & OCR)*: `CORE-303` (`<= 500 KB` JPEG + `receipt_upload_queue` + Drive `downloadReceipt`) → `CORE-304` (100% on-device ML Kit `ReceiptOcrService`).
  - *Track C (Itemized & Recurring)*: `DOM-401` (`ItemizedSplitCalculator`) + `CORE-402` (`RecurringExpenseEngine` with Jan-31 clamping & UUID v5 dedup).
  - *Track D (Exports)*: `CORE-403` (`ExportService`: formula-safe CSV, multi-page PDF, lossless JSON backup/restore).
- **Wave 2C — UI Assembly & Verification**:
  - *Junior Dev Track*: `UI-305` (FX chip, Receipt viewer, OCR Review sheet) + `UI-404` (`ItemizedSplitSheet`, Recurring UI) + `UI-405` (`AnalyticsScreen` via `fl_chart`, Export/Restore UI).
  - *QA Track*: `QA-306` + `QA-406` (automated v2→v3 migration, FX snapshot immutability, itemized proportional tax/tip property tests, Jan-31 recurring dedup, JSON round-trip, plus manual offline camera/ML Kit OCR device test).

### 4.5 What Cannot Be Rushed (External Review Lead Times vs Code Complete)

| Workstream | Timeline | Can You Use the App Meanwhile? |
| :--- | :--- | :--- |
| **Code Complete + Automated Tests + Sideloaded APK / TestFlight** | **3–5 days** (AI-agent fast-track) / **1.5–2 weeks** (human dev fast-track) | **Yes — 100% usable** for you and up to 100 friends/family via OAuth Testing mode + APK / Internal Testing / TestFlight. |
| **Google OAuth `drive.file` Public Verification** | **3–7 business days** (external Google Trust & Safety queue; requires Privacy Policy URL + demo video) | **Yes** — OAuth Testing mode works immediately while Google reviews your public consent screen. |
| **Public Play Store / App Store Production Release** | **2–14 days** *(Apple review ~1–3 days; new personal Google Play accounts require a 14-day / 12-tester closed test before public production release)* | **Yes** — Play Internal Testing (up to 100 testers, instant) & TestFlight External (24–48h) work immediately. |

