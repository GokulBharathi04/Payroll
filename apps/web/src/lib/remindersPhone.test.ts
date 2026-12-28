import { beforeEach, expect, it, vi } from 'vitest';

// The Android app with Firebase settings: a phone that hands out addresses, and a server that keeps them.
const phone = vi.hoisted(() => {
  const heard: Record<string, ((v: unknown) => void)[]> = {};
  const p = {
    token: 'token-1', twice: false, kept: [] as unknown[],
    // like Capacitor: an event nobody listens to is kept for the next listener
    say(v: string) { const l = heard.registration ?? []; if (l.length) l.forEach(f => f({ value: v })); else p.kept.push({ value: v }); },
    plugin: {
      addListener: async (name: string, f: (v: unknown) => void) => {
        (heard[name] ??= []).push(f);
        if (name === 'registration') p.kept.splice(0).forEach(f);
        return { remove: async () => { heard[name] = heard[name].filter(x => x !== f); } };
      },
      checkPermissions: async () => ({ receive: 'granted' }),
      requestPermissions: async () => ({ receive: 'granted' }),
      createChannel: async () => {},
      register: async () => { setTimeout(() => { p.say(p.token); if (p.twice) setTimeout(() => p.say(p.token)); }); },
      unregister: async () => {},
    },
  };
  return p;
});
const server = vi.hoisted(() => ({ rows: new Set<string>(), signedOut: 0, offline: false }));
vi.mock('@capacitor/push-notifications', () => ({ PushNotifications: phone.plugin }));
vi.mock('./platform', () => ({ isNativeApp: () => true, BUILT_WITH_FIREBASE: true }));
vi.mock('./router', () => ({ navigate: () => {} }));
vi.mock('./supabase', () => ({
  run: async (c: Promise<{ data: unknown }>) => (await c).data,
  sb: {
    auth: { signOut: async () => { server.signedOut++; } },
    rpc: async (name: string, a: { p_address: string }) => {
      if (server.offline) throw new Error('Failed to fetch');
      if (name === 'save_reminder_target') server.rows.add(a.p_address);
      if (name === 'remove_reminder_target') server.rows.delete(a.p_address);
      return { data: server.rows.has(a.p_address) };
    },
  },
}));

const settle = () => new Promise(r => setTimeout(r, 20));
let r: typeof import('./reminders');
beforeEach(async () => {
  const kept = new Map<string, string>();
  vi.stubGlobal('localStorage', { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => kept.set(k, v), removeItem: (k: string) => kept.delete(k) });
  vi.stubGlobal('navigator', { userAgent: 'Android' });
  vi.stubGlobal('window', {});
  Object.assign(phone, { token: 'token-1', twice: false }); phone.kept.length = 0;
  Object.assign(server, { signedOut: 0, offline: false }); server.rows.clear();
  vi.resetModules();
  r = await import('./reminders');
  r.listenForReminders();
});

it('an address told twice isn’t used after it is dropped', async () => {
  phone.twice = true;
  await r.turnOnReminders(); await settle();
  await r.turnOffReminders();
  expect(server.rows.size).toBe(0);
  phone.token = 'token-2';
  await r.turnOnReminders(); await settle();
  expect([...server.rows]).toEqual(['token-2']);
  expect(await r.reminderState()).toBe('on');
});

it('a new address is saved when the server already dropped the old one', async () => {
  await r.turnOnReminders();
  server.rows.clear();
  phone.token = 'token-2';
  await r.refreshReminders();
  expect([...server.rows]).toEqual(['token-2']);
});

it('a new address that comes while the app is open is saved', async () => {
  await r.turnOnReminders();
  phone.say('token-3'); await settle();
  expect([...server.rows]).toEqual(['token-3']);
});

it('nothing is saved for someone who has them off', async () => {
  phone.say('token-3'); await settle();
  await r.refreshReminders();
  expect(server.rows.size).toBe(0);
});

it('signing out removes the address, and works offline too', async () => {
  await r.turnOnReminders();
  await r.signOut();
  expect([server.rows.size, server.signedOut]).toEqual([0, 1]);
  await r.turnOnReminders();
  server.offline = true;
  await r.signOut();
  expect(server.signedOut).toBe(2);
});
