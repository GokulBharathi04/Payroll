import { expect, test } from 'vitest';
import { chitMonth, latestCloseRequest, monthNoOf, parseSchedule, readSheet } from './chits';

test('a schedule pasted from a sheet', () => {
  expect(parseSchedule('₹1,55,000\n1,58,000.00\n\n 161000 ')).toEqual([155000, 158000, 161000]);
  expect(parseSchedule('155000\t158000\t161000')).toEqual([155000, 158000, 161000]);
});
test('a schedule with something that isn’t an amount', () => {
  expect(() => parseSchedule('1,55,000\nabc')).toThrow('Line 2 isn’t an amount: abc');
  expect(() => parseSchedule('0')).toThrow('Line 1 isn’t an amount: 0');
});

test('month numbers and calendar months', () => {
  expect(chitMonth('2026-11-01', 1)).toBe('2026-11-01');
  expect(chitMonth('2026-11-01', 3)).toBe('2027-01-01');
  expect(monthNoOf('2026-11-01', '2027-01-20')).toBe(3);
  expect(monthNoOf('2026-11-01', '2026-10-31')).toBe(0);
});

test('the front desk’s columns are recognised', () => {
  const r = readSheet([
    ['Sl.No', 'Name', 'Contact Number', 'Chit month', 'Paid', 'Employee no', 'Method'],
    ['1', 'Asha', '98470 1', '2', '5', 'e0001', 'Salary'],
    ['2', 'Ravi', '98470 2', '', '', '', ''],
  ], '2026-01-01');
  expect(r).toEqual([
    { ticket_no: 1, name: 'Asha', phone: '98470 1', employee_no: 'E0001', method: 'salary', chit_month: 2, paid: 5 },
    { ticket_no: 2, name: 'Ravi', phone: '98470 2', employee_no: null, method: 'desk', chit_month: null, paid: 0 },
  ]);
});
test('a chit month written as a month', () => {
  const read = (v: string) => readSheet([['Ticket', 'Name', 'Phone', 'Chit month'], ['1', 'A', '1', v]], '2026-01-01')[0].chit_month;
  expect(read('Mar 2026')).toBe(3);
  expect(read('March-2026')).toBe(3);
  expect(read('Mar-26')).toBe(3);
  expect(read('03/2026')).toBe(3);
});
test('mistakes say which row', () => {
  expect(() => readSheet([['Name'], ['A']], '2026-01-01')).toThrow('The file needs a ticket number column');
  expect(() => readSheet([['Ticket', 'Name', 'Phone', 'Paid'], ['x', 'A', '1', '2']], '2026-01-01')).toThrow('Row 2: the ticket number must be a whole number');
  expect(() => readSheet([['Ticket', 'Name', 'Phone', 'Paid'], ['1', 'A', '1', 'two']], '2026-01-01')).toThrow('Row 2: instalments paid must be a whole number');
  expect(() => readSheet([['Ticket', 'Name', 'Phone', 'Chit month'], ['1', 'A', '1', 'soon']], '2026-01-01')).toThrow('Row 2: chit month “soon” isn’t a month');
  expect(() => readSheet([['Ticket', 'Name', 'Phone', 'Method'], ['1', 'A', '1', 'cheque']], '2026-01-01')).toThrow('Row 2: method must be salary or desk');
});

test('the latest request to close a group', () => {
  const r = (status: 'waiting' | 'approved' | 'declined' | 'cancelled', requested_at: string) =>
    ({ id: status, group_id: 'g', status, requested_by: 'u', requested_by_name: 'U', requested_at, decided_at: null, note: null });
  expect(latestCloseRequest(null)).toBeNull();
  expect(latestCloseRequest([r('declined', '2026-12-01'), r('waiting', '2026-12-02')])?.status).toBe('waiting');
  expect(latestCloseRequest([r('declined', '2026-12-01'), r('cancelled', '2026-12-02')])).toBeNull();
});
