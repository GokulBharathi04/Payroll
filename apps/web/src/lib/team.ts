import { sb } from './supabase';
import type { Role } from './types';

// One row of team_logins(). The employee columns are null for office logins; is_active is false
// once the linked employee has left.
export type TeamLogin = {
  user_id: string; login: string; roles: Role[]; outlet_ids: string[];
  employee_id: string | null; employee_no: string | null; employee_name: string | null; is_active: boolean | null;
};

// What manage-users answers to remove_access. deleted is false when the account could only be blocked.
export type RemoveResult = { removed: boolean; signed_out_everywhere: boolean; deleted: boolean };

export const OFFICE_ROLES: Role[] = ['owner', 'payroll', 'front_desk', 'manager', 'supervisor'];
// A login linked to an employee (a staff login) can only be front desk, a manager or a supervisor.
export const STAFF_ROLES: Role[] = ['front_desk', 'manager', 'supervisor'];
// These roles work for chosen outlets.
export const needsOutlets = (roles: Role[]) => roles.includes('manager') || roles.includes('supervisor');

// An outlet phone: a shared login that only marks attendance, so its role never changes.
export const isOutletPhone = (t: Pick<TeamLogin, 'roles'>) => t.roles.includes('device');

// An office login that can be linked to the person's employee record, so that they see their own salary and attendance.
export const canLinkLogin = (t: Pick<TeamLogin, 'employee_id' | 'roles'>) =>
  !t.employee_id && t.roles.length > 0 && t.roles.every(r => STAFF_ROLES.includes(r));

export const roleChoices = (t: Pick<TeamLogin, 'employee_id'>): Role[] => (t.employee_id ? STAFF_ROLES : OFFICE_ROLES);

// Checks the roles picked for a login. A staff login may have none: it keeps its employee login.
export function rolesError(roles: Role[], outletIds: string[], staff: boolean): string | null {
  if (roles.length === 0 && !staff) return 'Pick at least one role';
  if (needsOutlets(roles) && outletIds.length === 0) return 'Pick the outlets they look after';
  return null;
}

export const hasLeft = (t: TeamLogin) => t.employee_id !== null && t.is_active === false;

// The signed-in owner can't reset or remove their own login from the team list.
export const canManageLogin = (t: TeamLogin, myUserId: string) => t.user_id !== myUserId;

export const resetQuestion = (login: string, pin: boolean) =>
  `Reset ${login}’s ${pin ? 'PIN' : 'password'}? Their current one stops working.`;

export const removeLoginQuestion = (name: string) =>
  `Remove ${name}’s portal login? They’ll be signed out and can’t sign in, and lose any role they have. You can create a new login for them later.`;

// The account is deleted when no access is left. If it could only be blocked, its login can't be made again.
export const removedMessage = (done: string, r: RemoveResult) =>
  r.signed_out_everywhere && !r.deleted ? `${done}. The same login can’t be created again.` : done;

export type ManageUsersRequest =
  | { action: 'create_office_login'; organisation_id: string; email?: string; username?: string; roles: Role[]; outlet_ids: string[] }
  | { action: 'create_employee_login'; employee_id: string }
  | { action: 'create_device_login'; organisation_id: string; outlet_id: string }
  | { action: 'reset_password'; organisation_id: string; user_id: string }
  | { action: 'remove_access'; organisation_id: string; user_id: string };

export const LOGIN_CODE_RE = /^[a-z0-9]{3,20}$/;

export const employeeUsername = (loginCode: string, employeeNo: string) =>
  `${loginCode}-${employeeNo}`.toLowerCase();

// A login made on the employee page carries their number and stays theirs. Without a role there would be nothing left of the login.
export const canUnlinkLogin = (t: Pick<TeamLogin, 'employee_id' | 'employee_no' | 'roles' | 'login'>, loginCode: string | null) =>
  !!t.employee_id && t.roles.length > 0 && t.login !== employeeUsername(loginCode ?? '', t.employee_no ?? '');

// Calls the manage-users Edge Function; a non-2xx answer throws its { error } text.
export async function manageUsers<T>(req: ManageUsersRequest): Promise<T> {
  const { data, error } = await sb.functions.invoke('manage-users', { body: req });
  if (error) {
    let message = 'Something went wrong. Try again.';
    const ctx = (error as { context?: unknown }).context;
    if (ctx instanceof Response) {
      try {
        const body = await ctx.json() as { error?: unknown };
        if (typeof body.error === 'string' && body.error) message = body.error;
      } catch { /* keep the generic message */ }
    } else if (error instanceof Error && /Failed to fetch|NetworkError/i.test(error.message)) {
      message = 'Can’t reach the server. Check your connection.';
    }
    throw new Error(message);
  }
  return data as T;
}
