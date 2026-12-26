# Payroll dates and the Manager role

Design, 26 Dec 2026. Asked for by Pixie on 26 Dec 2026. It adds to `2026-12-18-payroll-expansion-design.md` and
wins where the two differ.

## What was asked

1. Payroll details can be added and edited only from the 1st to the 15th of a month. Payroll runs can't be built for
   earlier dates. Each mistake gets its own error.
2. What each kind of user can open: the Owner everything; a Manager requests OT for others and adds employees but
   can't create payroll runs or approve amounts; an employee only sees their own payslip, requests leave and marks
   attendance.

## Decided (Pixie, 26 Dec 2026)

- From the 1st to the 15th, **last month's and this month's** payroll can be created and edited.
- **Manager is a new role** next to Supervisor.
- **Owner and Payroll approve overtime**; Managers only request it. Supervisors mark and correct attendance and set shifts.

## Payroll dates

"Today" is the date in India, taken from the server.

| Case | Message (code) |
|---|---|
| The payroll is locked | as before |
| Older than last month | November 2026 is too old to change. Only December 2026 and January 2027 can be worked on now. (PR002) |
| A month that hasn't started | February 2027 hasn't started yet. … (PR003) |
| The 16th to the end of the month | Payroll can be added or changed only from the 1st to the 15th. It opens again on 01 Feb 2027. (PR001) |

- Covers: creating or deleting a run, adding employees to it, attendance, monthly amounts, uploads and reopening.
- Doesn't cover (call): calculating, approving and locking. They finish work already entered, and salaries may be paid
  after the 15th. Parcel bills, chits, deduction switches, employees and contracts aren't payroll run details, so they
  stay open all month.
- Nobody can get around it, the owner included (call: "not more than that").
- Browsers lose direct write access to attendance and monthly amounts, so the check can't be skipped.

## Who can open what

| | Owner | Payroll | Manager | Supervisor | Front desk | Employee |
|---|---|---|---|---|---|---|
| Settings and team | ✓ | outlets, slabs | | | | |
| Payroll runs, pay, approvals | ✓ | ✓ | | | | |
| Add employees | ✓ | ✓ | own outlets | | | |
| Chits and parcel bills | ✓ | ✓ | | | ✓ | |
| Own payslip and profile | | | if also an employee | if also an employee | if also an employee | ✓ |
| Attendance for others (phase 4) | ✓ | ✓ | read | mark and correct | | |
| Request OT for others (phase 4) | ✓ | ✓ | ✓ | | | |
| Approve OT (phase 4) | ✓ | ✓ | | | | |
| Request leave, mark attendance (phase 4) | | | | | | ✓ |

- A manager is given outlets, like a supervisor. They see their outlets' staff (name, number, designation, department,
  phone, joining date) and add people with those details. Pay, bank and ID details are filled in by payroll, and a new
  person shows "No pay set" until then.
- Employees no longer see their chits or choose salary or desk in the portal (this changes sections 9.5, 9.6 and 11 of
  the main design). The front desk does it.
- Leave requests were a non-goal; they join phase 4.

## Approaches

- **Fixed access per role (picked):** as described in the request, enforced by the database.
- **Tick boxes per role in Settings:** more flexible, but every screen and rule would need checking against settings that can
  be combined in unsafe ways, such as a manager who sees salaries.

## Added after code review (26 Dec 2026)

- Pixie chose: a payroll from an older month that was never approved can be deleted. It could otherwise block later months.
- From the 16th, last month's payroll says corrections go into this month's payroll as arrears, because it won't open again.
- Reopening a payroll takes it back to draft, so it is calculated again before it is approved.
