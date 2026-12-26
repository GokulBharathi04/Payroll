# Phase 3: Job Roles, Transfers and Labour Cost Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every employee has a job role from a shared list and a dated history of outlets, and payroll cost can be read by outlet.

**Architecture:** `job_roles` keeps `employees.designation` and `department` in step through triggers. `employee_assignments` is the record of where someone works; `employees.outlet_id` is only the current home outlet, kept in step by the transfer functions and a daily job. A payslip stores the outlet it belongs to.

**Tech Stack:** Postgres 17 (Supabase, `btree_gist`, `pg_cron`), pgTAP, React 19 + TypeScript + Tailwind 4, vitest.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` sections 9.3, 9.4, 11; `2026-12-26-payroll-window-and-manager-design.md` for the Manager role

## Global Constraints

- New migration file only; `organisation_id` and RLS on both new tables; children reference `(id, organisation_id)`.
- `anon` gets nothing. Transfers are written only by functions that call `private.assert_payroll_access`.
- UI: sentence case, plain words, DD MMM YYYY. Payslip amounts don't change.

## Decisions made here

1. Two employees with the same designation but different departments become two roles, the less common one named "Cook (Service)", so nobody's department is lost.
2. Transfers and reassignments aren't tied to the 1st to 15th, because they change no pay. They can't be dated in a month whose payroll for that person is approved or locked.
3. A payslip in a payroll for one outlet keeps that outlet. A payslip in a payroll for all outlets follows the home outlet on the last day of the month, or on the leaving date, until it is approved.
4. A transfer dated on the day the current home started corrects that outlet. The newest transfer can be cancelled.
5. A transfer sets the employee's state of work to the new outlet's state.
6. Attendance comes in phase 4, so for now all of a payslip's cost goes to its outlet, as the spec says. `default_shift_id` also waits for phase 4.
7. Employees see their own moves without the reason, through `my_outlet_moves()`.
8. (added after review) A transfer into an outlet whose payroll is already closed can leave someone in no payroll, so
   `payroll_run_missing(p_run_id)` lists them and the run page warns.

## Review Focus

- A transfer dated in the future: the payslip for this month stays with the old outlet and next month's goes to the new one, even if the daily job hasn't run.
- Changing the joining date after a transfer: the history still starts on the joining date, and a date past the transfer is refused.
- A transfer while the month's payroll is open for one outlet: the person isn't paid twice.
- A role renamed while people hold it: every screen shows the new name.
- Another organisation's outlet, role or employee: refused.

---

### Task 1: Job roles

**Files:** Create `supabase/migrations/20261226200000_job_roles_and_transfers.sql`; Test `supabase/tests/database/roles_transfers.test.sql`; modify `manager.test.sql` (new `add_employee` arguments)

**Interfaces (produces):**
- `job_roles(id, organisation_id, title, department, description, responsibilities, default_structure_id, is_active, created_at)`; `employees.job_role_id`
- `private.link_job_roles(p_organisation_id uuid)` makes roles from designations and links employees; run by the migration and by `load_sample_data`
- `add_employee(p_outlet_id uuid, p_full_name text, p_job_role_id uuid, p_date_of_joining date, p_phone text) returns text`

- [x] Tests: designations become roles; a rename and a department change reach employees; picking a role fills both fields; a second "cook" is refused; a manager reads roles and can't write them; an employee reads only their own; another organisation sees none.
- [x] Fail, implement, pass, commit.

### Task 2: Assignments, transfers and the payslip outlet

**Files:** the same migration and test file

**Interfaces (produces):**
- `employee_assignments(id, organisation_id, employee_id, outlet_id, kind, effective_from, effective_to, reason, created_by, created_at)`; `payslips.outlet_id`
- `transfer_employee(p_employee_id uuid, p_outlet_id uuid, p_from date, p_reason text) returns uuid`, `reassign_employee(p_employee_id uuid, p_outlet_id uuid, p_from date, p_to date, p_reason text) returns uuid`, `end_assignment(p_assignment_id uuid, p_on date)`, `cancel_transfer(p_assignment_id uuid)`, `my_outlet_moves()`
- `private.home_outlet_on(p_employee_id uuid, p_on date) returns uuid`, `private.apply_due_transfers()`
- `labour_cost_by_outlet(p_organisation_id uuid, p_month date) returns table(outlet_id, payslips, gross, employer_cost, is_final)`
- `outlet_staff` + `visiting_until date`

- [x] Tests: each Review Focus line; temporary overlap refused; ending early; approved month refused; front desk and manager refused; labour cost adds up to the month's total.
- [x] Fail, implement, pass, commit.

### Task 3: Screens

**Files:** Create `lib/assignments.ts` (+ test), `pages/JobRoles.tsx`, `pages/OutletHistory.tsx`; modify `lib/types.ts`, `pages/{Settings,Employee,EmployeeForm,Staff,MyProfile,Overview,Run,Payslip,MyPayslip}.tsx`

**Interfaces (produces):** `assignmentState(a, today): 'past' | 'current' | 'future'`

- [x] vitest for the helper, fail, implement, pass. Settings > Job roles; role picker on both employee forms; Outlets card with Transfer and Reassign for some days; labour cost by outlet on Overview; payslips show their own outlet. `npm run build`, browser walk as owner, manager and employee, commit.
