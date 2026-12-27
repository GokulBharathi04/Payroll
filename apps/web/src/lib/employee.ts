import { canRunDesk, canRunPayroll } from './access';
import { canSeeAttendance } from './attendance';
import type { EmployeeLink, Role } from './types';

export type MenuItem = { to: string; label: string; match: (path: string) => boolean };

// Chits and parcel bills, for the office menu too.
export const DESK_MENU: MenuItem[] = [
  { to: '/chits', label: 'Chits', match: p => p.startsWith('/chits') },
  { to: '/parcel-bills', label: 'Parcel bills', match: p => p.startsWith('/parcel-bills') },
];

export const ATTENDANCE_MENU: MenuItem = { to: '/attendance', label: 'Attendance', match: p => p.startsWith('/attendance') };

// The menu for people who can't run payroll. Empty for payroll staff, who get the office menu.
export function employeeMenu(roles: Role[], employee: EmployeeLink | null): MenuItem[] {
  if (canRunPayroll(roles)) return [];
  const home: MenuItem = { to: '/', label: 'Home', match: p => p === '/' };
  const items = [home];
  if (canSeeAttendance(roles)) items.push(ATTENDANCE_MENU);
  if (roles.includes('manager')) items.push({ to: '/staff', label: 'Staff', match: p => p.startsWith('/staff') });
  if (canRunDesk(roles)) items.push(...DESK_MENU);
  if (!employee) return items;
  return [
    ...items,
    { to: '/my/attendance', label: 'My attendance', match: p => p.startsWith('/my/attendance') },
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
