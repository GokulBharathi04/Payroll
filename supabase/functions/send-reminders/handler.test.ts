import { deepStrictEqual } from 'node:assert/strict';
import { type Deps, handle, type Reminder } from './handler.ts';

const assertEquals = (a: unknown, b: unknown) => deepStrictEqual(a, b);
const TOKEN = '11111111-1111-4111-8111-111111111111';
const phone = (id: string, address: string): Reminder => ({ id, platform: 'android', address, web_keys: null, title: 'T', body: 'B', path: '/' });
const browser = (id: string, address: string): Reminder => ({ ...phone(id, address), platform: 'web', web_keys: { p256dh: 'p', auth: 'a' } });

function fake(list: Reminder[], answers: Record<string, 'sent' | 'gone' | Error> = {}) {
  const tried: string[] = [];
  const reports: { taken: string[]; sent: string[]; gone: string[] }[] = [];
  const errors: string[] = [];
  const send = (via: string) => (r: Reminder) => {
    tried.push(`${via} ${r.address}`);
    const a = answers[r.address] ?? 'sent';
    return a instanceof Error ? Promise.reject(a) : Promise.resolve(a);
  };
  const prepared: string[] = [];
  const deps: Deps = {
    prepare: (token) => {
      prepared.push(token);
      return token === TOKEN ? Promise.resolve() : Promise.reject({ code: '42501', message: 'Not allowed' });
    },
    take: (token) => token === TOKEN ? Promise.resolve(list) : Promise.reject({ code: '42501', message: 'Not allowed' }),
    android: send('android'),
    web: send('web'),
    report: (_token, taken, sent, gone) => {
      reports.push({ taken, sent, gone });
      return Promise.resolve();
    },
    logError: (m) => {
      errors.push(m);
    },
  };
  return { deps, prepared, tried, reports, errors };
}

Deno.test('sends to phones and browsers', async () => {
  const f = fake([phone('r1', 'a'), browser('r1', 'b'), browser('r2', 'c')]);
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 200, body: { sent: 3, failed: 0 } });
  assertEquals(f.tried.sort(), ['android a', 'web b', 'web c']);
  assertEquals(f.reports, [{ taken: ['r1', 'r2'], sent: ['r1', 'r2'], gone: [] }]);
});

Deno.test('one device that fails doesn\'t stop the others, and its address isn\'t logged', async () => {
  const f = fake([phone('r1', 'secret-address'), browser('r2', 'b'), browser('r3', 'c')], { 'secret-address': new Error('Firebase answered 500'), b: 'gone' });
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 200, body: { sent: 1, failed: 2 } });
  assertEquals(f.reports, [{ taken: ['r1', 'r2', 'r3'], sent: ['r3'], gone: ['b'] }]);
  assertEquals(f.errors, ['send-reminders: android: Firebase answered 500']);
});

Deno.test('the same trouble is logged once', async () => {
  const e = new Error('FCM_SERVICE_ACCOUNT is not set');
  const f = fake([phone('r1', 'a'), phone('r2', 'b')], { a: e, b: e });
  await handle({ token: TOKEN }, f.deps);
  assertEquals(f.errors.length, 1);
});

Deno.test('nothing to send', async () => {
  const f = fake([]);
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 200, body: { sent: 0, failed: 0 } });
  assertEquals(f.reports, []);
  assertEquals(f.prepared, [TOKEN]); // the first call makes the keys, with nothing to send
});

Deno.test('many at once go in groups', async () => {
  const f = fake(Array.from({ length: 95 }, (_, i) => browser(`r${i}`, `x${i}`)));
  let now = 0, most = 0;
  f.deps.web = async () => {
    most = Math.max(most, ++now);
    await new Promise((r) => setTimeout(r, 1));
    now--;
    return 'sent';
  };
  assertEquals((await handle({ token: TOKEN }, f.deps)).body, { sent: 95, failed: 0 });
  assertEquals(most, 40);
});

Deno.test('a wrong or missing token is refused', async () => {
  const f = fake([phone('r1', 'a')]);
  assertEquals((await handle({ token: '22222222-2222-4222-8222-222222222222' }, f.deps)).status, 403);
  for (const body of [null, {}, { token: 5 }, { token: 'x' }]) assertEquals((await handle(body, f.deps)).status, 400);
  assertEquals(f.tried, []);
});

Deno.test('a failure is logged, not explained', async () => {
  const f = fake([phone('r1', 'a')]);
  f.deps.take = () => Promise.reject(new Error('database at 10.0.0.5 refused'));
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 500, body: { error: 'Something went wrong' } });
  assertEquals(f.errors.length, 1);
});
