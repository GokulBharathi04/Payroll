# Leave in Two Steps Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Leave is approved first at the outlet, then by payroll or the owner; supervisors can request overtime.

**Architecture:** A request keeps `status = 'requested'` through the first step. New `leave_requests.outlet_step` columns record the first step, `review_leave` takes it, and `decide_leave` refuses to approve while it is still needed. Whether it is needed is worked out at that moment, so a request never waits for someone who no longer has the role.

**Tech Stack:** Postgres, React.

**Spec:** Pixie in the project chat, 28 Dec 2026: "the employee raises the request and it must be approved by either the manager or their supervisor before being approved by payroll or the owner", "Yes go with the approval method", and "Overtime rule is fine but make sure the permission request is being available for the supervisor also, not just the manager".

## Decisions

- The first step belongs to managers and supervisors who have the request's outlet (the home outlet on the first day of the leave). One of them is enough. The owner and payroll don't count unless they hold that role too.
- It is skipped when the outlet has no manager or supervisor, or when the request comes from a manager or supervisor. Someone whose employee record is inactive doesn't count.
- A refusal at the outlet ends the request. Payroll can't approve it afterwards; the employee can ask again.
- Payroll and the owner can refuse or cancel a request before the outlet has answered, so an unanswered one never holds up a payroll. They can't approve it.
- Someone who is both the outlet's manager or supervisor and payroll or owner decides once.
- Only payroll and the owner say paid or unpaid.
- Leave that payroll records for someone (`record_leave`) stays one step: nobody asked for it. It is refused for days the outlet refused, or that payroll refused before the outlet answered.
- A waiting request follows the person when they are transferred. An answer already given stands.
- Payroll can still cancel a waiting request and record the leave itself, for emergencies. Pixie is told.
- Requests already waiting when this goes live go to the outlet first. Decided ones stay as they are.
- Overtime: `request_ot` and `cancel_ot` accept supervisors too, for their own outlets and never for themselves. Who decides doesn't change.

## Global Constraints

- New migration files only. `set search_path = ''`, explicit grants.
- Plain words in the app.

## Review Focus

- The last manager or supervisor of an outlet is removed while a request waits: payroll can decide it.
- Payroll refuses early, then tries "Change": it can't become approved without the outlet.
- Approved leave changed from paid to unpaid: no first step asked for again.
- Two people answer at once: the second is told it is done.
- A supervisor of another outlet, or another organisation: refused.

## Tasks

### Task 1: Database (`supabase/migrations/20261228163935_leave_steps.sql`, `supabase/tests/database/leave_steps.test.sql`)

- [ ] Tests first, for every decision and review focus line; update `attendance.test.sql` where the owner decided directly.
- [ ] Columns `outlet_step text ('waiting' | 'approved' | 'refused' | 'not_needed')`, `outlet_step_by`, `outlet_step_at`, `outlet_step_note`.
- [ ] `public.review_leave(p_id uuid, p_approve boolean, p_note text)`, `public.leave_waiting(p_organisation_id uuid) returns table (id uuid, waits_for text, can_review boolean)` with `waits_for` `outlet` or `payroll`.
- [ ] `decide_leave`, `request_ot`, `cancel_ot` replaced.

### Task 2: Screens (`lib/attendance.ts`, `AttendanceRequests.tsx`, `MyAttendance.tsx`)

- [ ] Unit tests for `leaveStep` (the words under the status) and `canRequestOt`.
- [ ] The outlet approves or refuses with a note; payroll sees who it waits for; the employee sees which step it is at.
- [ ] CLAUDE.md and README.
- [ ] Try it in a browser as employee, supervisor and owner.
