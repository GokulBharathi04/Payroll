# Employee app, first release: payslips and profile — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a signed-in employee read their own approved payslips and details, on the website and in an Android
app (`com.pickurpixel.payroll`) built by GitHub Actions.

**Architecture:** One migration adds read-only, own-rows access for employees (payslips from approved or locked
runs, their printed lines, worked days, own photo). The React app gets employee screens behind phase 1's role-aware
shell, with the payslip layout shared with the office page. Capacitor 9 wraps the same build as an Android app; a new
workflow builds a test APK on every change and a signed release bundle when the signing key is stored as secrets.

**Tech Stack:** Supabase (Postgres 17, RLS, Storage), pgTAP, React 19 + TypeScript + Vite 7 + Tailwind 4, vitest
(added in phase 1), Capacitor 9 (`@capacitor/core`, `@capacitor/cli`, `@capacitor/android` 9.2.x), Node 24,
GitHub Actions with Java 21 and the runner's Android SDK.

**Spec:** `docs/superpowers/specs/2026-12-19-employee-app-starter-design.md`. It builds on
`docs/superpowers/specs/2026-12-18-payroll-expansion-design.md` (sections 9.2, 9.8, 11) and on phase 1
(`docs/superpowers/plans/2026-12-18-phase-1-team-logins.md`). Read the first in full and phase 1's Tasks 2, 3, 5
and 6.

## Global Constraints

- Start only after phase 1 is merged into `dev`: `origin/dev` has the `team_roles` and `login_admin` migrations and `apps/web/src/lib/access.ts`. Work on branch `employee-app-starter` from `origin/dev`; PR into `dev`.
- Pre-flight: confirm these phase 1 names in the merged code before Task 1, and use the merged names if any differ (ledger each difference as a ruling): `employees.user_id`, `private.my_employee_ids()`, policy `employees_select_self`, `private.my_organisation_ids()` including employees' organisations, `Role`, `EmployeeLink`, `canRunPayroll(roles)`, `useOrg()` returning `roles`, `employee`, `access`, `apps/web/src/pages/Home.tsx`.
- Every schema change is a NEW file in `supabase/migrations/` named `<UTC timestamp>_<snake_name>.sql`, sorting after every existing file. Never edit a migration that has been applied.
- Migrations reach payroll-dev with the Supabase MCP `apply_migration`, then the file is renamed to the version `list_migrations` records (`CLAUDE.md`).
- Every new rule gets a pgTAP test, especially isolation between organisations and between employees.
- Employees get no insert, update or delete grants; access is select policies only. No employee access to `payroll_runs`, `payslip_inputs`, contracts, structures or rules.
- An employee sees a payslip only while its run is `approved` or `locked`, and only the lines with `on_payslip = true`.
- UI text: sentence case, plain words, Indian number formatting (₹1,25,000), dates as DD MMM YYYY.
- The repository is public: no keystore, passwords or other secrets in it.
- Android: app id `com.pickurpixel.payroll`, app name `Payroll`, web folder `dist`, no native plugins, `versionCode` from the GitHub Actions run number, `versionName` from `apps/web/package.json`.
- Signing secrets are named exactly `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
- Android builds run only in GitHub Actions: the build workspace can't download the Android SDK. Locally, run `npx cap sync android` (Node 24 at `/opt/node24/bin`) and the web build.
- Database tests: `supabase db start && supabase test db` where Docker works; otherwise push the branch and use the `db-check` run on the PR, which is the final word either way.
- Web tests: `cd apps/web && npm test && npm run build`.

## Review Focus

1. A payroll is approved, then reopened to fix a mistake → the employee stops seeing that month until it's approved again. (Task 1 test.)
2. The same employee number in two organisations (every organisation starts at E0001) → an employee only ever sees their own organisation's payslip. (Task 1 test.)
3. One person with a supervisor or front desk role and an employee link → the employee menu (Home, Payslips, Profile); an owner or payroll user who is also an employee → the office menu. (Task 2 test.)
4. A new joiner with no payslips, no photo and no bank details → "No payslips yet" on Home and the list, "—" for missing details, no broken image. (Task 2 tests for the helpers; Task 6 hand check.)
5. Someone opens a colleague's payslip link (`#/my/payslips/<their id>`) → "This payslip isn't available." with a link back, never a blank page or an error. (Task 1 test for access; Task 6 hand check for the screen.)

---

### Task 1: Employees read their own payslips

**Files:**
- Create: `supabase/migrations/<UTC timestamp>_employee_self_access.sql`
- Test: `supabase/tests/database/self_access.test.sql`

**Interfaces:**
- Consumes: phase 1 (`employees.user_id`, `private.my_employee_ids()`); `public.approve_payroll_run(p_run_id uuid)`,
  `public.reopen_payroll_run(p_run_id uuid)`, `public.load_sample_data(org)` (one locked run two months ago and one
  calculated run last month; Rajesh Kumar and Suresh Babu have payslips in both); storage bucket `employee-files`
  with names `<organisation_id>/<employee_id>/<kind>-<time>.<ext>`.
- Produces:
  - `private.my_payslip_ids() returns setof uuid` — `language sql stable security definer set search_path = ''`;
    ids of `payslips` whose `employee_id in (select private.my_employee_ids())` and whose run's status is
    `approved` or `locked`. Execute granted to `authenticated` only, re-granting alongside the existing private
    helpers.
  - Select policies `to authenticated`: `payslips_select_self` (`id in (select private.my_payslip_ids())`),
    `payslip_lines_select_self` (`on_payslip and payslip_id in (select private.my_payslip_ids())`),
    `payslip_worked_days_select_self` (`payslip_id in (select private.my_payslip_ids())`).
  - Storage policy `employee_files_select_self` on `storage.objects` for select `to authenticated`:
    `bucket_id = 'employee-files'` and `name like <organisation_id>/<employee id>/photo-%` for an employee id in
    `private.my_employee_ids()` (match on the employee's own organisation and id).

- [ ] **Step 1: Write the failing tests** in `self_access.test.sql`, in the existing style (`begin; select plan(N);
  … select * from finish(); rollback;`, ids in `set_config('test.*', …)`). Setup as `postgres`: users owner A
  `aaaaaaaa-…`, owner B `bbbbbbbb-…`, E `eeeeeeee-…`, F `ffffffff-…`, G `99999999-…`. Owner A creates "Kitchen A"
  (KL) and loads sample data; owner B creates "Kitchen B" (KL) and loads sample data. Link logins with
  `update public.employees set user_id = …`: E → Rajesh Kumar in A, F → Suresh Babu in A, G → Rajesh Kumar in B.
  Insert three `storage.objects` rows in `employee-files`: Rajesh A's `photo-1.jpg`, Rajesh A's `id-card-1.pdf`,
  Suresh A's `photo-1.jpg`. Keep A's locked run id and last month's run id. Assertions:

```sql
-- as E
select is((select count(*)::int from public.payslips), 1, 'E sees only the locked month at first');
select is((select count(*)::int from public.payslips where run_id = current_setting('test.run_last')::uuid), 0, 'a calculated payroll stays hidden');
select is((select count(*)::int from public.payslips where employee_id <> current_setting('test.rajesh_a')::uuid), 0, 'E sees no one else''s payslip');
select is((select count(*)::int from public.payslip_lines where not on_payslip), 0, 'working lines stay hidden');
select is((select count(*)::int from public.payslip_lines), current_setting('test.rajesh_lines')::int, 'E sees every printed line of the locked payslip');
select is((select count(*)::int from public.payslip_worked_days), current_setting('test.rajesh_days')::int, 'E sees their worked days');
select is((select count(*)::int from public.payroll_runs), 0, 'no access to payroll runs');
select is((select count(*)::int from public.payslip_inputs), 0, 'no access to payslip inputs');
select is((select count(*)::int from public.employee_contracts), 0, 'no access to contracts');
select is((select count(*)::int from storage.objects where bucket_id = 'employee-files'), 1, 'E sees one file');
select ok((select name from storage.objects where bucket_id = 'employee-files') like '%/photo-1.jpg', 'that file is E''s own photo');
-- as owner A: approve last month's run
-- as E
select is((select count(*)::int from public.payslips), 2, 'an approved payroll appears');
-- as owner A: reopen it
-- as E
select is((select count(*)::int from public.payslips), 1, 'a reopened payroll disappears again');
-- as G (Rajesh in Kitchen B)
select is((select count(*)::int from public.payslips where organisation_id = current_setting('test.org_a')::uuid), 0, 'same employee number in another organisation sees nothing of A');
-- as postgres: Suresh leaves (is_active = false); then as F
select is((select count(*)::int from public.payslips), 0, 'someone who has left loses access');
-- as owner A
select is((select count(*)::int from public.payslips), current_setting('test.org_a_slips')::int, 'payroll staff still see every payslip');
-- as owner B
select is((select count(*)::int from public.payslips where organisation_id = current_setting('test.org_a')::uuid), 0, 'other organisations still see none');
```

  `test.rajesh_lines`, `test.rajesh_days` and `test.org_a_slips` are counted as `postgres` before switching role
  (printed lines and worked days of Rajesh A's locked payslip; all of A's payslips).

- [ ] **Step 2: Run to see them fail**

Run: `supabase db reset && supabase test db` (or push and read the `db-check` run)
Expected: `self_access.test.sql` fails at 'E sees only the locked month at first' (E sees 0 rows: no policy yet).

- [ ] **Step 3: Write the migration** with everything in this task's Produces block. Start the file with a comment
  saying what employees can now read and that writes stay with payroll staff.

- [ ] **Step 4: Run the tests**

Run: `supabase db reset && supabase test db`
Expected: PASS, all files (existing tests unchanged).

- [ ] **Step 5: Commit**

```bash
git add supabase/migrations/*_employee_self_access.sql supabase/tests/database/self_access.test.sql
git commit -m "Let employees read their own approved payslips and photo"
```

---

### Task 2: Shared payslip layout and employee helpers

**Files:**
- Create: `apps/web/src/components/PayslipDocument.tsx`
- Create: `apps/web/src/lib/employee.ts`
- Test: `apps/web/src/lib/employee.test.ts`
- Modify: `apps/web/src/pages/Payslip.tsx`

**Interfaces:**
- Consumes: phase 1 `Role`, `EmployeeLink`, `canRunPayroll`; existing `Employee`, `Payslip`, `PayslipLine`,
  `WorkedDay` types, `fmtMoney`, `fmtNum`, `fmtDate`, `fmtMonth`, `rupeesInWords`, `PF_ESI_NOTE`.
- Produces:

```ts
// components/PayslipDocument.tsx — the <article> of today's Payslip.tsx, unchanged in look:
// header (organisation, outlet, "Payslip", month), employee details, days box, earnings and deductions
// (lines with on_payslip only), net pay with rupees in words, PF/ESI note.
export function PayslipDocument(props: {
  orgName: string; outletName: string; employee: Employee; slip: Payslip; lines: PayslipLine[]; worked: WorkedDay[];
}): JSX.Element;
// lib/employee.ts
export type MenuItem = { to: string; label: string; match: (path: string) => boolean };
export function employeeMenu(roles: Role[], employee: EmployeeLink | null): MenuItem[];
//   [] when canRunPayroll(roles); else Home '/' and, with an employee link, Payslips '/my/payslips', Profile '/my/profile'
export function lastFour(value: string | null | undefined): string;   // '—' if empty or blank, else '•••• ' + last 4 non-space characters
export function latestPayslip<T extends { period_month: string }>(rows: T[]): T | null;
```

- [ ] **Step 1: Write the failing tests** in `employee.test.ts` (`link` is any `EmployeeLink` fixture):

```ts
test('payroll staff keep the office menu', () => expect(employeeMenu(['payroll'], link)).toEqual([]));
test('an owner who is also an employee keeps the office menu', () => expect(employeeMenu(['owner'], link)).toEqual([]));
test('an employee gets home, payslips and profile', () =>
  expect(employeeMenu([], link).map(i => [i.to, i.label])).toEqual([['/', 'Home'], ['/my/payslips', 'Payslips'], ['/my/profile', 'Profile']]));
test('a supervisor who is also an employee gets the employee menu', () =>
  expect(employeeMenu(['supervisor'], link).map(i => i.label)).toEqual(['Home', 'Payslips', 'Profile']));
test('front desk without an employee link gets home only', () => expect(employeeMenu(['front_desk'], null).map(i => i.to)).toEqual(['/']));
test('payslips stays highlighted on a payslip', () => expect(employeeMenu([], link)[1].match('/my/payslips/abc')).toBe(true));
test('home is highlighted only on home', () => expect(employeeMenu([], link)[0].match('/my/profile')).toBe(false));
test('lastFour', () => {
  expect(lastFour('1234 5678 9012')).toBe('•••• 9012');
  expect(lastFour('12')).toBe('•••• 12');
  expect(lastFour(null)).toBe('—');
  expect(lastFour('   ')).toBe('—');
});
test('latestPayslip', () => {
  expect(latestPayslip([])).toBeNull();
  expect(latestPayslip([{ period_month: '2026-10-01' }, { period_month: '2026-11-01' }, { period_month: '2026-09-01' }])?.period_month).toBe('2026-11-01');
});
```

- [ ] **Step 2: Run to see them fail**

Run: `cd apps/web && npm test`
Expected: FAIL (`./employee` not found).

- [ ] **Step 3: Implement `employee.ts` and `PayslipDocument.tsx`**, then make `Payslip.tsx` render
  `PayslipDocument` inside its existing header and "how this was worked out" section, and use `lastFour` for the
  bank account in the document (today's local `masked`).

- [ ] **Step 4: Run the tests and build**

Run: `npm test && npm run build`
Expected: PASS; build succeeds.

- [ ] **Step 5: Commit**

```bash
git add apps/web/src/components/PayslipDocument.tsx apps/web/src/lib/employee.ts apps/web/src/lib/employee.test.ts apps/web/src/pages/Payslip.tsx
git commit -m "Share the payslip layout and add helpers for employee screens"
```

---

### Task 3: Employee screens

**Files:**
- Create: `apps/web/src/pages/MyPayslips.tsx`, `apps/web/src/pages/MyPayslip.tsx`, `apps/web/src/pages/MyProfile.tsx`
- Modify: `apps/web/src/App.tsx`, `apps/web/src/pages/Home.tsx`

**Interfaces:**
- Consumes: Task 1 policies; Task 2 `PayslipDocument`, `employeeMenu`, `lastFour`, `latestPayslip`; phase 1
  `useOrg()` (`org`, `outlets`, `roles`, `employee`), `canRunPayroll`; existing `outletName(outlets, id)`,
  `useFileUrl(path)`, `useLoad`, `PageHeader`, `Empty`, `Loading`, `ErrorNote`, `Button`, `Link`.
- Produces: routes `#/my/payslips`, `#/my/payslips/<id>`, `#/my/profile`; `MyPayslip({ id }: { id: string })`.

- [ ] **Step 1: Shell.** In `App.tsx`, when `!canRunPayroll(roles)`: the menu is `employeeMenu(roles, employee)`,
  and routes are `/` → `Home`, `my/payslips/<id>` → `MyPayslip`, `my/payslips` → `MyPayslips`, `my/profile` →
  `MyProfile` (all three only with an employee link); anything else → `Home`, as in phase 1. Office users are
  unchanged.

- [ ] **Step 2: Screens.** All queries filter on `employee.id`; row-level security does the rest.
  - `MyPayslips`: `payslips` → `id, period_month, net_pay, paid_days, month_days`, newest first. Rows show the
    month (`fmtMonth`), net pay, and "<paid> of <month days> days paid", each linking to the payslip. Empty:
    "No payslips yet" / "They appear here once your payroll is approved."
  - `Home`: for an employee link, above phase 1's lines, a card from the same query: "Latest payslip", the month,
    net pay, and "View payslip"; or the same empty text.
  - `MyPayslip`: payslip by id with `.eq('employee_id', employee.id).maybeSingle()`, its lines (by `sequence`),
    worked days and the employee's own row. No payslip → "This payslip isn't available." with a link to
    Payslips. Otherwise `PageHeader` (back to Payslips, title "Payslip for <month>", action "Print or save as
    PDF" → `window.print()`) and `PayslipDocument`. No working table, no draft warning.
  - `MyProfile`: own `employees` row. Photo from `useFileUrl(photo_path)` when there is one (nothing shown
    otherwise), then name, employee no, outlet, designation, department, date of joining, phone, bank account
    (`lastFour`), IFSC, PAN (`lastFour`), UAN, ESI number, each "—" when empty. Last line: "To change any of
    these, ask your payroll team."

- [ ] **Step 3: Run the tests and build**

Run: `cd apps/web && npm test && npm run build`
Expected: PASS; build succeeds. (These screens are checked by hand in Task 6.)

- [ ] **Step 4: Commit**

```bash
git add apps/web/src
git commit -m "Add employee screens: latest payslip, payslips and profile"
```

---

### Task 4: Android app and its build

**Files:**
- Modify: `apps/web/package.json`, `apps/web/package-lock.json` (`@capacitor/core` and `@capacitor/android` ^9.2.0 as dependencies, `@capacitor/cli` ^9.2.0 as a dev dependency)
- Create: `apps/web/capacitor.config.ts`
- Create: `apps/web/android/` (generated by `npx cap add android`)
- Modify: `apps/web/android/app/build.gradle` (or `.kts`, whichever the template generates)
- Create: `apps/web/src/lib/platform.ts`; Test: `apps/web/src/lib/platform.test.ts`
- Modify: `apps/web/src/pages/MyPayslip.tsx`, `apps/web/src/pages/Payslip.tsx`
- Create: `.github/workflows/android.yml`
- Modify: `.github/workflows/web-check.yml`, `.github/workflows/deploy-test.yml` (Node 24)

**Interfaces:**
- Consumes: Task 3 `MyPayslip`; the web build in `apps/web/dist`.
- Produces: `isNativeApp(): boolean` (wraps `Capacitor.isNativePlatform()`); workflow `android` with artifacts
  `payroll-debug-apk` (every run) and `payroll-release-aab` (when signing secrets exist, on pushes to `dev` and
  manual runs).

- [ ] **Step 1: Write the failing test** in `platform.test.ts`:

```ts
test('the website is not the native app', () => expect(isNativeApp()).toBe(false));
```

- [ ] **Step 2: Run to see it fail** — `npm test`; Expected: FAIL (`./platform` not found).

- [ ] **Step 3: Add Capacitor.** With `PATH=/opt/node24/bin:$PATH`: install the three packages, write
  `capacitor.config.ts` (app id, app name, web folder from Global Constraints), `npm run build`, then
  `npx cap add android`. Implement `platform.ts`. Hide the "Print or save as PDF" action on both payslip pages
  when `isNativeApp()`.

- [ ] **Step 4: Versions and signing in Gradle.** In the app module: `versionCode` from env `VERSION_CODE`
  (default 1), `versionName` from env `VERSION_NAME` (default `apps/web/package.json`'s version). A `release`
  signing config used only when env `ANDROID_KEYSTORE_FILE` is set, reading `ANDROID_KEYSTORE_PASSWORD`,
  `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Without it, release builds stay unsigned and debug builds are
  unaffected.

- [ ] **Step 5: Workflows.**
  - `android.yml`: triggers on pull requests touching `apps/web/**` or itself, pushes to `dev` with the same
    paths, and `workflow_dispatch`. One job on `ubuntu-latest` (its preinstalled Android SDK): checkout, Node 24
    with npm cache, `npm ci`, `npm run build`, `npx cap sync android`, Java 21 (temurin), then in
    `apps/web/android`: `./gradlew assembleDebug` with `VERSION_CODE=${{ github.run_number }}` and
    `VERSION_NAME` from `package.json`; upload `app/build/outputs/apk/debug/app-debug.apk` as
    `payroll-debug-apk`. Release step only when not a pull request and `ANDROID_KEYSTORE_BASE64` is set (test it
    through an env value, since `secrets` can't be used in `if`): decode the keystore to
    `$RUNNER_TEMP/upload.jks`, set `ANDROID_KEYSTORE_FILE` and the three other values from secrets,
    `./gradlew bundleRelease`, upload `app/build/outputs/bundle/release/app-release.aab` as
    `payroll-release-aab`.
  - `web-check.yml` and `deploy-test.yml`: `node-version: 24`.

- [ ] **Step 6: Run the checks you can run here**

Run: `cd apps/web && npm test && npm run build && PATH=/opt/node24/bin:$PATH npx cap sync android && python3 -c "import yaml; [yaml.safe_load(open(f)) for f in ['../../.github/workflows/android.yml','../../.github/workflows/web-check.yml','../../.github/workflows/deploy-test.yml']]"`
Expected: tests PASS, build succeeds, sync prints "Sync finished", YAML loads. The Gradle build is proven by the
`android` run on the PR (Task 6).

- [ ] **Step 7: Commit**

```bash
git add apps/web .github/workflows
git commit -m "Package the web app as an Android app with Capacitor and build it in CI"
```

---

### Task 5: Privacy page and documentation

**Files:**
- Create: `apps/web/public/privacy.html`
- Modify: `README.md`, `CLAUDE.md`

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces: `https://gokulbharathi04.github.io/Payroll/privacy.html` once deployed.

- [ ] **Step 1: Privacy page.** A standalone HTML page (no app code, readable on a phone), title "Payroll app
  privacy policy" and a "Last updated" date. It covers, in plain words: what the app shows (your employee details
  and payslips, provided by your employer); what it keeps on your phone (your sign-in session, removed when you
  sign out); who can see your data (your employer's owner and payroll staff; Pick your Pixel runs the service for
  them); no ads, no tracking, no selling of data; that a later version will use your location and a photo only
  at the moment you mark attendance, and will ask first; how to get your login removed (ask your payroll team);
  contact `queries@pickurpixel.com`. Mark it in the commit message as needing the user's review before it goes on
  the Play listing.

- [ ] **Step 2: README.** Add "Android app": how a tester installs the debug APK from a workflow run's artifacts;
  the release steps from spec 5.5, with the upload key commands
  `keytool -genkeypair -v -keystore payroll-upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000`
  and `base64 -w0 payroll-upload.jks` (the output is `ANDROID_KEYSTORE_BASE64`); the four secret names; where the
  `.aab` appears; Data safety answers for this release (collected: user IDs, for sign-in and account management,
  required; encrypted in transit; not shared with third parties; deletion through the employer's payroll staff;
  no location, photos, contacts or device identifiers yet), noting they must be checked against Play's current
  form; the privacy policy address.

- [ ] **Step 3: CLAUDE.md.** Add "Employee access": employees read only their own payslips from approved and locked
  runs (`private.my_payslip_ids()`), printed lines only, their worked days and own photo; no writes. Add "Android
  app": Capacitor 9 in `apps/web` (`apps/web/android` is generated; hand edits only in the app module's Gradle
  file), Node 24, `android.yml` builds the debug APK and, with the four secrets, the release bundle; release
  uploads are by hand.

- [ ] **Step 4: Check the page** — open `apps/web/dist/privacy.html` after `npm run build` and confirm it's in the
  build output. Expected: present, no script tags.

- [ ] **Step 5: Commit**

```bash
git add apps/web/public/privacy.html README.md CLAUDE.md
git commit -m "Add the app's privacy policy page (wording to be reviewed) and document employee access and Android builds"
```

---

### Task 6: Apply to payroll-dev, open the PR, check by hand

**Files:**
- Rename: `supabase/migrations/*_employee_self_access.sql` to the recorded version

**Interfaces:**
- Consumes: everything above.
- Produces: the release on payroll-dev, the test site and an installable APK.

- [ ] **Step 1: Apply the migration** to payroll-dev (`rfhiuyhnmtvovfpdgbjo`) with the Supabase MCP
  `apply_migration` (name `employee_self_access`), rename the file to the version `list_migrations` shows, and
  confirm the list matches `ls supabase/migrations` one-to-one. Commit the rename:

```bash
git add supabase/migrations
git commit -m "Record the applied version of the employee access migration"
```

- [ ] **Step 2: Check security** with `get_advisors` (security). Expected: no new warnings beyond the known ones.

- [ ] **Step 3: Push and open the PR** into `dev`. Expected: `db-check`, `web-check` and `android` pass; the
  `android` run has a `payroll-debug-apk` artifact. Merging waits for the user's go-ahead (it publishes the test
  site).

- [ ] **Step 4: Check by hand on the test site** after merging, in a fresh organisation with sample data and a
  login code:
  1. Owner creates Rajesh Kumar's portal login; signing in as him shows Home with the locked month's payslip and a
     menu of Home, Payslips, Profile.
  2. Payslips lists one month; the payslip looks like the office one, without the working table.
  3. Owner approves last month: Rajesh sees two. Owner reopens it: back to one.
  4. Opening Suresh Babu's payslip address as Rajesh shows "This payslip isn't available."
  5. Profile shows details with the bank account and PAN cut to the last 4 digits; a new joiner with no photo or
     bank details shows "—" and no broken image, and "No payslips yet" on Home.
  6. The office payslip page looks as before.
  7. `privacy.html` opens without signing in.

- [ ] **Step 5: Check the APK** from the PR's `android` run on an Android phone: it installs and opens; Rajesh can
  sign in with his PIN; steps 1–3 behave as on the website; there's no print button; the phone's back button goes
  from a payslip to the list and from the list to Home.
