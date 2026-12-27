# Phase 4: Attendance, Overtime and Leave Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff mark attendance with location and photo, supervisors correct it, overtime and leave are requested and approved, and payroll takes its unpaid days from it.

**Architecture:** Marks, corrections, planned offs, holidays, leave and overtime are the records. `private.compute_attendance` works out one row per person and day (`attendance_days`) from them, and a changed day sends a calculated payroll back to draft, as parcel bills do. `calculate_payroll_run` reads the days into `payslip_worked_days`. All writes go through functions.

**Tech Stack:** Postgres 17 (Supabase, `pg_cron`, Storage), pgTAP, React 19 + TypeScript + Tailwind 4, vitest, browser geolocation and `getUserMedia`.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` sections 9.7, 9.8, 10.1, 11; `2026-12-26-payroll-window-and-manager-design.md` wins where they differ (who requests and approves overtime, leave requests, the 1st to 15th).

## Global Constraints

- New migration file only; `organisation_id` and RLS on every new table; children reference `(id, organisation_id)`; `anon` gets nothing; `authenticated` only reads the new tables.
- Mark times are the server's. Marks are never edited or deleted, only reviewed.
- UI: sentence case, plain words, DD MMM YYYY. Nobody without payroll access sees pay.
- Nothing changes for an organisation until its owner sets a start month.

## Decisions made here

1. Pixie chose (27 Dec 2026): Owner and Payroll approve leave and mark it paid or unpaid. Managers and Supervisors see leave for their outlets. So a Supervisor's correction can be present, half day or absent, not leave.
2. Managers, Payroll and the Owner request overtime for others; Owner and Payroll decide it. Nobody decides, corrects or reviews their own. An owner can decide a request they raised, or an organisation with one owner could never approve any (this changes the spec's call 7).
3. `organisation_settings.attendance_from` (the first of a month) replaces `attendance_source`. Payrolls from that month on use attendance; earlier ones stay typed in.
4. A person needs a shift (`employee_schedules`) to be tracked. Someone without one keeps typed-in unpaid days, and the payroll page says so.
5. Attendance for last month can be corrected until the 15th, this month's on any day, older never, with the payroll error codes PR001 and PR002. Reviews and decisions stay possible until the payroll is approved, because they finish work already entered.
6. A payroll that uses attendance can be calculated early but approved only after the month is over and nothing is waiting (marks, overtime, leave).
7. Unplanned weekly off: the first absent day of the week. Approved leave is never turned into the weekly off.
8. An "in" without an "out" counts as present and is listed on the payroll page for someone to check.
9. Split shifts: worked time is the sum of in-to-out pairs; the shift's break comes off only when there is one pair.
10. A shift's times can't change once days use it; a new shift is made instead, so past days keep their meaning.
11. Outlet devices with a PIN, and deleting old photos, need the Edge Function, so they come in a second PR of this phase. The Android app's location and camera permissions come with phase 5; until then staff mark in the phone's browser.
12. After the review: a short day on a paid day off costs nothing; days before a first shift stay paid and are pointed out; approved overtime counts without a shift; an empty shift stops tracking; a waiting request can always be refused, and leave reaching into an approved month changes only the open days; only payroll changes holidays up to today; only the home outlet sets a shift.

## Review Focus

- A night shift that ends after midnight, on the last day of a month.
- A mark or decision saved at the same moment the payroll is approved.
- A person transferred or helping out: which supervisor sees which day, and which outlet bears the cost.
- A supervisor who is also an employee acting on their own attendance, leave or overtime.
- Joining, leaving, or getting a first shift in the middle of a month, for monthly and daily pay.

---

### Task 1: Tables, access, shifts and planning

**Files:** Create `supabase/migrations/20261227120000_attendance.sql`; Test `supabase/tests/database/attendance.test.sql`

**Interfaces (produces):**
- Tables `shifts`, `employee_schedules`, `off_days`, `holidays`, `attendance_marks`, `attendance_corrections`, `attendance_day_changes`, `attendance_days`, `ot_requests`, `leave_requests`; `outlets.latitude/longitude/radius_m`; `employees.attendance_consent_at`; settings `attendance_from`, `photo_required`, `review_accuracy_m`, `daily_paid_holidays`, `ot_in_payroll`
- `save_shift(p_id, p_organisation_id, p_outlet_id, p_name, p_start, p_end, p_break_minutes, p_grace_minutes, p_half_day_minutes, p_is_active) returns uuid`, `set_schedule(p_employee_id, p_shift_id, p_from, p_usual_off_day)`, `set_week_off(p_employee_id, p_week, p_off_date)`, `save_holiday(p_organisation_id, p_outlet_id, p_date, p_name)`, `delete_holiday(p_id)`
- `attendance_staff(p_organisation_id, p_from, p_to)`; `private.compute_attendance(p_employee_id, p_from, p_to)`

- [x] Tests: each role reads and writes only its outlets; another organisation sees nothing; day results for present, late, half day, split shift, night shift, planned, usual and unplanned weekly off, holiday, joining mid-week.
- [x] Fail, implement, pass, commit.

### Task 2: Marking, reviewing and correcting

**Files:** the same

**Interfaces (produces):** `give_attendance_consent()`, `mark_attendance(p_kind, p_latitude, p_longitude, p_accuracy_m, p_photo_path) returns table(outlet_id, marked_at, review_status, review_reason)`, `supervisor_mark_attendance(p_employee_id, p_kind, p_at, p_note)`, `review_mark(p_mark_id, p_approve, p_reason)`, `correct_attendance_day(p_employee_id, p_date, p_status, p_first_in, p_last_out, p_reason)`; bucket `attendance-photos` at `<organisation_id>/<employee_id>/<yyyy-mm>/<uuid>.jpg`

- [x] Tests: consent and photo needed; inside, outside and weak location; a photo can't be used twice; second "in" refused; own marks and days refused; corrections logged; dates refused with PR001 and PR002.
- [x] Fail, implement, pass, commit.

### Task 3: Overtime and leave

**Files:** the same

**Interfaces (produces):** `request_ot(p_employee_id, p_date, p_minutes, p_reason)`, `decide_ot(p_id, p_approve, p_minutes, p_note)`, `cancel_ot(p_id)`, `request_leave(p_from, p_to, p_reason)`, `record_leave(p_employee_id, p_from, p_to, p_paid, p_reason)`, `decide_leave(p_id, p_approve, p_paid, p_note)`, `cancel_leave(p_id)`

- [x] Tests: who can request and decide; overlap refused; paid and unpaid leave reach the day; only approved minutes count.
- [x] Fail, implement, pass, commit.

### Task 4: Into payroll

**Files:** the same

**Interfaces (produces):** `payslip_worked_days.source ('start' | 'attendance' | 'manual')`, `private.attendance_month(p_employee_id, p_month, p_pay_basis)`, wrappers for `calculate_payroll_run` and `approve_payroll_run`, `use_attendance(p_payslip_id)`, `payroll_attendance_notes(p_run_id)`, `overtime_report(p_organisation_id, p_month)`, `labour_cost_by_outlet` split by days worked

- [x] Tests: unpaid days for monthly and daily pay; typed values win until `use_attendance`; a change sends the payroll to draft; approval refused early or with items waiting; frozen after approval; labour cost adds up to the payslips' total.
- [x] Fail, implement, pass, commit.

### Task 5: Screens

**Files:** Create `lib/attendance.ts` (+ test), `lib/marking.ts`, `pages/MarkAttendance.tsx`, `pages/MyAttendance.tsx`, `pages/Attendance.tsx`, `pages/AttendancePlan.tsx`, `pages/AttendanceRequests.tsx`, `pages/AttendanceSettings.tsx`; modify `App.tsx`, `lib/{employee,types,deductions}.ts`, `pages/{Home,Settings,Run,Overview}.tsx`

- [x] vitest for the helpers, fail, implement, pass. Build, then a browser walk as owner, manager, supervisor and employee.

### Task 6: Review and pull request

- [x] Update `CLAUDE.md` and `README.md`, run every test, one review of the whole branch, fix, open the PR into `dev`.
