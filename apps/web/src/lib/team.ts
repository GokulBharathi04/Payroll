import { sb } from './supabase';
import type { Role } from './types';

export type TeamLogin = {
  user_id: string; login: string; roles: Role[]; outlet_ids: string[];
  employee_id: string | null; employee_no: string | null; employee_name: string | null;
};

export type ManageUsersRequest =
  | { action: 'create_office_login'; organisation_id: string; email?: string; username?: string; roles: Role[]; outlet_ids: string[] }
  | { action: 'create_employee_login'; employee_id: string }
  | { action: 'reset_password'; organisation_id: string; user_id: string }
  | { action: 'remove_access'; organisation_id: string; user_id: string };

export const LOGIN_CODE_RE = /^[a-z0-9]{3,20}$/;

export const employeeUsername = (loginCode: string, employeeNo: string) =>
  `${loginCode}-${employeeNo}`.toLowerCase();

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
