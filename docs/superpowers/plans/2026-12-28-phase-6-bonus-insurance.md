# Bonus Rounds and Insurance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner and payroll work out bonuses with their own formula and pay them through payroll, and keep the staff group insurance.

**Architecture:** A bonus round holds its inputs, its formula as a checked expression tree, and one entry per person. `private.calculate_payslip` reads approved entries for the month (as it reads parcel bills), so nothing is copied to `payslip_inputs`. Insurance is two tables plus a cost by outlet that only the overview shows.

**Tech Stack:** Postgres, React. No new packages: the formula parser is about 80 lines (`lib/formula.ts`), because `jsep` knows neither `RATE%` nor `and`/`or` as words.

**Spec:** `docs/superpowers/specs/2026-12-18-payroll-expansion-design.md`, sections 9.10 and 9.11. PF and ESI (9.9) are the second part of phase 6, in their own plan.

## Decisions

- Pixie's later rules win over the design: employees see no insurance screen, only the "Bonus" line on their payslip. Owner and payroll only; managers never see amounts.
- Pay months follow the payroll dates: a round can be approved or reopened only on the 1st to 15th, for last month's or this month's payroll (`private.check_payroll_month`). Drafts can be prepared on any day.
- A round is `draft` or `approved`. Paid is worked out per person: `payslip_id` in a locked payroll, or `paid_on` when paid outside payroll. An entry belongs to at most one of them.
- Period and pay month are whole months. Pay inputs count approved and locked payrolls only; the page names months in the period that aren't approved yet.
- A person who left before the pay month, or whose salary structure has no bonus rule, is paid from the round: a bank file, a printed slip and a paid date.
- A salary structure needs a rule with input code `BONUS` (an earning). The run warns when a bonus has none. Payroll-dev's structures don't have one yet.
- A bonus is never negative and is rounded to the rupee. A typed input without a value leaves the amount empty, and the round can't be approved.
- Insurance premium goes into labour cost on the overview only: per day of the policy, by each person's own share if set, the rest equally by covered days.
- The owner is reminded once, 30 days before a policy ends or on the first day after that, between 10 am and 6 pm, unless a later policy of the same kind exists.

## Global Constraints

- New migration files only. RLS on every table, explicit grants, `set search_path = ''`. Written only by functions.
- Nothing typed by a person is ever run as code or SQL.
- Amounts `numeric(14,2)`. UI text in plain words, ₹ in Indian format, DD MMM YYYY.

## Review Focus

- A formula that divides by zero for one person, or an `if` that guards against it.
- A bonus paid outside payroll, and the same bonus in a payroll: never both.
- A payroll already approved for the pay month when the round is approved; a payroll run deleted or reopened after.
- Inputs changed or removed after amounts were typed in.
- Insurance: a person covered for part of the policy; a policy with nobody covered; overlapping covers.
- Another organisation, a manager, the front desk and an employee: no access.

## Tasks

### Task 1: Insurance in the database (`..._insurance.sql`, `insurance.test.sql`)

- [ ] `insurance_policies`, `insurance_covers` (`id`, no overlap per policy and person).
- [ ] `save_insurance_policy`, `delete_insurance_policy`, `add_insurance_covers(p_policy_id, p_employee_ids uuid[], p_from date) returns integer`, `save_insurance_cover`, `delete_insurance_cover`, `insurance_cost_by_outlet(p_organisation_id, p_month) returns table (outlet_id, people, cost)`.
- [ ] Reminder kind `insurance_renewal`.

### Task 2: Bonus in the database (`..._bonus.sql`, `bonus.test.sql`)

- [ ] `bonus_rounds` (with `inputs jsonb`), `bonus_entries`.
- [ ] `private.formula_text(tree, codes)` checks and writes out a tree; `private.eval_formula(tree, inputs)` works it out.
- [ ] `save_bonus_round`, `calculate_bonus_round`, `save_bonus_entry`, `approve_bonus_round`, `reopen_bonus_round`, `delete_bonus_round`, `set_bonus_paid`.
- [ ] `private.calculate_payslip` adds the bonus to the `BONUS` input rule; `payroll_run_warnings` gets `no_bonus_rule`; sample structures get the rule.

### Task 3: Screens

- [ ] `lib/formula.ts` (parser, tests), `lib/bonus.ts`, `pages/Bonuses.tsx`, `pages/BonusRound.tsx`, `pages/Insurance.tsx`, menu, overview, reminders for owners.
- [ ] CLAUDE.md and README. Try it in a browser.
