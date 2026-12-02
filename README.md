# FairLedger

A free, unlimited, offline-first expense-splitting mobile app where every user stores and syncs their data in **their own Google Drive** (`drive.file` scope) with zero daily expense limits and zero developer-hosted database costs.

## Architecture Highlights

- **Local-First SQLite (`sqflite`)**: Instant offline expense logging, balance calculation, and activity history.
- **User-Owned Google Cloud Sync (`GoogleDriveSyncRepository`)**:
  - Uses OAuth 2.0 `https://www.googleapis.com/auth/drive.file` (least-privilege access only to files/folders created by the app).
  - Each group maps to a shared Google Drive folder (`FairLedger_Groups/<groupId>/`).
  - Each member writes immutable, append-only operation batches (`ops_<userId>_<hlc>.json`) ordered via **Hybrid Logical Clocks (HLC)** so offline edits never overwrite another member's changes.
- **Pluggable `SyncRepository` Interface**: Defaults to Google Drive; can be extended with a BYO-GCP / Firestore adapter.
- **Exact Financial Math**: All amounts use 64-bit integer minor units (e.g., cents/paise) with deterministic penny allocation and greedy min-cash-flow debt simplification.

## Prerequisites & Local Setup

1. **Install Flutter SDK** (3.19+ / Dart 3.3+): https://docs.flutter.dev/get-started/install
2. **Generate platform folders** (`android/` and `ios/`) inside this directory:
   ```bash
   flutter create . --org dev.fairledger --project-name fairledger
   ```
3. **Configure Free Google OAuth 2.0 Client IDs** (for Google Sign-In + Drive API):
   - Create a free Google Cloud project in [Google Cloud Console](https://console.cloud.google.com/).
   - Enable the **Google Drive API**.
   - Configure the OAuth Consent Screen and add scope `https://www.googleapis.com/auth/drive.file`.
   - Create an **Android OAuth Client ID** (with your package name `dev.fairledger.fairledger` and debug/release SHA-1) and/or an **iOS OAuth Client ID** (adding the reversed client ID URL scheme to `ios/Runner/Info.plist`).
4. **Install dependencies & run tests**:
   ```bash
   flutter pub get
   flutter test
   flutter run
   ```
