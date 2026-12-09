# FairLedger — Reference Documentation Index

**Project:** FairLedger (`dev.fairledger.fairledger`, v`0.1.0+1`)  
**Charter:** 100% Free Forever • Zero Daily Limits • User-Owned Google Drive / BYO-GCP Storage • Clean-Room IP Safe  

---

## 1. Documentation Suite

| Doc | File | Owner | Purpose |
| :--- | :--- | :--- | :--- |
| **01** | [`01_PRODUCT_PLAN.md`](./01_PRODUCT_PLAN.md) | `ba_client` | Product vision, personas, clean-room IP/trademark rules, zero-limit charter, multi-phase strategy, Google OAuth `drive.file` verification & Privacy Policy plan, NFRs. |
| **02** | [`02_FEATURE_SPECIFICATIONS.md`](./02_FEATURE_SPECIFICATIONS.md) | `ba_client` | Detailed functional specs, edge cases, UI/UX copy guidelines, and objective acceptance criteria for all **22 features** (`FEAT-P1-01`..`10`, `FEAT-P2-01`..`07`, `FEAT-P3-01`..`05`). |
| **03** | [`03_ARCHITECTURE_AND_ADRS.md`](./03_ARCHITECTURE_AND_ADRS.md) | `architect` | File-by-file & symbol-by-symbol codebase gap audit, Mermaid system & sync diagrams, and formal ADRs (`ADR-001`..`ADR-008`) resolving `drive.file` sync, 1-on-1 ledgers, `'local_me'` migration, `sqflite` vs Drift, and Phase 2/3 schemas. |
| **04** | [`04_TECHNICAL_DEVELOPMENT_GUIDE.md`](./04_TECHNICAL_DEVELOPMENT_GUIDE.md) | `architect` | Confirmed tech stack & permissive OSS license matrix, layer boundaries, complete SQLite v1–v4 DDL & migration rules, Riverpod/Sync contracts, platform/OAuth prerequisites, and testing strategy. |
| **05** | [`05_TICKET_BACKLOG.md`](./05_TICKET_BACKLOG.md) | `architect` & `ba_client` | Complete numbered ticket backlog across Sprints 0–6 (preserving Sprint 1 kickoff IDs `ARCH-101`..`QA-109`), with role owners, target files, dependencies, and objective acceptance criteria. |
| **06** | [`06_SPRINT_PLANS.md`](./06_SPRINT_PLANS.md) | `architect` & `ba_client` | Sequenced Sprint 0–6 execution plans, critical paths, risk mitigations, DoD gates, and the **End-to-End Traceability Matrix** (`FEAT-*` -> Tickets -> Sprint -> Verification). |

---

## 2. Project Delivery & Environment Status

- **Sprint 0 (Planning & Architecture):** Completed (`BA-001`, `BA-002`, `ARCH-001`, `ARCH-002`, `ARCH-003`, `QA-001`).
- **Sprint 1 & Sprint 2 (Phase 1 MVP Core & Completion):** Implemented and verified on GitHub Actions CI (`https://github.com/jsnsree/fairledger`, commit `d01b563`, run `47018401663`: `flutter analyze --no-fatal-infos` 0 errors/0 warnings, `+53: All tests passed!`, `fairledger-debug-apk` built). Only physical 2-account device Drive E2E verification (`QA-109` / Gate 0 in [`QA_DRIVE_E2E_MATRIX.md`](./QA_DRIVE_E2E_MATRIX.md)) remains pending a real device + GCP OAuth setup.
- **Sprint 3 (Phase 2 Pro Part 1 — Multi-Currency FX, Receipt Drive Upload & On-Device OCR):** Completed and verified on GitHub Actions CI (commit `db4e591`, run `47183812860`: FX/OCR Gate passed).
- **Sprint 4 (Phase 2 Pro Part 2 — Itemized Splits, Recurring Bills, Charts & Export/Restore):** Completed and verified on GitHub Actions CI (commit `62926bd`, run `47193866174`: `flutter analyze --no-fatal-infos` 0 errors/0 warnings, `+108: All tests passed!`, `fairledger-debug-apk` built, Phase 2 Feature-Complete Free Gate passed).
- **Sprint 5 (Phase 3 Polish Part 1 — E2EE Vault, Home Widgets, Local Reminders & UPI Deep Links):** Completed and verified on GitHub Actions CI (commit `b524dc4`, run `47252889277`: `flutter analyze --no-fatal-infos` 0 errors/0 warnings, `+140: All tests passed!`, `fairledger-debug-apk` built, Privacy & Ecosystem Gate passed).
- **Sprint 6 (Phase 3 Part 2 — BYO-GCP Firestore Adapter, `workmanager` Sync, i18n/RTL, WCAG AA & Release Kit):** Completed and verified on GitHub Actions CI (commit `edbf86e`, run `47275755184`: `flutter analyze --no-fatal-infos` 0 errors/0 warnings, `+149: All tests passed!`, `fairledger-debug-apk` built, Production Store & OAuth Gate passed).
- **Current Stage (Native Platform Configs, Pages & Release CI):** Checked-in `android/` & `ios/` release manifests, custom launcher icon/splash assets, deep links, ProGuard rules, widget providers, `.github/workflows/release.yml`, and GitHub Pages (`https://jsnsree.github.io/fairledger/`, `docs/index.html` & `docs/privacy.html`) verified across Linux tests, Android debug APK, Android R8 AAB, and iOS no-codesign release builds (commit `e6e5049`, run `48258277621`); ready for `$0` Google Cloud OAuth setup, keystore secrets, Xcode WidgetKit wiring, and physical 2-account E2E verification (`QA_DRIVE_E2E_MATRIX.md`).
- **CI Execution:** Because `flutter` and `dart` SDKs are not installed on this local Windows workstation, static analysis, automated tests, and Android debug APK smoke builds execute via GitHub Actions (`.github/workflows/ci.yml`).

---

## 3. Role Quick-Start Onboarding

- **BA / Client (`ba_client`)**: Review `01_PRODUCT_PLAN.md` & `02_FEATURE_SPECIFICATIONS.md`; prepare Store/OAuth kit under `BA-604` prior to Phase 3 launch.
- **Software Architect (`architect`)**: Enforce layer boundaries, `ADR-001`..`008`, and SQLite migration contracts (`03_ARCHITECTURE_AND_ADRS.md`, `04_TECHNICAL_DEVELOPMENT_GUIDE.md`).
- **Senior Developer (`senior_developer`)**: Start Sprint 1 with `ARCH-101` -> `ARCH-102` -> `CORE-103` (`lib/domain/models.dart`, `hlc.dart`, `debt_simplifier.dart`, `lib/data/*`, `lib/state/ledger_providers.dart`).
- **Junior Developer (`junior_developer`)**: Start Sprint 1 with `DOM-106` (`money.dart`, `split_calculator.dart`), then execute `UI-104` -> `UI-105` (`lib/ui/*`).
- **QA / Tester (`qa_tester`)**: Audit Sprint 0 completeness (`QA-001`), then execute Sprint 1 `QA-107` (`sqflite_common_ffi` + fake `SyncRepository`), `QA-108` (`widget_test.dart`), and `QA-109` (2-account Drive E2E matrix).
