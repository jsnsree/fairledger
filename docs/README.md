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

## 2. R4 Team Decision & Environment Status

- **Decision (Conclude Sprint 0 Planning & Technical Confirmation):** Per `ORIGINAL_REQUEST.md` (`R4`), this engagement completes **Sprint 0** (`BA-001`, `BA-002`, `ARCH-001`, `ARCH-002`, `ARCH-003`, verified by `QA-001`), delivering the complete product plan, 22 feature specifications, resolved ADRs (`ADR-001`..`008`), confirmed technical development details, full numbered ticket backlog, and Sprint 1–6 execution plans.
- **Why Development is Staged for Sprint 1:** `flutter` and `dart` SDKs are not installed on this Windows host, preventing local execution of `flutter create .`, `flutter pub get`, `flutter analyze`, and `flutter test`. Staging **Sprint 1** cleanly lets `senior_developer`, `junior_developer`, and `qa_tester` immediately execute `ARCH-101`..`QA-109` on any Flutter-equipped workstation or CI runner without rework or blocked design decisions.

---

## 3. Role Quick-Start Onboarding

- **BA / Client (`ba_client`)**: Review `01_PRODUCT_PLAN.md` & `02_FEATURE_SPECIFICATIONS.md`; prepare Store/OAuth kit under `BA-604` prior to Phase 3 launch.
- **Software Architect (`architect`)**: Enforce layer boundaries, `ADR-001`..`008`, and SQLite migration contracts (`03_ARCHITECTURE_AND_ADRS.md`, `04_TECHNICAL_DEVELOPMENT_GUIDE.md`).
- **Senior Developer (`senior_developer`)**: Start Sprint 1 with `ARCH-101` -> `ARCH-102` -> `CORE-103` (`lib/domain/models.dart`, `hlc.dart`, `debt_simplifier.dart`, `lib/data/*`, `lib/state/ledger_providers.dart`).
- **Junior Developer (`junior_developer`)**: Start Sprint 1 with `DOM-106` (`money.dart`, `split_calculator.dart`), then execute `UI-104` -> `UI-105` (`lib/ui/*`).
- **QA / Tester (`qa_tester`)**: Audit Sprint 0 completeness (`QA-001`), then execute Sprint 1 `QA-107` (`sqflite_common_ffi` + fake `SyncRepository`), `QA-108` (`widget_test.dart`), and `QA-109` (2-account Drive E2E matrix).
