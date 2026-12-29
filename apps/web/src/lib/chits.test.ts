import { expect, test } from 'vitest';
import { checkSheet, monthAmountsTemplate, readAmounts, ticketsTemplate, chitMonth, latestCloseRequest, monthNoOf, parseSchedule, readSheet } from './chits';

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

const group = { months: 3, tickets: 2, start_month: '2026-11-01' };
test('the monthly amounts from a file', () => {
  expect(readAmounts([['month_no', 'month', 'chit_amount'], ['2', 'Dec 2026', '1,58,000'], ['1', 'Nov 2026', '₹1,55,000'], ['3', 'Jan 2027', '161000']], 3)).toEqual([155000, 158000, 161000]);
  expect(readAmounts([['Chit amount'], ['1000'], ['2000'], ['3000']], 3)).toEqual([1000, 2000, 3000]);   // no month column: in order
});
test('mistakes in the monthly amounts', () => {
  expect(() => readAmounts([['month_no'], ['1']], 1)).toThrow('The file needs a "chit_amount" column');
  expect(() => readAmounts([['chit_amount'], ['1000']], 3)).toThrow('The file has 1 amounts, but the chit runs for 3 months');
  expect(() => readAmounts([['month_no', 'chit_amount'], ['1', '1000'], ['2', '']], 2)).toThrow('Row 3: enter an amount above 0');
  expect(() => readAmounts([['month_no', 'chit_amount'], ['1', '1000'], ['1', '1000']], 2)).toThrow('Row 3: month 1 is there twice');
  expect(() => readAmounts([['month_no', 'chit_amount'], ['1', '1000'], ['5', '1000']], 2)).toThrow('Row 3: the month number must be from 1 to 2');
});
test('both templates can be read back', () => {
  expect(monthAmountsTemplate(group, [155000, 158000, 161000])).toEqual([['month_no', 'month', 'chit_amount'], [1, 'Nov 2026', 155000], [2, 'Dec 2026', 158000], [3, 'Jan 2027', 161000]]);
  expect(monthAmountsTemplate(group, [])[1]).toEqual([1, 'Nov 2026', '']);
  expect(readAmounts(monthAmountsTemplate(group, [1, 2, 3]).map(r => r.map(String)), 3)).toEqual([1, 2, 3]);
  const t = ticketsTemplate(2);
  expect(t).toEqual([['ticket', 'name', 'contact_number', 'employee_no', 'method', 'chit_month', 'paid'], [1, '', '', '', 'desk', '', 0], [2, '', '', '', 'desk', '', 0]]);
  expect(readSheet(t.map(r => r.map(String)), '2026-11-01')).toHaveLength(2);
});
test('each ticket in the sheet is checked before saving', () => {
  const row = (o: Partial<ReturnType<typeof readSheet>[number]>) => ({ ticket_no: 1, name: 'Asha', phone: '98470 1', employee_no: null, method: 'desk' as const, chit_month: null, paid: 0, ...o });
  const people = [{ employee_no: 'E0001', is_active: true }];
  const check = (...rows: Parameters<typeof row>[0][]) => checkSheet(rows.map(row), group, people, '2026-12-10');
  expect(check({}, { ticket_no: 2, employee_no: 'E0001', name: '', phone: '', method: 'salary', chit_month: 2, paid: 2 })).toEqual([null, null]);
  expect(check({}, {})).toEqual(['This ticket is in the file more than once', 'This ticket is in the file more than once']);
  expect(check({ ticket_no: 3 })).toEqual(['The ticket number must be from 1 to 2']);
  expect(check({ name: '' })).toEqual(['Give a name and contact number, or an employee number']);
  expect(check({ employee_no: 'E0009' })).toEqual(['No employee has this number']);
  expect(check({ method: 'salary' })).toEqual(['Only employees can pay from their salary']);
  expect(check({ paid: 4 })).toEqual(['Instalments paid must be from 0 to 3']);
  expect(check({ chit_month: 3 })).toEqual(['The chit month hasn’t started yet']);
});
