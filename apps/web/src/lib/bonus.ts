import { addDays, isoDay } from './format';
import type { FormulaNode } from './formula';

export type AutoSource = 'DAYS_PRESENT' | 'PAID_DAYS' | 'WAGES_EARNED' | 'GROSS_EARNED' | 'BASIC_DA_EARNED' | 'MONTHS_OF_SERVICE' | 'MONTHS_IN_PERIOD';
export type BonusInput = { code: string; label: string; kind: 'auto'; source: AutoSource } | { code: string; label: string; kind: 'typed'; default: number | null };
export type BonusRound = {
  id: string; organisation_id: string; name: string; period_from: string; period_to: string; pay_month: string; inputs: BonusInput[]; formula: FormulaNode; formula_text: string;
  status: 'draft' | 'approved'; calculated_at: string | null; approved_at: string | null;
};
export type BonusEntry = {
  round_id: string; employee_id: string; inputs: Record<string, number | null>; amount: number | null; override_amount: number | null; override_note: string | null;
  included: boolean; payslip_id: string | null; paid_on: string | null; payslips: { payroll_runs: { status: string } | null } | null;
};

export const SOURCES: { value: AutoSource; label: string }[] = [
  { value: 'DAYS_PRESENT', label: 'Days present (attendance)' },
  { value: 'PAID_DAYS', label: 'Paid days' },
  { value: 'WAGES_EARNED', label: 'Wages earned (by the wage rules)' },
  { value: 'GROSS_EARNED', label: 'Gross pay earned' },
  { value: 'BASIC_DA_EARNED', label: 'Basic and DA earned' },
  { value: 'MONTHS_OF_SERVICE', label: 'Months of service' },
  { value: 'MONTHS_IN_PERIOD', label: 'Months in the period' },
];

export const TEMPLATES: { key: string; label: string; help: string; inputs: BonusInput[]; formula: string }[] = [
  { key: 'fixed', label: 'Same amount for everyone', help: 'A festival amount, the same for all.',
    inputs: [{ code: 'AMOUNT', label: 'Amount', kind: 'typed', default: null }], formula: 'AMOUNT' },
  { key: 'attendance', label: 'By days present', help: 'An amount for the full period, cut by days present, with a rating for each person.',
    inputs: [{ code: 'DAYS_PRESENT', label: 'Days present', kind: 'auto', source: 'DAYS_PRESENT' }, { code: 'FULL_DAYS', label: 'Days for the full amount', kind: 'typed', default: null },
      { code: 'AMOUNT', label: 'Full amount', kind: 'typed', default: null }, { code: 'RATING', label: 'Rating', kind: 'typed', default: 1 }],
    formula: 'round(min(DAYS_PRESENT / FULL_DAYS, 1) * AMOUNT * RATING)' },
  { key: 'percent', label: 'Percentage of wages', help: 'For a statutory bonus: fill in the monthly wage limit and the percentage from the current rules.',
    inputs: [{ code: 'WAGES', label: 'Wages earned', kind: 'auto', source: 'WAGES_EARNED' }, { code: 'MONTHS', label: 'Months in the period', kind: 'auto', source: 'MONTHS_IN_PERIOD' },
      { code: 'WAGE_LIMIT', label: 'Monthly wage limit', kind: 'typed', default: null }, { code: 'RATE', label: 'Percentage', kind: 'typed', default: null }],
    formula: 'round(min(WAGES, WAGE_LIMIT * MONTHS) * RATE%)' },
];

// Null while an input is missing.
export const finalAmount = (e: BonusEntry): number | null =>
  !e.included ? 0 : e.override_amount !== null ? Number(e.override_amount) : e.amount === null ? null : Number(e.amount);

export type EntryState = 'none' | 'waiting' | 'in_payroll' | 'approved' | 'paid' | 'paid_outside';
export function entryState(e: BonusEntry): EntryState {
  if (!finalAmount(e)) return 'none';
  if (e.paid_on) return 'paid_outside';
  const run = e.payslips?.payroll_runs?.status;
  return !run ? 'waiting' : run === 'locked' ? 'paid' : run === 'approved' ? 'approved' : 'in_payroll';
}

export const paidOutside = (left: string | null, payMonth: string) => left !== null && left < payMonth;

const WORDS = ['AND', 'OR', 'IF', 'MIN', 'MAX', 'ROUND'];
// "Rating (1 to 5)" → RATING_1_TO_5
export function codeFrom(label: string, taken: string[]): string {
  let base = label.toUpperCase().replace(/[^A-Z0-9]+/g, '_').replace(/^_+|_+$/g, '');
  if (!/^[A-Z]/.test(base)) base = `X_${base}`;
  base = base.slice(0, 17).replace(/_+$/, '');
  let code = base;
  for (let n = 2; WORDS.includes(code) || taken.includes(code); n++) code = `${base}_${n}`;
  return code;
}

const nextMonth = (m: string) => `${addDays(m, 31).slice(0, 7)}-01`;
export const monthEnd = (m: string) => addDays(nextMonth(m), -1);
// First days of the months from `back` before today's to `ahead` after it.
export function monthsAround(today: string, back: number, ahead: number): string[] {
  const [y, m] = today.split('-').map(Number);
  return Array.from({ length: back + ahead + 1 }, (_, i) => isoDay(new Date(y, m - 1 - back + i, 1)));
}
// Months of the period with no payroll, or with one that isn't approved yet: their pay isn't counted.
export function monthsWithoutPayroll(from: string, to: string, runs: { period_month: string; status: string }[]): string[] {
  const out: string[] = [];
  for (let m = from; m <= to; m = nextMonth(m)) {
    const these = runs.filter(r => r.period_month === m);
    if (these.length === 0 || these.some(r => r.status !== 'approved' && r.status !== 'locked')) out.push(m);
  }
  return out;
}
