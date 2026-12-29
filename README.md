# Payroll

Monthly payroll for restaurants: employees and their pay, attendance and overtime, salary rules, payslips and
bank transfer files. Built on Supabase with a React web app.

PF and ESI are worked out in a separate system and are not part of this app.

## Run the web app

```
cd apps/web
npm install
npm run dev
```

Open http://localhost:5173, create an account, set up your restaurant and choose **Load sample data** on the
overview to see two months of payroll for ten staff.

The app talks to the `payroll-dev` Supabase project by default. To use another project, copy
`apps/web/.env.example` to `apps/web/.env.local` and change the values.

## What's here

| Path | What it is |
|---|---|
| `supabase/migrations/` | Database schema, rules engine and sample data |
| `supabase/tests/database/` | pgTAP tests |
| `supabase/functions/` | Edge Functions (`manage-users` creates and resets logins, `clean-up-photos` deletes old attendance photos, `send-reminders` sends reminders) |
| `apps/web/` | The web app |

## How a payroll works

1. **Salary structures** list the rules in order: earnings (Basic, DA, HRA, overtime, incentive, tips),
   gross pay, deductions (Professional tax, advance recovery, parcel bill deductions) and net pay.
2. **Employees** have a contract: a structure, monthly or daily pay, and amounts for the contract rules.
3. A **payroll run** for a month creates a payslip for everyone with a contract. Enter unpaid days, overtime
   hours and the month's amounts, calculate, approve, then lock once salaries are paid.
4. **Payslips** can be printed or saved as PDF; the run gives a salary register and a bank transfer file.
   Only the owner and payroll see payslips. Employees see their salary and chit amount for each month.
5. **Team and employee logins**: the owner gives office staff a role (owner, payroll, front desk, manager or supervisor)
   in Settings > Team, and payroll staff can create a portal login for each employee (username like
   `aasife-e0007`, 6-digit PIN). Everyone chooses a new password or PIN at first sign-in.

### Dates, deductions and chits

- Payroll can be added or changed only from the 1st to the 15th, for last month and this month. Approving and locking
  work on any day.
- Deductions stop at half of the month's wages. What doesn't fit is carried to the next month, and the payslip says so.
- The front desk (and the owner and payroll) enter parcel bills and run chits: tickets, EMIs, receipts and who has taken
  the chit. An EMI can come off an employee's salary or be paid at the desk.
- When a chit is finished, the front desk asks to close it from the "⋯" menu on its page. The owner approves or declines.
- A manager sees the staff at their outlets, without pay, and can add new ones.
- Everyone has a job role from Settings > Job roles. Transfers and days at another outlet are on the employee's page, and
  the overview shows labour cost by outlet.

### Bonus and insurance

1. Add a bonus rule to each salary structure once: an earning of the type "Entered each month" with input code `BONUS`.
2. Bonuses > New bonus: choose the months it is for and the payroll it is paid with, pick a starting formula and change it.
3. Work out the amounts, type ratings or change single amounts, then approve (1st to 15th). Calculate that month's
   payroll and the bonus is on the payslips. People who left are paid from the bonus page, with a bank file and a slip.
4. Insurance: keep each group policy, its document and who it covers. The page points out staff without cover, and the
   overview adds the premium to the labour cost.

### Attendance, overtime and leave

1. Settings > Outlets: set each outlet's location. Settings > Attendance: choose the month payroll starts using attendance.
2. Attendance > Shifts and days off: add shifts, give them to staff, and plan weekly offs and holidays. People without a
   shift aren't tracked, and their unpaid days are typed in as before.
3. Employees mark in and out on their own phone, with a photo and their location. A mark away from the outlet waits for
   the supervisor. Supervisors can also mark for someone or correct a day.
4. Managers and supervisors request overtime for staff at their outlets, and the owner or payroll decides. Employees request
   leave: their outlet's manager or supervisor approves it first, then the owner or payroll, who marks it paid or unpaid. It goes
   straight to the owner or payroll when the outlet has no manager or supervisor, or one of them is asking.
5. Calculating the payroll takes unpaid days from attendance. Overtime is paid separately from the overtime report, or on the
   payslip if the owner turns that on.

Staff without a phone mark on one kept at the outlet. The owner adds it in Settings > Team > Add outlet phone and signs it in
once. Give each person a 4-digit PIN in Attendance > PINs; they type their employee number and PIN on that phone.

Photos are deleted after 90 days, or the days set in Settings > Attendance. This needs a one-time setup in each Supabase
project: deploy `clean-up-photos` without JWT checks, then run
`insert into private.app_settings values ('functions_url', 'https://<project ref>.supabase.co/functions/v1');`

Marking works in the browser and in the Android app. The phone asks for the camera and location the first time. To keep an outlet
phone on the marking screen, use Android's own screen pinning (Settings > Security > App pinning) and keep it on charge.

## Android app

The Android app (`com.pickurpixel.payroll`) is the web app in `apps/web`, packaged with Capacitor. It uses the
payroll-dev project, so test it with test organisations only.

### Install a test build

1. Open a finished run of the `android` workflow under Actions and download `payroll-debug-apk`. You need to be
   signed in to GitHub.
2. Unzip it and open `app-debug.apk` on the phone. Allow installs from that app when Android asks.
3. To install a newer test build, uninstall the old one first: each test build is signed with a different key.

### Reminders

People turn reminders on themselves, on Home. Setting them up in a project takes:

1. A free Firebase project with an Android app named `com.pickurpixel.payroll`. Its `google-services.json` goes in the
   repository secret `GOOGLE_SERVICES_JSON`; the app is built without reminders until it is there.
2. The Edge Function secret `FCM_SERVICE_ACCOUNT` (the whole JSON of a Firebase service account key).
3. `send-reminders` deployed without JWT checks, and `functions_url` set as for photos.

Browsers work without Firebase. Within 5 minutes the function makes a key pair for them and keeps it in
`private.app_settings` (`vapid_keys`). If that row is deleted, everybody using a browser has to turn reminders on again.

### Release to Google Play

1. Create a Google Play developer account. An organisation account needs business verification and a D-U-N-S
   number. A new personal account must run a closed test with at least 12 testers for 14 days in a row before the
   app can go public.
2. Create the upload key once and keep the file and its passwords somewhere safe, never in this repository:

   ```bash
   keytool -genkeypair -v -keystore payroll-upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000
   base64 -w0 payroll-upload.jks
   ```

3. Add these repository secrets: `ANDROID_KEYSTORE_BASE64` (the output of the `base64` command),
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` (`upload`) and `ANDROID_KEY_PASSWORD`.
4. Push to `dev` or run the `android` workflow by hand. The signed `.aab` is in the run's `payroll-release-aab`
   artifact.
5. In Play Console, create the app, fill in the listing and the Data safety form, upload the `.aab` to closed
   testing and invite the testers.

The privacy policy address is `https://gokulbharathi04.github.io/Payroll/privacy.html`.

Before the first upload to Google Play:

- Data safety form: the app includes the office screens, so declare what they collect too. That is names, email
  addresses, user IDs, phone numbers, bank details, government ID numbers, photos and ID card files. Marking attendance
  collects precise location and a photo, only while the app is open. Data is encrypted in transit, and there is no contacts
  or advertising data. Check the answers against Play's
  current form.
- Play's rules on account creation and privacy policies: the app offers "Create account" but has no way to delete an
  account, and it doesn't link to the privacy policy. Check the current rules, then add both or hide account
  creation in the app.
- If CAPTCHA is on, allow the hostname `localhost` in Turnstile, because the app's pages run there.
- In the app, CSV downloads and links in sign-up or password reset emails are untested. Use the website for those.
