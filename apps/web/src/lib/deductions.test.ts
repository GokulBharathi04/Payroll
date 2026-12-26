import { expect, test } from 'vitest';
import { canDeleteRun, deductionLabel, itemsFor, treatmentOf, windowNotice, type LineItem } from './deductions';

const item = (o: Partial<LineItem>): LineItem => ({
  payslip_id: 'p', rule_code: 'PARCEL', item_no: 1, source: 'parcel_bill', label: 'Bill 1', amount_due: 100, amount_taken: 100, amount_carried: 0, ...o,
});

test('known deductions have names, others show their code', () => {
  expect(deductionLabel('PT')).toBe('Professional tax');
  expect(deductionLabel('CHIT')).toBe('Chit');
  expect(deductionLabel('UNIFORM')).toBe('Uniform');
});

test('one amount typed in needs no breakdown', () => {
  expect(itemsFor('ADVANCE', [item({ rule_code: 'ADVANCE', source: 'input' })])).toEqual([]);
});
test('a bill, an EMI or a carried amount is always named', () => {
  expect(itemsFor('PARCEL', [item({})])).toHaveLength(1);
});
test('an amount cut back is shown even when typed in', () => {
  expect(itemsFor('ADVANCE', [item({ rule_code: 'ADVANCE', source: 'input', amount_taken: 40, amount_carried: 60 })])).toHaveLength(1);
});
test('only this line’s items, in order', () => {
  const rows = [item({ item_no: 2 }), item({ rule_code: 'CHIT' }), item({ item_no: 1 })];
  expect(itemsFor('PARCEL', rows).map(i => i.item_no)).toEqual([1, 2]);
});

test('how an earning counts, when the rule doesn’t say', () => {
  expect(treatmentOf({ category_code: 'BASIC', wage_treatment: null })).toBe('wages');
  expect(treatmentOf({ category_code: 'DA', wage_treatment: null })).toBe('wages');
  expect(treatmentOf({ category_code: 'ALW', wage_treatment: null })).toBe('excluded_allowance');
  expect(treatmentOf({ category_code: 'ALW', wage_treatment: 'wages' })).toBe('wages');
  expect(treatmentOf({ category_code: 'DED', wage_treatment: null })).toBeNull();
});

const win = { is_open: true, first_month: '2026-12-01', last_month: '2027-01-01', closes_on: '2027-01-15', next_open: '2027-02-01' };
test('payroll dates in words', () => {
  expect(windowNotice(win)).toBe('December 2026 and January 2027 can be changed until 15 Jan 2027.');
  expect(windowNotice({ ...win, is_open: false })).toBe('Payroll can be added or changed only from the 1st to the 15th. It opens again on 01 Feb 2027.');
});
test('a month outside the two that are open', () => {
  expect(windowNotice(win, '2026-11-01')).toBe('November 2026 is too old to change. It can still be calculated, approved and locked.');
  expect(windowNotice(win, '2026-12-01')).toBe('December 2026 and January 2027 can be changed until 15 Jan 2027.');
});
test('from the 16th, last month is closed for good and this month opens again', () => {
  const closed = { ...win, is_open: false };
  expect(windowNotice(closed, '2026-12-01')).toBe('December 2026 could be changed until 15 Jan 2027. Put corrections in the January 2027 payroll as arrears; it opens on 01 Feb 2027.');
  expect(windowNotice(closed, '2027-01-01')).toBe('Payroll can be added or changed only from the 1st to the 15th. It opens again on 01 Feb 2027.');
});
test('an old payroll can be deleted only if it was never approved', () => {
  expect(canDeleteRun(win, { period_month: '2026-11-01', status: 'draft', approved_at: null })).toBe(true);
  expect(canDeleteRun(win, { period_month: '2026-11-01', status: 'draft', approved_at: '2026-12-01T00:00:00Z' })).toBe(false);
  expect(canDeleteRun(win, { period_month: '2026-12-01', status: 'draft', approved_at: '2027-01-02T00:00:00Z' })).toBe(true);
  expect(canDeleteRun({ ...win, is_open: false }, { period_month: '2026-12-01', status: 'calculated', approved_at: null })).toBe(false);
  expect(canDeleteRun(win, { period_month: '2026-12-01', status: 'approved', approved_at: null })).toBe(false);
});
