# Employee app, first release: payslips and profile, on the web and Android

Status: approved approach (19 Dec 2026). Builds on `2026-12-18-payroll-expansion-design.md` (the main design):
sections 9.2 (team logins), 9.8 (employee portal and Android app) and 11 (who can do what).

## 1. Why

Staff should see their own payslips and details on their phones without asking the office. The main design puts
the employee portal in phase 4 and the Android app in phase 5, after attendance. This release moves a small part of
both forward, to straight after phase 1 (team logins):

- Staff get something useful early: payslips already exist in the system, so they only need a way to read their own.
- A new personal Google Play account must run a closed test with at least 12 testers for 14 days in a row before
  the app can go public. Starting that clock now means the store is ready when attendance arrives.
- PIN sign-in gets tried on the cheap Android phones staff actually use, before attendance depends on it.

Attendance, overtime, chits and reminders arrive later as updates to the same app.

## 2. Goals, non-goals, anti-goals

Goals:

- An employee who signs in (phase 1 login, `<code>-<employee no>` and a PIN) sees a home page with their latest
  payslip, a list of their payslips, each payslip in the same layout as the office one, and their own details.
- The same screens on the website and in an Android app, `com.pickurpixel.payroll`, built from the same code.
- GitHub Actions builds an installable test APK for every change, and a signed release bundle for the Play Store
  once the signing key is stored as repository secrets.
- A privacy policy page anyone can open, for the Play Store listing.

Non-goals (later phases, as in the main design): attendance marking, overtime requests, chits, insurance, the
per-employee deductions screen, reminders and push notifications, outlet device mode, location and camera, an
iPhone app, profile change requests, working offline, uploading to the Play Store from CI.

Anti-goals:

- An employee seeing anyone else's pay, or a payslip from a payroll that hasn't been approved.
- The app and the website behaving differently.
- The signing key, its passwords or any other secret in the repository (it's public).

## 3. Constraints

- Needs phase 1 merged into `dev`: employee logins and forced PIN change, `employees.user_id`,
  `private.my_employee_ids()` (active employees linked to the signed-in user), the `employees_select_self`
  policy, `private.my_organisation_ids()` including employees' organisations, and the role-aware shell
  (`OrgContextValue` with `roles`, `employee`, `access`; `canRunPayroll`; `Home.tsx`).
- Database rules from `CLAUDE.md`: new migration files only, explicit grants, RLS on every table, pgTAP tests for
  every new rule, especially isolation between organisations.
- The Android SDK can't be downloaded in the build workspace, so Android builds run only in GitHub Actions. The
  Android project itself (`apps/web/android`) is generated with the Capacitor CLI and committed.
- Capacitor 9 is the current release. It needs Node 24, and the Android target SDK is fixed by the Capacitor
  version, which meets Google Play's Android 16 (API 36) minimum for new apps.
- The app is built with the same Supabase values as the website. Until a production project exists, it talks to
  payroll-dev, so the closed test uses test organisations, not real staff pay.

## 4. Approaches

1. **Keep the main design's order.** The Android app ships once, complete, after attendance (phase 5). Staff wait
   the longest, and the Play Store's 14-day test starts late.
2. **Starter app straight after phase 1 (chosen).** Employee payslip and profile screens, wrapped as the Android
   app, with a closed test running while phases 2 to 4 are built. Costs: a small part of phase 4 moves earlier,
   and there are two store releases instead of one.
3. **Attendance first, before job roles and transfers.** Attendance would need reworking when transfers arrive
   (it picks the outlet an employee may mark at), and it wouldn't reach staff any sooner.

The user chose 2 on 19 Dec 2026.

## 5. Design

### 5.1 Who sees what (one migration)

- `private.my_payslip_ids() returns setof uuid`, security definer: payslips of `private.my_employee_ids()` whose
  payroll run is `approved` or `locked`. Executable by `authenticated`, like the other private helpers.
- New select policies for `authenticated`, added alongside the existing payroll-staff policies (Postgres allows a
  row if any policy allows it):
  - `payslips_select_self`: `id in (select private.my_payslip_ids())`.
  - `payslip_lines_select_self`: `on_payslip and payslip_id in (select private.my_payslip_ids())`. Employees see
    the lines printed on their payslip, not the working lines.
  - `payslip_worked_days_select_self`: `payslip_id in (select private.my_payslip_ids())`.
- No employee access to `payroll_runs`, `payslip_inputs`, contracts, structures or rules. The employee screens
  don't need them: being in the list already means the payroll is approved.
- Storage: `employee_files_select_self` on `storage.objects`: bucket `employee-files`, name
  `<organisation_id>/<own employee id>/photo-…`. Own photo only, not the ID card.
- Office access is unchanged: owner and payroll still see everything in their organisation.

### 5.2 Employee screens (web app)

For a signed-in user who can't run payroll (phase 1 shows them only Home), the menu becomes Home, plus Payslips and
Profile when they're linked to an employee in the current organisation. Owners and payroll staff who are also
employees keep the office screens and find their payslip there.

| Route | Screen |
|---|---|
| `#/` | Home (phase 1's page). For an employee: the latest payslip (month, net pay, "View payslip"), or "No payslips yet. They appear here once your payroll is approved." |
| `#/my/payslips` | Their payslips, newest first: month, net pay, paid days. |
| `#/my/payslips/<id>` | The payslip, same layout as the office payslip. No "how this was worked out" table and no draft warning. "Print or save as PDF" on the website only. |
| `#/my/profile` | Photo, name, employee no, outlet, designation, department, date of joining, phone, bank account (last 4 digits), IFSC, PAN (last 4), UAN, ESI number. "To change any of these, ask your payroll team." |

The payslip layout moves into one shared component used by both the office page and the employee page, so they
can't drift apart.

### 5.3 Privacy policy

`apps/web/public/privacy.html`: a static page published with the website, so it has a fixed address for the Play
listing. Plain words: what the app shows (your employee details and payslips), what it stores on the phone (your
sign-in session), who can see your data (your employer's payroll staff), no ads and no tracking, and a contact
address (queries@pickurpixel.com). It says that later versions will use location and a photo when marking
attendance, and how. The user reviews the wording before it goes on the Play listing.

### 5.4 Android app

- Capacitor 9 (`@capacitor/core`, `@capacitor/cli`, `@capacitor/android`) in `apps/web`. `capacitor.config.ts`:
  app id `com.pickurpixel.payroll`, app name "Payroll", web folder `dist`. The Vite build already uses relative
  paths (`base: './'`), so it runs unchanged inside the app.
- No native plugins in this release. The Android back button follows the app's history (hash routes), which is
  Capacitor's default.
- Inside the app, the web code knows it's running natively (`Capacitor.isNativePlatform()`) and hides "Print or
  save as PDF", since printing isn't available there.
- Version: `versionName` from `apps/web/package.json`, `versionCode` from the GitHub Actions run number, so every
  build can be uploaded.
- Workflow `android.yml`:
  - On pull requests touching `apps/web/**` and on pushes to `dev`: Node 24, `npm ci`, web build, `npx cap sync
    android`, Java 21, `./gradlew assembleDebug`; the debug APK is kept as a run artifact for testers to install.
  - When the repository secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and
    `ANDROID_KEY_PASSWORD` exist, on pushes to `dev` and on manual runs: also `./gradlew bundleRelease`, signed
    with that key; the `.aab` is kept as a run artifact. The user uploads it to the Play closed testing track by
    hand.
- `web-check.yml` moves to Node 24 as well, so both workflows build the web app the same way.

### 5.5 Release steps for the user (documented in the README)

1. Create a Google Play developer account. An organisation account (Pick your Pixel) skips the 12-tester rule
   but needs business verification and a D-U-N-S number.
2. Create the upload key once (`keytool` command in the README), keep it safe, and add it and its passwords as the
   four repository secrets. Play App Signing holds the real signing key, so a lost upload key can be replaced.
3. Create the app in Play Console, fill in the listing, the privacy policy address and the Data safety form (the
   README lists the answers for this release), upload the `.aab` to closed testing, and invite at least 12 testers.

## 6. Calls made here (please check)

1. The deductions screen waits for phase 2: until then deductions come from the salary structure, and they're
   already shown on each payslip.
2. The location and photo notice waits for phase 4: this release collects neither.
3. Employees see only the lines printed on their payslip, not the working lines.
4. Employees who have left lose access, as phase 1 decided (`my_employee_ids()` returns active employees only).
5. The profile shows the employee's own photo, not their ID card.
6. App name "Payroll" on the phone's home screen, with Capacitor's default icon until the user provides one.
7. No automatic upload to the Play Store; the user uploads the release bundle by hand.

## 7. Left to the builder

- Screen layouts and component split, following `components/ui.tsx` and the writing style.
- Test names and fixtures, index choices, error wording.
- Gradle and workflow details beyond what's fixed above.

## 8. Open, not decided here

- A production Supabase project before real staff use the app.
- Who the 12 or more closed testers will be, and which Play account type to use.
- Whether people who have left should keep reading their old payslips.
- The app icon and the store listing text and images.
