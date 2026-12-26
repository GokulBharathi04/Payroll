# Phase 2b: Chits Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Chit groups, tickets, monthly EMIs, draws and payments replace the front desk's sheet, and an EMI can come off the previous month's salary.

**Architecture:** Dues, draws and payments hang off the ticket. Reports are functions that check access and work figures out from payments, never stored totals. A structure rule of type `chit` feeds EMIs into the phase 2a item and limit step; locking a payroll posts the payments.

**Tech Stack:** Postgres 17 (Supabase), pgTAP, React 19 + TypeScript + Tailwind 4, vitest.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` section 9.6. **Builds on:** `2026-12-26-phase-2a-deductions.md`


> **Changed on 26 Dec 2026:** employees only see their own payslip, so the employee screens for deductions and chits in
> this plan (`MyDeductions.tsx`, `my_chits`, employees choosing salary or desk) were not built.

## Global Constraints

- As in phase 2a. Chit tables have no write grants: every change goes through a function that calls `private.assert_desk_access`.
- Payslip month M takes the EMIs of month M+1 set to `salary`, plus earlier unpaid salary EMIs. Nothing is posted before lock.
- Desk EMIs are overdue after `chit_desk_due_day` (default 10). "Today" is the date in India.
- Outsiders always pay at the desk.

## Decisions made here

1. A percentage commission is a percentage of the **chit value** (2% of ₹2,50,000 = ₹5,000).
2. Planned chits per month: one, or two when planned cash in hand covers two and tickets are left. This rule gives the sheet's months.
3. A payment counts in the month it was received, or in the EMI's month if it was paid early.
4. A draw that cash in hand doesn't cover is refused unless the person ticks "Record it anyway" (`p_allow_short`).
5. Wrong desk payments and draws are **voided with a reason**, not deleted.
6. A leaver's EMIs for months after the leaving month switch to desk; without a leaving date, all unpaid ones do.
7. Closing a ticket that hasn't taken the chit drops its future EMIs; one that has taken it still owes them all.
8. The staff can change salary or desk until the month's payroll is approved, and again once it is locked if the EMI is still unpaid. Employees only for this month onwards and only before approval.
9. The sheet import takes ticket, name, phone, employee number, chit month and instalments paid. Column names are matched loosely; to be checked against the real sheet.

## Review Focus

- A desk payment for an EMI already in an approved payroll: refused, so it isn't paid twice.
- Paying more than is left on an EMI: refused.
- The same ticket drawn twice: refused.
- An employee reading or changing someone else's ticket: refused.
- Two organisations with chits: neither sees the other's.

---

### Task 1: Groups, tickets and dues

**Files:** Create `supabase/migrations/20261226180000_chits.sql`; Test `supabase/tests/database/chits.test.sql`

**Interfaces (produces):** the spec's seven tables; `save_chit_group(p_id, p_organisation_id, p_name, p_registration_no, p_chit_value, p_emi, p_months, p_tickets, p_commission_type, p_commission_value, p_comparison_rate, p_start_month, p_notes) returns uuid`, `set_chit_schedule(p_group_id, p_rows jsonb)` (an array of amounts), `add_chit_ticket(p_group_id, p_ticket_no, p_employee_id, p_name, p_phone, p_default_method) returns uuid`, `remove_chit_ticket(p_ticket_id)`, `delete_chit_group(p_group_id)`, `start_chit_group(p_group_id)`, `close_chit_group(p_group_id)`

- [ ] Tests: starting with a missing ticket or month is refused; starting makes 34 × 26 = 884 EMIs of ₹7,500; an outsider can't be set to salary. Fail, implement, pass, commit.

### Task 2: Draws, payments, changes and reports

**Interfaces (produces):** `record_chit_draw(p_group_id, p_month_no, p_ticket_id, p_paid_on, p_paid_how, p_reference, p_allow_short) returns uuid`, `void_chit_draw(p_draw_id, p_reason)`, `record_chit_payment(p_due_id, p_amount, p_method, p_paid_on, p_note) returns text` (receipt number), `void_chit_payment(p_payment_id, p_reason)`, `set_chit_method(p_due_id, p_method)`, `transfer_chit_ticket(p_ticket_id, p_employee_id, p_name, p_phone, p_from_month_no, p_note)`, `close_chit_ticket(p_ticket_id, p_note)`, `import_chit_sheet(p_group_id, p_rows jsonb) returns integer`; reports `chit_group_months`, `chit_follow_up(p_group_id, p_month_no)`, `chit_ticket_balances`, `chit_comparison`, `my_chits()`

- [ ] Tests: planned two-chit months are 2, 4, 6, 8, 10, 13, 16, 23, 34 in all, ₹17,000 left; comparison row 1 is 3,100 / 77,500 / 2,32,500 / 37,500; each Review Focus line; a transfer keeps both holders. The full sheet isn't in the repository, so the test schedule is built to match the published figures. Fail, implement, pass, commit.

### Task 3: Payroll link

**Interfaces:** amount type `chit`; `private.lock_settlements(p_run_id)` extended to post payments; warning kind `no_chit_rule`

- [ ] Tests: December takes January's EMI; approve posts nothing; lock posts one payment linked to the payslip; two tickets under a tight limit take one whole EMI and leave the other due; desk EMIs aren't taken; a leaver's EMIs switch to desk. Fail, implement, pass, commit.

### Task 4: Screens

**Files:** Create `lib/chits.ts` (+ test), `pages/Chits.tsx`, `pages/ChitGroup.tsx`, `components/ChitReceipt.tsx`; modify `App.tsx`, `lib/employee.ts`, `pages/MyDeductions.tsx`, `pages/Structure.tsx`

- [ ] vitest for schedule pasting, sheet reading and the menu; build; look at every page in a browser at desktop and phone width against the local database; commit.
- [ ] Update `CLAUDE.md` and `README.md`; full test run; pull request into `dev`.
