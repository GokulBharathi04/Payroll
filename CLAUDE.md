# Payroll — notes for Claude Code

Monthly payroll for restaurants by Pick your Pixel: employees and contracts, attendance, rule-based salary
calculation, payslips and bank files. It follows the same stack and database rules as Pick your inventory, so
the two can later share an owner dashboard (labour cost against sales per outlet).

## Stack

- Backend: Supabase (Postgres 17, Auth, row-level security).
- Web app: `apps/web`, React + TypeScript + Vite + Tailwind, a static build with hash routing (`#/payroll`).
- Dev Supabase project: `payroll-dev`, ref `rfhiuyhnmtvovfpdgbjo` (Mumbai, `ap-south-1`).

## Scope

- PF and ESI are worked out in a separate system. There are no PF or ESI rules here; the payslip, run and
  overview screens say so (`PF_ESI_NOTE` in `apps/web/src/lib/payroll.ts`). UAN and ESI numbers are kept on the
  employee for reference only.
- Professional tax and similar amounts come from per-organisation slab tables (`slab_tables`, `slab_rows`).

## How salary is worked out

- A salary structure has versions (draft → active → retired). Only drafts change; activating checks the rules
  and retires the previous version. Payslips keep the version they used.
- A version is an ordered list of `salary_rules`. Each rule has a category (BASIC, DA, ALW, GROSS, DED, NET,
  EMPLOYER), a sign (−1 for deductions) and an amount type:
  `contract` (from the employee's contract), `fixed`, `percent` (of earlier rules or categories), `slab`,
  `input` (typed in for the month), `per_unit` (OT hours × a rate from contract amounts ÷ divisor × %), `sum`.
  `chit` takes the employee's chit EMIs. Rules may only use rules worked out before them; `activate_structure_version` enforces it.
- `private.calculate_payslip` runs the rules in order and writes `payslip_lines` with the base, rate and
  quantity, so every amount can be explained. Monthly pay is prorated by paid days when `prorate` is set;
  daily pay is amount × paid days.
- Contracts: a pay change is a new `employee_contracts` row from a date (`save_contract`); the previous one
  is closed the day before. A contract used in a payslip can't be edited.

## Payroll runs

- `create_payroll_run` → payslips for everyone with a contract in the month (days before joining or after
  leaving start as LOP) → calculated. Statuses: draft → calculated → approved → locked.
- Attendance (LOP days, OT hours) and monthly amounts are saved with `save_payslip_entries`; a change sends a
  calculated run back to draft. Approved runs must be reopened to change. Locked runs never change: mistakes go
  into next month as arrears. Triggers enforce this.

- **Payroll dates**: payroll can be created or changed only on the 1st to 15th (India time), and only for last month
  and this month. `private.check_payroll_month` raises `PR001` (closed dates), `PR002` (too old) or `PR003` (month not
  started); nobody bypasses it. Calculating, approving and locking work on any day. The one
  exception: a payroll older than last month that was never approved can be deleted (`approved_at` stays set after
  reopening). Reopening goes back to draft. The web app reads `payroll_window()`.
  Tests replace `private.today_in_india()` inside their transaction to pick the day.

## Deductions and the 50% limit

- Rules with an `employee_switch` can be turned off for the organisation (`organisation_settings.deductions_enabled`,
  owner only) or for one employee from a month (`set_employee_deduction`).
- Rules with a `deduction_priority` (chits 10, advances 20, parcel bills 30) are cut to fit half of the month's
  statutory wages (`wage_treatment` says what counts); rules without one are always taken in full. What was taken from
  each bill, EMI or carried amount is in `payslip_line_items`. EMIs are taken whole or not at all.
- Parcel bills (`parcel_bills`) and carried amounts are read when a run is calculated, never copied to
  `payslip_inputs`. Changing one sends calculated runs back to draft. Locking a run settles bills, writes
  `deduction_carry_forwards` for the next month and posts chit payments. An amount typed in while its deduction is off
  is carried too. Approving and locking refuse items already taken or paid (`private.deductions_gone`).
- The PF/ESI consultant still has to confirm which earnings count as wages before this is used for real pay.

## Chits

- `chit_groups` → `chit_schedule` (chit amount per month), `chit_tickets` → `chit_ticket_holders`, `chit_dues` (one EMI a
  month), `chit_draws`, `chit_payments`. Front desk, payroll and owner read them and change them only through functions.
- Month M's payslip takes the EMIs of month M+1 set to `salary`, and older unpaid salary EMIs. Payments and draws are
  cancelled with a reason, never deleted. `record_chit_draw` raises `PC001` when cash in hand doesn't cover the chit.
- Closing: the front desk and payroll ask (`request_chit_close`, kept in `chit_close_requests`); only the owner closes
  (`close_chit_group`, which also approves a waiting request) or declines with a reason. It must be finished, checked both
  times, and can't be reopened. In the app it is in the "⋯" menu, and the owner sees two dialogs (Pixie's rule).
- `import_chit_sheet` brings in a chit that is already running, from a CSV, all rows or none.

## Job roles and outlets

- `job_roles` is the list of designations. `employees.designation` and `department` are copies kept in step by triggers;
  set `job_role_id`, never the copies. `load_sample_data` makes roles from the designations it types.
- `employee_assignments` records where someone works: `home` (never overlapping, from the joining date) and `temporary`
  days elsewhere. Owner and payroll change it only through `transfer_employee`, `cancel_transfer`, `reassign_employee` and
  `end_assignment`, which refuse dates in a month already approved for that person.
- `employees.outlet_id` is only the current home outlet; `private.apply_due_transfers` moves it on the day for future
  transfers (pg_cron, 00:05 India time). For a given date use `private.home_outlet_on`.
- `payslips.outlet_id` is the home outlet on the last day of the month (or the leaving date), or the run's outlet for a
  payroll of one outlet. `labour_cost_by_outlet` splits each payslip by the days worked at each outlet, and uses this outlet when there are none.
- `payroll_run_missing` lists people with pay but no payslip although a payroll covers their outlet (they moved in or were
  added after it was made); the run page warns about them.
- `outlet_staff` lists people helping out too (`visiting_until`). Employees see their coming moves without the reason
  through `my_outlet_moves`.

## Bonus and insurance

- `bonus_rounds`: named inputs (typed, or worked out from pay, attendance or service), a formula and a pay month; `bonus_entries` has one row a person.
  The browser turns the formula into a tree (`lib/formula.ts`); the database checks it (`private.formula_text`) and works it out
  (`private.eval_formula`). A formula is never run as code or SQL. Pay counts from approved and locked payrolls only,
  each month up to an input's `limit`. A round whose pay, attendance or staff changed since it was worked out can't be approved (`private.bonus_outdated`).
- Approving and reopening a round follow the payroll dates of its pay month; drafts change on any day. `calculate_payslip` puts approved
  bonuses in the first earning rule with input code `BONUS` (`private.take_bonus`), never through `payslip_inputs`; without
  such a rule the run warns (`no_bonus_rule`). A bonus is on a payslip (`payslip_id`) or paid outside payroll (`paid_on`), never both.
- `insurance_policies` and `insurance_covers` (dated, no overlap per person): owner and payroll only, never on a payslip and never shown to
  employees. `insurance_cost_by_outlet` adds the premium to the overview's labour cost. Owners are reminded 30 days before
  the end (`insurance_renewal`). Documents are in `employee-files` under `<organisation_id>/insurance/`.

## Attendance, overtime and leave

- Records: `attendance_marks`, `attendance_corrections`, `off_days`, `holidays`, `ot_requests`, `leave_requests`, `employee_schedules`
  (shift from a date). `attendance_days` is worked out from them by `private.compute_attendance`, one row per person and
  day; never write it by hand. All writes go through functions. pg_cron closes each day at 00:10 India time.
- `organisation_settings.attendance_from` (first of a month, owner only) turns it on for payroll. From then `calculate_payroll_run`
  takes unpaid days from attendance (`payslip_worked_days.source`: `start`, `attendance` or `manual`; typed or uploaded values
  are kept until `use_attendance`). People without a shift are never tracked
  (`set_schedule` with no shift stops it), and days before a first shift stay paid, which the payroll page points out. Such a payroll can be approved only after
  the month ends, with no marks, overtime or leave waiting.
- A mark is `ok` inside the outlet's radius with a good enough location; otherwise it waits for a review and doesn't count until approved.
  The database decides time, day and outlet; the browser sends only position and photo path. A day without an "out" counts
  as worked and is flagged. No planned or usual day off: the first absence of the week is the weekly off.
- A short day on a paid day off costs nothing.
- Supervisors (own outlets), payroll and owner review marks, correct days and plan shifts. Managers and supervisors
  (own outlets), payroll and owner request overtime for others; only owner and payroll decide it. Nobody reviews, corrects or decides their own.
- Leave takes two steps (Pixie's rule): `review_leave` by a manager or supervisor of the outlet, then `decide_leave` by owner or
  payroll, paid or unpaid. `status` stays `requested` in between; `outlet_step` holds the first step. `private.leave_approvers` works
  out who can take it each time; nobody (no manager or supervisor there, or one of them is asking) means payroll decides alone.
  Payroll can refuse or cancel before the outlet answers, never approve. `record_leave` stays one step, but not for days
  the outlet refused. A waiting request follows a transfer (`private.leave_moved`).
- Employees ask for their own overtime (`request_my_ot`) in the same two steps (Pixie's rule): `review_ot` at the outlet they work at that day, then `decide_ot`.
  `ot_waiting` says whom it waits for. Overtime someone asks for others has `outlet_step` `not_needed`.
- What the signed-in person can answer now is counted on every screen change (`waitingForMe`, `loadWaitingForMe`) and shown on Home, Overview, the
  menu and the Requests tab; keep new kinds of request in that count.
- Last month's attendance can be changed until the 15th (`PR001`, `PR002`), and never once that person's payroll is approved.
- Overtime is on payslips only with `ot_in_payroll`; otherwise it is paid from `overtime_report`.
- Photos: private bucket `attendance-photos`, `<organisation_id>/<employee_id>/<yyyy-mm>/<uuid>.jpg`, needs the employee's
  consent (`give_attendance_consent`; asked again when photos are switched on). Managers can't open photos.
- Outlet phones: a login with the one role `device` and one outlet (`create_device_login` in `manage-users`), which reads no
  tables about people. `device_check_pin` takes the employee number and a 4-digit attendance PIN (`private.attendance_pins`,
  hashed, five wrong tries lock it for 15 minutes); `device_person`, `device_agree` and `device_mark_attendance` work for the
  person it found. The check returns nothing, and the others refuse to run in the same transaction: a caller that sees the
  answer in the transaction that counts the try could undo it and guess forever. Never merge the two. Both ways of marking use `private.record_mark`.
- Old photos: `private.request_photo_cleanup` (pg_cron, 02:20 India time) calls the `clean-up-photos` Edge Function with a
  token that works for 10 minutes (`private.job_tokens`); it deletes files older than `photo_retention_days`. It does nothing until
  `functions_url` is set in `private.app_settings`, by hand in each project. That function has `verify_jwt` off.
- Reminders: `private.send_reminders` (pg_cron, every 5 minutes) puts what came due in the last 15 minutes in `private.reminders`
  (unique per person, kind, day and subject, so never twice; `private.expected_shifts` says who should be at work) and calls the
  `send-reminders` Edge Function with a job token, only when something waits. People turn them on per phone or browser
  (`save_reminder_target`; addresses are in `private.reminder_targets`, never readable). Kinds: `mark_in`, `mark_in_late`,
  `mark_out`, `staff_late` (supervisors), `ot_decided`, `insurance_renewal` (owners). No chit reminders: employees don't see chits. The app only offers them on Android
  (Firebase secret `FCM_SERVICE_ACCOUNT`; browsers use a key pair the function makes, `vapid_keys` in `private.app_settings`)
  when built with `GOOGLE_SERVICES_JSON` (`VITE_ANDROID_PUSH`): registering without it closes the app.
- `private.mark_time()` is the clock for marks; tests replace it. In SQL, `least`/`greatest` ignore nulls: guard them.

## Employee files and uploads

- Photo and ID card files are in the private storage bucket `employee-files` at
  `<organisation_id>/<employee_id>/<kind>-<time>.<ext>` (5 MB, JPG/PNG/WebP, PDF for ID cards). Storage RLS keys
  on the first folder via `private.payroll_organisation_ids()`; the app shows them through signed URLs.
- The Uploads page (`#/uploads`) takes CSV files for one payroll run: attendance (`employee_no, lop_days, ot_hours`)
  through `import_attendance`, advance recovery (`employee_no, amount, note` → input code `ADVANCE`) through
  `import_advances`. Each import saves every row or none; employees not in the file are left unchanged.
- Its Chits tab (`ChitUpload.tsx`) fills in a chit that hasn't started from two files, each with a template: the monthly amounts
  (`set_chit_schedule`) and the tickets (`import_chit_sheet`, which also starts the chit). The chit's own page uses the same ticket upload.

## Employee access

- Pixie's rule: only owner and payroll see payslips. An employee (`employees.user_id`) sees two amounts a month, their
  salary (net pay) and what was taken for chits, through `my_salaries`, and only while the run is approved or locked
  (`private.my_payslip_ids()`). They also read their own attendance, leave and photo, never payslips, runs, inputs,
  contracts or structures. They write only by marking attendance and requesting overtime and leave. Managers and supervisors see no staff pay, only their own two amounts
  when their login is linked to their employee record: a login made on the employee page, or an office login the owner links
  in Settings > Team (`link_login`, undone with `unlink_login`).
- Their screens are `#/`, `#/my/salary`, `#/my/attendance` and `#/my/profile` (`#/my/payslips`, in older links, shows the
  salary page). Owners and payroll staff keep the office screens.

## Android app

- Capacitor 9 wraps the web build (`apps/web`, app id `com.pickurpixel.payroll`; the one native plugin is `@capacitor/push-notifications`). It needs
  Node 24. After a web build, run `npx cap sync android`.
- `apps/web/android` is generated. Hand edits are only in `app/build.gradle` (version, signing),
  `AndroidManifest.xml` (`allowBackup` off, so the session isn't backed up; camera and location permissions, never background
  location: Capacitor's web view asks for them when `getUserMedia` and `navigator.geolocation` are used, so no plugins for them; Firebase settings for reminders) and `MainActivity.java` (back button).
- `android.yml` builds the debug APK on every change and, when the four `ANDROID_*` secrets exist, a signed release
  bundle. Uploads to Google Play are by hand. Steps are in the README.

## Database rules (do not break these)

- Every schema change is a NEW file in `supabase/migrations/` named `<UTC timestamp>_<snake_name>.sql`.
  Never edit a migration that has been applied.
- Test site: `deploy-test.yml` publishes `apps/web` to GitHub Pages (https://gokulbharathi04.github.io/Payroll/)
  on every push to `dev`, against payroll-dev. It's for testing in batches, not the live payroll. The repository
  is public for this (Pages needs a paid plan for private repos): never commit secrets.
- No GitHub deploy workflow yet (it needs the Supabase access token and database password as repository
  secrets). Until then migrations are applied to the dev project with the Supabase MCP `apply_migration`, and
  the file is renamed to the version it recorded (`list_migrations`) so `supabase db push` lines up later.
- Every business table has `organisation_id` and RLS. Child tables reference parents through
  `(id, organisation_id)`. Roles are `owner`, `payroll`, `front_desk`, `manager`, `supervisor` and `device`, one
  `organisation_members` row per role, so a person can hold several. Payroll data is visible only to `owner` and
  `payroll` (`private.payroll_organisation_ids()`). Other roles see the organisation and outlets. The front desk also has chits and
  parcel bills. A manager sees staff at their own outlets without pay (`outlet_staff`), adds employees
  (`add_employee`), sees attendance, requests overtime and answers leave first, never payroll. Employees see no chits or bills beyond the chit amount in `my_salaries`. A supervisor
  sees and fixes attendance, requests overtime and answers leave first, only at the outlets in `member_outlets`.
  Members see only their own membership rows; owners see all of them, list them with `team_logins` and change
  them with `set_member_roles` (owner only). A staff login (linked to an employee) can only be `supervisor`,
  `manager` or `front_desk`, and can have every role taken off while keeping its employee login. A linked active employee
  (`employees.user_id`) reads only their own employee row, their organisation and its outlets, and their own salary amounts (see Employee access).
- Edge Functions are deployed with the Supabase MCP `deploy_edge_function`; secrets live in Supabase, never in
  the repo.
- Privileges are explicit: `anon` gets nothing; `authenticated` gets column-level grants. Runs, payslips,
  lines, contracts and versions are written only by functions (security definer, each checks
  `private.assert_payroll_access`).
- Amounts are `numeric(14,2)` in rupees; rates `numeric(18,6)`.

## Logins

- Office logins use an email, or `<login_code>-<name>` (`organisations.login_code`, unique). Employees use
  `<login_code>-<employee no>` (e.g. `aasife-e0007`) with a 6-digit PIN. Sign-in turns a plain username into
  `<username>@payroll.local`. The login code can't change or be cleared while any staff login uses it (trigger
  on `organisations`).
- Only `manage-users` makes `@payroll.local` logins: it sets `app_metadata.created_by = 'manage-users'`, and a
  deferred constraint trigger on `auth.users` refuses any other new `@payroll.local` row (deferred because GoTrue
  writes `app_metadata` just after the insert, in the same transaction). Staff logins (`@payroll.local` or
  linked to an employee) can't use `create_organisation`.
- Everyone chooses a new password or PIN at first sign-in and after a reset: `private.pending_password_changes`,
  read with `my_login_state()` and cleared by `mark_password_changed()`. This is enforced in the web app only;
  the database doesn't block other calls before the change.
- The `manage-users` Edge Function (`supabase/functions/manage-users/`) creates office and employee logins,
  resets passwords and PINs, and removes access. When a removed login has no access left anywhere, the account
  is deleted so its username or email can be used again; if the delete fails it is banned instead (and logged).
  It reads `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` from its environment and calls the service-role-only
  `admin_*` functions. A login used by more than one organisation can't be reset from one of them.
- Web: payroll screens show only for owner and payroll; the front desk also gets Chits and Parcel bills, managers get Attendance and Staff, supervisors get Attendance, other roles see Home, and employees also get My attendance, Salary and Profile. Owners
  manage the team in Settings > Team; owner and payroll create employee logins on the employee page (Portal
  login card). A Turnstile CAPTCHA shows when `VITE_TURNSTILE_SITE_KEY` is set (from the repository variable
  `TURNSTILE_SITE_KEY` in `deploy-test.yml`; the secret key lives only in Supabase).

## Tests

- pgTAP tests in `supabase/tests/database/*.test.sql`, run by `db-check.yml` with `supabase test db`.
  Add tests for every new rule, especially isolation between organisations.
- Web unit tests: `npm test` (vitest) in `apps/web`, run by `web-check.yml`.
- Edge Function tests: `deno test --config supabase/functions/manage-users/deno.json supabase/functions/manage-users/`
  and the same for `clean-up-photos` and `send-reminders` (that one with `--allow-env=ECE_KEYLOG`),
  run by `functions-check.yml`.

## Writing style for UI text

Sentence case, plain words, Indian number formatting (₹1,25,000) and dates as DD MMM YYYY.
