# FairLedger — Product Plan & Charter

**Document Status:** Approved for Architecture & Backlog Decomposition  
**Owner:** BA / Client (`ba_client`)  
**Product Version Baseline:** `0.1.0+1` (`pubspec.yaml`)  
**Scope:** Multi-Phase Product Plan (Phase 1 MVP, Phase 2 Pro Features Included Free, Phase 3 Polish, Privacy & BYO-GCP)

---

## 1. Executive Summary & Product Charter

### 1.1 Vision
**FairLedger** is a production-targeted, cross-platform (Android & iOS) mobile expense-splitting application built with Flutter, Riverpod, and local-first SQLite. It delivers complete functional parity with leading bill-splitting apps while guaranteeing:

1. **100% Free Forever**: Every core and "pro" capability—unlimited expenses, receipt photos, on-device OCR, itemized splitting, multi-currency FX, recurring bills, charts, and data exports—is included at **$0 cost**.
2. **Zero Daily Limits & Zero Paywalls**: No daily expense creation caps, no group/friend limits, no delayed timers, no ads, and no subscription upsells.
3. **User-Owned Cloud Storage & Privacy**: All financial data resides locally on the user's device and syncs directly to **each user's own Google Drive** (using the least-privilege `drive.file` OAuth scope and the user's free 15 GB Google storage) or an optional user-owned Google Cloud Platform (**BYO-GCP**) project. FairLedger operates **zero central developer-hosted databases**.
4. **Clean-Room IP & Copyright Safety**: Original brand identity, original Material 3 indigo/slate visual design (`lib/ui/theme.dart`), original UX copy, and independently written financial and sync logic using permissively licensed open-source packages.

### 1.2 Alignment with Existing Codebase
This plan builds directly on the existing `fairledger` workspace (`pubspec.yaml`, `README.md`, `lib/domain/`, `lib/data/`, `lib/state/`, `lib/ui/`, `test/`):
- **Domain Engine (`lib/domain/`)**: Integer minor-unit `Money` & `CurrencySpec`, deterministic `SplitCalculator` (5 modes), `DebtSimplifier` (greedy min-cash-flow), `HlcTimestamp`, and immutable domain models (`AppUser`, `ExpenseGroup`, `Expense`, `Settlement`, `SyncOperation`).
- **Data Layer (`lib/data/`)**: Offline-first SQLite persistence (`LocalDatabase` via `sqflite`), `SyncRepository` abstraction, `GoogleDriveSyncRepository`, and `LedgerCoordinator`.
- **State & UI (`lib/state/`, `lib/ui/`)**: Riverpod `LedgerNotifier` (`ledgerProvider`), `FairLedgerTheme`, `HomeShell`, `GroupDetailScreen`, and `AddExpenseSheet`.

---

## 2. Target Personas & Core Use Cases

| Persona | Profile & Context | Primary FairLedger Use Cases | Key Value Delivered |
| :--- | :--- | :--- | :--- |
| **1. Roommates (`Home`)** | 2–6 housemates sharing rent, utilities, Wi-Fi, and groceries over months/years. | Recurring monthly bills, multi-payer grocery runs, adjustment splits for personal items, monthly settle up via UPI/bank transfer. | Unlimited monthly logging, recurring automation (Phase 2), clear debt simplification. |
| **2. Trip Groups (`Trip`)** | 3–12 friends traveling internationally or on weekend getaways with intermittent connectivity. | Offline logging on flights/remote areas, mixed currencies (e.g., EUR/JPY/USD), receipt photos + itemized splitting, one-tap trip-end settlement plan. | True offline-first SQLite writes, free multi-currency FX snapshots & on-device OCR (Phase 2). |
| **3. Couples (`Couple`)** | Partners splitting shared living costs proportionally by income or 50/50. | Percentage or shares-based splits (e.g., 60%/40% or 2x/1x), private couple group or 1-on-1 ledger, spending analytics by category. | Zero-cost proportional splits, private Drive storage with optional E2E encryption (Phase 3). |
| **4. 1-on-1 Friends (`Friends`)** | Two coworkers, classmates, or friends frequently covering coffee, lunches, or tickets. | Quick 1-on-1 expenses without creating formal group clutter, cross-group net balance check on the `Friends` tab, partial cash/UPI settle ups. | Unified friend balance across all shared groups + direct 1-on-1 ledger. |
| **5. Power Users & BYO-GCP Families** | Privacy-conscious or technical users wanting real-time sync, backups, or self-hosted cloud control. | Connecting a personal Firebase/Firestore project (`SyncRepository` adapter), E2E QR key-wrapped group encryption, full JSON/CSV/PDF exports. | Full data ownership, zero vendor lock-in, portable lossless exports. |
| **6. Offline-First Solo / Pre-Sign-In Users** | Users who install and immediately log expenses before connecting a Google account. | Immediate local usage under `'local_me'` workspace, later signing into Google and seamlessly merging local history into their Google identity. | Zero-friction onboarding with non-destructive offline-to-cloud migration. |

---

## 3. Clean-Room IP, Copyright, Trademark & Trade-Dress Compliance Rules

To guarantee zero trademark, copyright, or trade-dress infringement across source code, UI, documentation, and store listings:

### 3.1 Brand, Naming & Trademark Rules
- **Original Brand Name**: **FairLedger** (`dev.fairledger.fairledger`).
- **Prohibited References**: Never reference, display, or imitate "Splitwise" (including names, taglines, slogans, house/envelope icons, or mascot imagery) anywhere in app UI, store metadata, screenshots, notifications, share templates, or code identifiers.
- **Pre-Release Clearance**: Before public store launch, perform trademark searches on USPTO (TESS), WIPO Global Brand Database, Google Play Store, and Apple App Store for "FairLedger" in Class 9 / Class 42 (financial/utility software).

### 3.2 Visual Trade-Dress & UI/UX Rules
- **Original Theme (`lib/ui/theme.dart`)**: Use `FairLedgerTheme` built on Material 3 (`useMaterial3: true`) with an **indigo/slate palette** (`seedColor = Color(0xFF3F51B5)`), emerald positive balance color (`Color(0xFF1B8A5A)`), crimson negative balance color (`Color(0xFFC63D3D)`), and 16dp outlined `CardThemeData` surfaces—explicitly distinct from competitors' teal/orange visual trade-dress.
- **Original Icons & Assets**: Use only standard Material Icons / Material Symbols or Apache-2.0 / MIT icon sets (e.g., Lucide). Create an original geometric ledger/balance vector icon for the app launcher.
- **Original Copy**: Author all onboarding text, empty states, button labels, dialog prompts, email/invite messages, and error messages from scratch in a clear, neutral, helpful tone.

### 3.3 Clean-Room Engineering & OSS Licensing Rules
- **Independent Implementation**: All financial algorithms (`Money`, `SplitCalculator`, `DebtSimplifier`) and sync protocols (`HlcTimestamp`, `GoogleDriveSyncRepository`) are authored cleanly from mathematical and protocol specifications without decompiling, inspecting, or copying proprietary binaries or code.
- **Permissive OSS Licenses Only**: All Dart/Flutter packages and native SDKs must carry permissive licenses (**MIT**, **BSD-2/3-Clause**, **Apache-2.0**, **Zlib**, or **ISC**). Copyleft (`GPL`, `AGPL`) and proprietary paid SDKs are strictly prohibited.
  - Current `pubspec.yaml` dependencies (`flutter_riverpod`, `sqflite`, `path`, `path_provider`, `google_sign_in`, `googleapis`, `extension_google_sign_in_as_googleapis_auth`, `http`, `uuid`, `intl`, `image_picker`, `flutter_lints`) are all MIT/BSD-3-Clause/Apache-2.0.
  - Planned Phase 2/3 additions (`fl_chart`, `csv`, `pdf`, `google_mlkit_text_recognition`, `workmanager`, `cryptography`, `url_launcher`, `flutter_local_notifications`, etc.) must be license-audited by `architect` before inclusion.

---

## 4. Zero-Limit & Zero-Paywall Policy

This policy is a **non-negotiable product invariant** enforceable during product review, code review, and QA acceptance:

1. **No Usage Caps**:
   - **Unlimited** daily, monthly, and lifetime expenses per user and per group.
   - **Unlimited** groups, 1-on-1 friend ledgers, and group members (subject only to Google Drive sharing limits).
   - **Unlimited** receipt photo attachments (stored in user's own Google Drive quota).
   - **Unlimited** on-device OCR receipt scans (executed locally via ML Kit at $0 marginal cost).
   - **Unlimited** multi-currency expenses, itemized splits, recurring rules, analytics charts, and CSV/PDF/JSON exports.
2. **No Monetization Walls or Dark Patterns**:
   - **Zero** subscription tiers ("Pro", "Plus", "Gold"), in-app purchases, trial countdowns, or paywall modals.
   - **Zero** artificial friction (no "wait 10 seconds to add another expense" timers, no disabled buttons for unpaid users).
   - **Zero** third-party advertising SDKs, behavioral ad tracking, or financial data brokerage.
3. **Zero-Cost Architecture Enabler**:
   - Because all storage lives on the user's SQLite database + Google Drive (or optional user-owned GCP project), and OCR/math/charts execute on-device, developer infrastructure cost remains **$0/month**, eliminating any economic pressure to introduce limits later.

---

## 5. Multi-Phase Release Strategy

### 5.1 Phase Overview

| Phase | Name | Strategic Goal | Feature IDs |
| :--- | :--- | :--- | :--- |
| **Phase 1** | **MVP Core Parity** | Ship a rock-solid, offline-first, multi-user expense splitter with all 5 split modes, edit/soft-delete, multi-payer, flexible settle up, Friends cross-group view, Activity feed, and reliable `drive.file` multi-user sync. | `FEAT-P1-01` .. `FEAT-P1-10` |
| **Phase 2** | **Pro Features (Included Free)** | Deliver every feature typically locked behind paid subscriptions—multi-currency FX snapshots, Drive receipt attachments, free on-device ML Kit OCR, itemized tax/tip splitting, recurring bills, charts, and CSV/PDF/JSON export/import. | `FEAT-P2-01` .. `FEAT-P2-07` |
| **Phase 3** | **Polish, Privacy & BYO-GCP** | Elevate ecosystem polish and power-user privacy—home screen quick-add widgets, local reminders & payment deep links (`upi://pay`), optional E2E group encryption, optional BYO-GCP Firestore adapter, full accessibility & localization. | `FEAT-P3-01` .. `FEAT-P3-05` |

### 5.2 Phase 1 Exit Criteria (MVP Release Gate)
- All 6 Sprint 1 user stories (`sprint_1_backlog.md`) and all `FEAT-P1-01`..`FEAT-P1-10` acceptance criteria verified.
- Architect's 3 critical design resolutions (`drive.file` multi-user sync, 1-on-1 friend ledgers, `'local_me'` migration) implemented and covered by automated unit, persistence, and widget tests plus 2-account manual Drive sync verification.
- Zero crashes on empty categories, invalid decimal inputs, offline writes, or concurrent sync triggers.

### 5.3 Phase 2 Exit Criteria (Feature-Complete Free Parity Gate)
- All `FEAT-P2-01`..`FEAT-P2-07` verified with deterministic integer math (including itemized proportional tax/tip and historical FX snapshot preservation).
- On-device OCR and image compression verified offline on Android and iOS without cloud billing APIs.
- Lossless JSON backup/restore round-trip and clean CSV/PDF exports verified.

### 5.4 Phase 3 Exit Criteria (Ecosystem & Production Hardening Gate)
- All `FEAT-P3-01`..`FEAT-P3-05` verified, including E2E encryption key-wrap recovery/failure paths and BYO-GCP adapter swap via Riverpod `syncRepoProvider`.
- WCAG 2.1 AA accessibility audit, dark mode audit, and Store Publishing / OAuth Verification checklists completed.

---

## 6. Store Publishing, Privacy Policy & Google OAuth Verification Plan

### 6.1 Google Cloud Console & OAuth `drive.file` Verification Plan ($0 Cost)
1. **OAuth Client Configuration**:
   - Register a free Google Cloud project solely for OAuth 2.0 Client IDs (Android package `dev.fairledger.fairledger` + debug/release SHA-1 fingerprints; iOS Bundle ID + reversed client ID URL scheme in `Info.plist`).
   - Enable **Google Drive API** on the project (client-side quota operates per authenticated end-user).
2. **Scope Minimization (`drive.file`)**:
   - Request only `email`, `profile`, and `https://www.googleapis.com/auth/drive.file`.
   - Never request the restricted full `drive` scope; `drive.file` avoids expensive third-party CASA Tier 2/3 security audits and limits app access strictly to files/folders created by FairLedger or explicitly opened by the user.
3. **OAuth Consent Screen Verification**:
   - Prepare app homepage URL, Privacy Policy URL, Terms of Service URL, and a short screen-recording demo video showing Google Sign-In, group folder creation/opening under `drive.file`, and expense sync so Google Trust & Safety approves the `drive.file` scope cleanly.

### 6.2 Privacy Policy & Store Data-Safety Disclosures
- **Core Privacy Commitments**:
  - **Local & User-Owned Storage Only**: Expenses, groups, settlements, and receipt photos are stored in local device SQLite and the user's own Google Drive (or optional user-configured BYO-GCP project).
  - **Zero Developer Access**: FairLedger operates no central backend; developers cannot read, mine, sell, or recover user financial records.
  - **On-Device Processing**: OCR (`google_mlkit_text_recognition`) and spending analytics run 100% locally on device.
  - **External Network Calls**: Strictly limited to (a) Google OAuth / Google Drive API (or user's BYO-GCP endpoint if configured) and (b) anonymous daily ECB/Frankfurter FX rate fetches in Phase 2 (sending no user identity or ledger data).
- **Store Forms**:
  - **Google Play Data Safety**: Declare no developer-collected financial data on developer servers; disclose user-initiated Google Drive sync and local/user-account data deletion controls (sign out, wipe local DB, delete Drive folder).
  - **Apple App Privacy ("Nutrition Labels")**: Declare "Data Not Linked to You / Not Collected by Developer" for analytics/tracking, and accurately disclose account/financial data synced to user's personal Google Drive.

### 6.3 Store Release Checklist
- Generate platform directories (`flutter create . --org dev.fairledger --project-name fairledger`) and configure release signing (`keystore` / App Store provisioning).
- Produce clean-room store listing assets: 1024x1024 FairLedger app icon, feature graphic, 6–8 light/dark screenshots highlighting zero limits, offline speed, 5 split modes, and Google Drive ownership.
- Publish web-hosted Privacy Policy & Support contact page prior to OAuth consent submission and store review.

---

## 7. Non-Functional Requirements (NFRs)

| Category | Requirement & Measurable Target |
| :--- | :--- |
| **NFR-1: Offline-First UX** | 100% of create, read, edit, soft-delete, settle-up, and balance-calculation flows must succeed with Airplane Mode enabled. UI updates optimistically from local SQLite; pending sync ops display accurately via `pendingOutboxCount` badge without blocking interaction. |
| **NFR-2: Financial Precision & Integrity** | All monetary values are stored and computed in **64-bit signed integer minor units** (`int` in Dart / `INTEGER` in SQLite). Zero `double` arithmetic for balances or ledger totals. Every expense must satisfy `sum(payers.paidMinor) == sum(splits.owedMinor) == amountMinor` and `amountMinor > 0`. Remainder allocation and debt simplification must be 100% deterministic across devices. |
| **NFR-3: Input & Remote Payload Safety** | Reject `NaN`, `Infinity`, negative split amounts, negative settlement amounts, and over-precision monetary decimals cleanly with user-readable errors (no silent truncation). Validate all remote sync payloads (schema version, sums, tombstone flags) inside atomic SQLite transactions before applying. |
| **NFR-4: Performance & Scalability** | Cold start to interactive `HomeShell` < 1.5s on mid-tier devices. Local SQLite balance/list queries < 100ms for 10,000+ expenses using indexed columns (`group_id`, `expense_date_millis`). Sync must use incremental/cursor tracking (`sync_cursors` / pagination) to avoid re-downloading unchanged history. Receipt images compressed to <= 500 KB JPEG before upload. |
| **NFR-5: Accessibility (a11y)** | Comply with WCAG 2.1 AA contrast ratios in both `FairLedgerTheme.light()` and `FairLedgerTheme.dark()`. Minimum 48x48dp touch targets for interactive controls. Support OS dynamic font scaling up to 200% without text clipping or overflow. Provide semantic labels for screen readers (never rely solely on green/red color to indicate owed vs owing—always include explicit sign or text like "owes you" / "you owe"). |
| **NFR-6: Dark Mode & Adaptive UI** | Full visual parity between Light and Dark Material 3 themes (`FairLedgerTheme.light()` / `dark()`), respecting system theme by default with an explicit user override in Settings. |
| **NFR-7: Data Portability & Recovery** | Soft-delete tombstones (`is_deleted = 1`) preserve distributed sync consistency across offline devices. Users can export 100% of their ledger data anytime to standard CSV, PDF, and lossless JSON (Phase 2) without rate limits or account lock-in. |
| **NFR-8: Clock & Sync Resilience** | Persist and re-seed HLC clock from local DB max `hlc_timestamp` on startup so clock monotonicity survives app restarts. Guard sync execution with a single-flight mutex to prevent concurrent overlapping sync runs. |
