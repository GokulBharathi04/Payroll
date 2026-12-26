import type { EmployeeLink, MemberRow, Organisation, Role } from './types';

// What the signed-in person can do in one organisation: roles they hold and the employee record linked to them.
export type OrgAccess = { org: Organisation; roles: Role[]; employee: EmployeeLink | null };

export const ROLE_ORDER: Role[] = ['owner', 'payroll', 'front_desk', 'manager', 'supervisor', 'device'];

export const ROLE_LABELS: Record<Role, string> = {
  owner: 'Owner',
  payroll: 'Payroll',
  front_desk: 'Front desk',
  manager: 'Manager',
  supervisor: 'Supervisor',
  device: 'Outlet device',
};

export function groupAccess(members: MemberRow[], links: EmployeeLink[]): OrgAccess[] {
  const byOrg = new Map<string, OrgAccess>();
  const entry = (org: Organisation) => {
    let a = byOrg.get(org.id);
    if (!a) { a = { org, roles: [], employee: null }; byOrg.set(org.id, a); }
    return a;
  };
  for (const m of members) {
    const a = entry(m.organisations);
    if (!a.roles.includes(m.role)) a.roles.push(m.role);
  }
  for (const l of links) entry(l.organisations).employee = l;
  const list = [...byOrg.values()];
  for (const a of list) a.roles.sort((x, y) => ROLE_ORDER.indexOf(x) - ROLE_ORDER.indexOf(y));
  return list.sort((x, y) => x.org.name.localeCompare(y.org.name));
}

export const canRunPayroll = (roles: Role[]) => roles.includes('owner') || roles.includes('payroll');

// Chits and parcel bills.
export const canRunDesk = (roles: Role[]) => canRunPayroll(roles) || roles.includes('front_desk');
