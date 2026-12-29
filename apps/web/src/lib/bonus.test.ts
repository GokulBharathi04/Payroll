import { expect, test } from 'vitest';
import { codeFrom, entryState, finalAmount, monthEnd, monthsAround, monthsWithoutPayroll, paidOutside, type BonusEntry } from './bonus';

const entry = (o: Partial<BonusEntry>): BonusEntry => ({
  round_id: 'r', employee_id: 'e', inputs: {}, amount: 1000, override_amount: null, override_note: null, included: true, payslip_id: null, paid_on: null, payslips: null, ...o,
});
const inRun = (status: string) => ({ payslip_id: 'p', payslips: { payroll_runs: { status } } });

test('an override wins, and someone left out gets nothing', () => {
  expect(finalAmount(entry({}))).toBe(1000);
  expect(finalAmount(entry({ override_amount: 0 }))).toBe(0);
  expect(finalAmount(entry({ amount: null }))).toBeNull();
  expect(finalAmount(entry({ included: false }))).toBe(0);
});
test('where a bonus is', () => {
  expect(entryState(entry({ included: false }))).toBe('none');
  expect(entryState(entry({ amount: 0 }))).toBe('none');
  expect(entryState(entry({}))).toBe('waiting');
  expect(entryState(entry(inRun('calculated')))).toBe('in_payroll');
  expect(entryState(entry(inRun('approved')))).toBe('approved');
  expect(entryState(entry(inRun('locked')))).toBe('paid');
  expect(entryState(entry({ paid_on: '2027-03-01' }))).toBe('paid_outside');
});
test('people who left before the pay month are paid from the round', () => {
  expect(paidOutside('2027-02-28', '2027-03-01')).toBe(true);
  expect(paidOutside('2027-03-05', '2027-03-01')).toBe(false);
  expect(paidOutside(null, '2027-03-01')).toBe(false);
});
test('a code from a name', () => {
  expect(codeFrom('Rating (1 to 5)', [])).toBe('RATING_1_TO_5');
  expect(codeFrom('Rating', ['RATING'])).toBe('RATING_2');
  expect(codeFrom('5 stars', [])).toBe('X_5_STARS');
  expect(codeFrom('Max', [])).toBe('MAX_2');
});
test('months of the period whose payroll isn’t approved', () => {
  const runs = [{ period_month: '2027-01-01', status: 'locked' }, { period_month: '2027-02-01', status: 'calculated' }, { period_month: '2027-02-01', status: 'approved' }];
  expect(monthsWithoutPayroll('2027-01-01', '2027-03-31', runs)).toEqual(['2027-02-01', '2027-03-01']);
});
test('months to choose from', () => {
  expect(monthsAround('2027-01-15', 2, 1)).toEqual(['2026-11-01', '2026-12-01', '2027-01-01', '2027-02-01']);
  expect(monthEnd('2027-02-01')).toBe('2027-02-28');
});
