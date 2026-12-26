# Phase 2a: Deductions and Parcel Bills Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every deduction can be switched on or off per organisation and per employee, parcel bills are entered one by one, and deductions stay within 50% of statutory wages with the rest carried forward.

**Architecture:** All money rules stay in Postgres. `private.calculate_payslip` works out each deduction as a list of items (bills, carried amounts, typed amounts), then a cap step fits them under the limit and writes `payslip_line_items`. Locking a payroll settles bills and creates the carried amounts. The web app adds settings, an employee panel, a parcel bills page and item lines on the payslip.

**Tech Stack:** Postgres 17 (Supabase), pgTAP, React 19 + TypeScript + Tailwind 4, vitest.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` sections 8, 9.5, 9.9 (statutory wages only), 10


> **Changed on 26 Dec 2026:** employees only see their own payslip, so the employee screens for deductions and chits in
> this plan (`MyDeductions.tsx`, `my_chits`, employees choosing salary or desk) were not built.

## Global Constraints

- New migration files only; never edit an applied one. Every business table has `organisation_id` and RLS; children reference `(id, organisation_id)`.
- `anon` gets nothing; `authenticated` gets explicit grants. Money tables are written only by security-definer functions that check access.
- Amounts `numeric(14,2)`, rates `numeric(18,6)`. UI: sentence case, plain words, ₹1,25,000, DD MMM YYYY.
- Cap: `DEDUCTION_CAP_PERCENT` = 50 from 2025-11-21, read from `statutory_parameters` for the last day of the month. No parameter in force = no cap.
- Statutory wages = wages + max(0, excluded − 50% × (wages + excluded)).
- Taken in this order: rules with no priority (never cut), then chits (10), advances (20), parcel bills (30).

## Decisions made here

1. **No switch row means on** (off for `PF` and `ESI`, which must be chosen). Otherwise a new employee's bills would silently not be deducted. `employee_deductions` holds dated changes, always from the 1st of a month.
2. **Bills and carried amounts are not copied into `payslip_inputs`** (the spec's `source = 'parcel_bills'`). They are read when the payslip is worked out and shown in `payslip_line_items`, so a recalculation can't overwrite a typed amount. A typed amount is added on top. `source` columns wait for phase 4 and 6, which need them.
3. Unsettled bills dated **on or before** the month's end are taken, so a bill entered late isn't lost.
4. On lock every bill in the payslip is settled and any part not taken becomes a carried amount.
5. Something that changes a payslip (switch, bill, setting, a lock) sends the affected *calculated* payrolls back to draft; months already approved or locked refuse the change.
6. A payroll can't be approved while the same bill, carried amount or EMI is in another month's payroll that isn't locked, so nothing is deducted twice.
7. Existing rules are given a switch, priority and wage treatment by the migration, and organisations keep every deduction their rules use, so no existing amount changes apart from the new limit.

## Review Focus

- A month with no earnings: nothing is taken, everything is carried, and net pay is 0, not negative.
- Two unlocked months holding the same bill: approving the second is refused.
- A bill edited or deleted after its payroll was approved: refused.
- A deduction switched off with bills waiting: bills stay unpaid and are taken when it is switched on again.
- Front desk or another organisation reading pay or bills that aren't theirs: refused.

---

### Task 1: Switches, parameters and settings

**Files:** Create `supabase/migrations/20261226170000_deductions.sql`; Test `supabase/tests/database/deductions.test.sql`

**Interfaces (produces):**
- Tables `organisation_settings(organisation_id, deductions_enabled text[], chit_desk_due_day int)`, `statutory_parameters(code, effective_from, value, note)`, `employee_deductions(organisation_id, employee_id, code, enabled, effective_from, note, set_by, set_at)`
- `salary_rules` + `employee_switch text`, `wage_treatment text`, `deduction_priority smallint`
- `private.chit_organisation_ids()`, `private.assert_desk_access(org uuid)`, `private.deduction_on(org uuid, employee uuid, code text, month date) returns boolean`, `private.mark_payrolls_stale(org uuid, employee uuid, from_month date)` (null employee = everyone)
- `set_employee_deduction(p_employee_id uuid, p_code text, p_enabled boolean, p_from_month date, p_note text)`, `employee_deduction_state(p_employee_id uuid, p_month date) returns table(code, enabled, since, note)`

- [ ] Write tests: PT off for one employee removes only their PT line; an organisation switch-off removes it for everyone; a switch from an approved month is refused; front desk can't call it; another organisation sees no rows.
- [ ] Run `supabase test db`; expect failure on the missing table. Implement. Run again; expect PASS. Commit.

### Task 2: Parcel bills, items, the limit and carrying forward

**Files:** the same migration and test file

**Interfaces (produces):**
- Tables `parcel_bills`, `payslip_line_items`, `deduction_carry_forwards` as in the spec; `payslips` + `statutory_wages`, `deduction_limit`
- `save_parcel_bill(p_id uuid, p_organisation_id uuid, p_employee_id uuid, p_bill_date date, p_bill_no text, p_amount numeric, p_note text) returns uuid`, `delete_parcel_bill(p_id uuid)`, `people_directory(p_organisation_id uuid)`, `payroll_run_warnings(p_run_id uuid) returns table(payslip_id, kind, amount)` with kinds `over_limit`, `carried`, `no_parcel_rule`

- [ ] Write tests with exact values: bills ₹380 + ₹420 + ₹340 deduct ₹1,140 in three items; wages ₹10,000 + excluded ₹14,000 give statutory wages ₹12,000 and a limit of ₹6,000; advance ₹5,000 and bills ₹2,000 against ₹6,000 take ₹5,000 and ₹1,000 and carry ₹1,000; after locking, next month takes the ₹1,000; PT over the limit is not cut; plus each Review Focus line.
- [ ] Fail, implement, pass, commit.

The fitting step, which the tests don't fully determine: room = limit − everything that can't be cut. Go through the cuttable rules by priority, then sequence; give each item min(room, item); an EMI is taken whole or not at all.

### Task 3: Office screens

**Files:** Modify `lib/types.ts`, `lib/payroll.ts`, `lib/access.ts`, `lib/employee.ts`, `App.tsx`, `pages/{Structure,Settings,Employee,Run,Home}.tsx`, `components/PayslipDocument.tsx`; Create `lib/deductions.ts` (+ test), `pages/DeductionsCard.tsx`, `pages/DeductionSettings.tsx`, `pages/ParcelBills.tsx`

**Interfaces (produces):** `canRunDesk(roles)`, `deductionLabel(code)`, `itemsFor(line, items)` (the items worth printing: more than one, or any carried)

- [ ] vitest for the helpers and the front desk menu, fail, implement, pass, `npm run build`, commit.

### Task 4: Employee view

**Files:** Create `pages/MyDeductions.tsx`; modify `App.tsx`, `lib/employee.ts`

- [ ] Menu test (`/my/deductions`, "Deductions"), then the page: own switches and own parcel bills, read only. Commit.
