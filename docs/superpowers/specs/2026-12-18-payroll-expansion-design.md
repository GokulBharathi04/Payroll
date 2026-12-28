# Payroll expansion: attendance, team logins, chits, PF/ESI, bonus and more

Design, 18 Dec 2026. Status: draft for approval.

This document covers how the Payroll system works today, the eleven additions asked for, the approach chosen,
and the design of each part: data, database functions, screens, settings, packages and example scenarios.
It is written so the work can be planned from it without going back to the people who asked for it. Decisions
taken in conversation are marked **(decided)**; calls made by the designer are marked **(call)** and listed again
in section 15 so they can be checked.

---

## 1. Why, and who it is for

Payroll is Pick your Pixel's monthly payroll product for restaurants. Today, attendance reaches payroll as two
hand-collected numbers per person per month (unpaid days and OT hours). The restaurant wants payroll to run from
attendance that staff mark themselves, with proof they were at the outlet. They also want supervisors to manage
attendance and OT for their teams, and the front desk to run the staff chit. They want PF, ESI, chits and other
deductions handled per employee, and bonuses worked out by a formula the owner controls. Everything should live in one system
instead of a fingerprint machine and spreadsheets. PF, ESI and professional tax are handled outside the system for the first client; the system offers them
as options other clients can switch on.

People who use it:

| Who | What they do |
|---|---|
| Owner | Everything, including team logins, settings, PF/ESI registration, insurance, bonus rounds |
| Payroll staff | Employees, pay, salary structures, payroll runs, PF/ESI, bonus rounds |
| Front desk | Chit groups, chit collections and payouts, parcel bills. No salaries |
| Supervisor | Attendance and OT for the staff of their outlets: mark, correct, raise and approve OT, set shifts. No salaries |
| Employee | Marks attendance, sees own attendance, payslips, deductions, chits, insurance cover; raises OT requests |
| Outlet device | A shared phone or tablet at an outlet where staff mark attendance with employee number, PIN and photo |
| Outside chit member | No login. Name and phone are kept on their chit membership |

## 2. How it works today (current working conditions)

Stack: Supabase (Postgres 17, Auth, RLS, Storage) on project `payroll-dev` (ref `rfhiuyhnmtvovfpdgbjo`,
ap-south-1); web app in `apps/web` (React 19, TypeScript, Vite 7, Tailwind 4, hash routing). Test site on GitHub
Pages from the `dev` branch. The repository is public.

Database (5 migrations, all applied to payroll-dev with matching versions):

- **Organisations, members, outlets.** Roles `owner`, `payroll`, `manager` (unused). Payroll data is visible only
  to owner and payroll (`private.payroll_organisation_ids()`). There is no way to add a second member: only
  `create_organisation` inserts a member row.
- **Salary engine.** A salary structure has versions (draft → active → retired). A version is an ordered list of
  `salary_rules` with a category (BASIC, DA, ALW, GROSS, DED, NET, EMPLOYER), a sign and an amount type
  (`contract`, `fixed`, `percent`, `slab`, `input`, `per_unit`, `sum`), plus an optional condition
  (`base_at_most`, `base_above`). `private.calculate_payslip` runs rules in order and writes `payslip_lines` with
  base, rate and quantity.
- **Contracts.** `employee_contracts` + `contract_components`; a pay change is a new contract from a date.
- **Payroll runs.** draft → calculated → approved → locked, enforced by triggers. One run per month per outlet
  (or whole organisation). Attendance for a payslip is two rows in `payslip_worked_days`: `LOP` (days) and
  `OT_HOURS` (hours). Monthly amounts (incentive, tips, advance, meals) are `payslip_inputs`. Days before
  joining or after leaving start as LOP.
- **Uploads.** CSV import of attendance (`import_attendance`) and advances (`import_advances`) into a run.
- **Employee files.** Photo and ID card in the private `employee-files` bucket.
- **Scope rule.** PF and ESI are worked out elsewhere; every screen shows `PF_ESI_NOTE`. Professional tax comes
  from per-organisation slab tables.

Web app pages: Overview, Payroll runs, Run, Payslip (print/PDF), Uploads, Employees, Employee, Salary structures,
Structure editor, Settings (organisation, outlets, slab tables), sign-in.

Known gaps found while reviewing (not all in scope here; see section 16):

1. Professional tax slabs are monthly and ignore the state; Kerala and Tamil Nadu levy PT half-yearly.
2. A structure version's "in use from" date isn't used; runs always take the currently active version.
3. A mid-month pay change applies the newest contract to the whole month.
4. Daily-wage pay counts calendar days minus LOP, so days off must be entered as LOP.
5. No way to invite or create a second login.
6. The isolation tests use users with no organisation, not a second organisation with data.

## 3. What is being added

As asked, with where each is designed:

| # | Addition (as asked) | Section |
|---|---|---|
| 1 | Job roles for employees, job-description wise | 9.3 |
| 2 | Bonus with new logic and separate input parameters; a formula column | 9.10 |
| 3 | Attendance integrated with payroll | 9.7 |
| 4 | Supervisor logins that can add and modify attendance and OT requests for others | 9.2, 9.7 |
| 5 | A way to mark attendance other than fingerprint scanner or keycard | 9.7, 9.8 |
| 6 | Attendance portal for employees | 9.8 |
| 7 | Assign employees across locations: internal transfers and reassignments | 9.4 |
| 8 | ESI, PF, insurance (insurance is group insurance paid by owners, not a deduction) | 9.9, 9.11 |
| 9 | Rename "Staff meals" deduction to "Parcel bill deductions" | 9.1, 9.5 |
| 10 | "Mark your attendance" notification; location tracked when marking | 9.7, 9.8 |
| 11 | Chit module (columns: Sl.No, Name, Month, Chit month, Contact Number, …), multiple chits per employee, deductible from salary | 9.6 |
| 12 | PF, ESI, chit and other deductions selectable per employee | 9.5 |

## 4. Goals, non-goals, anti-goals

Goals:

- Payroll runs from daily attendance marked by staff, with location and photo as proof, and supervisors able to
  fix what's wrong before payroll.
- Every new role sees only what it needs: supervisors and front desk never see salaries; employees see only their
  own records.
- Chits replace the front desk spreadsheet: groups, members (employees and outsiders), monthly dues, draws, cash
  in hand, balances, follow-up list, salary deduction or desk payment.
- Every deduction can be switched on or off for the organisation and for each employee (decided). PF and ESI are
  options for other clients, worked out from dated rates and ceilings; they're off for the first client, whose
  consultant files them and who doesn't deduct them from staff (decided).
- Overtime can be paid in payroll or separately, by a setting (decided); the first client pays it separately.
- Deductions chosen per employee, kept within the legal monthly limit, with anything over it carried forward.
- Bonus worked out by an owner-written formula over named inputs.
- Every amount on a payslip can still be explained line by line, as today.

Non-goals (this round):

- Leave balances, accrual and leave applications. Supervisors can mark a day as paid or unpaid leave; that's all.
- Continuous location tracking through a shift. Location is taken when marking in and out.
- Automatic face recognition. Photos are proof for review.
- Fingerprint or keycard hardware, and importing from such devices (none is staying in use).
- Native iPhone app. iPhone users use the web app.
- Offline marking.
- Running the chit draw or auction. The app records who took the chit.
- TDS / income tax, gratuity, full and final settlement workflow.
- Fixing the professional tax half-yearly gap (separate piece of work, section 16).

Anti-goals (would be a failure even if it works):

- Attendance that can be marked for someone else without a trace of who did it and how.
- Any employee, supervisor or front desk user seeing another person's pay.
- PF/ESI amounts wrong because a rate or ceiling was fixed in code.
- Chit money that moves without a payment record and receipt.
- Deductions silently taking more than the legal share of a month's wages.
- Payroll changing after it's locked.

## 5. Constraints

Project rules (from `CLAUDE.md`, unchanged):

- Every schema change is a new file in `supabase/migrations/`; never edit an applied migration. Apply to
  payroll-dev with the Supabase MCP `apply_migration`, then rename the file to the recorded version.
- Every business table has `organisation_id` and RLS; children reference parents by `(id, organisation_id)`.
- `anon` gets nothing; `authenticated` gets column-level grants. Runs, payslips, lines, contracts, versions (and,
  new here, attendance marks, chit payments, statutory results) are written only by security-definer functions
  that check access.
- Amounts `numeric(14,2)` in rupees; rates `numeric(18,6)`.
- pgTAP tests for every new rule, especially isolation between organisations and roles.
- UI text: sentence case, plain words, Indian number formatting, dates DD MMM YYYY.

Law and statutory values (checked 18 Dec 2026; confirm with the client's PF/ESI consultant before go-live):

- The four labour codes are in force since 21 Nov 2025. One definition of "wages" applies to PF, ESI and bonus;
  if excluded allowances exceed 50% of total remuneration, the excess counts as wages.
- EPF wage ceiling ₹15,000 until 16 Sep 2026; ₹25,000 from 17 Sep 2026.
- ESI wage ceiling ₹21,000 (₹25,000 for persons with disabilities), re-notified under the Social Security Code
  from 21 Nov 2026.
- Code on Wages, section 18: total deductions in a wage period may not exceed 50% of wages; any excess is
  recovered in later periods.
- Chits run by management fall under the Chit Funds Act, 1982 (in force in Tamil Nadu and Kerala) and must be
  sanctioned and registered. Management is to confirm registration; the app records the registration number.
- Rates and ceilings therefore live in a dated parameter table (section 10.2), never in code.

Platform and privacy:

- The repository is public: no secrets in it. FCM service account, VAPID private key and cron secret go into
  Supabase Edge Function secrets / Vault.
- Location and photos are personal data: employees see a plain notice and accept it before first marking;
  acceptance time is stored. Photos are kept for a limited time (setting, default 90 days).
- Many staff have no email. Employee logins must not need email or SMS (SMS in India needs DLT registration and
  costs per message).
- pgcrypto and Vault are installed on payroll-dev; pg_cron and pg_net are available but not yet enabled.

## 6. Approaches

1. **One web app for everyone.** Office screens, employee portal and outlet-device mode in the existing React app,
   installable from the browser; reminders by web push. One codebase, no store; reminders on iPhone only after
   adding to home screen; no background location.
2. **Web app plus an Android app for staff.** Same screens; the employee portal and outlet-device mode are also
   packaged as an Android app (Capacitor) on the Play Store, with FCM push. More dependable reminders and camera/GPS
   handling on the cheap Android phones most staff use; a store listing and a release per update; iPhone users
   use the web app.
3. **Off-the-shelf attendance app plus import.** Dropped: two systems, two logins, per-employee fees, and no
   integrated portal.

**Chosen: 2 (decided).** The web app serves everyone (office, and staff on iPhone or desktop). The same React
code is wrapped with Capacitor for an Android app used by staff and outlet devices. There is one codebase; the
Android build adds native plugins for location, camera and push.

All money and attendance rules stay inside Postgres functions, as today. Edge Functions are used only for
things the database can't do: creating logins and sending push notifications.

## 7. Delivery order

Each phase gets its own implementation plan, migrations and tests, and is usable on its own.

| Phase | Contents | Needs |
|---|---|---|
| 1 | Rename to parcel bill deductions; team logins and roles (front desk, supervisor, device, employee logins) | — |
| 2 | Per-employee deductions, parcel bills, wage treatment of earnings and the 50% limit with carry-forward; Chit module | 1 |
| 3 | Job roles; assignments and transfers; payslip outlet and labour cost by outlet | 1 |
| 4 | Attendance: shifts, schedules, holidays, marking (web), outlet devices (web), location and photo checks, supervisor corrections, OT requests, roll-up into payroll; employee portal (web) | 1, 3 |
| 5 | Android app (Capacitor) for staff and outlet devices; reminders (FCM and web push, scheduled) | 4 |
| 6 | Bonus rounds; insurance; then PF and ESI as switchable options (parameters, contribution periods, consultant report) | 2 |

(call) Phase 6 can run alongside 4–5 if another developer is available; it only depends on phase 2.

## 8. Changes to the salary engine (shared by several modules)

New columns on `salary_rules`:

```
employee_switch     text      -- deduction code (PF, ESI, PT, CHIT, PARCEL, ADVANCE, …); null = applies to everyone
wage_treatment      text      -- 'wages' | 'excluded_allowance' | 'not_counted'; for earnings; see 9.9
deduction_priority  smallint  -- order in which deductions are cut back under the 50% limit; null = never cut (statutory)
statutory_code      text      -- for amount_type 'statutory': PF_EE, PF_ER_EPF, PF_ER_EPS, PF_EDLI, PF_ADMIN, ESI_EE, ESI_ER
```

New amount types: `statutory` (PF/ESI, section 9.9) and `chit` (this month's chit instalments, section 9.6).
`activate_structure_version` checks the new fields (a `statutory` rule needs a valid `statutory_code`; at most one
`chit` rule; `employee_switch` codes come from a fixed list).

New table for sub-lines, so one rule can show several items (one per chit, per parcel bill total, carried amounts):

```
payslip_line_items (payslip_id, organisation_id, rule_code, item_no, source, ref_id, label,
                    amount_due numeric(14,2), amount_taken numeric(14,2), amount_carried numeric(14,2))
  PK (payslip_id, rule_code, item_no); FK (payslip_id, organisation_id) → payslips; written only by calculate_payslip
```

`private.calculate_payslip` changes, in order of evaluation:

1. A rule with `employee_switch` set is skipped (amount 0, no line) unless the employee has that switch on for the
   payslip month (`employee_deductions`, 9.5).
2. `statutory` and `chit` rules are worked out as in 9.9 and 9.6.
3. Before the NET rule, the 50% limit is applied (9.5). Lines and line items show amounts taken and carried.
4. Statutory results are kept on the payslip for the consultant report (`payslip_statutory`, 9.9).

`payslip_worked_days` gets `source text not null default 'manual'` ('manual' | 'attendance' | 'import').
`payslip_inputs` gets `source text not null default 'manual'` ('manual' | 'import' | 'parcel_bills' | 'bonus' |
'carry_forward').

`payslips` gets `outlet_id uuid` (home outlet at month end, 9.4).

## 9. Design by module

### 9.1 Rename "Staff meals" to "Parcel bill deductions" (phase 1)

- New migration that replaces `public.load_sample_data` (create or replace) so the sample structure has rule
  `PARCEL`, name "Parcel bill deductions", `input` type, input code `PARCEL`, `employee_switch` = `PARCEL`; sample
  months use `PARCEL` instead of `MEALS`.
- README and the payroll test text updated.
- Existing organisations' structures are their data: the app lets them rename the rule in a new draft. Nothing is
  rewritten in active versions.
- In phase 2, parcel bills become individual bills summed per month (9.5).

### 9.2 Team logins and roles (phase 1)

Roles: `owner`, `payroll`, `front_desk`, `supervisor`, `device`. Employee access comes from the employee record
being linked to a login, not from a role. The unused `manager` role becomes `supervisor` (migration updates any
rows and the check constraint).

(call) A person can hold more than one role in an organisation (for example a supervisor who also runs the front
desk). `organisation_members` primary key becomes `(organisation_id, user_id, role)`.

Tables:

```
organisation_members  (organisation_id, user_id, role, created_at, created_by)   -- PK (organisation_id, user_id, role)
member_outlets        (organisation_id, user_id, outlet_id)                      -- scope for supervisor, front_desk, device
                                                                                  -- PK (organisation_id, user_id, outlet_id)
organisations         + login_code text unique  -- short code used in usernames, e.g. 'aasife'
employees             + user_id uuid unique null references auth.users
                      + portal_consent_at timestamptz   -- accepted the location/photo notice
employee_pins         (employee_id PK, organisation_id, pin_hash text, failed_attempts int, locked_until timestamptz,
                       set_at timestamptz, set_by uuid)   -- pgcrypto crypt(); outlet-device PIN only,
                                                          -- separate from the sign-in PIN
```

Logins:

- **Office users** (owner, payroll, front desk): an email address, or a username when they have no email.
- **Employees**: username `<login_code>-<employee_no>` (for example `aasife-e0007`) and a 6-digit sign-in PIN,
  which they must change at first sign-in and after any reset (flag in the auth user's app metadata). The sign-in
  page already turns a plain username into `<username>@payroll.local`; this extends that. (call) No SMS or email.
- (call) The outlet-device PIN is a **separate** secret from the sign-in PIN, so a supervisor who resets someone's
  device PIN can't sign in as them or see their payslips. Sign-in is protected by Supabase Auth's rate limits and,
  on the web sign-in page, a CAPTCHA (Supabase Auth's built-in Turnstile/hCaptcha support).
- **Supervisors** are usually employees: they sign in with their employee login and get the supervisor role added.
- **Outlet devices**: username `<login_code>-device-<n>` with a long generated password, scoped to one outlet.

Creating logins needs the service role, so it is an Edge Function, `manage-users` (Deno, supabase-js admin client),
callable by owner (all) and payroll (employee logins only):

| Action | Who | What it does |
|---|---|---|
| `create_office_login(email or username, role, outlet_ids)` | owner | Creates auth user, member rows, outlet scope; returns a temporary password to show once |
| `create_employee_login(employee_id)` | owner, payroll | Creates auth user for the employee, links `employees.user_id`, sets a temporary sign-in PIN (must change at first sign-in), returns it once |
| `reset_sign_in_pin(employee_id)` | owner, payroll | New temporary sign-in PIN, must be changed at next sign-in |
| `set_device_pin(employee_id)` | owner, payroll, supervisor (own outlets) | New outlet-device PIN, shown once; employees can also change it in the portal |
| `create_device_login(outlet_id, name)` | owner | Creates the device user, role `device`, scoped to the outlet |
| `set_roles(user_id, roles, outlet_ids)` / `remove_login(user_id)` | owner | Changes or removes access (removing bans the auth user) |

Access helpers (private schema, security definer, like today's):

```
private.payroll_organisation_ids()   -- owner, payroll (unchanged)
private.chit_organisation_ids()      -- owner, payroll, front_desk
private.supervised_outlet_ids()      -- owner/payroll: all outlets of their orgs; supervisor: member_outlets
private.device_outlet_ids()          -- device: its outlet
private.my_employee_ids()            -- employees linked to auth.uid()
private.my_organisation_ids()        -- extended: member orgs + orgs where I am a linked employee
```

RLS tightening: `organisation_members` select becomes owner-only plus each user's own rows (today every member can
list all members).

Screens: Settings → Team (list logins, roles, outlets; create, change, remove); Employee page → "Portal login"
(create login, show username, reset PIN).

### 9.3 Job roles (phase 3)

```
job_roles (id, organisation_id, title, department, description text, responsibilities text,
           default_structure_id uuid null, default_shift_id uuid null, is_active bool, created_at)
           unique (organisation_id, title), unique (id, organisation_id)
employees + job_role_id uuid null, FK (job_role_id, organisation_id) → job_roles
```

- `description` is the job description; `responsibilities` the duties, one per line.
- (call) `designation` and `department` stay on employees for display and are kept in step with the job role by a
  trigger, so the payslip, register and lists keep working.
- Migration creates job roles from existing distinct designation/department pairs and links employees.
- Defaults: picking a job role on a new employee pre-fills the salary structure and shift.
- Who: owner and payroll edit; supervisors and employees read (employees see their own description in the portal).
- Screens: Settings → Job roles (list, add, edit, deactivate); employee form uses a job role picker.

### 9.4 Assignments and transfers (phase 3)

```
employee_assignments (id, organisation_id, employee_id, outlet_id, kind ('home' | 'temporary'),
                      effective_from date, effective_to date null, reason text, created_by, created_at)
  FK (employee_id, organisation_id), FK (outlet_id, organisation_id)
```

- **Home** assignment: where the employee belongs. Home assignments for one employee never overlap and always
  cover joining to today. `employees.outlet_id` is the current home outlet, kept in step by the functions and a
  daily job for future-dated transfers.
- **Temporary** reassignment: works at another outlet for a date range; home outlet unchanged.
- Functions (owner, payroll):
  - `transfer_employee(employee_id, outlet_id, from_date, reason)`: closes the current home assignment the day
    before, opens the new one.
  - `reassign_employee(employee_id, outlet_id, from_date, to_date, reason)`: temporary assignment.
  - `end_assignment(assignment_id, on_date)`.
- Migration: one home assignment per existing employee from their joining date.
- Attendance: on a date, an employee may mark at their home outlet or any temporary outlet for that date (9.7).
- Payroll: `payslips.outlet_id` = home outlet on the last day of the month (or leaving date). Outlet payroll runs
  pick employees by it. `add_run_payslips` changes accordingly.
- Labour cost: view `labour_cost_by_outlet(month)` splits each payslip's employer cost across outlets by days
  present at each outlet (from attendance); without attendance data, all goes to the payslip outlet. This is the
  figure the future shared owner dashboard with Pick your inventory will use.
- Screens: Employee page → "Outlets" history with "Transfer" and "Reassign for some days".

### 9.5 Per-employee deductions, parcel bills, the 50% limit (phase 2)

**Which deductions the organisation uses (decided).** The owner switches each deduction on or off for the whole
organisation in Settings (`organisation_settings.deductions_enabled`): PF, ESI, PT, chit, parcel bills, advances
and any other input-based deduction. A deduction that's off doesn't run for anyone and its per-employee switch
isn't shown. The first client starts with chit, parcel bills and advances on; PF, ESI and professional tax off
(decided: PF and ESI are filed by a consultant and PT is paid separately).

**Switches per employee (decided).**

```
employee_deductions (organisation_id, employee_id, code, enabled bool, effective_from date, set_by, set_at, note)
  PK (employee_id, code, effective_from)
  code in ('PF', 'ESI', 'PT', 'CHIT', 'PARCEL', 'ADVANCE', or any input code used by a deduction rule)
```

- Payroll staff set them on the employee page ("Deductions" panel). Employees see them read-only in the portal.
- PF and ESI switches follow the rules in 9.9: the system proposes the setting from pay and flags anyone within
  the limits who is switched off; it doesn't block.
- A deduction rule with `employee_switch` applies only to employees with that switch on for the month (8).
- Migration: switch on every code used by existing structures, for the organisation and for every existing
  employee, so nothing changes for existing data.

**Parcel bills.**

```
parcel_bills (id, organisation_id, employee_id, bill_date date, bill_no text, amount numeric(14,2), note,
              entered_by, entered_at, payslip_id uuid null)   -- payslip_id set when deducted
```

- Front desk and payroll enter bills as they happen. (Later, the Pick your inventory POS could post staff parcel
  bills here.)
- When a run is created, refreshed or calculated, each payslip's `PARCEL` input = unpaid bills dated in the month
  plus any carried amount, `source = 'parcel_bills'`. One line item per bill.
- On lock, bills fully taken get `payslip_id`.

**The 50% limit (Code on Wages s.18).**

- Applied in `calculate_payslip` before NET: total of all DED lines ≤ 50% of the month's statutory wages (9.9).
  (call) The limit is measured against statutory wages, the code's definition, so `wage_treatment` and the
  statutory-wages calculation in 9.9 are built in this phase, not phase 6. The percentage comes from the parameter
  table (`DEDUCTION_CAP_PERCENT`).
- If over, deductions with the highest `deduction_priority` number are cut first. Statutory deductions
  (`deduction_priority` null) are never cut; if they alone exceed the limit, the run shows a warning.
- (call) Order of cutting, last cut first: parcel bills (30), advances (20), chits (10). So the order of taking
  is chits, advances, parcel bills, after any PF, ESI or PT an organisation has switched on.
- What's cut is carried forward:

```
deduction_carry_forwards (id, organisation_id, employee_id, code, amount numeric(14,2), from_payslip_id,
                          to_month date, settled_payslip_id uuid null)
```

  Advances and parcel bills carry as inputs next month (`source = 'carry_forward'`). A chit instalment that isn't
  taken simply stays due on the chit ledger (9.6). The payslip shows "₹X carried to next month".

### 9.6 Chit (phase 2)

How it works (decided, from the front desk's sheet): management runs chit groups, the front desk follows them up.
Members can be employees or outsiders. Every member pays the EMI every month for the whole term, before and after
taking their chit. Each month one chit is given out, or two when cash in hand allows. A commission comes out
of each month's collection. Employees choose each month whether the EMI comes off their salary or they pay at the
desk later. One person can hold several chits (several tickets, in one group or across groups).

Worked example (the sheet, reproduced exactly): value ₹2,50,000; EMI ₹7,500; 26 months; 34 tickets; commission
₹5,000 a month (34 × 7,500 = 2,55,000 collected; 2,50,000 after commission). Chit amount rises from ₹1,55,000
(month 1) to ₹2,50,000 (month 26). Cash in hand(n) = cash in hand(n−1) + 2,50,000 − chit amount(n) × chits
given(n). Two chits go out in months 2, 4, 6, 8, 10, 13, 16 and 23; 34 in all; ₹17,000 left after month 26.

Tables:

```
chit_groups   (id, organisation_id, name, registration_no text, chit_value numeric(14,2), emi numeric(14,2),
               months int, tickets int, commission_type ('amount' | 'percent'), commission_value numeric(14,2),
               comparison_rate numeric(9,4),   -- % per month for the comparison columns (the sheet uses 2)
               start_month date, status ('planned' | 'running' | 'closed'), notes, created_at)
chit_schedule (organisation_id, group_id, month_no int, chit_amount numeric(14,2))   -- PK (group_id, month_no)
chit_tickets  (id, organisation_id, group_id, ticket_no int, default_method ('salary' | 'desk'),
               status ('active' | 'closed'), closed_note)                    -- unique (group_id, ticket_no)
chit_ticket_holders (id, organisation_id, ticket_id, employee_id uuid null, name text, phone text,
               from_month_no int, to_month_no int null, note)
               -- who holds the ticket over time; employee_id null ⇒ name and phone required;
               -- outsiders always pay at the desk
chit_draws    (id, organisation_id, group_id, month_no, ticket_id, holder_id, chit_amount numeric(14,2),
               paid_on date, paid_how ('cash' | 'bank' | 'upi'), reference, recorded_by, recorded_at)
               unique (ticket_id)   -- each ticket takes the chit once
chit_dues     (id, organisation_id, ticket_id, month_no int, due_month date, amount numeric(14,2),
               method ('salary' | 'desk'), method_set_by uuid)   -- unique (ticket_id, month_no)
chit_payments (id, organisation_id, ticket_id, due_id, holder_id, paid_on date, amount numeric(14,2),
               method ('salary' | 'cash' | 'upi' | 'bank'), payslip_id uuid null, receipt_no text,
               received_by uuid, note, created_at)
```

(call) Dues, draws and payments belong to the ticket, not the person, so a ticket can change hands mid-term
(a new person takes over and pays the back EMIs) and a holder who stops paying still shows as owing on the ticket.

Functions (owner, payroll, front desk; front desk is scoped to the organisation):

| Function | What it does |
|---|---|
| `create_chit_group(...)`, `set_chit_schedule(group_id, rows jsonb)` | Group and month-by-month chit amounts; schedule can be pasted from the sheet |
| `add_chit_ticket(group_id, ticket_no, employee_id \| name+phone, default_method)` | Adds a ticket and its first holder |
| `start_chit_group(group_id)` | Checks the ticket count and that the schedule is complete; creates `chit_dues` for every ticket and month |
| `record_chit_draw(group_id, month_no, ticket_id, paid_on, paid_how, reference)` | Records which ticket took the chit; warns if cash in hand doesn't cover it |
| `record_chit_payment(due_id, amount, method, paid_on, note)` | Desk payment; generates receipt number (counter `chit_receipt`) |
| `set_chit_method(due_id, method)` | Salary or desk for one month's EMI. Month M+1's EMI comes from month M's salary, so the choice can be changed by the front desk, or by the employee in the portal, until month M's payroll is approved (call) |
| `transfer_chit_ticket(ticket_id, employee_id \| name+phone, from_month_no, note)` | A new person takes over the ticket; unpaid dues stay on the ticket for the new holder |
| `close_chit_ticket(ticket_id, note)` | Closes a ticket; anything unpaid stays outstanding on the follow-up list |
| `import_chit_sheet(group_id, rows jsonb)` | One-time import of the current spreadsheet: tickets, names, phones, chit month, payments so far |

Payroll link:

- **Timing (decided):** a month's EMI comes from the previous month's salary. December's salary, paid around
  10 January, carries January's EMI.
- Structure rule `CHIT` (amount type `chit`, category DED, `employee_switch` CHIT, priority 10). For payslip
  month M, it takes the month M+1 dues with method `salary` on tickets the employee currently holds, plus any
  earlier salary dues left unpaid. Each due is one line item, for example "Chit A · ticket 12 · month 7 of 26".
- On `lock_payroll_run`, each item taken becomes a `chit_payments` row (method `salary`, `payslip_id`), paying that
  due. Nothing is posted before lock; reopening an approved run changes nothing on the ledger.
- Desk payers' EMI for a month is overdue after `chit_desk_due_day` of that month (default the 10th, around
  payday (call)). The front desk records a month's draw once the previous month's payroll is locked, so salary
  EMIs are already counted in cash in hand; the "cash in hand doesn't cover it" warning uses what's actually in.
- An employee who leaves with dues: their tickets switch to `desk` and appear on the follow-up list.

Views (read by front desk and owner):

- `chit_follow_up(group_id, month)`: the front desk's sheet. S.No (ticket), Name, Month (instalment month), Chit
  month (month the ticket took the chit, if taken), Contact number, instalments paid so far, EMI due, paid,
  method, overdue amount. (call) "Month" is read as the instalment month; instalments paid so far is shown
  alongside in case it meant that.
- `chit_ticket_balances`: per ticket: current holder, amount received (if taken), total payable (months × EMI),
  paid to date, payments left, opening balance this month, paid this month, closing balance.
- `chit_group_months`: per group per month, planned (from the schedule, assuming full collection) and actual
  (from payments): collection, commission, chits given, payouts, cash in hand.
- `chit_comparison`: the sheet's comparison columns per month: Int = chit amount × rate; Total Int = Int × months
  left; Total = chit amount + Total Int; Difference = Total − months × EMI.

Employee portal shows each ticket's balance and this month's method (changeable until the payroll is approved).
Outsiders have no login; receipts print from the browser.

Access: front desk reads employee name, number, phone and outlet through a security-definer view
`people_directory`, never the `employees` table itself (it holds bank details and pay).

### 9.7 Attendance (phase 4)

**Schedules.**

```
shifts              (id, organisation_id, outlet_id null, name, start_time time, end_time time,
                     break_minutes int, grace_minutes int default 10, half_day_minutes int, is_active)
                     -- end before start = crosses midnight; work_date is the date the shift starts
employee_schedules  (id, organisation_id, employee_id, effective_from date, shift_id, usual_off_day smallint null)
                     -- 0 = Sunday … 6 = Saturday; usual_off_day is only a default for planning
                     -- unique (employee_id, effective_from)
off_days            (organisation_id, employee_id, off_date date, set_by uuid, set_at timestamptz, note)
                     PK (employee_id, off_date)    -- the planned weekly off for that week
holidays            (id, organisation_id, outlet_id null, holiday_date date, name)   -- null outlet = all
outlets             + latitude numeric(9,6), longitude numeric(9,6), radius_m int default 150
```

Supervisors set shifts, schedules, weekly offs and holidays for their outlets; owner and payroll for all.

**Weekly offs (decided):** each person gets one weekly off a week, and the day changes from week to week, mostly
Monday to Thursday.

- Supervisors plan it in a week view (`off_days`). A week with nothing planned uses `usual_off_day` if set;
  otherwise the first day of that week with no attendance counts as the weekly off (call). Weeks run Monday to
  Sunday (call).
- Any weekly off, leave or absence on a Friday, Saturday or Sunday is **highlighted**, not blocked (decided): on
  the supervisor's grid, the employee's calendar and the payroll run.
- (call) No "sandwich" rule: a weekly off stays paid whatever happens on the days either side.

**Marking.**

```
attendance_marks (id, organisation_id, employee_id, outlet_id, kind ('in' | 'out'),
                  marked_at timestamptz default now(),          -- server time, never the phone's
                  source ('app' | 'web' | 'device' | 'supervisor'), device_user_id uuid null,
                  latitude numeric(9,6), longitude numeric(9,6), accuracy_m numeric(7,1), distance_m numeric(9,1),
                  within_area bool, photo_path text, review_status ('ok' | 'needs_review' | 'approved' | 'rejected'),
                  review_reason text, reviewed_by, reviewed_at, recorded_by uuid, note, created_at)
```

Rows are written only by functions and never edited except the review fields.

| Function | Who | Rules |
|---|---|---|
| `mark_attendance(kind, lat, lon, accuracy_m, photo_path)` | employee (self) | Picks the nearest outlet the employee may work at today (home or temporary). Needs portal consent and, if `photo_required`, a photo. Within area and accuracy ≤ `review_accuracy_m` → `ok`; otherwise `needs_review`. A second "in" without an "out" is refused with a plain message. |
| `device_mark_attendance(employee_no, pin, kind, lat, lon, accuracy_m, photo_path)` | device | PIN checked against `employee_pins` (5 wrong tries → locked 15 minutes (call)). Employee must be allowed at the device's outlet that day, else `needs_review`. |
| `supervisor_mark_attendance(employee_id, kind, at, note)` | supervisor (own outlets), payroll | For people who can't mark; `source = 'supervisor'`, `ok`; note required. |
| `review_mark(mark_id, approve, reason)` | supervisor (own outlets), payroll | Approves or rejects a `needs_review` mark. Nobody reviews their own marks. |

Location: `private.distance_m(lat1, lon1, lat2, lon2)` (haversine in SQL; no PostGIS needed).
`within_area` = distance − min(accuracy, 100) ≤ radius. (call) Marks outside the area or with weak GPS count only
once a supervisor approves them.

Photos: private bucket `attendance-photos`, path `<organisation_id>/<employee_id>/<yyyy-mm>/<uuid>.jpg`, live
camera only (no gallery), resized in the app to about 640 px / ~100 KB. Storage RLS like `employee-files`:
employees write only under their own folder, devices under their outlet's employees, supervisors read their
outlets', payroll reads all. A daily job deletes photos older than `photo_retention_days` (default 90 (call)).

**Days.**

```
attendance_days (organisation_id, employee_id, work_date date, outlet_id, shift_id,
                 status ('present' | 'half_day' | 'absent' | 'weekly_off' | 'holiday' | 'paid_leave' |
                         'unpaid_leave' | 'not_employed'),
                 first_in timestamptz, last_out timestamptz, worked_minutes int, late_minutes int,
                 extra_minutes int, ot_minutes int,          -- ot_minutes = approved OT only
                 pending_reviews int,                         -- marks still needing review
                 is_override bool, override_reason text, overridden_by uuid, computed_at)
                 PK (employee_id, work_date)
attendance_day_changes (id, organisation_id, employee_id, work_date, before jsonb, after jsonb,
                        changed_by uuid, changed_at, reason)
```

- `private.compute_attendance_day(employee_id, date)` builds the day from marks (ok or approved only), schedule,
  holidays and joining/leaving dates. It runs after every mark, review, schedule change and OT decision, and
  nightly for the previous day, so a no-show becomes `absent`.
- Worked minutes < `half_day_minutes` → `half_day`; no marks on a working day (not the week's off, not a
  holiday) → `absent`. A day worked on the weekly off or a holiday is `present` with `on_off_day = true`.
  `attendance_days` gets `on_off_day bool`; the Friday-to-Sunday highlight is computed in the views.
- `correct_attendance_day(employee_id, date, status, first_in, last_out, reason)` (supervisor for own outlets,
  payroll): sets an override; every change is logged in `attendance_day_changes`. Marks paid or unpaid leave too.

**OT requests.**

```
ot_requests (id, organisation_id, employee_id, work_date, minutes int, reason, status ('requested' | 'approved' |
             'rejected' | 'cancelled'), requested_by, requested_at, decided_by, decided_at, decided_minutes int,
             decision_note)
```

- Employees request for themselves; supervisors request for staff of their outlets (decided). Owner and payroll
  can do both.
- `decide_ot(request_id, approve, minutes, note)`: supervisor of that outlet, payroll or owner. (call) Nobody
  decides a request they raised or one for themselves. Only approved minutes count as OT (call).

**Into payroll.**

- (call) Attendance and payroll periods stay calendar months, as today.
- Organisation setting `attendance_source`: `manual` (as today: typed or uploaded) or `attendance`.
- `private.attendance_month(employee_id, month)` returns LOP days, OT hours, days present and days by outlet:
  - Monthly pay: LOP = absent + unpaid leave + ½ × half days + days not employed. Weekly offs, holidays and paid
    leave are paid.
  - Daily pay (call): paid days = present + ½ × half days (+ holidays if `daily_paid_holidays`); LOP = days in
    month − paid days. Weekly offs are unpaid. This removes today's "days off must be typed as LOP" workaround.
  - OT hours = approved OT minutes ÷ 60.
- **Overtime pay (decided):** setting `ot_in_payroll`. Off (the first client): approved OT is not written to
  payslips; it appears in a monthly **Overtime report** per person (approved hours, days worked on a weekly off
  or holiday, and an amount if the structure has an OT rate) with CSV export, for paying separately. On: OT hours
  go into the payslip as today.
- (call) A day worked on a weekly off or holiday is listed in the Overtime report as an extra day; it isn't paid
  in the salary.
- When `attendance_source = 'attendance'`, `create_payroll_run`, `refresh_payroll_run` and a new
  `pull_attendance(run_id)` write `payslip_worked_days` with `source = 'attendance'`. Payroll can still change a
  payslip by hand; that row becomes `source = 'manual'` with the existing edit screen.
- (call) A run can be calculated with items pending (marks to review, OT requests), and shows them. It can't be
  approved until they're cleared; payroll can clear them directly.
- Freezing: once a run is approved, attendance days, marks and OT requests for its employees in that month can't
  change ("Reopen the payroll first"). Once locked, never ("Correct it in next month's payroll as arrears").
  Enforced by triggers, as with payslip inputs today.

Supervisor screens (web and Android): Today (who's in, late, missing, needs review), Attendance (month grid
per employee with corrections and Friday-to-Sunday highlights), OT requests (raise, approve), Schedules (shifts,
a week view to plan each person's weekly off, holidays), Staff
PINs (reset).

### 9.8 Employee portal, Android app, reminders (portal web in phase 4; Android and reminders in phase 5)

**Portal screens** (same React app; shown when the login is linked to an employee):

- Mark attendance: big In/Out button, outlet name and distance, live camera, result ("Marked in at 9:02 am, Main
  restaurant" or "Outside the outlet area, sent to your supervisor").
- My attendance: month calendar with status, times, late minutes and OT per day.
- OT requests: raise one, see status.
- Payslips: own payslips from approved and locked runs only.
- Deductions: own switches, read-only.
- Chits: each ticket's balance, payments left, this month's method (changeable until payroll approval).
- Insurance: own cover.
- Profile: photo, phone, job role and description; "request a change" note to payroll.
- First visit: notice about location and photo use; accept to continue (`portal_consent_at`).

RLS for employees: own rows only (`private.my_employee_ids()`) on employees, payslips (approved/locked runs),
payslip_lines, payslip_line_items, payslip_worked_days, attendance_days, attendance_marks, ot_requests,
employee_deductions, chit tickets they hold (with dues, draws and payments), insurance_covers. Employees never get insert/update grants on
these; all writes go through functions.

**Outlet device mode**: a device login opens straight to a keypad (employee number → PIN → camera → In/Out). The
screen times out back to the keypad after each mark. On Android it runs in the Capacitor app with screen pinning.

**Android app (decided).** Capacitor wraps the `apps/web` build; same hash routes, same Supabase session.
Native plugins: geolocation, camera, push notifications. App id `com.pickurpixel.payroll` (call). Distributed
through the Play Store, internal testing track first (call). iPhone and desktop users use the web app, installable
with a web app manifest and service worker.

**Reminders.**

```
notification_targets (id, organisation_id, user_id, platform ('android' | 'web'), fcm_token text,
                      web_push jsonb, created_at, last_seen_at)
notification_log     (id, organisation_id, user_id, kind, ref_date date, sent_at, status)
                      unique (user_id, kind, ref_date)   -- never the same reminder twice
```

- pg_cron runs every 5 minutes and calls Edge Function `send-reminders` through pg_net, with a shared secret kept
  in Vault.
- Kinds: `mark_in` (10 minutes before shift start, if not marked in), `mark_in_late` (15 minutes after start, also
  to the supervisor), `mark_out` (30 minutes after shift end, if not marked out), `ot_decided`, `chit_due` (to
  employees paying at the desk who have an unpaid due), `insurance_renewal` (owner, 30 days before). Timings are settings
  (call: the defaults above).
- Android: FCM HTTP v1 with a service account (secret). Web: Web Push with VAPID keys (secret). Tapping a
  reminder opens the marking screen.
- Location is taken when marking, as the reminder's purpose; nothing runs in the background (decided).

### 9.9 PF and ESI (phase 6)

Dropped on 28 Dec 2026 (Pixie): PF and ESI are not built. The rest of this section is kept as a record only.

Decided: the first client's PF and ESI are filed by a separate consultant and are not deducted from staff, so
PF and ESI stay **switched off** for them. They're built as options other clients can switch on (organisation
setting `deductions_enabled`, 9.5), last within phase 6. `PF_ESI_NOTE` stays for organisations with them off;
`CLAUDE.md` scope section is updated to say PF/ESI are optional.

```
organisations + pf_registered bool, pf_establishment_code text, esi_registered bool, esi_employer_code text
employees     + date_of_birth date, pf_on_actual_wages bool default false, pf_member_since date,
                eps_member bool default true,                               -- false for those not in the pension scheme
                esi_member_since date, has_disability bool default false   -- ESI ceiling differs
esi_periods   (organisation_id, employee_id, period_start date, covered bool, decided_on_wages numeric(14,2))
              PK (employee_id, period_start)   -- Apr–Sep and Oct–Mar
payslip_statutory (payslip_id, organisation_id, statutory_wages, pf_wages, eps_wages, edli_wages, pf_ee, pf_er_epf,
                   eps, edli, pf_admin, esi_wages, esi_ee, esi_er, ncp_days)   -- for the consultant report and labour cost
```

**Statutory wages** (the codes' definition): each earning rule has `wage_treatment`:

- `wages`: counts as wages (defaults: BASIC, DA, arrears of these).
- `excluded_allowance`: excluded but counted in the 50% test (defaults: HRA, other allowances, overtime,
  incentive, tips).
- `not_counted`: outside both (defaults: bonus).

statutory wages = wages + max(0, excluded − 50% × (wages + excluded)), from the month's earned amounts. The
defaults must be confirmed with the client's PF/ESI consultant; they are data, editable in a structure draft.

**PF** (`statutory` rules PF_EE in DED; PF_ER_EPF, PF_ER_EPS, PF_EDLI, PF_ADMIN in EMPLOYER):

- Applies when the employee's PF switch is on for the month and the organisation is PF-registered.
- PF wages = statutory wages; capped at `PF_WAGE_CEILING` unless `pf_on_actual_wages`.
- Employee = 12% of PF wages. EPS = 8.33% of min(PF wages, ceiling), zero from age 58 (needs date of birth) and
  for anyone who isn't an EPS member (`eps_member`).
  Employer EPF = 12% of PF wages − EPS. EDLI and admin charges per parameters.
- Parameter values are those in force on the last day of the wage month (call).
- System proposal: switch on for anyone whose statutory wages are within the ceiling; warning on the run page
  for anyone within it who is switched off.

**ESI** (`statutory` rules ESI_EE in DED; ESI_ER in EMPLOYER):

- Coverage is decided at the start of each contribution period (or on joining) from wages excluding overtime
  against `ESI_WAGE_CEILING` (or the disability ceiling), and holds for the whole period (`esi_periods`).
- Contributions on the month's ESI wages: employee `ESI_EE_RATE`, employer `ESI_ER_RATE`, rounded up to the next
  rupee. Employees below `ESI_EE_EXEMPT_DAILY_WAGE` average daily wage pay no employee share.
- Inclusion of overtime in contribution wages, and the exemption threshold, to be confirmed with the consultant.

**Consultant report** (run page, approved or locked runs) (call): a CSV per month with UAN, ESI number, name,
days paid, LOP days, gross, statutory wages, PF wages, ESI wages, and the worked-out contributions when PF/ESI are
switched on. EPFO and ESIC portal upload files are not built until a client files directly from the system.

### 9.10 Bonus (phase 6)

Decided: bonus has its own inputs and a formula column the owner writes; it's paid through payroll.

```
bonus_rounds     (id, organisation_id, name, period_from date, period_to date, formula_text text,
                  formula_tree jsonb, pay_month date, status ('draft' | 'calculated' | 'approved' | 'paid'),
                  created_by, approved_by, approved_at)
bonus_parameters (id, organisation_id, round_id, code text, label, kind ('auto' | 'typed'),
                  auto_source text null, default_value numeric(14,4))
                  -- auto_source: DAYS_PRESENT, PAID_DAYS, WAGES_EARNED (statutory wages), GROSS_EARNED,
                  --              BASIC_DA_EARNED, MONTHS_OF_SERVICE, MONTHS_IN_PERIOD
bonus_entries    (organisation_id, round_id, employee_id, inputs jsonb, amount numeric(14,2),
                  override_amount numeric(14,2) null, override_note, included bool,
                  paid_via ('payroll' | 'separate'), paid_on date null)
                  PK (round_id, employee_id)
```

- Formula language: numbers, parameter codes, `+ − × ÷ %`, brackets, `min`, `max`, `round(x)` / `round(x, n)`,
  `if(condition, a, b)`, comparisons, `and`, `or`. Example: `round(min(WAGES_EARNED, CAP) * RATE%)`.
- The browser parses the formula with `jsep` into an expression tree; `save_bonus_formula(round_id, tree)` checks
  the tree (allowed node types and parameter codes only) and stores it. The database renders the canonical text
  from the tree. `private.eval_formula(tree, inputs)` evaluates it. Nothing is ever executed as code (call).
- `calculate_bonus_round(round_id)` fills auto inputs from approved and locked payslips and attendance in the
  period (call), evaluates the formula per employee, rounds to the rupee.
- Grid screen: one row per employee, a column per input (typed ones editable), the formula column, override with
  note, include/exclude.
- `approve_bonus_round` → amounts become input `BONUS` (`source = 'bonus'`) on the pay month's payslips when that
  run is created or refreshed. Structures need a `BONUS` input rule (ALW, `wage_treatment` not_counted); the
  sample structure gets one, and the run warns if a bonus has no rule to land on.
- (call) People who left during the period have no payslip in the pay month. Their entries are `paid_via =
  'separate'`: the round produces its own bank transfer file and a printable bonus slip for them, and records the
  date paid.
- Templates offered when creating a round (owner edits the numbers): statutory bonus (wage cap and percentage
  left blank for the owner to fill from current rules), fixed festival amount, attendance-based.

### 9.11 Insurance (phase 6)

Decided: group insurance paid by the owners; not a deduction.

```
insurance_policies (id, organisation_id, insurer, policy_no, kind ('group_health' | 'group_accident' | 'other'),
                    sum_insured numeric(14,2), premium numeric(14,2), period_from date, period_to date,
                    document_path text, notes)
insurance_covers   (organisation_id, policy_id, employee_id, covered_from date, covered_to date null,
                    sum_insured numeric(14,2) null, member_id_no text, nominee_name, nominee_relation,
                    premium_share numeric(14,2) null)
                    PK (policy_id, employee_id, covered_from)
```

- Owner and payroll manage; employees see their own cover; the owner gets a renewal reminder.
- (call) The premium appears only in labour cost by outlet (spread monthly over covered employees, or by
  `premium_share`), never on payslips.
- New joiners show a "not covered yet" flag on the insurance screen.

### 9.12 Reports

- `labour_cost_by_outlet(month)`: gross, employer PF/ESI, insurance share, by outlet.
- Attendance summary by outlet and month (present, absent, late, OT hours).
- Chit reports (9.6 views) with CSV export.
- Salary register and bank file unchanged, plus PF/ESI columns.

## 10. Settings and parameters

### 10.1 Organisation settings

```
organisation_settings (organisation_id PK,
  attendance_source text default 'manual',      -- 'manual' | 'attendance'
  photo_required bool default true,
  photo_retention_days int default 90,
  review_accuracy_m int default 100,            -- GPS accuracy worse than this → needs review
  default_radius_m int default 150,
  daily_paid_holidays bool default false,
  pending_blocks_approval bool default true,
  remind_before_start_min int default 10,
  remind_after_start_min int default 15,
  remind_after_end_min int default 30,
  ot_in_payroll bool default false,             -- false: overtime paid separately (Overtime report)
  deductions_enabled text[] default '{CHIT,PARCEL,ADVANCE}',   -- PF, ESI, PT off unless switched on
  chit_desk_due_day int default 10)
```

Owner edits these in Settings. `organisations` also gains `login_code`, `pf_registered`, `pf_establishment_code`,
`esi_registered`, `esi_employer_code`.

### 10.2 Statutory parameters (shared reference data, like `salary_rule_categories`)

```
statutory_parameters (code text, effective_from date, value numeric(18,6), note text)  PK (code, effective_from)
```

Readable by all signed-in users; changed only by migrations. Seed values (to confirm before go-live):

| Code | Value | From |
|---|---|---|
| PF_WAGE_CEILING | 15000 | 2014-09-01 |
| PF_WAGE_CEILING | 25000 | 2026-09-17 |
| PF_EE_RATE / PF_ER_RATE | 12 | — |
| EPS_RATE | 8.33 | — |
| EPS_MAX_AGE | 58 | — |
| PF_EDLI_RATE / PF_ADMIN_RATE | 0.5 / 0.5 | — |
| ESI_WAGE_CEILING | 21000 | 2017-01-01 |
| ESI_WAGE_CEILING_DISABLED | 25000 | 2017-01-01 |
| ESI_EE_RATE / ESI_ER_RATE | 0.75 / 3.25 | 2019-07-01 |
| ESI_EE_EXEMPT_DAILY_WAGE | 176 | to confirm |
| DEDUCTION_CAP_PERCENT | 50 | 2025-11-21 |

## 11. Who can do what

| | Owner | Payroll | Front desk | Supervisor | Employee | Device |
|---|---|---|---|---|---|---|
| Team logins, settings | ✓ | employee logins | | reset device PINs (own outlets) | | |
| Employees, pay, structures, runs | ✓ | ✓ | | | own payslips (read) | |
| Job roles | ✓ | ✓ | | read | own (read) | |
| Transfers, reassignments | ✓ | ✓ | | read (own outlets) | own (read) | |
| Shifts, schedules, holidays | ✓ | ✓ | | own outlets | own (read) | |
| Mark attendance | | | | for staff of own outlets | self | staff of its outlet |
| Review marks, correct days | ✓ | ✓ | | own outlets | | |
| OT requests | ✓ | ✓ | | raise and decide (own outlets) | raise for self | |
| Per-employee deductions | ✓ | ✓ | | | own (read) | |
| Parcel bills | ✓ | ✓ | ✓ | | own (read) | |
| Chits | ✓ | ✓ | ✓ | | own tickets, monthly method | |
| PF/ESI, consultant report | ✓ | ✓ | | | own lines (read) | |
| Bonus rounds | ✓ | ✓ | | | own amount on payslip | |
| Insurance | ✓ | ✓ | | | own cover (read) | |

## 12. Packages and services

| Package / service | Where | Used for |
|---|---|---|
| react, react-dom, @supabase/supabase-js, vite, tailwindcss, typescript | web (existing) | As today |
| @capacitor/core, @capacitor/cli, @capacitor/android | web → Android | Packages the web build as the Android app |
| @capacitor/geolocation | Android | Location when marking (web build uses `navigator.geolocation`) |
| @capacitor/camera, or `getUserMedia` in both | Android / web | Live selfie; gallery not allowed (builder picks; live capture is the requirement) |
| @capacitor/push-notifications + Firebase Cloud Messaging | Android | Reminder notifications; FCM token stored in `notification_targets` |
| vite-plugin-pwa | web | Web app manifest and service worker: install on phone/desktop, receive web push |
| jsep | web | Parses bonus formulas into an expression tree (evaluation happens in the database) |
| vitest | web (dev) | Tests for formula parsing, distance and display helpers |
| Edge Function `manage-users` (Deno, `npm:@supabase/supabase-js` admin) | Supabase | Creating logins, PINs, devices |
| Edge Function `send-reminders` (Deno, `npm:web-push`, `npm:google-auth-library` for FCM v1) | Supabase | Sending reminders |
| pg_cron, pg_net (enable) | Postgres | Reminder schedule, nightly attendance close, photo clean-up, future-dated transfers |
| pgcrypto (installed) | Postgres | PIN hashes |
| Vault (installed), Edge Function secrets | Supabase | Cron secret, FCM service account, VAPID private key |
| pgTAP | Postgres (tests) | Database tests in CI |

## 13. Example scenarios

1. **Cook marks in on her phone.** Deepa opens the Android app at 8:52 am at the beach outlet. A reminder came at
   8:50. She taps "Mark in" and the camera takes a selfie. She's 40 m from the outlet with 15 m accuracy:
   the mark is `ok` and her day shows present from 8:52.
2. **Dishwasher without a smartphone.** Manoj types E0006 and his PIN on the outlet tablet, which takes his photo
   and marks him in. A wrong PIN five times locks his PIN for 15 minutes.
3. **Forgot to mark.** Arun hasn't marked in 15 minutes after his shift started. He and his supervisor get a
   reminder. The supervisor marks him in from 10:05 with the note "phone not charged".
4. **Marked from home.** An employee marks "in" 2.3 km away. The mark is saved as `needs_review` and doesn't count.
   The supervisor rejects it and the day stays absent.
5. **Overtime.** Rajesh stays 1 hour 20 minutes past his shift. He requests 80 minutes of OT; his supervisor
   approves 60. The hour appears in December's Overtime report for separate payment. (With `ot_in_payroll` on,
   it would be paid in the payslip at the OT rule's rate.)
6. **Lent for a weekend.** Vinod is reassigned to the beach outlet for Saturday and Sunday. He can mark there on
   those days. His payslip stays under Main restaurant, and labour cost puts 2 days at the beach outlet.
7. **Transferred mid-month.** Suresh moves to the beach outlet from the 16th. His home outlet changes on the
   16th; the month's payslip belongs to the beach outlet; labour cost splits by days present.
8. **Supervisor's view.** The beach outlet supervisor sees only beach staff attendance and OT, and no salary
   anywhere.
9. **Chit month.** January for Group A: 34 dues of ₹7,500. Twenty employees' January EMIs came off December's
   salary when December's payroll was locked on 8 January. The other fourteen pay at the desk by the 10th. On
   12 January, cash in hand covers two chits, so two draws are recorded. The follow-up list shows three overdue.
10. **Two chits, tight month.** Fathima has two tickets and took leave without pay.
    The first chit's EMI fits under the 50% limit and the second doesn't, so it stays due. Her payslip shows it
    carried and the follow-up list shows it overdue.
11. **Payroll locked.** Locking December's payroll posts January's salary-deducted EMIs to the chit ledger;
    balances and "payments left" move.
12. **Leaving with chit dues.** An employee leaves. Their tickets switch to desk payment and appear on the
    follow-up list with the outstanding balance.
13. **Parcel bills.** The front desk enters three parcel bills for Arun in December (₹380, ₹420, ₹340). December's
    payslip deducts ₹1,140 as "Parcel bill deductions" with one line per bill.
14. **PF and ESI (a client with them switched on).** Rajesh's statutory wages are ₹22,000: PF on ₹22,000 (within the ₹25,000 ceiling); ESI
    stays as decided at the start of the period. Anitha earns ₹32,000 and has PF on actual wages: PF on
    ₹32,000, with EPS on ₹25,000.
15. **Festival bonus.** The owner creates "Onam 2027", inputs DAYS_PRESENT (auto) and RATING (typed), formula
    `round(DAYS_PRESENT / 300 * 5000 * RATING)`, calculates, overrides one amount with a note and approves. The
    amounts appear in the August payroll as "Bonus".
16. **Insurance renewal.** The owner gets a reminder 30 days before the group policy ends; two new joiners show
    "not covered yet".
17. **Ticket taken over.** An outsider holding ticket 9 drops out in month 5 before taking the chit. From month 6
    a new person holds ticket 9, pays the back EMIs at the desk, and the ticket's history shows both holders.

## 14. Testing

pgTAP, per phase, each file with two organisations that both hold data:

- Roles: supervisor sees only own outlets' attendance and no payroll tables; front desk sees chits and the people
  directory, no salaries; employee sees only own rows; device can only mark at its outlet.
- Attendance: distance function; within/outside area; PIN lockout; day computation for monthly and daily pay,
  half day, night shift, weekly off, holiday; overrides logged; freeze after approval and lock.
- OT: nobody decides their own; only approved minutes count.
- Deductions: switches; 50% limit and order; carry-forward of advances and parcel bills; chit left due.
- Chit: the sheet reproduced exactly (34 tickets, ₹7,500, ₹5,000 commission, schedule → two-chit months 2, 4, 6,
  8, 10, 13, 16, 23 and ₹17,000 in hand after month 26; comparison row 1 = 3,100 / 77,500 / 2,32,500 / 37,500);
  posting on lock; nothing posted on approve.
- PF/ESI: ceiling dates (₹15,000 before 17 Sep 2026, ₹25,000 after); EPS at 58; actual-wages option; ESI period
  holding; rounding up; 50% wages test.
- Bonus: formula checks reject unknown nodes and codes; evaluation; overrides; flow into payroll.
- Transfers: non-overlapping home assignments; payslip outlet; labour cost split.

Web: `npm run build` (type check) in CI as today, plus vitest. Android: build the APK in CI (phase 5) without
signing secrets in the repo.

## 15. Calls made in this design (please check)

1. Phase order in section 7; phase 6 may run alongside 4–5.
2. Employee logins are `<restaurant code>-<employee no>` with a 6-digit sign-in PIN, changed by the employee at
   first sign-in and after any reset; no SMS or email. The outlet-device PIN is a separate secret; supervisors can
   reset only device PINs.
3. One person can hold several roles; supervisors use their own employee login with the supervisor role added;
   the unused "manager" role becomes "supervisor".
4. Marks outside the outlet area or with weak GPS count only when a supervisor approves them.
5. Selfie required (setting), live camera only, kept 90 days, no face matching.
6. Mark time is the server's time; no offline marking.
7. Only approved OT counts; nobody approves their own request or a request they raised.
8. Daily-wage staff are paid for days present; weekly offs unpaid; holidays paid only if the setting is on.
9. Payroll can't be approved while marks or OT requests for the month are pending.
10. Attendance freezes when the month's payroll is approved (reopen to change) and for good when locked.
11. A payslip belongs to the home outlet at month end; labour cost is split by days present per outlet.
12. Order under the 50% limit: chits, then advances, then parcel bills (after PF, ESI and PT where an
    organisation has them on).
13. The 50% limit is measured against statutory wages.
14. Chit: the app records draws, doesn't run them; dues for the whole term are created when a group starts;
    the salary/desk choice for next month's EMI can change until this month's payroll is approved; salary
    payments count on lock; desk EMIs are overdue after the 10th.
15. PF/ESI rates and ceilings come from the parameter table, using the values in force on the last day of the
    month; the wage-treatment defaults need the consultant's confirmation.
16. Bonus is paid through payroll as an earning; auto inputs use approved and locked payrolls only.
17. Insurance premium appears in labour cost only, never on payslips.
18. Parcel bills are entered one by one and summed per month.
19. Android app id `com.pickurpixel.payroll`; Play Store internal testing first; iPhone users use the web app.
20. Reminder timings: 10 minutes before start, 15 minutes after start, 30 minutes after end.
21. Job role keeps `designation` and `department` in step, so existing screens keep working.
22. Attendance and payroll periods stay calendar months.
23. Wage treatment of earnings (statutory wages) is built in phase 2, because the 50% limit needs it.
24. Chit dues, draws and payments belong to the ticket, so tickets can change hands; the follow-up list shows
    instalments paid so far next to "Month".
25. Bonus for people who left before the pay month is paid from the bonus round with its own bank file.
26. EPS applies only to EPS members under 58 (`eps_member` on the employee).
27. Weeks run Monday to Sunday; a week with no planned off uses the usual off day, or else the first day without
    attendance; no sandwich rule.
28. With overtime paid separately, a day worked on a weekly off or holiday goes in the Overtime report as an
    extra day, not in salary.
29. PF/ESI: a monthly CSV for the consultant instead of EPFO/ESIC portal files; PF/ESI built last in phase 6.

## 16. Left to the builder

- Screen layouts and component structure, following the existing UI kit (`components/ui.tsx`) and writing style.
- Index choices, exact function signatures, error wording (plain, as today).
- Night-shift matching window for marks.
- Photo compression settings; Android minimum version; whether Android uses the Capacitor camera plugin or
  `getUserMedia` (live capture is the requirement).
- Column order of the consultant report, after checking with the consultant.
- Cron frequency beyond the 5-minute reminder job.
- How the one-time chit sheet import maps columns, after seeing the full spreadsheet.

## 17. Open, not decided here

- Professional tax for Kerala and Tamil Nadu is half-yearly; today's slabs are monthly and ignore state. Not
  needed for the first client (PT paid separately); a separate piece of work for future clients who switch PT on.
- Chit registration under the Chit Funds Act: management to confirm and record the registration number per group.
- Wage-treatment defaults: to confirm with the client's consultant before phase 2 goes live (they set the 50%
  limit). ESI exemption threshold and overtime in ESI wages: before phase 6 goes live.
- App language: English only for now; Malayalam or Tamil screens for staff would be a later addition.
- Leave management (balances, applications) is not included.
