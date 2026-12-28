import { deepStrictEqual, ok, rejects } from 'node:assert/strict';
import { createDecipheriv, createECDH, hkdfSync, randomBytes } from 'node:crypto';
import webpush from 'web-push';
import type { Reminder } from './handler.ts';
import { androidSender, webSender } from './push.ts';

const reminder: Reminder = { id: 'r1', platform: 'android', address: 'phone-1', web_keys: null, title: 'Your shift starts at 9:00 am', body: 'Mark in', path: '/' };
type Call = { url: string; init: RequestInit };
function fetcher(answer: (url: string) => Response) {
  const calls: Call[] = [];
  const f = (url: string | URL | Request, init?: RequestInit) => {
    calls.push({ url: String(url), init: init ?? {} });
    return Promise.resolve(answer(String(url)));
  };
  return { calls, fetch: f as typeof fetch };
}
const b64url = (b: ArrayBuffer | Uint8Array) => btoa(String.fromCharCode(...new Uint8Array(b as ArrayBuffer))).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
const unb64url = (s: string) => Uint8Array.from(atob(s.replaceAll('-', '+').replaceAll('_', '/')), (c) => c.charCodeAt(0));

const pair = await crypto.subtle.generateKey({ name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
const der = new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey));
const account = JSON.stringify({
  project_id: 'payroll-test',
  client_email: 'sender@payroll-test.iam.gserviceaccount.com',
  private_key: `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der)).replace(/(.{64})/g, '$1\n')}\n-----END PRIVATE KEY-----\n`,
});
const google = (send: () => Response) => (url: string) => url.includes('oauth2') ? Response.json({ access_token: 'access', expires_in: 3599 }) : send();

Deno.test('Android: signs in to Google once and sends the message', async () => {
  const f = fetcher(google(() => Response.json({ name: 'projects/payroll-test/messages/1' })));
  const send = androidSender(account, f.fetch);
  deepStrictEqual(await Promise.all([send(reminder), send({ ...reminder, address: 'phone-2' })]), ['sent', 'sent']);
  deepStrictEqual(f.calls.map((c) => c.url), [
    'https://oauth2.googleapis.com/token',
    'https://fcm.googleapis.com/v1/projects/payroll-test/messages:send',
    'https://fcm.googleapis.com/v1/projects/payroll-test/messages:send',
  ]);
  const jwt = new URLSearchParams(f.calls[0].init.body as string).get('assertion')!;
  const [h, c, s] = jwt.split('.');
  ok(await crypto.subtle.verify('RSASSA-PKCS1-v1_5', pair.publicKey, unb64url(s), new TextEncoder().encode(`${h}.${c}`)));
  const claims = JSON.parse(new TextDecoder().decode(unb64url(c)));
  deepStrictEqual([claims.iss, claims.scope, claims.aud, claims.exp - claims.iat], [
    'sender@payroll-test.iam.gserviceaccount.com', 'https://www.googleapis.com/auth/firebase.messaging', 'https://oauth2.googleapis.com/token', 3600]);
  deepStrictEqual(JSON.parse(f.calls[1].init.body as string), {
    message: {
      token: 'phone-1',
      notification: { title: 'Your shift starts at 9:00 am', body: 'Mark in' },
      data: { path: '/' },
      android: { priority: 'HIGH', ttl: '900s', notification: { channel_id: 'reminders' } },
    },
  });
  deepStrictEqual((f.calls[1].init.headers as Record<string, string>).authorization, 'Bearer access');
});

Deno.test('Android: a phone without the app any more is gone, other errors are not', async () => {
  const error = (status: number, errorCode: string) => Response.json({ error: { status: 'X', details: [{ '@type': 'type.googleapis.com/google.firebase.fcm.v1.FcmError', errorCode }] } }, { status });
  deepStrictEqual(await androidSender(account, fetcher(google(() => error(404, 'UNREGISTERED'))).fetch)(reminder), 'gone');
  await rejects(androidSender(account, fetcher(google(() => error(400, 'INVALID_ARGUMENT'))).fetch)(reminder), { message: 'Firebase answered 400 INVALID_ARGUMENT' });
  await rejects(androidSender(account, fetcher(google(() => new Response('not found', { status: 404 }))).fetch)(reminder), { message: 'Firebase answered 404' });
  await rejects(androidSender(account, fetcher(() => new Response('no', { status: 401 })).fetch)(reminder), { message: 'Google sign-in answered 401' });
});

Deno.test('Android: missing or wrong secret', async () => {
  await rejects(androidSender(undefined, fetch)(reminder), { message: 'FCM_SERVICE_ACCOUNT is not set' });
  await rejects(androidSender('{"a":1}', fetch)(reminder), { message: 'FCM_SERVICE_ACCOUNT is not a Firebase service account' });
  await rejects(androidSender('nonsense', fetch)(reminder), { message: 'FCM_SERVICE_ACCOUNT is not a Firebase service account' });
});

// A browser that can read what it is sent (RFC 8291).
const ecdh = createECDH('prime256v1');
ecdh.generateKeys();
const auth = randomBytes(16);
const web: Reminder = { ...reminder, platform: 'web', address: 'https://fcm.googleapis.com/fcm/send/abc', web_keys: { p256dh: b64url(ecdh.getPublicKey()), auth: b64url(auth) } };
const keys = webpush.generateVAPIDKeys();

Deno.test('browser: the browser can read the message', async () => {
  const f = fetcher(() => new Response(null, { status: 201 }));
  deepStrictEqual(await webSender(JSON.stringify(keys), 'https://payroll.example', f.fetch)(web), 'sent');
  const { url, init } = f.calls[0];
  const headers = init.headers as Record<string, string>;
  deepStrictEqual([url, headers.TTL, headers.Urgency, headers['Content-Encoding']], [web.address, '900', 'high', 'aes128gcm']);
  ok(headers.Authorization.includes(keys.publicKey));
  const b = new Uint8Array(init.body as Uint8Array);
  const salt = b.slice(0, 16), senderKey = b.slice(21, 21 + b[20]), cipher = b.slice(21 + b[20]);
  const ikm = hkdfSync('sha256', ecdh.computeSecret(senderKey), auth, new Uint8Array([...new TextEncoder().encode('WebPush: info\0'), ...ecdh.getPublicKey(), ...senderKey]), 32);
  const info = (s: string) => new TextEncoder().encode(`Content-Encoding: ${s}\0`);
  const d = createDecipheriv('aes-128-gcm', new Uint8Array(hkdfSync('sha256', new Uint8Array(ikm), salt, info('aes128gcm'), 16)), new Uint8Array(hkdfSync('sha256', new Uint8Array(ikm), salt, info('nonce'), 12)));
  d.setAuthTag(cipher.slice(-16));
  const text = new TextDecoder().decode(new Uint8Array([...d.update(cipher.slice(0, -16)), ...d.final()])).replace(/\x02\0*$/, '');
  deepStrictEqual(JSON.parse(text), { title: 'Your shift starts at 9:00 am', body: 'Mark in', path: '/' });
});

Deno.test('browser: gone, failing, and not set up', async () => {
  const to = (status: number) => webSender(JSON.stringify(keys), 'https://payroll.example', fetcher(() => new Response(null, { status })).fetch)(web);
  deepStrictEqual([await to(404), await to(410)], ['gone', 'gone']);
  await rejects(to(429), { message: 'The push service answered 429' });
  await rejects(webSender(undefined, 'https://payroll.example', fetch)(web), { message: 'VAPID_KEYS is not set' });
  await rejects(webSender('x', 'https://payroll.example', fetch)(web), { message: 'VAPID_KEYS is not a pair of keys' });
  await rejects(webSender(JSON.stringify(keys), 'http://not-secure.example', fetch)(web), /^Error: VAPID_KEYS or its subject is wrong/);
});

Deno.test('a network error doesn\'t show the address', async () => {
  const broken = ((url: string) => Promise.reject(new TypeError(`error sending request for url (${url})`))) as unknown as typeof fetch;
  await rejects(webSender(JSON.stringify(keys), 'https://payroll.example', broken)(web), { message: 'The push service can\'t be reached' });
  await rejects(androidSender(account, broken)(reminder), { message: 'Google sign-in can\'t be reached' });
});
