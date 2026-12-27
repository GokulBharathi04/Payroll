export type Deps = {
  callerId(): Promise<string | null>;
  // Throws { message, code } on a database error.
  rpc<T>(fn: string, args: Record<string, unknown>): Promise<T>;
  // Throws a Refusal when the login already exists.
  createUser(email: string, password: string, appMetadata: Record<string, string>): Promise<string>;
  deleteUser(userId: string): Promise<void>;
  setPassword(userId: string, password: string): Promise<void>;
  banUser(userId: string): Promise<void>;
  randomPin(): string; // 6 digits
  randomPassword(): string; // 12 characters, no look-alikes
  // Writes to the function's log. Never pass keys, tokens, passwords or PINs.
  logError(message: string): void;
};

export type Result = { status: number; body: Record<string, unknown> };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const STAFF_DOMAIN = /@payroll\.local$/i;
const OFFICE_ROLES = ['owner', 'payroll', 'front_desk', 'manager', 'supervisor'];
const GENERIC = 'Something went wrong. Try again.';

// Every login made here carries this marker: the database refuses other @payroll.local logins.
const APP_METADATA = { created_by: 'manage-users' };

// A refusal the person can act on: shown as it is, with status 400.
export class Refusal extends Error {}

const fail = (status: number, error: string): Result => ({ status, body: { error } });
const loginEmail = (username: string) => `${username}@payroll.local`;
const messageOf = (e: unknown) => (e instanceof Error ? e.message : 'unknown error');

function uuid(v: unknown, label: string): string {
  if (typeof v !== 'string' || !UUID.test(v)) throw new Refusal(`${label} is missing or not valid`);
  return v;
}

function uuidList(v: unknown, label: string): string[] {
  if (!Array.isArray(v)) throw new Refusal(`${label} must be a list`);
  return v.map((x) => uuid(x, label));
}

function officeRoles(v: unknown): string[] {
  if (!Array.isArray(v)) throw new Refusal('Roles must be a list');
  if (v.length === 0) throw new Refusal('Choose at least one role');
  for (const r of v) {
    if (typeof r !== 'string' || !OFFICE_ROLES.includes(r)) {
      throw new Refusal(`Unknown role: ${typeof r === 'string' ? r : ''}`);
    }
  }
  return v as string[];
}

// Database errors carry a string message and code; anything else is unexpected.
function dbError(e: unknown): { message: string; code: string } | null {
  if (e && typeof e === 'object') {
    const { message, code } = e as { message?: unknown; code?: unknown };
    if (typeof message === 'string' && typeof code === 'string') return { message, code };
  }
  return null;
}

// Run `step`; if it fails, delete the user created just before and rethrow.
async function rollbackOnFailure<T>(deps: Deps, newId: string, step: () => Promise<T>): Promise<T> {
  try {
    return await step();
  } catch (e) {
    try {
      await deps.deleteUser(newId);
    } catch {
      // The original error is the one to report; the orphan login needs removing by hand.
      deps.logError(`manage-users: could not delete new user ${newId} after a failed step`);
    }
    throw e;
  }
}

export async function handle(body: unknown, deps: Deps): Promise<Result> {
  try {
    const actor = await deps.callerId();
    if (!actor) return fail(401, 'Sign in first');
    const input = (body && typeof body === 'object' ? body : {}) as Record<string, unknown>;

    switch (input.action) {
      case 'create_office_login': {
        const org = uuid(input.organisation_id, 'Organisation');
        const hasEmail = input.email !== undefined && input.email !== null && input.email !== '';
        const hasUsername = input.username !== undefined && input.username !== null && input.username !== '';
        if (hasEmail === hasUsername) return fail(400, 'Give an email or a username, not both');
        const roles = officeRoles(input.roles);
        const outlets = uuidList(input.outlet_ids, 'Outlets');
        if (roles.includes('supervisor') && outlets.length === 0) {
          return fail(400, 'A supervisor needs at least one outlet');
        }
        if (roles.includes('manager') && outlets.length === 0) {
          return fail(400, 'A manager needs at least one outlet');
        }

        let login: string;
        let email: string;
        if (hasEmail) {
          if (typeof input.email !== 'string' || !EMAIL.test(input.email.trim())) {
            return fail(400, 'Enter a valid email');
          }
          if (STAFF_DOMAIN.test(input.email.trim())) {
            return fail(400, 'Use the username option for logins without an email');
          }
          await deps.rpc('admin_assert_owner', { p_actor: actor, p_organisation_id: org });
          login = email = input.email.trim().toLowerCase();
        } else {
          if (typeof input.username !== 'string') return fail(400, 'Enter a valid username');
          login = await deps.rpc<string>('admin_office_username', {
            p_actor: actor, p_organisation_id: org, p_name: input.username,
          });
          email = loginEmail(login);
        }

        const password = deps.randomPassword();
        const newId = await deps.createUser(email, password, APP_METADATA);
        await rollbackOnFailure(deps, newId, () =>
          deps.rpc('admin_add_office_login', {
            p_actor: actor, p_organisation_id: org, p_user_id: newId, p_roles: roles, p_outlet_ids: outlets,
          }));
        return { status: 200, body: { login, temporary_password: password } };
      }

      case 'create_employee_login': {
        const employeeId = uuid(input.employee_id, 'Employee');
        const rows = await deps.rpc<{ organisation_id: string; username: string; user_id: string | null }[]>(
          'admin_employee_login', { p_actor: actor, p_employee_id: employeeId });
        const row = Array.isArray(rows) ? rows[0] : undefined;
        if (!row) throw new Error('admin_employee_login returned no row');
        if (row.user_id) return fail(400, 'This person already has a login');

        const pin = deps.randomPin();
        const newId = await deps.createUser(loginEmail(row.username), pin, APP_METADATA);
        await rollbackOnFailure(deps, newId, () =>
          deps.rpc('admin_link_employee_login', { p_actor: actor, p_employee_id: employeeId, p_user_id: newId }));
        return { status: 200, body: { username: row.username, pin } };
      }

      case 'create_device_login': {
        const org = uuid(input.organisation_id, 'Organisation');
        const outlet = uuid(input.outlet_id, 'Outlet');
        const login = await deps.rpc<string>('admin_device_username', {
          p_actor: actor, p_organisation_id: org, p_outlet_id: outlet,
        });
        const password = deps.randomPassword();
        const newId = await deps.createUser(loginEmail(login), password, APP_METADATA);
        await rollbackOnFailure(deps, newId, () =>
          deps.rpc('admin_add_device_login', {
            p_actor: actor, p_organisation_id: org, p_user_id: newId, p_outlet_id: outlet,
          }));
        return { status: 200, body: { login, temporary_password: password } };
      }

      case 'reset_password': {
        const org = uuid(input.organisation_id, 'Organisation');
        const userId = uuid(input.user_id, 'User');
        const kind = await deps.rpc<string>('admin_prepare_reset', {
          p_actor: actor, p_organisation_id: org, p_user_id: userId,
        });
        const password = kind === 'employee' ? deps.randomPin() : deps.randomPassword();
        await deps.setPassword(userId, password);
        return { status: 200, body: { temporary_password: password } };
      }

      case 'remove_access': {
        const org = uuid(input.organisation_id, 'Organisation');
        const userId = uuid(input.user_id, 'User');
        const nothingLeft = await deps.rpc<boolean>('admin_remove_access', {
          p_actor: actor, p_organisation_id: org, p_user_id: userId,
        });
        if (nothingLeft !== true) {
          return { status: 200, body: { removed: true, signed_out_everywhere: false, deleted: false } };
        }
        // No access left anywhere: delete the account, so its username or email can be used again.
        // If that fails, ban it so it can't sign in.
        let deleted = true;
        try {
          await deps.deleteUser(userId);
        } catch (e) {
          deleted = false;
          deps.logError(`manage-users: could not delete user ${userId}, banned instead: ${messageOf(e)}`);
          await deps.banUser(userId);
        }
        return { status: 200, body: { removed: true, signed_out_everywhere: true, deleted } };
      }

      default:
        return fail(400, 'Unknown action');
    }
  } catch (e) {
    if (e instanceof Refusal) return fail(400, e.message);
    // Only the database's own refusals (raise exception) and access errors reach the screen.
    const db = dbError(e);
    if (db?.code === '42501') return fail(403, db.message);
    if (db?.code === 'P0001') return fail(400, db.message);
    deps.logError(`manage-users: ${db ? db.message : messageOf(e)}`);
    return fail(500, GENERIC);
  }
}
