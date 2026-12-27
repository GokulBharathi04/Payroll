import { deepStrictEqual } from 'node:assert/strict';
import { type Deps, handle } from './handler.ts';

const assertEquals = (a: unknown, b: unknown) => deepStrictEqual(a, b);
const TOKEN = '11111111-1111-4111-8111-111111111111';

// `old` are the photos the database lists; `stuck` are ones storage doesn't delete.
function fake(old: string[], stuck: string[] = []) {
  const forgotten: string[] = [];
  const errors: string[] = [];
  let lists = 0;
  const deps: Deps = {
    listOld: (token, limit, skip) => {
      lists++;
      return token === TOKEN ? Promise.resolve(old.slice(skip, skip + limit)) : Promise.reject({ code: '42501', message: 'Not allowed' });
    },
    remove: (names) => {
      const gone = names.filter((n) => !stuck.includes(n));
      old = old.filter((n) => !gone.includes(n));
      return Promise.resolve(gone);
    },
    forget: (_token, names) => {
      forgotten.push(...names);
      return Promise.resolve();
    },
    logError: (m) => {
      errors.push(m);
    },
  };
  return { deps, forgotten, errors, left: () => old, lists: () => lists };
}
const photos = (n: number) => Array.from({ length: n }, (_, i) => `org/emp/2027-01/${i}.jpg`);

Deno.test('deletes every old photo, in batches', async () => {
  const f = fake(photos(250));
  assertEquals(await handle({ token: TOKEN }, f.deps, 100), { status: 200, body: { deleted: 250 } });
  assertEquals(f.left(), []);
  assertEquals(f.forgotten, photos(250));
  assertEquals(f.lists(), 3);
});

Deno.test('nothing to delete', async () => {
  const f = fake([]);
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 200, body: { deleted: 0 } });
  assertEquals(f.forgotten, []);
});

Deno.test('a wrong or missing token is refused', async () => {
  const f = fake(photos(1));
  assertEquals((await handle({ token: '22222222-2222-4222-8222-222222222222' }, f.deps)).status, 403);
  for (const body of [null, {}, { token: 5 }, { token: 'x' }]) assertEquals((await handle(body, f.deps)).status, 400);
  assertEquals(f.left().length, 1);
});

Deno.test('a photo that stays is not forgotten, and doesn\'t loop forever', async () => {
  const all = photos(3);
  const f = fake(all, all);
  assertEquals(await handle({ token: TOKEN }, f.deps, 3), { status: 200, body: { deleted: 0 } });
  assertEquals(f.forgotten, []);
  assertEquals(f.lists(), 2);
  assertEquals(f.errors.length, 1);
});

Deno.test('photos that stay don\'t hold up the others', async () => {
  const all = photos(10);
  const f = fake(all, all.slice(0, 4));
  assertEquals(await handle({ token: TOKEN }, f.deps, 3), { status: 200, body: { deleted: 6 } });
  assertEquals(f.left(), all.slice(0, 4));
  assertEquals(f.errors.length, 1);
});

Deno.test('a failure is logged, not explained', async () => {
  const f = fake(photos(1));
  f.deps.remove = () => Promise.reject(new Error('storage at 10.0.0.5 refused'));
  assertEquals(await handle({ token: TOKEN }, f.deps), { status: 500, body: { error: 'Something went wrong' } });
  assertEquals(f.errors.length, 1);
  assertEquals(f.forgotten, []);
});
