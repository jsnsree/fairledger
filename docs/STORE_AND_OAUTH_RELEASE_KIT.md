# FairLedger — Store Listings, Privacy Policy, IP Clearance & OAuth Verification Kit (`BA-604`)

**Application:** FairLedger  
**Package / Bundle ID:** `dev.fairledger.fairledger`  
**Version:** `0.1.0+1`  
**Scope Model:** Google OAuth `email`, `profile`, `https://www.googleapis.com/auth/drive.file`  

---

## 1. Clean-Room Store Listing Copy (Google Play & Apple App Store)

### App Name & Subtitle
- **Title (<= 30 chars):** `FairLedger: Split & Sync Free`
- **Short Description (<= 80 chars):** `100% free, unlimited expense splitting synced directly to your own Google Drive.`

### Full Store Description (Play Store / App Store)
> Split shared bills, group trips, household rent, and 1-on-1 balances with **FairLedger** — 100% free forever with **zero daily limits**, zero ads, zero paywalls, and **zero developer servers**.
>
> **Your Cloud, Your Data**
> - **Offline-First SQLite Storage:** Add and edit expenses even on flights or offline trips. Changes merge cleanly without conflicts.
> - **Zero-Setup Google Drive Sync (`drive.file`):** FairLedger creates and accesses only the shared group folders and receipt files you explicitly authorize — never your unrelated Drive files.
> - **Optional End-to-End Group Encryption (E2EE):** Enable AES-256-GCM encryption per group and share decryption keys out-of-band via QR code.
> - **Optional BYO-GCP / Firestore Mode:** Power users and families can connect their own Google Cloud / Firebase Firestore project with custom security rules.
>
> **Everything Included Free**
> - Equal, exact amount, percentage, weighted share, and itemized receipt line splits (with tax & tip allocation)
> - Multi-currency expenses with immutable FX rate snapshots & debt simplification toggle
> - Free on-device receipt OCR scanning (runs offline via Google ML Kit) & compressed photo backup
> - Recurring expenses, spending analytics charts, UPI payment links (with explicit confirm guard), CSV/PDF reports, and lossless JSON backup/restore
> - Accessible Material 3 light & dark themes, screen-reader semantics, 200% font scaling, and RTL Arabic support

### Release Notes (`0.1.0+1`)
- Initial clean-room release of FairLedger (Phases 1–3): offline-first ledger, Google Drive (`drive.file`) sync, multi-currency FX, on-device receipt OCR, itemized splits, recurring bills, charts, CSV/PDF/JSON export, optional E2EE QR key exchange, UPI deep links, local reminders, home widget bridge, optional BYO-GCP Firestore adapter, and English / Arabic RTL localization.

---

## 2. Privacy Policy (`privacy-policy.md` Publish-Ready Text)

**Effective Date:** December 2026  
**Developer Contact:** `privacy@fairledger.dev` *(update before store submission)*  

1. **Zero Central Servers:** FairLedger does not operate developer-owned application servers, telemetry pipelines, ad SDKs, or user analytics trackers.
2. **Local Storage:** All expenses, groups, settlement records, recurring rules, FX snapshots, and preferences are stored locally on your device in SQLite. Encryption keys for E2EE groups are stored locally in Android Keystore / iOS Keychain (`flutter_secure_storage`).
3. **Google Drive Access (`drive.file`):** When you sign in with Google, FairLedger requests only `email`, `profile`, and `https://www.googleapis.com/auth/drive.file` scopes. FairLedger can only read/write the group folders, sync operation logs, and receipt images created or explicitly opened within FairLedger.
4. **Optional BYO-GCP / Firestore:** If you opt in to Advanced BYO-GCP mode, data syncs exclusively to the GCP / Firebase project you configure and govern under your own security rules.
5. **On-Device Receipt OCR:** Receipt text scanning runs locally via ML Kit Text Recognition on your device; FairLedger does not upload images to developer servers.
6. **Data Export & Deletion:** You may export all ledger records anytime via CSV, PDF, or lossless JSON, sign out, delete shared folders from your Google Drive, or uninstall the app to remove local data.

---

## 3. Google Play Data Safety & Apple App Privacy Declarations

| Question / Category | FairLedger Declaration | Justification |
| :--- | :--- | :--- |
| **Does your app collect or share user data with developer/third parties?** | **No collection by developer** | All ledgers stay on-device or inside user's own Google Drive / user's own GCP project (`drive.file`). |
| **Account Info (Name, Email)** | Stored on-device / user Drive only; optional anonymous offline mode `'local_me'` supported | Used solely to display member names and map shared folders across group members. |
| **Financial / Purchase / Expense Data** | User-controlled in local SQLite & user Drive/BYO-GCP; optionally E2EE encrypted (`AES-256-GCM`) | Developer has zero server access or decryption visibility. |
| **Photos (Receipts)** | Compressed locally (<= 500 KB) & uploaded to user's Drive / Firestore doc | User-initiated attachments only; OCR processed on-device. |
| **Crash / Analytics / Advertising ID** | **None collected / No ad SDKs** | Zero third-party analytics or ad dependencies in `pubspec.yaml`. |
| **Account Deletion Mechanism** | Sign out + Delete local records / remove group folders in Google Drive | No developer-side user database exists to purge. |

---

## 4. Clean-Room IP & Trademark Clearance Checklist

Verify **0 prohibited hits** prior to build submission:

- [x] **Brand Name:** `FairLedger` (distinct clean-room finance utility name; no visual or phonetic overlap with commercial competitors).
- [x] **Package / Application ID:** `dev.fairledger` / `dev.fairledger.fairledger`.
- [x] **Color Palette:** Material 3 indigo seed `#3F51B5`, calibrated WCAG 2.1 AA `#0E6F45` / `#B3261E` (light) and `#6CE3AE` / `#FF8A80` (dark).
- [x] **Code & String Audit Command:** Run `grep -rn -i "<prohibited competitor terms>" lib/ test/ docs/` -> must equal **0 hits**.
- [ ] **USPTO TESS & WIPO Global Brand Database Check:** Confirm zero conflicting active Class 9 / Class 36 marks for `"FairLedger"` in target launch jurisdictions before trademark filing.

---

## 5. Google OAuth `drive.file` Consent Screen Verification Script

Google classifies `https://www.googleapis.com/auth/drive.file` as a **Recommended Non-Sensitive** scope (narrower and simpler than full `drive`), requiring an OAuth Consent Screen + brief YouTube verification demo if published publicly beyond 100 test users:

### Screen-Recording Demo Script (~90 seconds)
1. **0:00–0:15 (Offline Capability):** Launch FairLedger offline, create an expense group and add an expense (`Zero daily limits` banner visible).
2. **0:15–0:35 (OAuth Consent Screen):** Tap `Cloud Sync -> Connect Google Drive`. Show the OAuth consent screen clearly displaying `FairLedger`, the Google Client ID, and the exact single Drive permission requested: *"See, edit, create, and delete only the specific Google Drive files you use with this app"* (`drive.file`).
3. **0:35–0:55 (Merge & Drive Folder Creation):** Approve consent, tap `Merge & Continue` for `'local_me'` migration, tap `Sync Now`, and show the created `FairLedger_Groups/<group>` folder and `ops_<memberKey>.json` inside Google Drive web UI.
4. **0:55–1:20 (1-Tap Friend Join under `drive.file`):** Share invite link with a second account, open link in FairLedger, authorize the specific shared folder/file via Drive Picker (`drive.file` grant), add a counter-expense from Device B, and sync both devices.
5. **1:20–1:30 (Least-Privilege & Privacy Summary):** Point out Settings -> Privacy & Zero-Limit Promise and Privacy Policy URL confirming zero unrelated Drive files are ever accessed.
