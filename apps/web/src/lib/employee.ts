import { canRunPayroll } from './access';
import type { EmployeeLink, Role } from './types';

export type MenuItem = { to: string; label: string; match: (path: string) => boolean };

// The menu for people who can't run payroll. Empty for payroll staff, who get the office menu.
export function employeeMenu(roles: Role[], employee: EmployeeLink | null): MenuItem[] {
  if (canRunPayroll(roles)) return [];
  const home: MenuItem = { to: '/', label: 'Home', match: p => p === '/' };
  if (!employee) return [home];
  return [
    home,
    { to: '/my/payslips', label: 'Payslips', match: p => p.startsWith('/my/payslips') },
    { to: '/my/profile', label: 'Profile', match: p => p.startsWith('/my/profile') },
  ];
}

// Shows only the end of an account or ID number.
export function lastFour(value: string | null | undefined): string {
  const s = (value ?? '').replace(/\s/g, '');
  return s ? `•••• ${s.slice(-4)}` : '—';
}

export function latestPayslip<T extends { period_month: string }>(rows: T[]): T | null {
  return rows.reduce<T | null>((best, r) => (best && best.period_month >= r.period_month ? best : r), null);
}
