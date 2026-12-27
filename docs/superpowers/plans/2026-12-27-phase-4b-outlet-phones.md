# Phase 4b: Outlet Phones and Old Photos Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff without a phone of their own mark attendance on a shared phone at the outlet with their employee number and a PIN, and attendance photos are deleted after a set time.

**Architecture:** An outlet phone is a login with the role `device` and one outlet, made by `manage-users`. It reads no employee data: three functions take the employee number and PIN and answer for that person only. Marking shares `private.record_mark` with the employee's own marking. Each night `pg_cron` calls the new Edge Function `clean-up-photos` through `pg_net` with a one-time token; the function deletes files through the Storage API, because SQL can't.

**Tech Stack:** Postgres 17 (`pgcrypto`, `pg_cron`, `pg_net`), pgTAP, Deno Edge Functions, React 19 + TypeScript, vitest.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` sections 9.2, 9.7, 9.8.

## Global Constraints

- New migration file only; `anon` gets nothing; PIN hashes are never readable from the app.
- UI: sentence case, plain words. An outlet phone never shows pay, and shows one person's name only after the right PIN.

## Decisions made here

1. The attendance PIN has 4 digits and is separate from the sign-in PIN. Five wrong tries lock it for 15 minutes; a new PIN unlocks it. Easy PINs (all the same digit, 1234, 4321) are refused.
2. Checking a PIN and reading the answer are two calls (`device_check_pin`, then `device_person`), found in review: PostgREST lets the caller turn an answer into an error, which rolls back the count of wrong tries. The interfaces below are from before this.
3. Owner, payroll and the supervisor of the person's outlet give a new PIN, shown once. Employees with a login can choose their own under Profile. Nobody gives a PIN to themselves this way.
4. A person who doesn't work at that outlet that day can still mark; it waits for a review (`other_outlet`). The phone's own location is checked too, so a phone taken home doesn't count.
5. The notice about location and photos is read and accepted on the outlet phone, once, by people who haven't.
6. An outlet phone's login has no other role and isn't asked to change its password. To move a phone to another outlet, remove its login and make a new one.
7. Photos are kept 90 days, and the owner can choose 60 to 365. Never less than 60, because last month's attendance can be checked until the 15th.
8. The nightly job needs `functions_url` in `private.app_settings`, set once per project by hand. Without it nothing is deleted. The token it sends is new each night and works for 10 minutes, so there is no shared secret to keep.

## Review Focus

- Guessing PINs, and whether a wrong try is always counted.
- What someone holding the phone can read or write with its login beyond marking.
- A mark by someone from another outlet, or after midnight.
- Deleting only photos that are old enough, for the right organisation, and stopping when a delete fails.

---

### Task 1: Database

**Files:** Create `supabase/migrations/20261227160000_outlet_phones.sql`; Test `supabase/tests/database/outlet_phones.test.sql`

**Interfaces (produces):** `set_attendance_pin(p_employee_id) returns text`, `set_my_attendance_pin(p_pin)`, `attendance_pin_status(p_organisation_id) returns table(employee_id, set_at, locked_until)`, `device_person(p_employee_no, p_pin) returns table(problem, employee_id, full_name, next_kind, last_in_at, agreed, photo_required)`, `device_agree(p_employee_no, p_pin) returns text`, `device_mark_attendance(p_employee_no, p_pin, p_kind, p_latitude, p_longitude, p_accuracy_m, p_photo_path) returns table(problem, marked_at, review_status, review_reason)`; service role only: `admin_device_username`, `admin_add_device_login`, `admin_old_photos(p_token, p_limit)`, `admin_photos_deleted(p_token, p_names)`

- [x] Write the failing tests, see them fail
- [x] Write the migration, see them pass, run the other database tests

### Task 2: Edge Functions

**Files:** Modify `supabase/functions/manage-users/handler.ts`; Create `supabase/functions/clean-up-photos/{index,handler,handler.test}.ts`, `deno.json`; Modify `.github/workflows/functions-check.yml`

- [x] `create_device_login` with `organisation_id`, `outlet_id` answers `{ login, temporary_password }`; the new user is deleted when linking fails
- [x] `clean-up-photos`: refuses a wrong token, deletes in batches, stops when a batch fails or deletes nothing

### Task 3: Screens

**Files:** Create `apps/web/src/pages/OutletPhone.tsx`, `apps/web/src/lib/outletPhone.ts`(+test), `apps/web/src/pages/AttendancePins.tsx`; Modify `App.tsx`, `TeamSection.tsx`, `lib/team.ts`, `MyProfile.tsx`, `AttendancePlan.tsx`, `AttendanceSettings.tsx`, `lib/attendance.ts`

- [x] Outlet phone: number, PIN, notice, photo, result, then back to the start by itself
- [x] Settings > Team: add an outlet phone; it can be reset and removed, not given roles
- [x] Give PINs on the Attendance page; choose your own under Profile; days photos are kept under Settings

### Task 4: Closing a chit group (added by Pixie, 27 Dec 2026)

A tucked-away button, the warning "This would close the current chit group. Do you want to proceed?", then the owner's
approval. Only the owner approves. The owner closing one also goes through two steps.

**Files:** Create `supabase/migrations/20261227170000_chit_closing.sql`, `supabase/tests/database/chit_closing.test.sql`, `apps/web/src/pages/ChitClosing.tsx`; Modify `ChitGroup.tsx`, `Chits.tsx`, `Overview.tsx`, `ui.tsx`, `lib/chits.ts`

Decided here: a group still has to be finished (every chit given, every EMI paid) to be asked for or closed; the owner's
two steps are the same with or without a request; approving checks everything again.

- [x] Tests first, then the migration
- [x] Screens, tried in a browser

### Task 5: Check, review, pull request

- [x] Walk through it in a browser with real storage
- [x] One review of the whole branch; fix what matters; docs; pull request
