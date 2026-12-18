# Phase 1: Parcel bill rename and team logins Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rename the "Staff meals" deduction to "Parcel bill deductions", and let the owner create logins for
payroll staff, front desk, supervisors and employees, each seeing only what their role allows.

**Architecture:** Builds on the existing system: new Postgres migrations (roles, outlet scope, login code, employee
link, service-role-only admin functions), one Supabase Edge Function `manage-users` for the parts that need the
Auth admin API (creating users, setting passwords, banning), and changes to the existing React app (role-aware
shell, Team section in Settings, Portal login card on the employee page, forced PIN/password change, optional
CAPTCHA). Money logic is untouched.

**Tech Stack:** Supabase (Postgres 17, Auth, RLS, Edge Functions on Deno), pgTAP, React 19 + TypeScript + Vite 7 +
Tailwind 4, vitest (new, web), `@marsidev/react-turnstile` (new, web), Deno test (Edge Function).

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md`, sections 9.1 and 9.2 (phase 1 in
section 7). Read both before starting.

**Scope notes (decided while planning):** The outlet-device login, the device PIN (`employee_pins`,
`set_device_pin`) and the helpers `chit_organisation_ids`, `supervised_outlet_ids` and `device_outlet_ids` move to
the phases that first use them (device and supervisor tools in phase 4, chits in phase 2). `portal_consent_at` moves
to phase 4. The `device` value is still added to the role check now. An owner can also reset an office user's
password (needed for username-only logins; not in the spec's table).

## Global Constraints

- Every schema change is a NEW file in `supabase/migrations/` named `<UTC timestamp>_<snake_name>.sql`. Never edit a migration that has been applied.
- Every business table has `organisation_id` and RLS. Child tables reference parents through `(id, organisation_id)`.
- Privileges are explicit: `anon` gets nothing; `authenticated` gets column-level grants. Security-definer functions check access themselves.
- Amounts are `numeric(14,2)` in rupees; rates `numeric(18,6)`.
- pgTAP tests in `supabase/tests/database/*.test.sql` for every new rule, especially isolation between organisations and roles.
- UI text: sentence case, plain words, Indian number formatting (₹1,25,000), dates as DD MMM YYYY.
- The repository is public: no secrets in it. The service role key exists only inside the Edge Function's environment.
- Roles: `owner`, `payroll`, `front_desk`, `supervisor`, `device`. The unused `manager` role becomes `supervisor`. A person can hold more than one role in an organisation.
- Employee username: `<login_code>-<employee_no>` lower-cased (for example `aasife-e0007`), signed in as `<username>@payroll.local`, with a 6-digit PIN they must change at first sign-in and after any reset. No SMS or email.
- Supervisors and front desk never see salaries; employees see only their own record.
- Work goes on branch `phase-1-team-logins`, created from `origin/dev`; PR into `dev` (which publishes the test site).
- Database tests run with `supabase db start && supabase test db` (needs Docker). If Docker isn't available, push the branch and rely on the `db-check` workflow on the PR.

## Review Focus

1. The only owner demotes or removes themselves → the organisation would be locked. Expect a refusal: "An organisation needs at least one owner" / "You can't remove your own access". (Task 2, Task 3 tests.)
2. A login for someone who has left (`is_active = false`) → refused with "This person has left". (Task 3 test.)
3. An office username that looks like an employee username (`e0001`), or a login code already used by another organisation → refused with a plain message, never a raw constraint error. (Task 2, Task 3 tests.)
4. The auth user is created but the database step then fails → the new auth user is deleted, so no orphan login exists. (Task 4 test.)
5. One person with several roles, or in several organisations → one entry per organisation in the switcher, with roles merged. (Task 5 test.)

---

### Task 1: Rename "Staff meals" to "Parcel bill deductions"

**Files:**
- Create: `supabase/migrations/20261219040000_parcel_bill_deductions.sql`
- Modify: `supabase/tests/database/payroll.test.sql`
- Modify: `README.md` (line 33)

**Interfaces:**
- Consumes: existing `public.load_sample_data(uuid)` and `private.sample_month(...)` in `supabase/migrations/20261206124734_sample_data.sql`.
- Produces: sample structure "Monthly staff" has rule `PARCEL` ("Parcel bill deductions", category `DED`, `input`, input code `PARCEL`, sign −1, sequence 130). Sample inputs use code `PARCEL`. Later phases rely on the input code `PARCEL`.

- [ ] **Step 1: Create the branch**

```bash
git fetch origin dev design/payroll-expansion
git switch -c phase-1-team-logins origin/dev
git merge --no-edit origin/design/payroll-expansion   # brings in the spec and this plan
```

- [ ] **Step 2: Write the failing tests** in `supabase/tests/database/payroll.test.sql`: change `select plan(14);` to `select plan(16);`, change the net pay test's description to `'net pay = gross − professional tax (200) − parcel bills (600)'` (the value 30815.00 is unchanged), and add before `select * from finish();`:

```sql
select is(
  (select count(*)::int from public.salary_rules r join public.structure_versions v on v.id = r.version_id
   where v.status = 'active' and r.code = 'PARCEL' and r.name = 'Parcel bill deductions' and r.input_code = 'PARCEL'),
  1, 'sample structure deducts parcel bills');
select is((select count(*)::int from public.payslip_inputs where code = 'MEALS'), 0, 'no staff meal inputs left');
```

- [ ] **Step 3: Run the tests to see them fail**

Run: `supabase db reset && supabase test db`
Expected: FAIL on "sample structure deducts parcel bills" (count 0) and "no staff meal inputs left" (count > 0).

- [ ] **Step 4: Write the migration**

`create or replace function public.load_sample_data(p_organisation_id uuid)` with the body copied from the sample-data
migration, changing only: the rule row `(…, 130, 'MEALS', 'Staff meals', …, 'MEALS', …)` becomes
`(…, 130, 'PARCEL', 'Parcel bill deductions', …, 'PARCEL', …)`, and every `"MEALS":600` key in the
`private.sample_month` calls becomes `"PARCEL":600`. Start the file with a two-line comment saying why. Grants are
kept by `create or replace`; don't restate them.

- [ ] **Step 5: Update README line 33** to "…deductions (Professional tax, advance recovery, parcel bill deductions)…".

- [ ] **Step 6: Run the tests**

Run: `supabase db reset && supabase test db`
Expected: PASS, all files. Also `grep -rn "MEALS\|Staff meals" supabase/migrations/2026121904* README.md` prints nothing.

- [ ] **Step 7: Commit**

```bash
git add supabase/migrations/20261219040000_parcel_bill_deductions.sql supabase/tests/database/payroll.test.sql README.md
git commit -m "Rename staff meals deduction to parcel bill deductions"
```

---

### Task 2: Roles, outlet scope and the login code

**Files:**
- Create: `supabase/migrations/20261219040100_team_roles.sql`
- Test: `supabase/tests/database/team.test.sql`

**Interfaces:**
- Consumes: `public.organisations`, `public.organisation_members`, `public.outlets`, `private.owner_organisation_ids()` (foundation migration).
- Produces:
  - `organisation_members`: role check `('owner','payroll','front_desk','supervisor','device')`, primary key `(organisation_id, user_id, role)`, new column `created_by uuid`. Existing `manager` rows become `supervisor`.
  - `public.member_outlets (organisation_id uuid, user_id uuid, outlet_id uuid)`, PK `(organisation_id, user_id, outlet_id)`, FK `(outlet_id, organisation_id)` → `outlets (id, organisation_id)` on delete cascade, FK `user_id` → `auth.users` on delete cascade.
  - `organisations.login_code text unique`, check `login_code ~ '^[a-z0-9]{3,20}$'`; `authenticated` gets `update (login_code)`.
  - `private.check_team_roles(p_organisation_id uuid, p_roles text[], p_outlet_ids uuid[]) returns void` — raises: `'Choose at least one role'`; `'Unknown role: <role>'` for anything outside owner/payroll/front_desk/supervisor; `'A supervisor needs at least one outlet'`; `'That outlet isn''t in this organisation'`.
  - `private.replace_member_roles(p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[], p_by uuid) returns void` — deletes the user's rows in both tables for that organisation and inserts the new ones; then raises `'An organisation needs at least one owner'` if the organisation has no owner left.
  - `public.set_member_roles(p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[]) returns void` — security definer; caller must be an owner of the organisation (else errcode 42501 `'Only the owner can manage logins'`); the user must already be a member or a linked employee of that organisation (else `'That person has no login in this organisation'`); then `check_team_roles` and `replace_member_roles`.
  - `public.team_logins(p_organisation_id uuid) returns table (user_id uuid, login text, roles text[], outlet_ids uuid[], employee_id uuid, employee_no text, employee_name text)` — owner only (42501 otherwise). One row per user who is a member or linked employee; `login` is the auth email with `@payroll.local` removed; sorted by login.
  - RLS: `organisation_members` and `member_outlets` select `using (organisation_id in (select private.owner_organisation_ids()) or user_id = (select auth.uid()))`. No insert/update/delete grants on either table.

- [ ] **Step 1: Write the failing tests** in `supabase/tests/database/team.test.sql` (wrap in `begin; … select * from finish(); rollback;` like the existing files). Setup: four users in `auth.users` — owner A `a…0a`, owner B `b…0b`, user C `c…0c`, user D `d…0d`; as owner A create organisation "Kitchen A" (KL) and load sample data; as owner B create "Kitchen B" (KL) and load sample data; `reset role;` and insert `(org A, C, 'supervisor')` directly. Assertions:

```sql
select throws_ok($$ insert into public.organisation_members values (<org A>, <D>, 'manager') $$, '23514', null, 'manager is no longer a role');
-- as owner A
select lives_ok($$ select public.set_member_roles(<org A>, <C>, '{front_desk,supervisor}', array[<Main restaurant id>]) $$, 'owner gives two roles');
select throws_ok($$ select public.set_member_roles(<org A>, <C>, '{supervisor}', '{}') $$, 'A supervisor needs at least one outlet');
select throws_ok($$ select public.set_member_roles(<org A>, <C>, '{supervisor}', array[<an org B outlet>]) $$, 'That outlet isn''t in this organisation');
select throws_ok($$ select public.set_member_roles(<org A>, <C>, '{manager}', '{}') $$, 'Unknown role: manager');
select throws_ok($$ select public.set_member_roles(<org A>, <A>, '{payroll}', '{}') $$, 'An organisation needs at least one owner');
select throws_ok($$ select public.set_member_roles(<org A>, <D>, '{payroll}', '{}') $$, 'That person has no login in this organisation');
select is((select count(*)::int from public.organisation_members where organisation_id = <org A>), 3, 'owner sees every member row');
select is((select count(*)::int from public.team_logins(<org A>)), 2, 'team list has owner and C');
select lives_ok($$ update public.organisations set login_code = 'kitchena' where id = <org A> $$, 'owner sets login code');
-- as owner B
select throws_ok($$ select public.set_member_roles(<org A>, <C>, '{payroll}', '{}') $$, '42501', null, 'other owner can''t manage');
select is((select count(*)::int from public.organisation_members), 1, 'owner B sees only own membership');
select throws_ok($$ update public.organisations set login_code = 'kitchena' where id = <org B> $$, '23505', null, 'login code is unique');
select throws_ok($$ update public.organisations set login_code = 'Bad Code' where id = <org B> $$, '23514', null, 'login code format');
-- as C (front desk + supervisor in org A)
select is((select count(*)::int from public.organisations), 1, 'C sees org A');
select is((select count(*)::int from public.outlets), 2, 'C sees org A outlets');
select is((select count(*)::int from public.employees), 0, 'C sees no employees');
select is((select count(*)::int from public.payslips), 0, 'C sees no payslips');
select is((select count(*)::int from public.organisation_members), 2, 'C sees only own rows');
select throws_ok($$ select * from public.team_logins(<org A>) $$, '42501', null, 'only owners list the team');
```

Use `set_config('test.*', …)` for ids, as the existing tests do; `plan(20)`.

- [ ] **Step 2: Run to see them fail**

Run: `supabase db reset && supabase test db`
Expected: `team.test.sql` fails (functions and columns don't exist).

- [ ] **Step 3: Write the migration** with everything in this task's Produces block. Order: drop the old role check, `update … set role = 'supervisor' where role = 'manager'`, add the new check, swap the primary key, add `created_by`, create `member_outlets`, add `login_code`, the private functions, the two public functions, RLS policies (drop and recreate `organisation_members_select`), grants, and `revoke execute … from public, anon` / `grant execute … to authenticated` for the two public functions. Private functions follow the existing pattern (`revoke execute on all functions in schema private from public, anon, authenticated`, then re-grant only `my_organisation_ids`, `payroll_organisation_ids`, `owner_organisation_ids`). Update the foundation's role comment in a comment at the top of this file.

- [ ] **Step 4: Run the tests**

Run: `supabase db reset && supabase test db`
Expected: PASS, all files.

- [ ] **Step 5: Commit**

```bash
git add supabase/migrations/20261219040100_team_roles.sql supabase/tests/database/team.test.sql
git commit -m "Add team roles, outlet scope and organisation login code"
```

---

### Task 3: Employee link, password-change flag and admin functions

**Files:**
- Create: `supabase/migrations/20261219040200_login_admin.sql`
- Test: `supabase/tests/database/logins.test.sql`

**Interfaces:**
- Consumes: Task 2's `private.check_team_roles`, `private.replace_member_roles`, `organisations.login_code`.
- Produces:
  - `employees.user_id uuid unique references auth.users(id) on delete set null` (not in any grant: only functions set it).
  - `private.my_employee_ids() returns setof uuid` — active employees whose `user_id = auth.uid()`.
  - `private.my_organisation_ids()` replaced: member organisations union organisations of `my_employee_ids()`.
  - Policy `employees_select_self` on `employees` for select `using (id in (select private.my_employee_ids()))`.
  - `private.pending_password_changes (user_id uuid primary key references auth.users on delete cascade, set_at timestamptz not null default now())`.
  - `public.my_login_state() returns table (must_change_password boolean, employee_login boolean)` and `public.mark_password_changed() returns void` (deletes the caller's row) — executable by `authenticated`.
  - Service-role-only (`revoke execute … from public, anon, authenticated; grant execute … to service_role`). `p_actor` is the caller's user id, passed by the Edge Function. Access errors use errcode 42501.
    - `public.admin_assert_owner(p_actor uuid, p_organisation_id uuid) returns void` — `'Only the owner can manage logins'`.
    - `public.admin_office_username(p_actor uuid, p_organisation_id uuid, p_name text) returns text` — owner check; `'Set the organisation''s login code first'`; name must match `^[a-z0-9]{2,20}$` after trim/lower (`'Use 2 to 20 letters or digits for the username'`) and must not match `^e[0-9]+$` (`'That looks like an employee username. Pick another name.'`); returns `login_code || '-' || name`.
    - `public.admin_add_office_login(p_actor uuid, p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[]) returns void` — owner check, `check_team_roles`, `replace_member_roles(…, p_actor)`, inserts into `pending_password_changes`.
    - `public.admin_employee_login(p_actor uuid, p_employee_id uuid) returns table (organisation_id uuid, username text, user_id uuid)` — actor must be owner or payroll of the employee's organisation (`'You don''t have access to this person''s login'`); `'This person has left'` if `is_active` is false; `'Set the organisation''s login code first'`; username = `login_code || '-' || lower(employee_no)`.
    - `public.admin_link_employee_login(p_actor uuid, p_employee_id uuid, p_user_id uuid) returns void` — same access check; `'This person already has a login'` if `user_id` is set; sets `user_id`; flags a password change.
    - `public.admin_prepare_reset(p_actor uuid, p_organisation_id uuid, p_user_id uuid) returns text` — returns `'employee'` when the user is a linked employee of that organisation (actor owner or payroll), `'office'` when a member (actor owner only: `'Only the owner can reset this login'`); otherwise `'That person has no login in this organisation'`; flags a password change.
    - `public.admin_remove_access(p_actor uuid, p_organisation_id uuid, p_user_id uuid) returns boolean` — `'You can''t remove your own access'` if actor = user; office members need an owner actor, employee-only logins owner or payroll; deletes the user's `organisation_members` and `member_outlets` rows in that organisation, sets `employees.user_id = null` for that organisation; raises `'An organisation needs at least one owner'` if none left; returns true when the user has no membership and no employee link anywhere.

- [ ] **Step 1: Write the failing tests** in `supabase/tests/database/logins.test.sql`. Setup: users owner A, owner B, P (payroll in org A), D (no rows yet), E (no rows yet); orgs A and B with sample data; `update organisations set login_code = 'kitchena'` for org A only (as owner A); insert `(org A, P, 'payroll')` directly. Rajesh Kumar is `E0001` in org A. Run admin calls after `reset role; set local role service_role;`. Assertions:

```sql
-- as authenticated owner A
select throws_ok($$ select public.admin_assert_owner(<A>, <org A>) $$, '42501', null, 'admin functions are not for signed-in users');
-- as service_role
select is(public.admin_office_username(<A>, <org A>, ' Desk '), 'kitchena-desk', 'office username');
select throws_ok($$ select public.admin_office_username(<A>, <org A>, 'e0001') $$, 'That looks like an employee username. Pick another name.');
select throws_ok($$ select public.admin_office_username(<B>, <org B>, 'desk') $$, 'Set the organisation''s login code first');
select throws_ok($$ select public.admin_add_office_login(<B>, <org A>, <D>, '{front_desk}', '{}') $$, '42501', null, 'other owner');
select throws_ok($$ select public.admin_add_office_login(<P>, <org A>, <D>, '{front_desk}', '{}') $$, '42501', null, 'payroll can''t add office logins');
select lives_ok($$ select public.admin_add_office_login(<A>, <org A>, <D>, '{front_desk}', '{}') $$, 'owner adds front desk');
select is((select count(*)::int from private.pending_password_changes where user_id = <D>), 1, 'D must change password');
select is((select username from public.admin_employee_login(<P>, <Rajesh>)), 'kitchena-e0001', 'payroll gets employee username');
select throws_ok($$ select * from public.admin_employee_login(<B>, <Rajesh>) $$, '42501', null, 'other org can''t');
select lives_ok($$ select public.admin_link_employee_login(<A>, <Rajesh>, <E>) $$, 'link Rajesh');
select throws_ok($$ select public.admin_link_employee_login(<A>, <Rajesh>, <D>) $$, 'This person already has a login');
-- (as postgres) update employees set is_active = false where full_name = 'Anitha Menon'
select throws_ok($$ select * from public.admin_employee_login(<A>, <Anitha>) $$, 'This person has left');
select is(public.admin_prepare_reset(<A>, <org A>, <E>), 'employee', 'reset employee login');
select throws_ok($$ select public.admin_prepare_reset(<P>, <org A>, <D>) $$, '42501', null, 'payroll can''t reset office logins');
select is(public.admin_prepare_reset(<A>, <org A>, <D>), 'office', 'owner resets office login');
select throws_ok($$ select public.admin_remove_access(<A>, <org A>, <A>) $$, 'You can''t remove your own access');
-- as E (authenticated)
select results_eq($$ select must_change_password, employee_login from public.my_login_state() $$, $$ values (true, true) $$, 'E must change PIN');
select lives_ok($$ select public.mark_password_changed() $$, 'E changes PIN');
select is((select must_change_password from public.my_login_state()), false, 'flag cleared');
select is((select count(*)::int from public.employees), 1, 'E sees only own employee row');
select is((select count(*)::int from public.payslips), 0, 'E sees no payslips yet');
select is((select count(*)::int from public.organisations), 1, 'E sees own organisation');
-- as service_role
select is(public.admin_remove_access(<A>, <org A>, <E>), true, 'E has no access left');
select is((select user_id from public.employees where id = <Rajesh>), null, 'Rajesh unlinked');
```

`plan(25)`.

- [ ] **Step 2: Run to see them fail**

Run: `supabase db reset && supabase test db`
Expected: `logins.test.sql` fails (functions don't exist).

- [ ] **Step 3: Write the migration** with everything in this task's Produces block, re-granting private helpers as in Task 2.

- [ ] **Step 4: Run the tests**

Run: `supabase db reset && supabase test db`
Expected: PASS, all files.

- [ ] **Step 5: Commit**

```bash
git add supabase/migrations/20261219040200_login_admin.sql supabase/tests/database/logins.test.sql
git commit -m "Link employees to logins and add admin functions for managing logins"
```

---

### Task 4: Edge Function `manage-users`

**Files:**
- Create: `supabase/functions/manage-users/handler.ts`
- Create: `supabase/functions/manage-users/index.ts`
- Create: `supabase/functions/manage-users/deno.json`
- Test: `supabase/functions/manage-users/handler.test.ts`
- Modify: `supabase/config.toml` (add `[functions.manage-users]` with `verify_jwt = true`)
- Create: `.github/workflows/functions-check.yml`

**Interfaces:**
- Consumes: Task 3's `admin_*` functions via `rpc` with the service role.
- Produces: `POST /functions/v1/manage-users`, JSON body by `action`. Responses: 200 with the body below; `{ error: string }` with 401 (no valid session: `'Sign in first'`), 403 (DB errcode 42501), 400 (bad input or any other DB error, message passed through), 500 (`'Something went wrong. Try again.'`).

| `action` | Request fields | 200 body | Calls, in order |
|---|---|---|---|
| `create_office_login` | `organisation_id`, exactly one of `email` / `username`, `roles: string[]`, `outlet_ids: string[]` | `{ login, temporary_password }` | email: `admin_assert_owner`; username: `admin_office_username` → email `<result>@payroll.local`; `createUser`; `admin_add_office_login` |
| `create_employee_login` | `employee_id` | `{ username, pin }` | `admin_employee_login` (refuse if `user_id` set: `'This person already has a login'`); `createUser(<username>@payroll.local, pin)`; `admin_link_employee_login` |
| `reset_password` | `organisation_id`, `user_id` | `{ temporary_password }` | `admin_prepare_reset` → `'employee'` uses a PIN, `'office'` a password; `setPassword` |
| `remove_access` | `organisation_id`, `user_id` | `{ removed: true, signed_out_everywhere: boolean }` | `admin_remove_access`; if true, `banUser` |

If any step after `createUser` fails, `deleteUser(newId)` runs before the error is returned.

```ts
// handler.ts
export type Deps = {
  callerId(): Promise<string | null>;
  rpc<T>(fn: string, args: Record<string, unknown>): Promise<T>;   // throws { message, code } on DB error
  createUser(email: string, password: string): Promise<string>;
  deleteUser(userId: string): Promise<void>;
  setPassword(userId: string, password: string): Promise<void>;
  banUser(userId: string): Promise<void>;
  randomPin(): string;        // 6 digits, crypto.getRandomValues
  randomPassword(): string;   // 12 characters from an alphabet without 0/O/1/l/I
};
export async function handle(body: unknown, deps: Deps): Promise<{ status: number; body: Record<string, unknown> }>;
```

`index.ts` wires `Deps` with `@supabase/supabase-js` (service role client from `SUPABASE_URL` and
`SUPABASE_SERVICE_ROLE_KEY`; caller from `admin.auth.getUser(<bearer token>)`; `createUser` with
`email_confirm: true`; ban with `ban_duration: '876000h'`), handles `OPTIONS` and adds CORS headers
(`Access-Control-Allow-Origin: *`, `Access-Control-Allow-Headers: authorization, x-client-info, apikey, content-type`)
to every response.

- [ ] **Step 1: Write the failing tests** in `handler.test.ts` with a fake `Deps` that records calls:

```ts
Deno.test('no session → 401', …)                       // callerId() null → status 401, body.error 'Sign in first'
Deno.test('unknown action → 400', …)                    // body.error 'Unknown action'
Deno.test('office login needs email or username, not both', …)   // 400 'Give an email or a username, not both'
Deno.test('office login by username', …)
  // rpc admin_office_username → 'kitchena-desk'; expect createUser('kitchena-desk@payroll.local', 12-char password),
  // rpc admin_add_office_login with the new id, roles and outlet_ids; 200 { login: 'kitchena-desk', temporary_password }
Deno.test('employee login: creates user with 6-digit PIN and links it', …)
  // rpc admin_employee_login → { organisation_id, username: 'kitchena-e0001', user_id: null }
  // expect createUser('kitchena-e0001@payroll.local', /^\d{6}$/), rpc admin_link_employee_login, 200 { username, pin }
Deno.test('employee login: link fails → new user deleted', …)
  // admin_link_employee_login throws { message: 'This person already has a login' } → deleteUser(newId), 400 with that message
Deno.test('access error → 403', …)                      // rpc throws { code: '42501', message: 'Only the owner can manage logins' }
Deno.test('reset employee login uses a PIN', …)          // admin_prepare_reset → 'employee'; setPassword(userId, /^\d{6}$/)
Deno.test('remove access bans when nothing is left', …)  // admin_remove_access → true; banUser called; body.signed_out_everywhere true
```

- [ ] **Step 2: Run to see them fail**

Run: `deno test supabase/functions/manage-users/`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement `handle` in `handler.ts`**, then `index.ts` and `deno.json` (`"imports": { "@supabase/supabase-js": "npm:@supabase/supabase-js@2" }`).

- [ ] **Step 4: Run the tests**

Run: `deno test supabase/functions/manage-users/ && deno check supabase/functions/manage-users/index.ts`
Expected: PASS, 9 tests; check clean.

- [ ] **Step 5: Add `.github/workflows/functions-check.yml`**: on pull requests touching `supabase/functions/**`, `denoland/setup-deno@v2` (deno `v2.x`), then the two commands from Step 4.

- [ ] **Step 6: Commit**

```bash
git add supabase/functions/manage-users supabase/config.toml .github/workflows/functions-check.yml
git commit -m "Add manage-users function for creating and managing logins"
```

---

### Task 5: Roles in the web app shell

**Files:**
- Modify: `apps/web/package.json` (devDependency `vitest`, script `"test": "vitest run"`)
- Modify: `.github/workflows/web-check.yml` (add `- run: npm test` after build)
- Create: `apps/web/src/lib/access.ts`
- Test: `apps/web/src/lib/access.test.ts`
- Modify: `apps/web/src/lib/types.ts`, `apps/web/src/lib/org.tsx`, `apps/web/src/App.tsx`, `apps/web/src/pages/Settings.tsx`
- Create: `apps/web/src/pages/Home.tsx`

**Interfaces:**
- Consumes: RLS from Tasks 2–3 (own `organisation_members` rows; own `employees` row).
- Produces (later tasks use these names):

```ts
// types.ts
export type Role = 'owner' | 'payroll' | 'front_desk' | 'supervisor' | 'device';
export type Organisation = { id: string; name: string; state_code: string; login_code: string | null };
export type MemberRow = { organisation_id: string; role: Role; organisations: Organisation };
export type EmployeeLink = { id: string; organisation_id: string; employee_no: string; full_name: string; outlet_id: string; organisations: Organisation };
// Employee gains: user_id: string | null
// access.ts
export type OrgAccess = { org: Organisation; roles: Role[]; employee: EmployeeLink | null };
export const ROLE_ORDER: Role[] = ['owner', 'payroll', 'front_desk', 'supervisor', 'device'];
export const ROLE_LABELS: Record<Role, string>;   // Owner, Payroll, Front desk, Supervisor, Outlet device
export function groupAccess(members: MemberRow[], links: EmployeeLink[]): OrgAccess[];  // one per org, roles in ROLE_ORDER, sorted by org name
export function canRunPayroll(roles: Role[]): boolean;   // owner or payroll
// org.tsx: OrgContextValue replaces `role` and `memberships` with
//   roles: Role[]; employee: EmployeeLink | null; access: OrgAccess[];
```

- [ ] **Step 1: Write the failing tests** in `access.test.ts`:

```ts
test('two role rows for one org merge', () => {
  expect(groupAccess([m('o1', 'supervisor'), m('o1', 'front_desk')], [])).toEqual([{ org: org1, roles: ['front_desk', 'supervisor'], employee: null }]);
});
test('employee-only org appears with no roles', …)        // groupAccess([], [link('o2')]) → [{ org: org2, roles: [], employee: link }]
test('member and employee in the same org combine', …)     // roles ['supervisor'], employee set, one entry
test('sorted by organisation name', …)
test('canRunPayroll', …)                                   // owner true, payroll true, ['supervisor','front_desk'] false, [] false
```

- [ ] **Step 2: Run to see them fail**

Run: `cd apps/web && npm install && npm test`
Expected: FAIL (`access.ts` missing).

- [ ] **Step 3: Implement `access.ts`** and the type changes.

- [ ] **Step 4: Run the tests**

Run: `npm test`
Expected: PASS, 5 tests.

- [ ] **Step 5: Wire the app.** `App.tsx` `SignedIn.load` reads own `organisation_members` rows (`organisation_id, role, organisations(id, name, state_code, login_code)`) and own `employees` rows (`id, organisation_id, employee_no, full_name, outlet_id, organisations(…same…)`), builds `groupAccess`, picks the current org as today, and shows `Onboarding` only when the list is empty. `Shell`: the existing nav and pages only when `canRunPayroll(roles)`; otherwise a single nav item "Home" and every route renders `<Home />`. Footer shows role labels joined with ", " (or "Employee" when there are no roles). Org switcher lists `access`. `Settings.tsx`: `const owner = roles.includes('owner')`.

`Home.tsx` (copy): title "Welcome, <employee name or login>". Lines: "Your access in <org>: <role labels>." For supervisor: "Attendance and overtime tools for your outlets will appear here." For front desk: "Chit and parcel bill tools will appear here." For an employee link: their employee number and outlet, and "Your attendance, payslips and chits will appear here."

- [ ] **Step 6: Build**

Run: `npm run build && npm test`
Expected: both pass.

- [ ] **Step 7: Commit**

```bash
git add apps/web .github/workflows/web-check.yml
git commit -m "Make the web app role-aware: payroll screens only for owner and payroll"
```

---

### Task 6: Sign-in, forced PIN or password change, and sign-in protection

**Files:**
- Create: `apps/web/src/lib/passwords.ts`
- Test: `apps/web/src/lib/passwords.test.ts`
- Modify: `apps/web/src/pages/Auth.tsx`, `apps/web/src/App.tsx`
- Modify: `apps/web/package.json` (dependency `@marsidev/react-turnstile`), `apps/web/.env.example` (add `VITE_TURNSTILE_SITE_KEY=`)
- Modify: `.github/workflows/deploy-test.yml` (build step `env: VITE_TURNSTILE_SITE_KEY: ${{ vars.TURNSTILE_SITE_KEY }}`)

**Interfaces:**
- Consumes: `public.my_login_state()`, `public.mark_password_changed()` (Task 3).
- Produces: `newSecretError(value: string, confirm: string, pinOnly: boolean): string | null`; `SetPasswordPage({ pinOnly, onDone }: { pinOnly: boolean; onDone: () => void })`.

- [ ] **Step 1: Write the failing tests** in `passwords.test.ts`:

```ts
expect(newSecretError('12345', '12345', true)).toBe('Use exactly 6 digits.');
expect(newSecretError('12a456', '12a456', true)).toBe('Use exactly 6 digits.');
expect(newSecretError('123456', '123457', true)).toBe('The two don’t match.');
expect(newSecretError('123456', '123456', true)).toBeNull();
expect(newSecretError('short', 'short', false)).toBe('Use at least 8 characters.');
expect(newSecretError('long enough', 'long enough', false)).toBeNull();
```

- [ ] **Step 2: Run to see them fail** — `npm test`; Expected: FAIL (module missing).

- [ ] **Step 3: Implement `passwords.ts`**, then:
  - `SetPasswordPage` takes `pinOnly`: title "Choose your PIN" / "Choose a new password"; PIN inputs use `inputMode="numeric"`, `maxLength={6}`; validates with `newSecretError`; on success calls `sb.auth.updateUser({ password })`, then `sb.rpc('mark_password_changed')`, then `onDone`.
  - `App.tsx`: after a session exists, call `my_login_state()`; if `must_change_password`, render `SetPasswordPage` with `pinOnly = employee_login` before anything else; the existing recovery flow passes `pinOnly={false}`.
  - `Auth.tsx` sign-in: field label "Email or username", hint "Staff: your restaurant code and employee number, like aasife-e0007"; password label "Password or PIN"; wrong-credentials message "That username or email and password or PIN don’t match." When `VITE_TURNSTILE_SITE_KEY` is set, render `<Turnstile siteKey=…>` in the form and pass `options: { captchaToken }` to `signInWithPassword`, `signUp` and `resetPasswordForEmail`; when unset, no widget and no token.

- [ ] **Step 4: Run** — `npm test && npm run build`; Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add apps/web .github/workflows/deploy-test.yml
git commit -m "Ask for a new PIN or password after first sign-in or reset; optional CAPTCHA"
```

---

### Task 7: Team section in Settings

**Files:**
- Create: `apps/web/src/lib/team.ts`
- Test: `apps/web/src/lib/team.test.ts`
- Create: `apps/web/src/pages/TeamSection.tsx`
- Modify: `apps/web/src/pages/Settings.tsx` (login code field in `OrganisationSection`; render `<TeamSection />` for owners)

**Interfaces:**
- Consumes: Task 2's `set_member_roles`, `team_logins`, `organisations.login_code`; Task 4's `manage-users`; Task 5's `ROLE_LABELS`, `roles`.
- Produces:

```ts
// team.ts
export type TeamLogin = { user_id: string; login: string; roles: Role[]; outlet_ids: string[]; employee_id: string | null; employee_no: string | null; employee_name: string | null };
export type ManageUsersRequest =
  | { action: 'create_office_login'; organisation_id: string; email?: string; username?: string; roles: Role[]; outlet_ids: string[] }
  | { action: 'create_employee_login'; employee_id: string }
  | { action: 'reset_password'; organisation_id: string; user_id: string }
  | { action: 'remove_access'; organisation_id: string; user_id: string };
export async function manageUsers<T>(req: ManageUsersRequest): Promise<T>;   // sb.functions.invoke; throws Error(body.error)
export function employeeUsername(loginCode: string, employeeNo: string): string;
export const LOGIN_CODE_RE = /^[a-z0-9]{3,20}$/;
```

- [ ] **Step 1: Write the failing tests** in `team.test.ts`:

```ts
expect(employeeUsername('aasife', 'E0007')).toBe('aasife-e0007');
expect(LOGIN_CODE_RE.test('aasife')).toBe(true);
expect(LOGIN_CODE_RE.test('Aasife')).toBe(false);
expect(LOGIN_CODE_RE.test('ab')).toBe(false);
// manageUsers: with sb.functions.invoke mocked to return { error: { context: new Response(JSON.stringify({ error: 'Only the owner can manage logins' }), { status: 403 }) } }
await expect(manageUsers({ action: 'remove_access', organisation_id: 'o', user_id: 'u' })).rejects.toThrow('Only the owner can manage logins');
```

- [ ] **Step 2: Run to see them fail** — `npm test`; Expected: FAIL.

- [ ] **Step 3: Implement `team.ts`**, then the screens:
  - Organisation section (owner): field "Login code" with hint "Short code staff type before their employee number, like aasife-e0007. Lowercase letters and digits, 3 to 20." Saved with the existing update; checked with `LOGIN_CODE_RE` before saving.
  - `TeamSection` (owner only), title "Team". Table: Login, Roles, Outlets, Employee, actions "Change roles", "Reset password" / "Reset PIN" (employee logins), "Remove access". Data from `team_logins`.
  - "Add login" modal: radio "Email" / "Username" (username shows the `<login code>-` prefix and is disabled with a note if no login code is set), role checkboxes (Owner, Payroll, Front desk, Supervisor), outlet checkboxes shown when Supervisor is ticked. Save calls `create_office_login`. The result panel shows the login and temporary password once with a "Copy" button and the line "Shown once. They’ll choose a new password the first time they sign in."
  - "Change roles" modal → `set_member_roles`. "Remove access" → confirm "Remove <login>’s access to <org>?" → `remove_access`. "Reset" → shows the new temporary password or PIN once, as above.
  - Errors from functions show in the modal with `ErrorNote`.

- [ ] **Step 4: Run** — `npm test && npm run build`; Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add apps/web
git commit -m "Add Team section: owners create and manage logins"
```

---

### Task 8: Portal login card on the employee page

**Files:**
- Create: `apps/web/src/pages/PortalLoginCard.tsx`
- Modify: `apps/web/src/pages/Employee.tsx` (render the card in the page grid; owner and payroll only)

**Interfaces:**
- Consumes: Task 7's `manageUsers`, `employeeUsername`; `Employee.user_id`, `Organisation.login_code` (Task 5).
- Produces: `PortalLoginCard({ employee, onChanged }: { employee: Employee; onChanged: () => void })`.

- [ ] **Step 1: Build the card.** States and copy:
  - No login code: "Set a login code in Settings before creating staff logins." with a link to `#/settings`.
  - Employee has left: "This person has left, so they can’t have a login."
  - No login: "No portal login yet." Button "Create login" → `create_employee_login` → shows "Username: <username>", "PIN: <pin>", "Shown once. They’ll choose their own PIN the first time they sign in."
  - Has login: "Username: <employeeUsername(...)>". Buttons "Reset PIN" (→ `reset_password` with `user_id`, shows the new PIN once) and "Remove login" (confirm, → `remove_access`).
  - Call `onChanged` after create and remove so the page reloads `user_id`.

- [ ] **Step 2: Build** — `cd apps/web && npm run build`; Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add apps/web/src/pages/PortalLoginCard.tsx apps/web/src/pages/Employee.tsx
git commit -m "Add portal login card to the employee page"
```

---

### Task 9: Apply to payroll-dev, deploy, check and document

**Files:**
- Modify: `CLAUDE.md` (roles and logins; Edge Functions; deploy rule)
- Modify: `README.md` (roles and logins in the feature list)
- Rename: the three migration files to the versions recorded by `list_migrations`

**Interfaces:**
- Consumes: everything above.
- Produces: phase 1 live on payroll-dev and the test site.

- [ ] **Step 1: Apply migrations** to payroll-dev (`rfhiuyhnmtvovfpdgbjo`) with the Supabase MCP `apply_migration`, one per file in order, using the name after the timestamp (`parcel_bill_deductions`, `team_roles`, `login_admin`).

- [ ] **Step 2: Rename the files** to the versions `list_migrations` shows, and confirm the list matches `ls supabase/migrations` one-to-one.

- [ ] **Step 3: Deploy the function** with the Supabase MCP `deploy_edge_function` (`manage-users`, files from Task 4, `verify_jwt: true`). If the gateway rejects valid sessions, redeploy with `verify_jwt: false`: the function checks the token itself with `auth.getUser`.

- [ ] **Step 4: Check security** with `get_advisors` (security). Expected: no `admin_*` function in the "signed-in users can execute" list; the earlier known warnings only.

- [ ] **Step 5: Update docs.** `CLAUDE.md`: replace the role line with the five roles and who sees what; add "Logins" (usernames, PINs, forced change, `manage-users`, service-role-only `admin_*` functions) and "Edge Functions are deployed with the Supabase MCP `deploy_edge_function`; secrets live in Supabase, never in the repo." `README.md`: add team and employee logins to the feature list.

- [ ] **Step 6: Open the PR** into `dev`, wait for `db-check`, `web-check` and `functions-check` to pass, merge; the test site publishes.

- [ ] **Step 7: Check by hand on the test site** (https://gokulbharathi04.github.io/Payroll/), with a fresh organisation and sample data:
  1. Owner sets login code `testa`; a login code already used elsewhere shows "That code is already used."
  2. Owner adds username `desk` as Front desk + Supervisor for Main restaurant; signs in as `testa-desk` in a private window; is asked for a new password; sees only Home with both roles; opening `#/employees` shows Home.
  3. Owner creates Rajesh's portal login; signs in as `testa-e0001` with the PIN; must choose a 6-digit PIN; sees Home with E0001 and Main restaurant.
  4. Owner resets Rajesh's PIN; the old PIN no longer works.
  5. Owner removes `testa-desk`'s access; that session can no longer sign in.
  6. Owner tries to remove their own owner role: "An organisation needs at least one owner."

- [ ] **Step 8: Turn on CAPTCHA (needs the project owner).** Create a Cloudflare Turnstile widget for `gokulbharathi04.github.io` and `localhost`; add the site key as repository variable `TURNSTILE_SITE_KEY` and push to `dev` so the test site shows the widget; only then enable Bot protection (Turnstile, secret key) in the Supabase dashboard under Authentication. Also turn on leaked-password protection there. Order matters: enabling CAPTCHA before the widget is live blocks every sign-in.

- [ ] **Step 9: Commit**

```bash
git add CLAUDE.md README.md supabase/migrations
git commit -m "Record applied migration versions and document roles and logins"
```
