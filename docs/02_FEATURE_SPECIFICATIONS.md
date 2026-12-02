# FairLedger — Full Feature Specifications

**Document Status:** Approved for Architecture & Ticket Decomposition  
**Owner:** BA / Client (`ba_client`)  
**Scope:** Complete functional specifications for Phase 1 (`FEAT-P1-01`–`10`), Phase 2 (`FEAT-P2-01`–`07`), and Phase 3 (`FEAT-P3-01`–`05`).  
**Policy:** Zero daily limits, zero paywalls, clean-room FairLedger copy and Material 3 indigo/slate UI (`lib/ui/theme.dart`).

---

## Feature Index

### Phase 1: MVP Core Parity
- **`FEAT-P1-01`**: Google Auth, Offline Workspace Fallback & `'local_me'` Identity Migration Prompt UX *(Sprint 1 Story 5)*
- **`FEAT-P1-02`**: Unlimited Groups & 1-on-1 Friend Ledgers
- **`FEAT-P1-03`**: All 5 Split Modes, Multi-Payer, Participant Selection, Notes & Date Picker *(Sprint 1 Story 2)*
- **`FEAT-P1-04`**: Expense Detail View, Edit Mode & Soft-Delete Tombstones *(Sprint 1 Story 1)*
- **`FEAT-P1-05`**: Net Balances & Group Debt Simplification Toggle
- **`FEAT-P1-06`**: Flexible Settle Up & Settlement History *(Sprint 1 Story 3)*
- **`FEAT-P1-07`**: Friends Tab, Cross-Group Balances & Friendly Display Names *(Sprint 1 Story 6 & Story 5)*
- **`FEAT-P1-08`**: Unified Activity Feed (Expenses, Settlements & Tombstones)
- **`FEAT-P1-09`**: Offline-First Sync & `drive.file`-Compatible Group Invite / Join UX *(Sprint 1 Story 4)*
- **`FEAT-P1-10`**: Search, Filtering & Basic App Settings

### Phase 2: Pro Features (Included Free)
- **`FEAT-P2-01`**: Multi-Currency Expenses & Free ECB/Frankfurter FX Rate Snapshots
- **`FEAT-P2-02`**: Unlimited Receipt Photo Attachments to Google Drive
- **`FEAT-P2-03`**: Free On-Device Receipt OCR (ML Kit)
- **`FEAT-P2-04`**: Itemized Receipt Splitting with Proportional Tax & Tip
- **`FEAT-P2-05`**: Recurring Expenses & Local Auto-Generation
- **`FEAT-P2-06`**: Spending Charts & Category Analytics
- **`FEAT-P2-07`**: Full CSV, PDF & JSON Export and Backup/Import

### Phase 3: Polish, Privacy & BYO-GCP
- **`FEAT-P3-01`**: Home Screen Quick-Add Widgets & App Shortcuts
- **`FEAT-P3-02`**: Smart Local Reminders & Payment Deep Links (`upi://pay`, etc.)
- **`FEAT-P3-03`**: Optional End-to-End Group Encryption (QR / Key Wrap)
- **`FEAT-P3-04`**: Optional BYO-GCP Firestore Real-Time Sync Adapter
- **`FEAT-P3-05`**: Accessibility, Localization (i18n) & Store Release Polish

---

## Phase 1: MVP Core Parity

---

### `FEAT-P1-01` — Google Auth, Offline Workspace Fallback & `'local_me'` Identity Migration Prompt UX

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 5 (*Offline-to-Google Identity Migration & Friendly Display Names*)
- **User Story**:  
  *As a new or offline-first user, I want to start logging expenses immediately without signing in, and when I later connect my Google Account, I want a clear confirmation prompt to merge my offline `'local_me'` records into my Google identity so that I never lose local history or split my balances across two identities.*

#### Functional Rules & Edge Cases
1. **Immediate Offline Workspace**: On first app launch with no signed-in Google user (`state.currentUser == null`), `LedgerState.activeUserId` defaults to `'local_me'`. All Phase 1 group, friend, expense, and settlement features work without requiring sign-in.
2. **Google Sign-In (`drive.file` Scope)**: Signing in via `_CloudTab` ("Connect Google Drive") authenticates with scopes `email`, `profile`, and `https://www.googleapis.com/auth/drive.file`, caches the user profile in local SQLite (`users` table), and initializes sync readiness.
3. **One-Time `'local_me'` Migration Detection**: Immediately upon successful Google Sign-In, if local SQLite contains any groups (`member_ids`), expenses (`payers`, `splits`, `updated_by`), settlements (`from_user_id`, `to_user_id`, `updated_by`), or pending `sync_outbox` records referencing `'local_me'`, the app presents a modal confirmation dialog before syncing.
4. **Confirmation & Atomic Merge**:
   - **If User Confirms ("Merge & Continue")**: Replace `'local_me'` references across local groups, expenses, settlements, and pending outbox operations with the signed-in user's canonical ID (e.g., normalized lowercase email) in a single atomic transaction, enqueue/update sync state, and show a confirmation `SnackBar`.
   - **If User Taps "Not Now"**:
     - The user **remains signed in** as `user.email`, **but** all unmerged `'local_me'` records remain strictly local-only and are **never uploaded to Google Drive** (`syncAll()` explicitly skips any group, expense, settlement, or outbox operation that still references `'local_me'`) so `'local_me'` never leaks into shared Drive folders.
     - A persistent/dismissible banner on `_CloudTab` and `_GroupsTab` displays the unmerged offline item count with a **"Merge Now"** CTA so the user can trigger the atomic merge at any time later.
     - Unmerged `'local_me'` balances are surfaced separately in the UI (e.g., an `"Offline Local Balance"` sub-row/section) rather than being silently dropped or misclassified as a friend named `'local_me'` in the `Friends` tab.
5. **Re-Sign-In Idempotency**: If the user signs out and later signs back into the same Google account, no duplicate migration prompt appears if no `'local_me'` records exist.
6. **Edge Case — Different Account Sign-In**: If the device already holds synced records for Account A and the user signs into Account B, do not silently merge Account A's records into Account B; only `'local_me'` offline records are eligible for automatic identity migration.
7. **Error Handling**: If Google Sign-In is canceled by the user (`account == null`), remain in `'local_me'` mode without showing an error banner. Network/OAuth errors show a friendly inline message in `_CloudTab` and do not crash.

#### UI/UX & Copy Guidelines
- **Location**: `HomeShell` (`_CloudTab`), plus global modal dialog triggered on sign-in transition.
- **Copy**:
  - Cloud Tab Header: `"Your Own Google Cloud Storage"`
  - Sign-In CTA: `"Connect Google Drive"`
  - Migration Dialog Title: `"Merge Offline Records?"`
  - Migration Dialog Body: `"You have [N] groups and [M] expenses created offline on this device. Merge them into your Google account ([email]) so you can back up and sync them to your Google Drive?"`
  - Migration Actions: `"Not Now"` (TextButton) / `"Merge & Continue"` (FilledButton).
  - Unmerged Offline Banner (`_CloudTab` & `_GroupsTab`): `"You have [N] unmerged offline records kept local-only. Tap Merge Now to sync them with [email]."` with `"Merge Now"` action button.
  - Success SnackBar: `"Merged offline records into [displayName]."`

#### Objective Acceptance Criteria
1. Launching the app offline allows creating groups, expenses, and settlements under `'local_me'` with zero sign-in walls.
2. Signing into Google when `'local_me'` records exist triggers the `"Merge Offline Records?"` dialog displaying accurate counts.
3. Confirming migration replaces all `'local_me'` references across groups, expenses, settlements, and `sync_outbox` atomically, leaving zero `'local_me'` rows in those tables, and recalculates balances seamlessly.
4. Tapping `"Not Now"` keeps the user signed in as `user.email`, excludes all `'local_me'` groups/ops from `syncAll()` Drive uploads, displays unmerged `'local_me'` balances separately (never as a friend named `'local_me'`), and shows a `"Merge Now"` banner on `_CloudTab` and `_GroupsTab`.
5. Canceling Google Sign-In leaves all `'local_me'` data intact and displays no unhandled error state.

#### Architect Confirmation Needed
- Confirm the exact atomic SQLite migration mechanics (including handling `sync_outbox` JSON payload rewriting, HLC `nodeId` updates if needed, and avoiding duplicate member entries when `'local_me'` and the Google email already coexist in a group).

---

### `FEAT-P1-02` — Unlimited Groups & 1-on-1 Friend Ledgers

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **User Story**:  
  *As a user, I want to create an unlimited number of expense groups and 1-on-1 friend ledgers with zero daily caps so that I can track every trip, household, couple, and casual 1-on-1 shared cost in one place.*

#### Functional Rules & Edge Cases
1. **Unlimited Creation**: Zero caps on number of groups, 1-on-1 ledgers, members, or expenses.
2. **Group Properties**: Groups support `name` (non-empty trimmed string, max 80 chars recommended), `category` (`GroupCategory`: `trip`, `home`, `couple`, `friends`, `other`), `defaultCurrency` (any `CurrencySpec.supported` ISO-4217 code in Phase 1; expanded in Phase 2), `memberIds` (deduplicated lowercase emails + creator), and `simplifyDebts` (default `true`, editable).
3. **1-on-1 Friend Ledgers**: Users can log a direct 1-on-1 expense with a specific friend (by email/contact profile) from the `Friends` tab (`FEAT-P1-07`) or a quick "+ Friend Expense" flow without creating a named multi-person group.
   - Direct 1-on-1 ledgers must **not** clutter the `Groups` tab list; they surface inside the `Friends` tab and contribute to the user's overall balance and friend balance.
   - Direct 1-on-1 ledgers must sync cleanly across both participants' devices when signed in.
4. **Group Management**: Users can edit group name, category, default currency (for future expenses), and `simplifyDebts` setting from `GroupDetailScreen` settings/menu.
5. **Edge Cases**:
   - Creating a group with empty/whitespace name is blocked with inline validation (`"Please enter a group name"`).
   - Invalid/malformed email entries in the member field are caught and surfaced cleanly before saving.
   - Duplicate member emails (including creator's own email with different casing/whitespace) are normalized (`trim().toLowerCase()`) and deduplicated.

#### UI/UX & Copy Guidelines
- **Location**: `HomeShell` (`_GroupsTab` FAB `"New Group"`, Create Group Dialog), `Friends` tab (`FEAT-P1-07`), `GroupDetailScreen`.
- **Groups Tab**: Shows `"Overall Balance (Unlimited & Free)"` summary card + list of non-direct `ExpenseGroup` cards (`category` icon, `name`, `memberCount`, `defaultCurrency`, and user's net balance inside that group).
- **Empty State**: `"No groups yet. Tap New Group to start splitting!"`

#### Objective Acceptance Criteria
1. Users can create > 20 groups and > 50 expenses in a single day with zero throttling, prompts, or paywalls.
2. Creating a group with `" Alice@Gmail.com, alice@gmail.com "` normalizes and deduplicates to a single `"alice@gmail.com"` alongside the creator.
3. Direct 1-on-1 expenses do not appear as clutter in `_GroupsTab`, appear under the corresponding friend in the `Friends` tab, and update overall net balances accurately.
4. Editing a group's `name`, `category`, or `simplifyDebts` persists across app restarts and generates a sync op.

#### Architect Confirmation Needed
- Confirm the canonical data model for 1-on-1 friend ledgers (e.g., canonical 2-member direct `ExpenseGroup` with `isDirect = true` vs nullable `group_id` on `expenses`/`settlements`) and how direct ledgers are hidden from `_GroupsTab` and synced under `drive.file`.

---

### `FEAT-P1-03` — All 5 Split Modes, Multi-Payer, Participant Selection, Notes & Date Picker

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 2 (*Multi-Payer, Participant Selection, Notes & Live Validation*)
- **User Story**:  
  *As a member splitting a bill, I want to choose who paid (including multiple payers), select which members participated, split using any of 5 modes (Equal, Exact, Percentage, Shares, Adjustment), attach notes and an expense date, and see live remaining-amount validation before saving so that complex real-world bills are always accurate.*

#### Functional Rules & Edge Cases
1. **All 5 Split Modes (`SplitCalculator`)**:
   - **Equal (`=`)**: Divides `totalMinor` equally across **checked participants** (`participantIds`), allocating remainder minor units deterministically in sorted `userId` order. At least 1 participant must remain checked.
   - **Exact (`Exact`)**: User enters exact minor/major amounts per member; sum must equal `totalMinor` exactly. Unchecked/blank members default to `0`.
   - **Percentage (`%`)**: User enters percentages per member; sum must equal `100.0%` (within `0.01` tolerance), distributed via largest-remainder (Hamilton) method.
   - **Shares (`Shares`)**: User enters non-negative weights (e.g., `2`, `1`, `0.5`); total shares must be `> 0`, distributed via Hamilton method.
   - **Adjustment (`+/-`)**: User enters signed minor/major adjustments (e.g., `+5.00` for dessert or `-2.00` discount); adjustments cannot exceed `totalMinor`, remaining amount is split equally among checked participants, and no participant's final owed amount may be `< 0`.
2. **Multi-Payer Support**:
   - Toggle between single-payer dropdown (fast default) and `"Multiple people paid"` mode.
   - In multi-payer mode, each group member has an amount input; `sum(payers.paidMinor)` must equal `amountMinor`, and payers with `0` paid are omitted from `payers` list.
3. **Participant Selection**:
   - Each member has a checkbox to include/exclude them from the expense split (especially critical for `Equal` and `Adjustment` splits when 1 person skips a meal/activity).
   - If all participants are unchecked, saving is blocked with `"Select at least one participant"`.
4. **Notes & Expense Date**:
   - Render `_notesController` as an optional multiline `"Notes (optional)"` text field in `AddExpenseSheet` (currently initialized in `add_expense_sheet.dart` lines 24/148–150 but not rendered in `build()`).
   - Provide an interactive **Date Picker** defaulting to today (`DateTime.now()`), passing `expenseDateMillis` to `LedgerCoordinator.recordExpense`.
5. **Live Remaining Validation & Input Hardening**:
   - Display a live summary banner above `"Save Expense"` showing remaining/difference for `Exact` (e.g., `"$5.00 left to assign"` / `"Matched"`), `Percentage` (e.g., `"10.0% remaining"` / `"100.0% matched"`), `Adjustment` (live per-person preview), and `Multi-Payer` (e.g., `"$12.00 paid of $20.00 ($8.00 remaining)"`).
   - Reject `NaN`, `Infinity`, `-Infinity`, negative exact/percentage/share inputs, and over-precision monetary decimals (e.g., `"12.345"` for USD where `minorDigits == 2`, or `"10.5"` for JPY where `minorDigits == 0`) with a clear `FormatException` message rather than silent truncation in `Money.parseMajor`.
6. **Category Safety**:
   - Provide non-empty category selection (`Food & Drink`, `Groceries`, `Travel`, `Lodging`, `Utilities`, `Entertainment`, `General`). Guard UI rendering (e.g., `GroupDetailScreen` avatar) against empty category strings from synced/legacy records (`category.isEmpty ? '?' : category[0]`).

#### UI/UX & Copy Guidelines
- **Location**: `lib/ui/add_expense_sheet.dart` (`AddExpenseSheet`).
- **Layout**: Modal bottom sheet with sticky header, Description, Amount + Category row, Date chip/field, Paid by (Single / Multiple toggle), `SegmentedButton<SplitMode>` (`=`, `Exact`, `%`, `Shares`, `+/-`), member checklist/inputs with friendly names (`"You"`, `displayName`), live validation badge (green `FairLedgerTheme.positiveColor` when balanced, error color when unbalanced), optional Notes field, and full-width `"Save Expense"` `FilledButton`.

#### Objective Acceptance Criteria
1. All 5 split modes produce `sum(splits.owedMinor) == totalMinor` and persist accurately to SQLite and `sync_outbox`.
2. Unchecking 1 of 3 members in `Equal` mode splits the expense 50/50 across the 2 checked members only.
3. Multi-payer mode allows Alice paying `$30` and Bob paying `$20` on a `$50` bill, enforces `sum(payers) == 5000`, and blocks saving if sums mismatch.
4. Notes and selected Expense Date are visible, editable, persisted in SQLite, and displayed when viewing the expense.
5. Entering `"12.345"` USD, `"10.5"` JPY, `"NaN"`, or `"Infinity"` displays a clear inline validation error and never silently truncates or throws an unhandled exception.

---

### `FEAT-P1-04` — Expense Detail View, Edit Mode & Soft-Delete Tombstones

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 1 (*Edit & Soft-Delete Expenses*)
- **User Story**:  
  *As a user, I want to tap any expense to see who paid, how it was split, its notes and date, edit any part of it, or delete it if entered by mistake so that group balances stay accurate across all synced devices.*

#### Functional Rules & Edge Cases
1. **Expense Detail View**: Tapping an expense card in `GroupDetailScreen` or `_ActivityTab` opens an Expense Detail sheet/screen showing title, formatted amount, category, date, notes (if present), full payer breakdown (`payers`), per-member split breakdown (`splits`), last updated by (friendly display name), and Edit / Delete actions.
2. **Edit Expense**:
   - Tapping `"Edit"` opens `AddExpenseSheet` pre-populated with the existing expense's `title`, `amountMinor`, `category`, `expenseDateMillis`, `notes`, `payers` (single or multi-payer), `splitMode`, checked participants, and original `shareValue` inputs.
   - Saving updates the **existing** expense `id` (does **not** create a duplicate row), stamps a new `hlcTimestamp` and `updatedBy`, persists via `upsertExpenseLww`, and enqueues a `SyncOpType.upsertExpense` op.
3. **Soft-Delete Tombstone**:
   - Tapping `"Delete"` prompts a confirmation dialog (`"Delete Expense?"`).
   - Confirming sets `isDeleted = true` (preserving the record as a tombstone), advances `hlcTimestamp` and `updatedBy`, persists via `upsertExpenseLww`, and enqueues `SyncOpType.deleteExpense`.
   - Soft-deleted expenses are immediately excluded from `DebtSimplifier.computeNetBalances` and `simplify`, recalculating group/friend/overall balances instantaneously.
4. **HLC Conflict Edge Case**: If Device A edits an expense offline at HLC `T1` and Device B deletes it offline at `T2 > T1`, LWW converges deterministically to `T2` (deleted) on both devices after sync.
5. **Group Sync Validation**: Remote `deleteExpense` ops must have `isDeleted == true` to be accepted.

#### UI/UX & Copy Guidelines
- **Location**: `GroupDetailScreen` (tap expense `ListTile`), new Expense Detail modal/screen or `AddExpenseSheet(expenseToEdit: exp)` edit mode.
- **Copy**:
  - Edit Sheet Header: `"Edit Expense — [Group Name]"`
  - Save CTA in Edit Mode: `"Update Expense"`
  - Delete Confirmation: `"Delete '[Title]'? Balances in [Group Name] will be recalculated immediately and synced to group members."`
  - Undo/Feedback SnackBar: `"Expense deleted."`

#### Objective Acceptance Criteria
1. Tapping any expense displays all payers, splits, notes, and date.
2. Editing an expense updates the existing record's `id` with a strictly greater `hlcTimestamp`, updates balances immediately, and syncs cleanly without duplicating the expense.
3. Deleting an expense prompts confirmation, sets `isDeleted = true`, hides the expense from active group expense lists, enqueues `SyncOpType.deleteExpense`, and recalculates balances immediately.
4. Syncing a tombstone op to a second device removes the expense from active balances on that device too.

---

### `FEAT-P1-05` — Net Balances & Group Debt Simplification Toggle

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **User Story**:  
  *As a group member, I want to see my net balance overall and per group, and toggle debt simplification on or off per group so that I can either settle with minimal transfers or view exact pairwise debts.*

#### Functional Rules & Edge Cases
1. **Overall Net Balance (`_GroupsTab`)**: Displays the active user's total net balance across all non-deleted expenses and settlements, grouped by currency (positive in emerald green with `+` sign; negative in crimson red with `-` sign; plus explicit accessible label `"You are owed"` / `"You owe"`).
2. **Per-Group Balance Summary (`_GroupsTab` & `GroupDetailScreen`)**: Each group card and detail header displays the active user's net standing in that group (e.g., `"You are owed $45.00"`, `"You owe $12.50"`, or `"Settled up"`).
3. **`simplifyDebts` Enforcement (`GroupDetailScreen`)**:
   - Currently `GroupDetailScreen` unconditionally calls `DebtSimplifier.simplify(...)` ignoring `group.simplifyDebts`.
   - When `group.simplifyDebts == true`: Compute minimal transfers across the group using `DebtSimplifier.simplify` (greedy min-cash-flow).
   - When `group.simplifyDebts == false`: Compute **direct pairwise net balances** between each pair of members (from shared expenses & settlements within that group) without chaining across third parties.
4. **Group Toggle & Sync**: Toggling `"Simplify group debts"` inside `GroupDetailScreen` updates `group.simplifyDebts`, advances `group.hlcTimestamp`, saves via `upsertGroupLww`, and enqueues `SyncOpType.upsertGroup` so all members share the setting.

#### UI/UX & Copy Guidelines
- **Location**: `HomeShell` (`_GroupsTab`), `GroupDetailScreen` (Settlement Plan card + Group Settings toggle).
- **Copy**:
  - When `simplifyDebts == true`: Card title `"Simplified Settlement Plan"` with helper subtitle `"Minimized transfers across group members"`.
  - When `simplifyDebts == false`: Card title `"Direct Pairwise Balances"` with helper subtitle `"Debt simplification is off for this group"`.
  - Accessibility: Never rely on color alone; pair amounts with `"owes you"` / `"you owe"` / `"Settled up"`.

#### Objective Acceptance Criteria
1. Given chained debts (Alice paid $30 for Alice/Bob/Charlie; Bob paid $20 for Bob/Charlie), `simplifyDebts == true` shows 1 transfer (`Charlie -> Alice $20.00`), while `simplifyDebts == false` shows pairwise transfers (`Bob -> Alice $10.00`, `Charlie -> Alice $10.00`, `Charlie -> Bob $10.00`).
2. Toggling `simplifyDebts` updates the UI immediately, persists across app restarts, and emits an `upsertGroup` sync op.
3. Multi-currency expenses within a group remain cleanly separated per currency in Phase 1 (never summing USD cents with INR paise).

---

### `FEAT-P1-06` — Flexible Settle Up & Settlement History

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 3 (*Flexible Settle Up & Settlement History*)
- **User Story**:  
  *As a user paying back a friend, I want to record full or partial settlements with an editable payer, recipient, amount, payment method, date, and note, and view or delete past settlements if logged in error so that repayments match real-world transactions.*

#### Functional Rules & Edge Cases
1. **Flexible Settle Up Sheet**:
   - Can be launched pre-filled from a suggested transfer (`"Settle $20.00"` button in `GroupDetailScreen` or `Friends` tab) OR opened manually via a `"Settle Up"` action in `GroupDetailScreen` / Friend Detail.
   - **Editable Fields**:
     - `fromUserId` (Payer) and `toUserId` (Recipient), with validation that `fromUserId != toUserId`.
     - `amount` (pre-filled with suggested balance, editable for **partial** or custom repayments; must be `> 0` and obey strict `Money.parseMajor` precision rules).
     - `currency` (defaults to transfer/group currency).
     - `method` (`Cash`, `UPI`, `Bank`, `Other`).
     - `settledAtMillis` (Date picker defaulting to now).
     - `note` (optional text field, e.g., `"UPI ref 4192"`).
2. **Settlement History & Soft-Delete**:
   - Display non-deleted settlements in a `"Settlement History"` section (or tabbed/toggleable view) inside `GroupDetailScreen` and inside `_ActivityTab`.
   - Tapping a settlement allows viewing details, editing, or **soft-deleting** (`isDeleted = true` tombstone, `SyncOpType.deleteSettlement`) with a confirmation dialog, immediately recalculating balances.
3. **Edge Case**: Recording a settlement larger than the currently owed amount is permitted (it flips the net direction transparently, e.g., advance/overpayment), unless `amountMinor <= 0` which is rejected.

#### UI/UX & Copy Guidelines
- **Location**: `GroupDetailScreen`, new `SettleUpSheet` modal bottom sheet, Friend Detail screen (`FEAT-P1-07`), `_ActivityTab` (`FEAT-P1-08`).
- **Copy**:
  - Sheet Title: `"Record a Settlement"`
  - Method Chips/Dropdown: `"Cash"`, `"UPI"`, `"Bank"`, `"Other"`
  - Confirm CTA: `"Save Settlement"`
  - Delete Prompt: `"Delete this settlement of [amount] from [payer] to [recipient]? Group balances will be updated."`

#### Objective Acceptance Criteria
1. Users can open Settle Up with a pre-filled suggested transfer and modify the amount to record a partial payment (e.g., `$10.00` of a `$25.00` debt), reducing remaining debt to `$15.00`.
2. Choosing `fromUserId == toUserId` or `amount <= 0` displays an inline validation error and disables/blocks saving.
3. Recorded settlements appear in Group Settlement History and `_ActivityTab` with method, date, and note.
4. Soft-deleting a settlement sets `isDeleted = true`, enqueues `SyncOpType.deleteSettlement`, and restores the prior debt balance immediately.

---

### `FEAT-P1-07` — Friends Tab, Cross-Group Balances & Friendly Display Names

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 6 (*Friends Tab & Cross-Group Balances*) & Story 5 (*Friendly Display Names*)
- **User Story**:  
  *As a user with expenses across multiple groups and 1-on-1 hangouts, I want a dedicated Friends tab showing my net balance with each friend and friendly display names everywhere so that I always know who I owe or who owes me at a glance.*

#### Functional Rules & Edge Cases
1. **Navigation Update (`HomeShell`)**: Expand `NavigationBar` from 3 to 4 destinations: `Groups`, `Friends`, `Activity`, `Google Cloud`.
2. **Friend Discovery & Cross-Group Aggregation**:
   - Aggregate every distinct non-self participant across all `groups`, direct 1-on-1 ledgers, `expenses`, and `settlements`.
   - Compute net balance between active user (`state.activeUserId`) and each friend per currency across **all** shared groups + 1-on-1 ledgers.
   - Note: Cross-group balance per friend is the sum of pairwise net positions between the active user and that friend across each group (respecting each group's settlements and expenses).
3. **Friend Detail View**:
   - Tapping a friend opens a `FriendDetailScreen` showing:
     - Overall net balance with that friend (per currency).
     - Breakdown by shared group + 1-on-1 ledger.
     - Quick `"Add 1-on-1 Expense"` FAB/button and `"Settle Up"` button.
4. **Add Friend / Start 1-on-1 Ledger**:
   - FAB on `Friends` tab (`"Add Friend"` / `"1-on-1 Expense"`) lets the user enter a friend's email and optional display nickname, creating a cached `AppUser` profile locally and/or initiating a 1-on-1 ledger.
5. **Friendly Display Name Resolution**:
   - Implement a centralized display-name resolver used consistently across `GroupDetailScreen`, `AddExpenseSheet`, `SettleUpSheet`, `Friends` tab, and `_ActivityTab`:
     - If `userId == state.activeUserId` -> `"You"` (or `"You ([displayName])"` where helpful).
     - Else look up cached `users` table `displayName` -> if present and non-empty, use `displayName`; otherwise fall back to the local part of email or raw `userId`.
   - Never expose raw `'local_me'` string in user-facing UI labels (display `"You"`).

#### UI/UX & Copy Guidelines
- **Location**: `HomeShell` (`NavigationBar` + new `_FriendsTab`), new `FriendDetailScreen`, and shared display-name helper used across all `lib/ui/` widgets.
- **Copy**:
  - Tab Label: `"Friends"`
  - Positive friend balance: `"owes you $X.XX"` (`FairLedgerTheme.positiveColor`)
  - Negative friend balance: `"you owe $X.XX"` (`FairLedgerTheme.negativeColor`)
  - Zero balance: `"Settled up"`
  - Empty State: `"No friends yet. Add a friend or create a group to track shared expenses."`

#### Objective Acceptance Criteria
1. `HomeShell` renders 4 bottom navigation tabs: `Groups`, `Friends`, `Activity`, and `Google Cloud`.
2. A friend who owes `$15.00` in Group A and is owed `$5.00` in a 1-on-1 ledger displays a net cross-group balance of `"owes you $10.00"` in the `Friends` tab.
3. No screen displays the raw string `'local_me'` to the user; active user renders as `"You"` and known users render their `displayName`.
4. Tapping a friend opens their breakdown across shared groups and allows adding a 1-on-1 expense or settling up.

---

### `FEAT-P1-08` — Unified Activity Feed (Expenses, Settlements & Tombstones)

- **Phase**: Phase 1 (MVP)
- **Priority**: P1 (High)
- **User Story**:  
  *As a group member, I want a chronological Activity feed showing all added, edited, and deleted expenses as well as settlements with clear group context and friendly names so that I can audit every change made by me or my friends.*

#### Functional Rules & Edge Cases
1. **Unified Event Stream**: `_ActivityTab` merges `state.expenses` (including `isDeleted == true` tombstones!) and `state.settlements` (including `isDeleted == true` tombstones), sorted newest-first by HLC timestamp / action timestamp.
2. **Clear Visual Differentiation**:
   - **Active Expense**: Shows icon by category, title, group name, friendly actor (`"Added/updated by [Name]"`), formatted amount, and whether `"You get back $X"` / `"You owe $Y"` / `"Not involved"`.
   - **Deleted Expense Tombstone (`isDeleted == true`)**: Shown with muted/strikethrough styling and `"Deleted"` badge so users understand why a balance changed after sync.
   - **Settlement / Deleted Settlement**: Distinct payment icon, `"[Payer] paid [Recipient]"` + method (`Cash`/`UPI`/`Bank`/`Other`), group name, and `"Deleted"` badge if soft-deleted.
3. **Tap Navigation**: Tapping an expense activity item opens its Expense Detail / Group context; tapping a settlement opens its Settlement Detail / Group context.
4. **Filter Toggle (Optional/Lightweight)**: Allow quick filter chips (`All`, `Expenses`, `Settlements`) or clean empty state when no activity exists.

#### UI/UX & Copy Guidelines
- **Location**: `lib/ui/home_shell.dart` (`_ActivityTab`).
- **Copy**:
  - Empty State: `"No activity yet. Expenses and settlements across your groups will appear here."`
  - Deleted Expense Label: `"Deleted by [DisplayName]"`
  - Settlement Title: `"[FromName] paid [ToName]"`

#### Objective Acceptance Criteria
1. `_ActivityTab` displays both active expenses, soft-deleted expense tombstones, and settlements (active and soft-deleted) in reverse chronological order.
2. All user IDs in `_ActivityTab` resolve to friendly display names (`"You"`, `displayName`, etc.), never raw `'local_me'`.
3. Tapping an active activity item navigates to the corresponding expense/settlement detail or group.

---

### `FEAT-P1-09` — Offline-First Sync & `drive.file`-Compatible Group Invite / Join UX

- **Phase**: Phase 1 (MVP)
- **Priority**: P0 (Blocker)
- **Traces To**: Sprint 1 Story 4 (*`drive.file`-Compatible Group Invite, Join & Membership Sync*)
- **User Story**:  
  *As a signed-in user, I want to invite friends to a group, join groups shared with me under Google's least-privilege `drive.file` scope, and reliably sync offline edits without duplicate downloads, data corruption, or silent failures.*

#### Functional Rules & Edge Cases
1. **Invite Flow Fixes (`GroupDetailScreen._showInviteDialog`)**:
   - Validate non-empty, syntactically valid email address; normalize lowercase.
   - Update `group.memberIds` locally (adding the invited email, bumping `hlcTimestamp`, saving via `upsertGroupLww`, and enqueuing `SyncOpType.upsertGroup`) **even if offline**, and invoke `syncRepo.inviteMemberByEmail` when online. Offline invites are stored locally (e.g., pending Drive permission grant / invite queue) and automatically provisioned on Google Drive during the next `syncAll()`.
   - Provide a shareable invite payload / deep link (`fairledger://join?...`) and copyable Invite Code action (`"Copy Invite Link / Code"`) containing the group metadata and Drive container/file reference so the recipient can open and authorize the shared container under `drive.file`.
   - Show clear success `SnackBar` (`"Added [email] and shared group invite."`) or actionable error `SnackBar` (never swallow errors silently).
2. **Join Group Flow (`drive.file` One-Time Authorization)**:
   - Provide `"Join Shared Group"` action in `_GroupsTab` / `_CloudTab` (supporting both `fairledger://join?...` deep links and pasted Invite Codes) that guides the joining member through a one-time `drive.file` authorization step (Google Picker / open-file authorization) for the shared group folder and existing member operation files, then pulls all existing operations into local SQLite.
3. **Sync Reliability & Validation**:
   - Single-flight sync mutex prevents overlapping `syncAll()` calls from UI taps + lifecycle triggers.
   - Incremental sync cursor / already-applied deduplication skips previously processed remote files/ops (removing the current duplicate `pullOperations` pass in `LedgerCoordinator.syncAll()`).
   - Strict remote payload validation in `_applyRemoteOp` inside an atomic SQLite transaction: reject unknown `schemaVersion`, invalid HLC, negative amounts, `sum(payers) != amountMinor`, `sum(splits) != amountMinor`, or `deleteExpense`/`deleteSettlement` ops where `isDeleted != true`.
   - Seed `LedgerCoordinator._clock` from persisted max `hlc_timestamp` on app startup so HLC stays monotonic across restarts.
4. **Offline Outbox Indicator**: `HomeShell` AppBar badge displays exact `state.pendingOutboxCount`; tapping Sync when signed out redirects or prompts `"Sign in with Google in the Google Cloud tab to sync."` cleanly.

#### UI/UX & Copy Guidelines
- **Location**: `GroupDetailScreen._showInviteDialog`, `_GroupsTab` ("Join Group" button), `_CloudTab` (last synced timestamp, pending queue status, error/retry UI), `HomeShell` AppBar sync icon + badge.
- **Copy**:
  - Sync Status (Cloud Tab): `"Last synced: [relative time]"` / `"[N] pending changes waiting to upload"` / `"All changes backed up to your Google Drive"`.
  - Invite Dialog: `"Invite Member"`, helper text explaining that friends join via their Google account under private `drive.file` access.

#### Objective Acceptance Criteria
1. Inviting a member updates `group.memberIds` immediately so the new member is selectable in `AddExpenseSheet` right away, stores offline invites locally for automatic Drive permission/container provisioning on the next `syncAll()`, and displays a success or error `SnackBar`.
2. Under `drive.file` scope, Member A can share a `fairledger://join?...` link or Invite Code, Member B can paste/open it to complete the one-time `drive.file` authorization step (Google Picker / open-file authorization) for the shared folder and existing member files, and both members converge to identical balances after bidirectional offline edits.
3. Re-running `syncNow()` with no new remote or local changes downloads `0` duplicate ops and uploads `0` ops.
4. Malformed remote ops (e.g., `sum(splits) != amountMinor` or `isDeleted == false` on `deleteExpense`) are rejected without corrupting local SQLite.
5. Restarting the app and adding a new expense produces an `HlcTimestamp` strictly greater than any persisted timestamp in SQLite.

#### Architect Confirmation Needed
- **CRITICAL (`R2`)**: Confirm and specify the exact `drive.file` multi-user sync protocol (e.g., fixed-ID per-member appendable op file opened via Google Picker / invite link vs BYO-GCP vs alternative) so `GoogleDriveSyncRepository` and the Invite/Join UI share a single verified contract, along with `sync_cursors` table schema and `nextPageToken` pagination.

---

### `FEAT-P1-10` — Search, Filtering & Basic App Settings

- **Phase**: Phase 1 (MVP)
- **Priority**: P1 (High)
- **User Story**:  
  *As a user with growing expense history, I want to search and filter expenses and groups and customize my default currency, theme mode, and display name in Settings so that finding transactions and personalizing FairLedger is effortless.*

#### Functional Rules & Edge Cases
1. **Search & Filter**:
   - Search bar in `_GroupsTab` (filter groups by name) and `GroupDetailScreen` / `_ActivityTab` (search expenses by title or notes).
   - Filter chips in `GroupDetailScreen` / `_ActivityTab`: Category filter, Date range preset (`All`, `This Month`, `Last Month`), and `"Include Settled / Hide Settled Groups"` toggle on `_GroupsTab`.
   - Case-insensitive substring matching executed efficiently against local SQLite / in-memory state.
2. **Basic Settings Screen** (accessible from `HomeShell` AppBar gear icon or `_CloudTab`):
   - **Profile Display Name**: Edit local display name (updates `users` record; synced/shown as friendly name).
   - **Default Currency**: Select default `CurrencySpec.supported` code for newly created groups and 1-on-1 expenses.
   - **Appearance**: Theme selector (`System Default`, `Light`, `Dark`) wired to `FairLedgerTheme.light()` / `FairLedgerTheme.dark()`.
   - **About & Zero-Limit Charter**: Displays app version, clean-room Privacy Policy summary, and confirmation of 100% free / zero-limit status.
   - **Local Cache / Sign Out Controls**: Clear sign-out action with clear warning if `pendingOutboxCount > 0`.

#### UI/UX & Copy Guidelines
- **Location**: `HomeShell` AppBar (Search & Settings actions), `GroupDetailScreen` search bar/filter chips, new `SettingsScreen`.
- **Copy**: `"Settings"`, `"Theme"`, `"Default Currency"`, `"Privacy & Zero-Limit Promise"`.

#### Objective Acceptance Criteria
1. Typing a query in Group Detail filters visible expenses in real time by title or notes without mutating underlying balances.
2. Switching Theme between Light, Dark, and System updates the UI immediately and persists across app restarts.
3. Changing Default Currency pre-selects that currency in the Create Group dialog and new 1-on-1 expenses.
4. Attempting to sign out with `pendingOutboxCount > 0` warns the user that unsynced local changes exist before confirming.

---

## Phase 2: Pro Features (Included Free)

---

### `FEAT-P2-01` — Multi-Currency Expenses & Free ECB/Frankfurter FX Rate Snapshots

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P1 (High)
- **User Story**:  
  *As an international traveler, I want to log expenses in any ISO-4217 currency with automatic free daily exchange rate snapshots so that I can split foreign bills effortlessly and optionally view converted totals in my home currency without paying for a subscription.*

#### Functional Rules & Edge Cases
1. **Per-Expense Currency Selector**: In `AddExpenseSheet`, allow overriding `group.defaultCurrency` with any ISO-4217 currency (`CurrencySpec` expanded to full ISO-4217 catalog with accurate `minorDigits`, e.g., `0` for `JPY`/`KRW`, `2` for `USD`/`EUR`/`INR`, `3` for `KWD`/`BHD`).
2. **Free FX Rate Fetching & Caching**:
   - Fetch daily reference exchange rates from a free, zero-API-key open endpoint (e.g., Frankfurter / European Central Bank API) using `http`.
   - Cache rates locally in SQLite by `(base_currency, quote_currency, rate_date)`.
   - Never send any user email, group ID, or expense data in FX requests.
3. **Immutable FX Snapshot on Expense**:
   - When an expense currency differs from `group.defaultCurrency`, attach an immutable FX rate snapshot (rate + source + date, or manual override rate entered by the user if offline with no cached rate).
   - Historical expenses **never** recalculate retroactively when future FX rates change.
4. **Dual Display Mode**:
   - Preserve exact native-currency ledger balances (`DebtSimplifier` per currency) so users can settle in original currency without rounding surprises, **or** optionally enable `"Convert balances to [group.defaultCurrency]"` using each expense's locked snapshot rate (with deterministic minor-unit rounding).

#### UI/UX & Copy Guidelines
- **Location**: `AddExpenseSheet` (currency picker chip next to amount + `"1 EUR = 1.0850 USD (ECB)"` editable rate chip), `GroupDetailScreen` (optional converted-summary toggle).
- **Copy**: `"Exchange Rate Snapshot (Free • ECB)"`, `"Offline? Enter custom rate or use last cached rate from [date]."`.

#### Objective Acceptance Criteria
1. Users can add a `JPY` (0 minor digits) and `EUR` (2 minor digits) expense inside a `USD` group with zero paywalls.
2. An expense records its FX rate snapshot at creation/edit time; updating today's cached FX rate later does not alter last week's expense snapshot.
3. When offline with no cached rate for a currency pair, the user can enter a manual rate and save seamlessly.

#### Architect Confirmation Needed
- Confirm SQLite schema additions (`fx_rates` cache table, FX snapshot fields on `expenses`, `SyncOperation` schema version compatibility) and exact integer/rational FX conversion rounding rules.

---

### `FEAT-P2-02` — Unlimited Receipt Photo Attachments to Google Drive

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P1 (High)
- **User Story**:  
  *As a trip organizer or roommate, I want to attach unlimited receipt photos to expenses and have them stored in the group's Google Drive folder so that everyone can verify bills anytime without paying cloud storage fees.*

#### Functional Rules & Edge Cases
1. **Capture & Pick**: In `AddExpenseSheet` (create or edit mode), users can attach a receipt photo via Camera or Photo Library (`image_picker`), or remove/replace an existing attachment.
2. **On-Device Compression**: Compress captured images locally to JPEG (target <= 500 KB, max dimension e.g. 1600px, EXIF orientation normalized) before queueing for upload.
3. **Offline-First Local Cache & Deferred Upload**:
   - Save the compressed JPEG to app-local receipt cache directory immediately so the receipt is viewable offline right away.
   - If online and signed in, upload via `SyncRepository.uploadReceipt` (or enqueue pending receipt upload in sync outbox so offline attachments upload automatically on next `syncNow()`).
   - Store `receiptDriveFileId` (and local/receipt UUID reference) on `Expense`.
4. **Remote Viewing**: Other group members tap the receipt thumbnail in Expense Detail to download and locally cache the JPEG from the shared Drive container on demand.
5. **Zero Limits**: Unlimited receipt attachments per expense/month.

#### UI/UX & Copy Guidelines
- **Location**: `AddExpenseSheet` (`"Attach Receipt"` button + thumbnail preview), Expense Detail view (tap thumbnail for full-screen pinch-to-zoom viewer), `GroupDetailScreen` (small receipt icon indicator on expense row).
- **Copy**: `"Attach Receipt (Free • Stored in your Drive)"`, `"Pending upload — will sync when online"`.

#### Objective Acceptance Criteria
1. Attaching a 5 MB camera photo compresses it to <= 500 KB JPEG locally and attaches it to the expense offline.
2. On sync, the compressed receipt uploads to the group's Drive container and `receiptDriveFileId` syncs to other group members.
3. Group members can tap the receipt indicator on an expense to view the receipt full-screen, cached locally after first download.

#### Architect Confirmation Needed
- Confirm local-to-Drive receipt upload queue mechanics (how offline receipts link to `sync_outbox` before `receiptDriveFileId` is assigned by Drive) and `drive.file` sharing permissions on uploaded receipt files.

---

### `FEAT-P2-03` — Free On-Device Receipt OCR (ML Kit)

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P1 (High)
- **User Story**:  
  *As a user holding a long grocery or restaurant receipt, I want to scan it on-device for free to auto-extract merchant name, date, total, tax/tip, and line items so that I save time without any scan limits or privacy leaks.*

#### Functional Rules & Edge Cases
1. **100% On-Device Execution**: Use `google_mlkit_text_recognition` locally on device. Zero cloud OCR APIs, zero server calls, zero daily scan limits.
2. **Extracted Fields**:
   - Candidate **Merchant / Title** (from top header lines).
   - Candidate **Date** (common date patterns).
   - Candidate **Subtotal**, **Tax**, **Tip**, and **Grand Total** (parsed into exact minor-unit candidates using the selected currency's `minorDigits`).
   - Candidate **Line Items** (description + quantity/price pairs) handed directly to `FEAT-P2-04` if user chooses itemized splitting.
3. **Human-in-the-Loop Review**: Present parsed fields in a fast review overlay where the user can accept, edit, or discard extracted values before populating `AddExpenseSheet`. Never silently overwrite already-entered amounts without confirmation.
4. **Edge Cases**: Blurry/handwritten receipts or unsupported scripts degrade gracefully (`"Couldn't read all items clearly — enter or adjust manually"`), keeping the attached receipt photo intact.

#### UI/UX & Copy Guidelines
- **Location**: `AddExpenseSheet` (`"Scan Receipt (On-Device)"` action alongside Attach Receipt) and OCR Review Sheet.
- **Copy**: `"Scanning receipt on your device..."`, `"No data leaves your phone for OCR."`

#### Objective Acceptance Criteria
1. Scanning a printed receipt offline (Airplane Mode on) extracts merchant, total, and line-item candidates within 3 seconds with zero network requests.
2. Users can scan > 20 receipts consecutively with zero rate limits or paywalls.
3. Blurry/empty images display a friendly fallback message and never crash the app.

---

### `FEAT-P2-04` — Itemized Receipt Splitting with Proportional Tax & Tip

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P1 (High)
- **User Story**:  
  *As a friend splitting a shared dinner or grocery receipt, I want to assign individual line items to specific people and have tax, tip, and discounts split proportionally so that everyone pays strictly for what they ordered.*

#### Functional Rules & Edge Cases
1. **Itemized Split Workflow**: Accessible from `AddExpenseSheet` (`"Itemize Receipt"` button or split mode extension) or pre-populated from `FEAT-P2-03` OCR output.
2. **Line Items**: Each line item has `name`, `amountMinor > 0`, and `assignedMemberIds` (1 or more participants). If assigned to multiple people (e.g., shared appetizer), the item's minor units split equally among its assignees using deterministic remainder allocation.
3. **Extras (Tax, Tip, Service Fee, Discount)**:
   - User enters `taxMinor`, `tipMinor`, and optional `discountMinor` (or `%` tip convenience button that computes exact minor units).
   - **Proportional Allocation**: Tax, tip, and discount are distributed across members proportionally to each member's assigned item subtotal using the deterministic largest-remainder (Hamilton) method so `sum(memberItemTotals + proportionalTax + proportionalTip - proportionalDiscount) == grandTotalMinor` **always holds**.
   - Option toggle for `"Split tax/tip equally"` vs `"Split proportionally"` (default: proportional).
4. **Persistence & Sync Compatibility**: Resulting per-member totals compile cleanly into `Expense.splits` (`owedMinor` summing exactly to `amountMinor`) and optionally preserve itemized line metadata for future editing/viewing.
5. **Edge Cases**:
   - Unassigned line item blocks saving (`"Assign '[Item]' to at least one person"`).
   - Zero-subtotal receipt (only tax/tip) splits evenly or rejects cleanly.

#### UI/UX & Copy Guidelines
- **Location**: `ItemizedSplitSheet` launched from `AddExpenseSheet`.
- **Copy**: `"Itemized Split"`, `"Add Item"`, `"Tax"`, `"Tip"`, `"Proportional tax & tip applied"`, live per-person total chips at bottom.

#### Objective Acceptance Criteria
1. Given Item A (`$20.00`, Alice), Item B (`$10.00`, Bob), Tax (`$3.00`), Tip (`$6.00`), Grand Total (`$39.00`): proportional allocation yields Alice `$26.00` (`2000 + 200 + 400`) and Bob `$13.00` (`1000 + 100 + 200`), summing to `3900`.
2. Any remainder cents from proportional tax/tip allocation are assigned deterministically so `sum(splits.owedMinor) == grandTotalMinor` holds for 100% of test cases.
3. Saving writes a valid `Expense` accepted by `LedgerCoordinator` and syncs accurately to other group members.

#### Architect Confirmation Needed
- Confirm whether itemized line-item breakdown metadata is stored in a new `expense_items` column/JSON field on `Expense` (and `SyncOperation`) or compiled into `SplitMode` metadata so other devices can re-open and edit itemized receipts.

---

### `FEAT-P2-05` — Recurring Expenses & Local Auto-Generation

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a roommate sharing monthly rent and Wi-Fi bills, I want to set an expense to repeat automatically on a schedule so that I don't have to re-enter identical monthly bills manually.*

#### Functional Rules & Edge Cases
1. **Recurrence Configuration**: In `AddExpenseSheet`, add `"Repeat"` selector: `Never` (default), `Weekly`, `Every 2 Weeks`, `Monthly`, `Yearly`, plus optional `End Date` or `"Until paused"`.
2. **Idempotent Occurrence Generation**:
   - When a scheduled occurrence date arrives (evaluated on app open / foreground resume and/or periodic local background check), generate the concrete `Expense` for that period, enqueue its `SyncOperation`, and advance `next_due_millis`.
   - **Multi-Device Duplicate Prevention**: Because multiple group members may open the app offline, recurring generation must be owned by a designated rule creator or keyed deterministically (e.g., deterministic occurrence key/UUID derived from `(ruleId, periodIndex)` so two generators cannot create duplicate rent charges for the same month).
3. **Rule Management**: Users can view active recurring rules in `GroupDetailScreen` / `SettingsScreen`, edit future templates, pause, or delete a recurring rule (deleting the rule stops future occurrences without deleting past generated expenses).
4. **Calendar Edge Cases**: Monthly recurrence created on the 31st clamps cleanly to the last day of shorter months (e.g., Feb 28/29, Apr 30) without skipping months.

#### UI/UX & Copy Guidelines
- **Location**: `AddExpenseSheet` (`"Repeat"` dropdown), `GroupDetailScreen` (`"Recurring (N)"` chip/sheet).
- **Copy**: `"Repeats Monthly on the 1st"`, `"Generated automatically from recurring schedule"`.

#### Objective Acceptance Criteria
1. Creating a monthly recurring expense on Jan 31 schedules Feb 28/29, Mar 31, Apr 30 without skipping February.
2. Opening the app after a due date has passed generates the exact missed period occurrence(s) once and updates balances.
3. Deleting/pausing a recurring rule stops future generation while preserving previously generated expenses.

#### Architect Confirmation Needed
- Confirm recurring rules SQLite table (`recurring_rules`), sync replication strategy across members, and deterministic occurrence ID generation to prevent duplicate generation across devices.

---

### `FEAT-P2-06` — Spending Charts & Category Analytics

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a user tracking household or trip spending, I want clear visual charts showing monthly spending trends, category breakdowns, and per-member totals for free so that I understand where our money goes.*

#### Functional Rules & Edge Cases
1. **Chart Views** (using permissive `fl_chart`):
   - **Category Breakdown**: Donut/bar chart of total spending by expense category (`Food & Drink`, `Groceries`, `Travel`, `Lodging`, `Utilities`, `Entertainment`, `General`).
   - **Monthly Trend**: Bar/line chart of spending over the last 6–12 months.
   - **Member Summary**: Total paid vs total owed share per group member.
2. **Scopes & Filters**: Available per-group (from `GroupDetailScreen` Analytics button) and overall across all groups (from `HomeShell` / Analytics tab or action). Filterable by currency (or converted to base currency when FX snapshots exist) and date range (`This Month`, `Last 3 Months`, `This Year`, `All Time`).
3. **Calculation Rules**: Exclude soft-deleted expenses (`isDeleted == true`) and exclude `Settlement` transfers from "spending" totals (settlements are debt repayments, not new consumption).
4. **Empty State**: If zero expenses match the selected filter, show a clean empty-state illustration/card instead of an empty chart axis crash.

#### UI/UX & Copy Guidelines
- **Location**: `GroupDetailScreen` (`Icons.bar_chart` AppBar action -> `AnalyticsScreen`), and overall Analytics entry from `_GroupsTab`.
- **Copy**: `"Spending Insights (Free)"`, `"Total Group Spend"`, `"Your Share"`.

#### Objective Acceptance Criteria
1. Category chart totals sum exactly to total non-deleted expenses (excluding settlements) for the selected filter.
2. Dark mode and light mode render legible chart labels, legends, and contrast compliant with WCAG AA.
3. Tapping a category slice/bar displays exact formatted currency amount and percentage share.

---

### `FEAT-P2-07` — Full CSV, PDF & JSON Export and Backup/Import

- **Phase**: Phase 2 (Pro Included Free)
- **Priority**: P1 (High)
- **User Story**:  
  *As a user who owns my data, I want one-tap export to CSV, PDF summary report, and lossless JSON backup—plus JSON restore—at zero cost so that I can audit spreadsheets, share trip reports, or migrate devices anytime.*

#### Functional Rules & Edge Cases
1. **CSV Export** (via permissive `csv` package):
   - Export a single group or all groups into RFC-4180 compliant UTF-8 CSV with columns: `Date`, `Group`, `Title`, `Category`, `Currency`, `Amount`, `Paid By`, `Your Share`, `Net Impact`, `Split Mode`, `Notes`, `Type (Expense/Settlement)`, `Deleted`.
   - Escape formula-injection prefixes (`=`, `+`, `-`, `@` at cell start when appropriate or standard spreadsheet safety) and handle multi-line notes cleanly.
2. **PDF Summary Report** (via permissive `pdf` package):
   - Generate a clean, multi-page A4/Letter FairLedger PDF report for any group: Header (Group name, date range, total spend), Current Member Balances, Settlement Plan, and itemized Expense & Settlement table.
3. **Lossless JSON Full Backup & Restore**:
   - Export full schema-versioned JSON snapshot containing `users`, `groups`, `expenses`, `settlements`, and metadata.
   - **Import / Restore**: Allow importing a FairLedger JSON backup with pre-import summary preview (`N groups, M expenses`) and HLC LWW merge into local SQLite (non-destructive merge or explicit clean restore option), validating all invariants before committing.
4. **System Share Sheet**: Exported files save via OS share sheet / file picker (`Save to Files`, email, Drive, etc.) completely offline.

#### UI/UX & Copy Guidelines
- **Location**: `GroupDetailScreen` menu (`"Export Group (CSV / PDF)"`), `SettingsScreen` (`"Export & Backup"` -> CSV, PDF, Full JSON Export, Restore JSON Backup).
- **Copy**: `"Your data belongs to you — export anytime with zero limits."`

#### Objective Acceptance Criteria
1. Exporting a group to CSV produces valid UTF-8 CSV with exact decimal currency strings (e.g., `19.99`, never floating-point artifacts like `19.9900000001`).
2. Exporting a group to PDF generates a valid readable PDF containing balances, settlement plan, and all non-deleted expenses.
3. Exporting to Full JSON on Device A and importing on a fresh Device B restores 100% of groups, expenses, splits, payers, and settlements with identical net balances.

---

## Phase 3: Polish, Privacy & BYO-GCP

---

### `FEAT-P3-01` — Home Screen Quick-Add Widgets & App Shortcuts

- **Phase**: Phase 3 (Polish & Ecosystem)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a frequent spender, I want a home screen widget showing my overall balance and a one-tap Quick Add shortcut so that I can log a coffee or cab ride in seconds without navigating menus.*

#### Functional Rules & Edge Cases
1. **Home Screen Widget (Android AppWidget & iOS WidgetKit)**:
   - Displays primary currency net balance (`"+$42.50 owed to you"` / `"-$18.00 you owe"` / `"All settled up"`) updated from shared local storage whenever expenses/settlements change.
   - Includes `"Quick Add"` tap target opening FairLedger directly into `AddExpenseSheet` (defaulting to most recently used group or quick group selector).
2. **Launcher App Shortcuts (Long-Press Icon)**:
   - `"Add Expense"` and `"Settle Up"` deep-link shortcuts.
3. **Privacy Option**: Toggle in Settings (`"Hide amounts on home screen widget"`) to mask exact numbers (`"Balances hidden"` + Quick Add button only) for lock-screen/shared-device privacy.

#### UI/UX & Copy Guidelines
- **Location**: Native Android/iOS widget extensions + Flutter deep-link router + `SettingsScreen` widget privacy toggle.
- **Copy**: `"FairLedger"`, `"Quick Add"`, `"Tap to log expense"`.

#### Objective Acceptance Criteria
1. Adding or settling an expense updates the home screen widget balance summary within OS widget refresh constraints.
2. Tapping `"Quick Add"` on the widget or launcher shortcut opens `AddExpenseSheet` directly from cold start.
3. Enabling `"Hide amounts on home screen widget"` masks monetary figures immediately.

---

### `FEAT-P3-02` — Smart Local Reminders & Payment Deep Links

- **Phase**: Phase 3 (Polish & Ecosystem)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a user who forgets to settle trips or pay monthly rent, I want opt-in local reminders and one-tap payment deep links (like UPI) so that settling up with friends takes one tap without needing any central notification server.*

#### Functional Rules & Edge Cases
1. **100% Local Scheduled Reminders**:
   - Opt-in local OS notifications (using permissive local notification plugin; **zero** developer push servers) for:
     - Upcoming/due recurring bills (`FEAT-P2-05`).
     - Optional weekly/monthly gentle summary reminder if the user has unsettled negative balances (`"You have unsettled balances in [N] groups"`).
   - Respect OS notification permissions; if denied, degrade gracefully without nagging.
2. **Payment Deep Links & Shareable Summaries**:
   - In `SettleUpSheet` / suggested transfer card:
     - Allow users to optionally save their own payment handle in Settings (e.g., UPI VPA `name@bank`, PayPal.me username, or generic payment note — stored locally / shared in group profile).
     - Generate a `"Pay via UPI"` button launching `upi://pay?pa=<vpa>&pn=<name>&am=<majorAmount>&cu=INR&tn=FairLedger` (via `url_launcher`) when currency is `INR` and recipient VPA is known, or `"Share Settlement Summary"` copying/sharing clean text (`"Settling $20.00 for Weekend Trip via FairLedger"`).
     - Prompt `"Mark as Paid in FairLedger?"` upon returning from external payment app (user confirms before recording `Settlement`, preventing false auto-settlements if payment was canceled in the UPI/bank app).

#### UI/UX & Copy Guidelines
- **Location**: `SettingsScreen` (Notifications & Payment Handle), `SettleUpSheet` (`"Pay via App"` / `"Share Request"` buttons).
- **Copy**: `"Did your payment complete? Tap Confirm to record this settlement in FairLedger."`

#### Objective Acceptance Criteria
1. Enabling recurring or balance reminders schedules local notifications offline with zero server dependencies.
2. Tapping `"Pay via UPI"` for an `INR` transfer constructs a valid `upi://pay` URI with exact 2-decimal amount and opens an installed UPI handler (or displays `"No UPI app found"` cleanly on simulator/unsupported devices).
3. Returning from an external payment app never records a settlement until the user explicitly confirms.

---

### `FEAT-P3-03` — Optional End-to-End Group Encryption (QR / Key Wrap)

- **Phase**: Phase 3 (Polish & Ecosystem)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a privacy-focused user, I want to optionally enable end-to-end encryption on a group so that operation JSON files and receipt photos stored in Google Drive are encrypted client-side and unreadable even by Google Drive itself.*

#### Functional Rules & Edge Cases
1. **Opt-In Per Group**: Group creator can enable `"End-to-End Encryption (E2EE)"` when creating a group (or upgrade an unencrypted group for future ops with clear notice).
2. **Client-Side Cryptography**:
   - Generate a 256-bit group symmetric key (`GroupKey`) using a permissive Dart cryptography library (e.g., AES-256-GCM or XChaCha20-Poly1305 with authenticated associated data).
   - Encrypt `ops_*.json` payloads and receipt JPEGs on device prior to calling `SyncRepository.pushOperations` / `uploadReceipt`; decrypt on device after download before SQLite ingestion.
3. **Key Exchange (QR / Invite Key Wrap)**:
   - Share the `GroupKey` out-of-band via an in-person **QR code** or copyable secret invite link fragment (never stored unencrypted in the Drive folder alongside ciphertext).
   - Store `GroupKey` locally in OS secure storage (`flutter_secure_storage` / Keychain / Android Keystore).
4. **Failure & Recovery States**:
   - If a member opens an encrypted Drive folder without the `GroupKey`, display a clear `"Enter or Scan Group Encryption Key"` prompt rather than crashing on JSON decode.
   - Explicitly warn the user during setup: `"Zero-knowledge encryption: FairLedger has no servers and cannot recover lost group keys."`

#### UI/UX & Copy Guidelines
- **Location**: Create Group dialog / Group Settings (`"End-to-End Encryption"` switch + `"Show Key QR"` / `"Scan Key QR"`).
- **Copy**: `"Encrypted on your device before Drive upload. Share the QR key directly with group members."`

#### Objective Acceptance Criteria
1. On an E2EE-enabled group, uploaded Drive op files and receipt blobs contain authenticated ciphertext only (plaintext titles/amounts/emails do not appear in Drive file bytes).
2. Member B scanning Member A's QR key decrypts synced expenses and receipts seamlessly.
3. Opening an encrypted group without the key prompts for key entry/scan and does not corrupt local SQLite.

#### Architect Confirmation Needed
- Confirm cipher choice (AES-256-GCM vs XChaCha20-Poly1305), encrypted envelope JSON format (`schemaVersion` / `encVersion` / nonce / tag), QR payload format, and secure key storage dependency license.

---

### `FEAT-P3-04` — Optional BYO-GCP Firestore Real-Time Sync Adapter

- **Phase**: Phase 3 (Polish & Ecosystem)
- **Priority**: P2 (Medium)
- **User Story**:  
  *As a power user or family tech admin, I want to optionally connect my own Google Cloud / Firebase Firestore project as the sync backend so that my group gets instant real-time updates while still retaining 100% ownership of our cloud project.*

#### Functional Rules & Edge Cases
1. **Pluggable `SyncRepository` Adapter**:
   - Implement `GcpFirestoreSyncRepository implements SyncRepository` alongside the default `GoogleDriveSyncRepository`, switched cleanly via Riverpod `syncRepoProvider` based on user settings.
2. **User-Provided Project Configuration**:
   - In `SettingsScreen` / `_CloudTab` (`"Advanced: Bring Your Own GCP Project"`), user imports/enters their own Firebase/GCP project configuration (Project ID, App ID, API Key / config JSON) and authenticates.
   - Maintain local-first SQLite + HLC invariants (`LocalDatabase` + `LedgerCoordinator`) identically regardless of whether Drive or BYO-GCP is active.
3. **Real-Time Listener & Fallback**:
   - When active and online, subscribe to real-time updates for user's groups; when offline, queue in `sync_outbox` identically to Drive sync.
   - Receipts can optionally continue using `drive.file` or user's GCS bucket within their GCP project.
4. **Safety**: Default experience for 99% of users remains zero-setup Google Drive (`GoogleDriveSyncRepository`); BYO-GCP is strictly optional under `"Advanced Cloud Settings"`.

#### UI/UX & Copy Guidelines
- **Location**: `_CloudTab` / `SettingsScreen` -> `"Sync Backend (Advanced)"`.
- **Copy**: `"Default: Your Google Drive (Zero Setup)"`, `"Advanced: Your Own GCP / Firestore Project"`.

#### Objective Acceptance Criteria
1. Switching `syncRepoProvider` to `GcpFirestoreSyncRepository` requires zero changes to `lib/domain/` or UI expense forms.
2. Two devices configured with the same BYO-GCP project sync expenses and settlements via `SyncRepository` and converge via HLC LWW.
3. Invalid/incomplete BYO-GCP credentials fail gracefully with actionable validation errors and allow one-tap revert to Google Drive.

#### Architect Confirmation Needed
- Confirm Firestore collection/document schema matching `SyncOperation`, security rules template for BYO-GCP users, and how runtime config loading integrates with Flutter Firebase/REST packages.

---

### `FEAT-P3-05` — Accessibility, Localization (i18n) & Store Release Polish

- **Phase**: Phase 3 (Polish & Ecosystem)
- **Priority**: P1 (High)
- **User Story**:  
  *As a user anywhere in the world—including users relying on screen readers, large text, RTL scripts, or dark mode—I want FairLedger to be fully accessible, localized, reliable in background sync, and verified for App Store / Play Store distribution.*

#### Functional Rules & Edge Cases
1. **Accessibility (WCAG 2.1 AA)**:
   - Explicit `Semantics` labels on all balance cards, split mode segments, icon buttons, receipt thumbnails, and sync badges.
   - Zero color-only indicators (always pair green/red with `+`/`-` and descriptive text).
   - Verified layout integrity at 200% system font scale and 48x48dp minimum touch targets.
2. **Localization & RTL Support**:
   - Extract all hardcoded English strings into ARB localization resources (`flutter_localizations` + `intl`).
   - Support RTL layouts (`Directionality`) and locale-aware date/number/currency formatting (`NumberFormat`, `DateFormat`).
3. **Background Sync Hardening (`workmanager`)**:
   - Periodic background sync when `pendingOutboxCount > 0` and network is available (respecting OS battery optimization and single-flight sync mutex).
4. **Store & OAuth Verification Readiness**:
   - Finalize clean-room launcher icons, splash screens, Play Store / App Store metadata, Privacy Policy screen/link, and Google OAuth `drive.file` consent verification demo checklist.

#### UI/UX & Copy Guidelines
- **Location**: App-wide (`lib/l10n/`, `lib/ui/`, `android/`, `ios/`).
- **Copy**: Complete clean-room localization glossary (avoiding any competitor terminology).

#### Objective Acceptance Criteria
1. All interactive widgets pass Flutter semantic tree & contrast checks in both light and dark themes at 200% text scaling.
2. Switching device locale (including an RTL locale such as Arabic and non-USD currencies) renders localized strings, mirrored navigation/icons, and properly formatted currency/dates without overflow.
3. `workmanager` background sync flushes `sync_outbox` without overlapping foreground sync or crashing when signed out.
