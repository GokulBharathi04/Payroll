import { describe, expect, it, vi } from 'vitest';

vi.mock('./supabase', () => ({
  sb: { functions: { invoke: vi.fn() } },
}));

import { sb } from './supabase';
import {
  canLinkLogin, canManageLogin, canUnlinkLogin, employeeUsername, hasLeft, LOGIN_CODE_RE, manageUsers, OFFICE_ROLES, removedMessage,
  removeLoginQuestion, resetQuestion, roleChoices, rolesError, STAFF_ROLES, type TeamLogin,
} from './team';

const invoke = sb.functions.invoke as unknown as ReturnType<typeof vi.fn>;

describe('team helpers', () => {
  it('builds an employee username from the login code and employee number', () => {
    expect(employeeUsername('aasife', 'E0007')).toBe('aasife-e0007');
  });

  it('accepts only lowercase letters and digits, 3 to 20', () => {
    expect(LOGIN_CODE_RE.test('aasife')).toBe(true);
    expect(LOGIN_CODE_RE.test('Aasife')).toBe(false);
    expect(LOGIN_CODE_RE.test('ab')).toBe(false);
    expect(LOGIN_CODE_RE.test('a'.repeat(21))).toBe(false);
  });
});

describe('manageUsers', () => {
  it('returns the function data', async () => {
    invoke.mockResolvedValueOnce({ data: { removed: true }, error: null });
    await expect(manageUsers({ action: 'remove_access', organisation_id: 'o', user_id: 'u' })).resolves.toEqual({ removed: true });
    expect(invoke).toHaveBeenCalledWith('manage-users', { body: { action: 'remove_access', organisation_id: 'o', user_id: 'u' } });
  });

  it('throws the error text from the response body', async () => {
    invoke.mockResolvedValueOnce({
      data: null,
      error: { context: new Response(JSON.stringify({ error: 'Only the owner can manage logins' }), { status: 403 }) },
    });
    await expect(manageUsers({ action: 'remove_access', organisation_id: 'o', user_id: 'u' })).rejects.toThrow('Only the owner can manage logins');
  });
});

const office: TeamLogin = {
  user_id: 'u1', login: 'kitchena-desk', roles: ['front_desk'], outlet_ids: [],
  employee_id: null, employee_no: null, employee_name: null, is_active: null,
};
const staff: TeamLogin = {
  user_id: 'u2', login: 'kitchena-e0007', roles: [], outlet_ids: [],
  employee_id: 'e7', employee_no: 'E0007', employee_name: 'Rajesh Kumar', is_active: true,
};

describe('changing roles', () => {
  it('offers every office role to an office login', () => {
    expect(roleChoices(office)).toEqual(OFFICE_ROLES);
    expect(OFFICE_ROLES).toEqual(['owner', 'payroll', 'front_desk', 'manager', 'supervisor']);
  });

  it('offers front desk, manager and supervisor to a staff login', () => {
    expect(roleChoices(staff)).toEqual(STAFF_ROLES);
    expect(STAFF_ROLES).toEqual(['front_desk', 'manager', 'supervisor']);
  });

  it('needs a role for an office login, but a staff login may have none', () => {
    expect(rolesError([], [], false)).toBe('Pick at least one role');
    expect(rolesError([], [], true)).toBeNull();
    expect(rolesError(['front_desk'], [], false)).toBeNull();
  });

  it('needs outlets for a supervisor', () => {
    expect(rolesError(['supervisor'], [], true)).toBe('Pick the outlets they look after');
    expect(rolesError(['manager'], [], false)).toBe('Pick the outlets they look after');
    expect(rolesError(['supervisor'], ['o1'], true)).toBeNull();
  });
});

describe('team list', () => {
  it('marks a login of someone who has left', () => {
    expect(hasLeft(staff)).toBe(false);
    expect(hasLeft({ ...staff, is_active: false })).toBe(true);
    expect(hasLeft(office)).toBe(false);
  });

  it('doesn’t let the owner reset or remove their own login', () => {
    expect(canManageLogin(office, 'u1')).toBe(false);
    expect(canManageLogin(office, 'someone-else')).toBe(true);
  });

  it('asks before a reset, in PIN or password words', () => {
    expect(resetQuestion('kitchena-desk', false)).toBe('Reset kitchena-desk’s password? Their current one stops working.');
    expect(resetQuestion('kitchena-e0007', true)).toBe('Reset kitchena-e0007’s PIN? Their current one stops working.');
  });
});

describe('removing a login', () => {
  it('says the login can be made again later', () => {
    expect(removeLoginQuestion('Rajesh Kumar')).toBe(
      'Remove Rajesh Kumar’s portal login? They’ll be signed out and can’t sign in, and lose any role they have. You can create a new login for them later.');
  });

  it('says so when the account could only be blocked, not deleted', () => {
    expect(removedMessage('Login removed', { removed: true, signed_out_everywhere: true, deleted: true })).toBe('Login removed');
    expect(removedMessage('Access removed', { removed: true, signed_out_everywhere: false, deleted: false })).toBe('Access removed');
    expect(removedMessage('Login removed', { removed: true, signed_out_everywhere: true, deleted: false })).toBe(
      'Login removed. The same login can’t be created again.');
  });
});

describe('linking a login to an employee', () => {
  it('is for manager, supervisor and front desk logins without an employee', () => {
    expect(canLinkLogin({ ...office, roles: ['manager'] })).toBe(true);
    expect(canLinkLogin(office)).toBe(true);
    expect(canLinkLogin(staff)).toBe(false);
    expect(canLinkLogin({ ...office, roles: ['owner'] })).toBe(false);
    expect(canLinkLogin({ ...office, roles: ['payroll', 'manager'] })).toBe(false);
    expect(canLinkLogin({ ...office, roles: ['device'] })).toBe(false);
  });
});

describe('undoing a link', () => {
  const linked: TeamLogin = { ...staff, login: 'kitchena-manager', roles: ['manager'] };
  it('is for linked logins that weren’t made for the employee', () => {
    expect(canUnlinkLogin(linked, 'kitchena')).toBe(true);
    expect(canUnlinkLogin({ ...linked, login: 'kitchena-e0007' }, 'kitchena')).toBe(false);
    expect(canUnlinkLogin({ ...linked, roles: [] }, 'kitchena')).toBe(false);
    expect(canUnlinkLogin(office, 'kitchena')).toBe(false);
  });
});
