# FairLedger — Gate 0 & 2-Account `drive.file` E2E Verification Matrix (`QA-109`)

**Ticket:** `QA-109` (`FEAT-P1-09`)  
**Owner:** QA Engineer (`qa_tester`)  
**Architectural Alignment:** `docs/03_ARCHITECTURE_AND_ADRS.md` (`ADR-001`, `ADR-002`, `ADR-003`) & `docs/04_TECHNICAL_DEVELOPMENT_GUIDE.md` (§5, §6)  
**Execution Status:** **PENDING DEVICE/SDK RUN** — `flutter` and `dart` SDKs are not installed on the current Windows host (`C:\Users\ASUS\.gemini\antigravity\scratch\fairledger`), so Gate 0 and physical 2-account E2E execution must be completed on a Flutter-equipped workstation with two real Google accounts.

---

## 1. Gate 0 — Mandatory Local SDK, Platform & `$0` OAuth Prerequisites

All items in Gate 0 must pass before running the 2-account manual E2E matrix on devices/emulators.

| Check ID | Category | Command / Verification Step | Pass Criteria | Status |
| :--- | :--- | :--- | :--- | :--- |
| **G0-01** | SDK Toolchain | Run `flutter --version` and `dart --version` | Flutter `>=3.19.0`, Dart `>=3.3.0 <4.0.0` | Pending (no local SDK) |
| **G0-02** | Platform Scaffolding | At repo root run:<br>`flutter create . --org dev.fairledger --project-name fairledger --platforms=android,ios` | `android/` and `ios/` generated cleanly without overwriting `lib/`, `test/`, `pubspec.yaml`, or `docs/` | Pending |
| **G0-03** | Dependencies & Static Analysis | Run `flutter pub get` and `flutter analyze` | Exit code `0`; zero errors, zero warnings, zero lint violations (`analysis_options.yaml`) | Pending |
| **G0-04** | Automated Unit, DB, Sync & Widget Suites | Run `flutter test` (`money_test.dart`, `split_calculator_test.dart`, `debt_simplifier_test.dart`, `hlc_test.dart`, `local_database_test.dart`, `ledger_coordinator_test.dart`, `widget_test.dart`) | 100% tests pass with 0 skipped/failed cases | Pending |
| **G0-05** | Android Manifest & Gradle | Verify `android/app/build.gradle`: `applicationId "dev.fairledger.fairledger"`, `minSdkVersion 24`, `targetSdkVersion 34` (or `35`).<br>Verify `AndroidManifest.xml` `<intent-filter>` handles `android:scheme="fairledger"` (`host="join"` and `host="key"`) | APK builds (`flutter build apk --debug`) and deep links route into `HomeShell` (`AppLinks`) | Pending |
| **G0-06** | iOS Info.plist *(if testing iOS)* | Verify deployment target `>=14.0`; `CFBundleURLTypes` includes reversed Google Client ID (`com.googleusercontent.apps.<CLIENT_ID>`) and `fairledger` custom scheme | iOS runner builds cleanly and handles `fairledger://join` | Pending |
| **G0-07** | Google Cloud `$0` OAuth Setup | 1. Create free GCP project (`fairledger-oauth`, no billing required).<br>2. Enable **Google Drive API** and **Google Picker API**.<br>3. Configure OAuth Consent Screen (**Testing** mode) with scopes **only**: `email`, `profile`, `https://www.googleapis.com/auth/drive.file`.<br>4. Register Android OAuth Client ID (`dev.fairledger.fairledger` + debug/release SHA-1) and iOS Client ID.<br>5. Add **Account A** and **Account B** as Test Users. | Consent screen shows only `drive.file` (never broad `drive` scope); both test accounts sign in on physical devices/emulators | Pending |

---

## 2. Test Accounts & Protocol Artifacts Reference

- **Device A / Account A:** Google Test Account A (e.g., `alice.qa@gmail.com`), Display Name `"Alice"`
- **Device B / Account B:** Google Test Account B (e.g., `bob.qa@gmail.com`), Display Name `"Bob"`
- **Optional Account C:** Google Test Account C (for non-creator invite / permission-recovery testing)
- **Drive Artifacts (`ADR-001`, `GoogleDriveSyncRepository`):**
  - Root folder on creator's Drive: `FairLedger_Groups/`
  - Group container folder: `group_<groupId>/` (`appProperties`: `flType=groupFolder`, `flGroupId=<groupId>`)
  - Pre-provisioned fixed-ID snapshot: `snapshot.json` (`flType=snapshot`, `flCompactionEpoch=0`)
  - Group manifest: `group_manifest.json` (`flType=manifest`, `snapshotFileId`, `memberFileMap`, `memberIds`)
  - Per-member op log: `ops_<memberKey>.json` where `memberKey = sha256(normalizedEmail).substring(0, 16)` (`flType=memberOps`, `flAuthorHash=<memberKey>`, `flCompactionEpoch=0`)

---

## 3. Manual E2E Verification Matrix (2-Google-Account `drive.file`)

Execute scenarios sequentially on two physical Android/iOS devices (or two Play-Services emulators) running the Gate 0 build.

| Case ID | Scenario & ADR Ref | Actor / Device | Step-by-Step Procedure | Expected UI & Local SQLite Outcome | Expected Google Drive / Sync Outcome | Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **E2E-01** | Offline Workspace & `'local_me'` Migration (`ADR-003`) | Device A (signed out) | 1. Launch app without signing in.<br>2. Create offline group `"Offline Pre-Merge"` and add a `$10.00` expense.<br>3. Go to **Google Cloud** tab -> tap **Connect Google Drive** -> sign in as **Account A**.<br>4. First test `"Not Now"` -> inspect **Groups** and **Google Cloud** tabs -> tap **Sync Now** -> then tap **Merge Now** on the banner. | 1. Modal `"Merge Offline Records?"` appears with accurate counts.<br>2. While deferred (`"Not Now"`), `"Unmerged Offline Data ... Merge Now"` banner is visible.<br>3. After `"Merge Now"`, `countLocalMeRecords() == 0`; creator is `'Account A'` (`"You"`). | While deferred (`"Not Now"`), `syncAll()` skips `'local_me'` groups/outbox (`0` `'local_me'` ops uploaded). After `"Merge Now"`, sync uploads migrated group/expense cleanly. | Pending |
| **E2E-02** | Group Creation & Fixed-ID Container Provisioning (`ADR-001`) | Device A (**Account A**) | 1. On **Groups** tab, tap **New Group**.<br>2. Enter name `"Alpine Trip"`, currency `USD`, type `TRIP`, tap **Create**.<br>3. Tap **Sync to Google Drive** (AppBar cloud icon) or **Sync Now**. | `"Alpine Trip"` appears on **Groups** tab; `Pending offline changes: 0` after sync; `groups.drive_folder_id` is populated. | Drive shows `FairLedger_Groups/group_<id>/` containing `snapshot.json`, `group_manifest.json`, and `ops_<memberKeyA>.json`. | Pending |
| **E2E-03** | Invite Member B & Pre-Provision Fixed-ID Op File (`ADR-001`) | Device A (**Account A**) | 1. Open `"Alpine Trip"` -> tap **Invite Member via Google Drive** icon.<br>2. Enter **Account B** email (mixed case, e.g., `Bob.QA@gmail.com`) -> tap **Invite**.<br>3. Tap **Copy Invite Link** and send the `fairledger://join?v=1&f=...` link (or folder ID) to Device B. | Dialog normalizes email to lowercase, displays `fairledger://join?...` URI, and shows `SnackBar` `"Invited bob.qa@gmail.com"`. | Drive grants `writer` permission to Account B on `group_<id>/`, `snapshot.json`, `group_manifest.json`, and pre-created `ops_<memberKeyB>.json`; `memberFileMap` updated in `group_manifest.json`. | Pending |
| **E2E-04** | Account B Picker / Invite Join under `drive.file` (`ADR-001`) | Device B (**Account B**) | 1. Sign in as **Account B** on Device B.<br>2. Open the `fairledger://join?...` deep link (or on **Groups** / **Google Cloud** tab tap **Join Shared Group**, authorize via Google Picker if prompted, paste invite URI, tap **Join Group**). | `"Alpine Trip"` appears on Device B's **Groups** tab with both members (`You`, `Alice`); no `403`/`404` errors. | Account B's `drive.file` token is bound to `group_<id>/`, `snapshot.json`, `group_manifest.json`, `ops_<memberKeyA>.json`, and `ops_<memberKeyB>.json`; `sync_cursors` rows recorded for pulled files. | Pending |
| **E2E-05** | Concurrent Offline Edits on Both Devices | Device A & Device B (Airplane Mode) | 1. Enable **Airplane Mode** (Wi-Fi & cellular OFF) on **both** devices.<br>2. **Device A**: Add Expense `"Cabin"` (`$120.00`, Equal split between Alice & Bob, Note: `"2 nights"`), then edit `"Cabin"` to `$100.00` (Note: `"Discount applied"`).<br>3. **Device B**: Add Expense `"Groceries"` (`$40.00`, Equal split between Alice & Bob) + record Settlement `"Bob paid Alice $15.00"` (`Method: UPI`, Note: `"Advance"`). | Both devices update local balances immediately offline without errors:<br>- Device A shows `"Cabin"` (`$100.00`, Alice `+50.00`).<br>- Device B shows `"Groceries"` (`$40.00`) & Settlement (`$15.00`).<br>Pending outbox badges are `> 0` on both devices. | Zero network calls; all ops queued in local `sync_outbox` with valid monotonic HLC timestamps. | Pending |
| **E2E-06** | Bidirectional Sync & Balance Convergence (`ADR-001` + HLC LWW) | Device A & Device B (Online) | 1. Disable Airplane Mode on **Device A** -> tap **Sync Now**.<br>2. Disable Airplane Mode on **Device B** -> tap **Sync Now**.<br>3. On **Device A**, tap **Sync Now** a second time so Device A pulls Device B's newly pushed ops. | After round-trip sync:<br>- Both devices show `"Cabin"` = `$100.00` (with `"Discount applied"`), `"Groceries"` = `$40.00`, and Settlement = `$15.00` (`UPI`, `"Advance"`).<br>- Net calculation: Alice paid `$100` (share `$50`), Bob paid `$40` (share `$20`) -> Bob owed Alice `$30.00`; after `$15.00` settlement, **both devices display identical transfer: `Bob -> Alice $15.00`**.<br>- **Friends** tab and **Activity** feed match on both devices. | Device A writes only to `ops_<memberKeyA>.json`; Device B writes only to `ops_<memberKeyB>.json`. Zero `ops_*` file overwrites across members. | Pending |
| **E2E-07** | Zero Duplicate Downloads on Re-Sync (`sync_cursors`) | Device A & Device B (Online, no edits) | 1. With zero new local or remote edits, tap **Sync Now** on **Device A**.<br>2. Tap **Sync Now** on **Device B**.<br>3. Inspect **Google Cloud** tab `"Last synced ... (↑ X uploaded, ↓ Y downloaded)"` and Drive API logs (if verbose logging enabled). | Both devices report **`(↑ 0 uploaded, ↓ 0 downloaded)`**; balances and lists remain unchanged with zero duplicate records. | `pullOperationsIncremental` compares `headRevisionId`, `md5Checksum`, and `compactionEpoch` against `sync_cursors` and skips downloading unchanged files (`0` file payload downloads). | Pending |
| **E2E-08** | Soft-Delete Tombstones & `simplifyDebts` Convergence | Device A & Device B | 1. **Device A**: Open `"Groceries"` -> tap **Delete** -> confirm soft-delete -> Sync.<br>2. **Device B**: Sync -> open **Activity** tab -> verify `"Groceries (Deleted)"` tombstone appears -> verify balance updates to `Bob -> Alice $35.00` (`$50.00 - $15.00`).<br>3. Verify Settlement History still displays `$15.00` settlement on both devices. | Both devices remove `"Groceries"` from active group expenses, show `"Groceries (Deleted)"` on **Activity** tab, and converge on `Bob -> Alice $35.00`. | `SyncOpType.deleteExpense` with `isDeleted: true` wins via HLC LWW and is persisted in `applied_ops`. | Pending |
| **E2E-09** | 1-on-1 Direct Friend Ledger & Canonical Folder Rule (`ADR-002`) | Device A & Device B | 1. On **Device A** (**Friends** tab) -> tap **Add Friend** -> enter **Account B** email -> add 1-on-1 expense `"Coffee"` (`$10.00`, paid by Alice).<br>2. Sync Device A -> Invite/Join on Device B (if not yet joined) -> Sync Device B.<br>3. Check **Groups** tab vs **Friends** tab on both devices. | - 1-on-1 ledger is **hidden** from **Groups** tab (`isDirect == true`).<br>- **Friends** tab shows cross-group net total (`$35.00 + $5.00 = $40.00`).<br>- `FriendDetailScreen` shows separate breakdown rows for `"Alpine Trip"` (`$35.00`) and `"1-on-1 Ledger"` (`$5.00`). | Canonical UUID v5 group ID matches across both devices; lexicographically smaller email owns canonical Drive container (`ADR-002`). | Pending |
| **E2E-10** | `drive.file` Permission / Non-Authorized Folder Recovery | Device B (**Account B**) | 1. Attempt **Join Shared Group** on Device B using a Drive folder ID **not** shared with Account B (or before Picker authorization).<br>2. Repeat after sharing & opening via Google Picker (`DrivePickerSheet`). | 1. Unshared/unauthorized attempt shows clear actionable message (`"Google Drive access is not yet authorized for folder ... Please open it using Google Picker first."`) with zero crash and zero SQLite corruption.<br>2. After authorization, join & sync succeed cleanly. | HTTP `403`/`404` handled gracefully in `joinGroupContainer` / `_tryReadWithAuthTracking` (`missingAuthorizedFileIds`). | Pending |
| **E2E-11** | Same-User Multi-Device Concurrent Push (`412` CAS) | Device A1 & Device A2 (**Account A** on 2 devices) | 1. Sign in as **Account A** on two devices (A1, A2) for `"Alpine Trip"`.<br>2. Create different offline expenses on A1 and A2.<br>3. Trigger **Sync Now** simultaneously on both. | Neither device loses its expense; after re-syncing, both expenses appear on A1, A2, and Device B. | `writeMemberLog` detects stale `headRevisionId` / `If-Match` `412` -> throws `RemoteRevisionConflictException` -> `pushOperations` re-reads `ops_<memberKeyA>.json`, merges ops, and retries up to 3 attempts. | Pending |
| **E2E-12** | Least-Privilege Scope & Zero-Limit Charter Audit | Device A & Google Account Settings | 1. Open Google Account -> Security -> Third-party access -> inspect **FairLedger** permissions.<br>2. Create >25 groups / >60 expenses offline in one session. | Only `drive.file` + profile/email granted (cannot read arbitrary Drive files). Zero paywalls, zero daily expense caps, zero Splitwise branding/strings. | Confirmed `drive.file` only per `04_TECHNICAL_DEVELOPMENT_GUIDE.md` §5.4. | Pending |

---

## 4. Execution Sign-Off Log

| Field | Value |
| :--- | :--- |
| **Tested Commit / Tag** | `___________________________` |
| **Device A (Model / OS)** | `___________________________` |
| **Device B (Model / OS)** | `___________________________` |
| **Tester Name** | `___________________________` |
| **Date Executed** | `___________________________` |
| **Gate 0 Result** | `[ ] PASS  [ ] FAIL` |
| **E2E-01 .. E2E-12 Result** | `[ ] ALL PASS  [ ] FAIL (attach logs/screenshots)` |
