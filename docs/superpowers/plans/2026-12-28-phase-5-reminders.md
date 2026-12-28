# Attendance Reminders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** People who turn reminders on are told to mark in and out, supervisors are told who is late, and employees hear when their overtime is decided.

**Architecture:** Every 5 minutes `private.send_reminders()` writes the reminders that are due into `private.reminders`, and only when there is something to send calls the Edge Function `send-reminders` with a one-time job token (as photo clean-up does). The function takes them, sends through Firebase (Android) or Web Push (browsers), and reports back.

**Tech Stack:** Postgres (pg_cron, pg_net), Deno with `web-push`, React, `@capacitor/push-notifications`.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md`, section 9.8. Pixie chose Firebase for Android on 28 Dec 2026.

## Decisions

- Turning reminders on is each person's choice, per device. Nobody gets any before that.
- `private.reminder_targets` (one row per device) and `private.reminders` (what was sent) are in the private schema: a device address is like a key, and no screen lists them. The design had them in `public`.
- `reminders` is unique on user, kind, day and `subject`. The subject lets a supervisor hear about two shifts on one day and an employee about two overtime decisions.
- A reminder that is more than 15 minutes late is never sent.
- `chit_due` is left out: Pixie's later rule is that employees see no chits. `insurance_renewal` belongs to phase 6.
- The one-time token of phase 4 is used, not a secret in Vault.
- Only addresses of the real browser push services are accepted, so the function can't be made to call other servers.
- Signing out drops the device's address with the browser or Firebase; the next send finds it gone and deletes the row.
- The Android app is built with reminders only when `GOOGLE_SERVICES_JSON` is set as a repository secret; registering without it closes the app.

## Global Constraints

- New migration files only. RLS on, explicit grants, `set search_path = ''`.
- Defaults: 10 minutes before the start, 15 after the start, 30 after the end. Empty means that reminder is off. Owner only.
- Location is taken only when marking. Nothing runs in the background.
- No secrets in the repository.

## Review Focus

- A shift that starts just after midnight, or ends the next day: judged by the shift's own day.
- A mark waiting for review counts as marked.
- Days off, holidays, approved leave, people who left or have not joined: no reminder.
- A phone passed to someone else: the old person's reminders stop.
- A failing or slow push service: the others are still sent, and nothing is sent twice.

## Tasks

### Task 1: What is due (`supabase/migrations/20261228162623_reminders.sql`, `supabase/tests/database/reminders.test.sql`)

- [ ] Tests first: each kind at its first and last minute, once only, the review focus cases, settings off, isolation between organisations, privileges.
- [ ] `public.save_reminder_target(p_platform text, p_address text, p_web_keys jsonb)`, `public.remove_reminder_target(p_address text)`, `public.has_reminder_target(p_address text) returns boolean`, `public.reminder_key() returns text`
- [ ] `private.queue_reminders()`, `private.send_reminders()`, cron `payroll-send-reminders` `*/5 * * * *`
- [ ] `public.admin_take_reminders(p_token uuid)`, `public.admin_reminders_sent(p_token uuid, p_sent uuid[], p_gone text[])`, service role only

### Task 2: Sending (`supabase/functions/send-reminders/`)

- [ ] Tests first: both platforms, one failing device, a gone device, a wrong token, missing secrets.
- [ ] Secret: `FCM_SERVICE_ACCOUNT` (Firebase JSON). The function makes the browsers' key pair itself on its first call (`admin_browser_keys`, kept in `private.app_settings`), so nobody has to copy a private key.

### Task 3: The app (`apps/web/src/lib/reminders.ts`, `components/Reminders.tsx`, `public/sw.js`, `public/manifest.webmanifest`)

- [ ] "Turn on reminders" on Home, "Turn off", and what to do when the browser blocked them or on an iPhone.
- [ ] Tapping one opens the marking page, Attendance (supervisor) or My attendance (overtime).
- [ ] The three timings in Settings, Attendance.
- [ ] Android: plugin, channel, icon, workflow writes `google-services.json` from the secret.

### Task 4: Finish

- [ ] Privacy policy, README, CLAUDE.md. Whole suite, browser try, one review of the branch, pull request, approval card.
