import { describe, expect, it, vi } from 'vitest';

vi.mock('./supabase', () => ({
  sb: { functions: { invoke: vi.fn() } },
}));

import { sb } from './supabase';
import { employeeUsername, LOGIN_CODE_RE, manageUsers } from './team';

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
