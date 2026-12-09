# FairLedger

A 100% free, unlimited, offline-first expense-splitting app for Android and iOS where users store and sync shared ledgers directly in **their own Google Drive** (`drive.file` scope) — or optionally connect their **own GCP / Firebase Firestore project** — with zero ads, zero paywalls, and zero developer-hosted servers.

## Features (Phases 1–3)

- **Offline-First SQLite (`sqflite`) & HLC Conflict Resolution**: Instant expense logging, editing, and soft-delete tombstones ordered deterministically by Hybrid Logical Clocks (`lib/domain/hlc.dart`).
- **Google Drive Sync (`drive.file` Scope)**: Fixed-ID per-member operation logs (`ops_<memberKey>.json`), `group_manifest.json`, CAS optimistic concurrency (`412`), `'local_me'` atomic offline migration, and 1-on-1 friend ledgers.
- **Multi-Currency, Receipts & OCR**: Immutable FX rate snapshots (`FxRateService`), compressed receipt attachments (`<= 500 KB`), and offline on-device ML Kit OCR (`ReceiptOcrService`).
- **Power Expense Splitting & Analytics**: 5 split modes (`equal`, `exact`, `percentage`, `shares`, `adjustment`), itemized receipt line splitting with tax/tip allocation, debt simplification toggle, recurring bills, spending charts, and formula-safe CSV, PDF, and lossless JSON backup/restore.
- **Privacy, Widgets, Reminders & Payments**: Optional per-group **AES-256-GCM E2EE** with QR key exchange (`EncryptedSyncRepository`), home-screen Quick-Add widgets (`FairLedgerWidgetProvider` / `ios/FairLedgerWidget`), smart local reminders, and `upi://pay` links with explicit `"Mark as Paid"` confirmation guard.
- **BYO-GCP Firestore, Background Sync & Accessibility**: Runtime-swappable `GcpFirestoreSyncRepository` (`sync_adapter_config`), `workmanager` background outbox sync, English + Arabic (`ar`) RTL localization, 200% font-scale layout safety, and WCAG 2.1 AA contrast.

## Prerequisites & Local Setup

1. **Install Flutter SDK** (`Flutter >= 3.29` / `Dart >= 3.7`, CI runs `3.50.1`): https://docs.flutter.dev/get-started/install
2. **Generate localizations, launcher icons & splash assets**:
   ```bash
   flutter pub get
   flutter gen-l10n
   dart run flutter_launcher_icons -f flutter_launcher_icons.yaml
   dart run flutter_native_splash:create --path=flutter_native_splash.yaml
   ```
3. **Run static analysis & full automated test suite**:
   ```bash
   flutter analyze --no-fatal-infos
   flutter test --reporter expanded
   ```
4. **Configure Free Google OAuth 2.0 (`drive.file`)**:
   - Create a free project in [Google Cloud Console](https://console.cloud.google.com/) and enable **Google Drive API** + **Google Picker API**.
   - Configure OAuth consent (`email`, `profile`, `https://www.googleapis.com/auth/drive.file`).
   - Add an **Android OAuth Client ID** (`dev.fairledger.fairledger` + debug/release SHA-1) and/or an **iOS OAuth Client ID** (replacing `REPLACE_WITH_REVERSED_IOS_CLIENT_ID` in `ios/Runner/Info.plist`).
5. **Signed Play Store Releases & Privacy Policy Hosting**:
   - Copy `android/key.properties.example` to `android/key.properties` for local signed builds, or configure `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEY_ALIAS`, `ANDROID_STORE_PASSWORD`, and `ANDROID_KEY_PASSWORD` in GitHub Secrets and push a `v*` tag for `.github/workflows/release.yml`.
   - Enable **GitHub Pages** (`Source: Deploy from branch -> main / docs`) to publish `docs/index.html` and `docs/privacy.html`.
   - Follow [`docs/QA_DRIVE_E2E_MATRIX.md`](./docs/QA_DRIVE_E2E_MATRIX.md) and [`docs/STORE_AND_OAUTH_RELEASE_KIT.md`](./docs/STORE_AND_OAUTH_RELEASE_KIT.md) for device E2E and store submission.
