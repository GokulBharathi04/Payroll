import { deepStrictEqual, match } from 'node:assert/strict';

const assertEquals = (a: unknown, b: unknown) => deepStrictEqual(a, b);
const assertMatch = (a: string, re: RegExp) => match(a, re);
import { type Deps, handle } from './handler.ts';

const ORG = '11111111-1111-4111-8111-111111111111';
const OUTLET = '22222222-2222-4222-8222-222222222222';
const EMP = '33333333-3333-4333-8333-333333333333';
const USER = '44444444-4444-4444-8444-444444444444';
const NEW_ID = '55555555-5555-4555-8555-555555555555';
const CALLER = '66666666-6666-4666-8666-666666666666';

type Call = { fn: string; args: Record<string, unknown> };

// A fake that records calls. `results` maps an rpc name to a value to return, or an Error-like to throw.
// Like PostgREST, a function that returns a table comes back as an array of rows.
function fake(results: Record<string, unknown> = {}, caller: string | null = CALLER) {
  const rpcs: Call[] = [];
  const log: string[] = [];
  const deps: Deps = {
    callerId: () => Promise.resolve(caller),
    rpc: <T>(fn: string, args: Record<string, unknown>) => {
      rpcs.push({ fn, args });
      const r = results[fn];
      if (r && typeof r === 'object' && 'message' in r && 'code' in r) return Promise.reject(r);
      return Promise.resolve(r as T);
    },
    createUser: (email, password) => {
      log.push(`create ${email} ${password}`);
      return Promise.resolve(NEW_ID);
    },
    deleteUser: (id) => {
      log.push(`delete ${id}`);
      return Promise.resolve();
    },
    setPassword: (id, password) => {
      log.push(`set ${id} ${password}`);
      return Promise.resolve();
    },
    banUser: (id) => {
      log.push(`ban ${id}`);
      return Promise.resolve();
    },
    randomPin: () => '123456',
    randomPassword: () => 'Abcdefgh2345',
  };
  return { deps, rpcs, log };
}

Deno.test('no session → 401', async () => {
  const f = fake({}, null);
  const r = await handle({ action: 'remove_access' }, f.deps);
  assertEquals(r.status, 401);
  assertEquals(r.body.error, 'Sign in first');
  assertEquals(f.rpcs.length, 0);
});

Deno.test('unknown action → 400', async () => {
  const r = await handle({ action: 'nope' }, fake().deps);
  assertEquals(r.status, 400);
  assertEquals(r.body.error, 'Unknown action');
});

Deno.test('office login needs email or username, not both', async () => {
  const f = fake();
  const base = { action: 'create_office_login', organisation_id: ORG, roles: ['payroll'], outlet_ids: [] };
  for (const extra of [{}, { email: 'a@b.com', username: 'desk' }]) {
    const r = await handle({ ...base, ...extra }, f.deps);
    assertEquals(r.status, 400);
    assertEquals(r.body.error, 'Give an email or a username, not both');
  }
  assertEquals(f.rpcs.length, 0);
  assertEquals(f.log.length, 0);
});

Deno.test('office login by username', async () => {
  const f = fake({ admin_office_username: 'kitchena-desk' });
  const r = await handle({
    action: 'create_office_login', organisation_id: ORG, username: 'Desk', roles: ['manager'], outlet_ids: [OUTLET],
  }, f.deps);
  assertEquals(r.status, 200);
  assertEquals(r.body, { login: 'kitchena-desk', temporary_password: 'Abcdefgh2345' });
  assertEquals(f.log, ['create kitchena-desk@payroll.local Abcdefgh2345']);
  assertEquals(f.rpcs.map((c) => c.fn), ['admin_office_username', 'admin_add_office_login']);
  assertEquals(f.rpcs[0].args, { p_actor: CALLER, p_organisation_id: ORG, p_name: 'Desk' });
  assertEquals(f.rpcs[1].args, {
    p_actor: CALLER, p_organisation_id: ORG, p_user_id: NEW_ID, p_roles: ['manager'], p_outlet_ids: [OUTLET],
  });
});

Deno.test('office login by email checks owner first and rolls back on failure', async () => {
  const f = fake({ admin_add_office_login: { code: 'P0001', message: 'That login is already in use' } });
  const r = await handle({
    action: 'create_office_login', organisation_id: ORG, email: 'a@b.com', roles: ['payroll'], outlet_ids: [],
  }, f.deps);
  assertEquals(r.status, 400);
  assertEquals(r.body.error, 'That login is already in use');
  assertEquals(f.rpcs.map((c) => c.fn), ['admin_assert_owner', 'admin_add_office_login']);
  assertEquals(f.log, ['create a@b.com Abcdefgh2345', `delete ${NEW_ID}`]);
});

Deno.test('employee login: creates user with 6-digit PIN and links it', async () => {
  const f = fake({ admin_employee_login: [{ organisation_id: ORG, username: 'kitchena-e0001', user_id: null }] });
  f.deps.randomPin = () => '493021';
  const r = await handle({ action: 'create_employee_login', employee_id: EMP }, f.deps);
  assertEquals(r.status, 200);
  assertEquals(r.body, { username: 'kitchena-e0001', pin: '493021' });
  assertEquals(f.log, ['create kitchena-e0001@payroll.local 493021']);
  assertMatch(f.log[0].split(' ')[2], /^\d{6}$/);
  assertEquals(f.rpcs.map((c) => c.fn), ['admin_employee_login', 'admin_link_employee_login']);
  assertEquals(f.rpcs[1].args, { p_actor: CALLER, p_employee_id: EMP, p_user_id: NEW_ID });
});

Deno.test('employee login: already has a login → 400 and no user created', async () => {
  const f = fake({ admin_employee_login: [{ organisation_id: ORG, username: 'kitchena-e0001', user_id: USER }] });
  const r = await handle({ action: 'create_employee_login', employee_id: EMP }, f.deps);
  assertEquals(r.status, 400);
  assertEquals(r.body.error, 'This person already has a login');
  assertEquals(f.log, []);
});

Deno.test('employee login: link fails → new user deleted', async () => {
  const f = fake({
    admin_employee_login: [{ organisation_id: ORG, username: 'kitchena-e0001', user_id: null }],
    admin_link_employee_login: { code: 'P0001', message: 'This person already has a login' },
  });
  const r = await handle({ action: 'create_employee_login', employee_id: EMP }, f.deps);
  assertEquals(r.status, 400);
  assertEquals(r.body.error, 'This person already has a login');
  assertEquals(f.log[1], `delete ${NEW_ID}`);
});

Deno.test('employee login: empty result is an error', async () => {
  const f = fake({ admin_employee_login: [] });
  const r = await handle({ action: 'create_employee_login', employee_id: EMP }, f.deps);
  assertEquals(r.status, 500);
  assertEquals(r.body.error, 'Something went wrong. Try again.');
});

Deno.test('access error → 403', async () => {
  const f = fake({ admin_employee_login: { code: '42501', message: 'Only the owner can manage logins' } });
  const r = await handle({ action: 'create_employee_login', employee_id: EMP }, f.deps);
  assertEquals(r.status, 403);
  assertEquals(r.body.error, 'Only the owner can manage logins');
});

Deno.test('unexpected error → 500 without details', async () => {
  const f = fake();
  f.deps.rpc = () => Promise.reject(new Error('connection to db at 10.0.0.5 refused'));
  const r = await handle({ action: 'reset_password', organisation_id: ORG, user_id: USER }, f.deps);
  assertEquals(r.status, 500);
  assertEquals(r.body, { error: 'Something went wrong. Try again.' });
});

Deno.test('bad ids are rejected before any call', async () => {
  const f = fake();
  const r = await handle({ action: 'reset_password', organisation_id: 'x', user_id: USER }, f.deps);
  assertEquals(r.status, 400);
  assertEquals(f.rpcs.length, 0);
});

Deno.test('reset employee login uses a PIN', async () => {
  const f = fake({ admin_prepare_reset: 'employee' });
  const r = await handle({ action: 'reset_password', organisation_id: ORG, user_id: USER }, f.deps);
  assertEquals(r.status, 200);
  assertMatch(String(r.body.temporary_password), /^\d{6}$/);
  assertEquals(f.log, [`set ${USER} 123456`]);
});

Deno.test('reset office login uses a password', async () => {
  const f = fake({ admin_prepare_reset: 'office' });
  const r = await handle({ action: 'reset_password', organisation_id: ORG, user_id: USER }, f.deps);
  assertEquals(r.body, { temporary_password: 'Abcdefgh2345' });
  assertEquals(f.log, [`set ${USER} Abcdefgh2345`]);
});

Deno.test('remove access bans when nothing is left', async () => {
  const f = fake({ admin_remove_access: true });
  const r = await handle({ action: 'remove_access', organisation_id: ORG, user_id: USER }, f.deps);
  assertEquals(r.status, 200);
  assertEquals(r.body, { removed: true, signed_out_everywhere: true });
  assertEquals(f.log, [`ban ${USER}`]);
});

Deno.test('remove access keeps the account when it is used elsewhere', async () => {
  const f = fake({ admin_remove_access: false });
  const r = await handle({ action: 'remove_access', organisation_id: ORG, user_id: USER }, f.deps);
  assertEquals(r.body, { removed: true, signed_out_everywhere: false });
  assertEquals(f.log, []);
});
