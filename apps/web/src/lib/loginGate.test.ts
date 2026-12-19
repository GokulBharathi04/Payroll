import { describe, it, expect } from 'vitest';
import { loginGate } from './loginGate';

describe('loginGate', () => {
  it('reports a failed check when the call errors', () => {
    expect(loginGate({ data: null, error: { message: 'network' } })).toBe('check_failed');
  });
  it('lets the person through when there is no row', () => {
    expect(loginGate({ data: [], error: null })).toEqual({ mustChange: false, pinOnly: false });
  });
  it('asks for a change when the flag is set', () => {
    expect(loginGate({ data: [{ must_change_password: true, employee_login: true }], error: null }))
      .toEqual({ mustChange: true, pinOnly: true });
  });
});
