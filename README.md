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
| `supabase/functions/` | Edge Functions (`manage-users` creates and resets logins) |
| `apps/web/` | The web app |

## How a payroll works

1. **Salary structures** list the rules in order: earnings (Basic, DA, HRA, overtime, incentive, tips),
   gross pay, deductions (Professional tax, advance recovery, parcel bill deductions) and net pay.
2. **Employees** have a contract: a structure, monthly or daily pay, and amounts for the contract rules.
3. A **payroll run** for a month creates a payslip for everyone with a contract. Enter unpaid days, overtime
   hours and the month's amounts, calculate, approve, then lock once salaries are paid.
4. **Payslips** can be printed or saved as PDF; the run gives a salary register and a bank transfer file.
5. **Team and employee logins**: the owner gives office staff a role (owner, payroll, front desk, supervisor or
   device) in Settings > Team, and payroll staff can create a portal login for each employee (username like
   `aasife-e0007`, 6-digit PIN). Everyone chooses a new password or PIN at first sign-in.
