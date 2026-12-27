import { expect, test } from 'vitest';
import { employeeMenu, lastFour, latestPayslip } from './employee';
import type { EmployeeLink } from './types';

const link: EmployeeLink = {
  id: 'e1', organisation_id: 'o1', employee_no: 'E0001', full_name: 'Rajesh Kumar', outlet_id: 'out1',
  organisations: { id: 'o1', name: 'Kitchen A', state_code: 'KL', login_code: 'kitchena' },
};

test('payroll staff keep the office menu', () => expect(employeeMenu(['payroll'], link)).toEqual([]));
test('an owner who is also an employee keeps the office menu', () => expect(employeeMenu(['owner'], link)).toEqual([]));
test('an employee gets home, attendance, payslips and profile', () =>
  expect(employeeMenu([], link).map(i => [i.to, i.label])).toEqual([['/', 'Home'], ['/my/attendance', 'My attendance'], ['/my/payslips', 'Payslips'], ['/my/profile', 'Profile']]));
test('a supervisor who is also an employee gets the employee menu', () =>
  expect(employeeMenu(['supervisor'], link).map(i => i.label)).toEqual(['Home', 'Attendance', 'My attendance', 'Payslips', 'Profile']));
test('the front desk gets chits and parcel bills', () =>
  expect(employeeMenu(['front_desk'], null).map(i => i.to)).toEqual(['/', '/chits', '/parcel-bills']));
test('a manager gets attendance and staff, and no payroll', () => expect(employeeMenu(['manager'], null).map(i => i.to)).toEqual(['/', '/attendance', '/staff']));
test('a supervisor who isn’t an employee gets home and attendance', () => expect(employeeMenu(['supervisor'], null).map(i => i.to)).toEqual(['/', '/attendance']));
test('a manager who is also an employee gets both', () =>
  expect(employeeMenu(['manager'], link).map(i => i.to)).toEqual(['/', '/attendance', '/staff', '/my/attendance', '/my/payslips', '/my/profile']));
test('payslips stays highlighted on a payslip', () => expect(employeeMenu([], link)[2].match('/my/payslips/abc')).toBe(true));
test('home is highlighted only on home', () => expect(employeeMenu([], link)[0].match('/my/profile')).toBe(false));
test('lastFour', () => {
  expect(lastFour('1234 5678 9012')).toBe('•••• 9012');
  expect(lastFour('12')).toBe('•••• 12');
  expect(lastFour(null)).toBe('—');
  expect(lastFour('   ')).toBe('—');
});
test('latestPayslip', () => {
  expect(latestPayslip([])).toBeNull();
  expect(latestPayslip([{ period_month: '2026-10-01' }, { period_month: '2026-11-01' }, { period_month: '2026-09-01' }])?.period_month).toBe('2026-11-01');
});
