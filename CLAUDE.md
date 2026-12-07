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
  Rules may only use rules worked out before them; `activate_structure_version` enforces it.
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

## Employee files and uploads

- Photo and ID card files are in the private storage bucket `employee-files` at
  `<organisation_id>/<employee_id>/<kind>-<time>.<ext>` (5 MB, JPG/PNG/WebP, PDF for ID cards). Storage RLS keys
  on the first folder via `private.payroll_organisation_ids()`; the app shows them through signed URLs.
- The Uploads page (`#/uploads`) takes CSV files for one payroll run: attendance (`employee_no, lop_days, ot_hours`)
  through `import_attendance`, advance recovery (`employee_no, amount, note` → input code `ADVANCE`) through
  `import_advances`. Each import saves every row or none; employees not in the file are left unchanged.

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
  `(id, organisation_id)`. Payroll data is visible only to the `owner` and `payroll` roles
  (`private.payroll_organisation_ids()`); `manager` sees the organisation and outlets only.
- Privileges are explicit: `anon` gets nothing; `authenticated` gets column-level grants. Runs, payslips,
  lines, contracts and versions are written only by functions (security definer, each checks
  `private.assert_payroll_access`).
- Amounts are `numeric(14,2)` in rupees; rates `numeric(18,6)`.

## Tests

- pgTAP tests in `supabase/tests/database/*.test.sql`, run by `db-check.yml` with `supabase test db`.
  Add tests for every new rule, especially isolation between organisations.

## Writing style for UI text

Sentence case, plain words, Indian number formatting (₹1,25,000) and dates as DD MMM YYYY.
