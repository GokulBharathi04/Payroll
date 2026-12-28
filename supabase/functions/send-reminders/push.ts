import webpush from 'web-push';
import type { Send } from './handler.ts';

const KEEP_SECONDS = 900; // a phone that is off for longer doesn't get it any more

// Network errors can hold the whole address, which works like a key. Say only who couldn't be reached.
async function call(fetcher: typeof fetch, who: string, url: string, init: RequestInit): Promise<Response> {
  try {
    return await fetcher(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(10_000) });
  } catch (e) {
    throw new Error(`${who} ${(e as Error)?.name === 'TimeoutError' ? 'took too long' : 'can\'t be reached'}`);
  }
}

const base64url = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
const encode = (v: unknown) => base64url(new TextEncoder().encode(JSON.stringify(v)));

type Account = { project_id: string; client_email: string; private_key: string };

function readAccount(secret: string | undefined): Account {
  if (!secret) throw new Error('FCM_SERVICE_ACCOUNT is not set');
  try {
    const a = JSON.parse(secret);
    if (a.project_id && a.client_email && a.private_key) return a;
  } catch { /* said below, without the secret */ }
  throw new Error('FCM_SERVICE_ACCOUNT is not a Firebase service account');
}

async function googleAccess(a: Account, fetcher: typeof fetch): Promise<string> {
  const der = Uint8Array.from(atob(a.private_key.replace(/-----[^-]+-----|\s/g, '')), (c) => c.charCodeAt(0));
  const algorithm = { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' };
  const key = await crypto.subtle.importKey('pkcs8', der, algorithm, false, ['sign']);
  const iat = Math.floor(Date.now() / 1000);
  const claims = { iss: a.client_email, scope: 'https://www.googleapis.com/auth/firebase.messaging', aud: 'https://oauth2.googleapis.com/token', iat, exp: iat + 3600 };
  const unsigned = `${encode({ alg: 'RS256', typ: 'JWT' })}.${encode(claims)}`;
  const signature = await crypto.subtle.sign(algorithm, key, new TextEncoder().encode(unsigned));
  const res = await call(fetcher, 'Google sign-in', 'https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${unsigned}.${base64url(new Uint8Array(signature))}` }).toString(),
  });
  if (!res.ok) {
    await res.body?.cancel();
    throw new Error(`Google sign-in answered ${res.status}`);
  }
  return (await res.json()).access_token;
}

// Android phones, through Firebase. `secret`: the service account's JSON file.
export function androidSender(secret: string | undefined, fetcher: typeof fetch): Send {
  let access: Promise<string> | undefined; // one sign-in for the whole batch
  return async (r) => {
    const account = readAccount(secret);
    const token = await (access ??= googleAccess(account, fetcher));
    const res = await call(fetcher, 'Firebase', `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(account.project_id)}/messages:send`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({
        message: {
          token: r.address,
          notification: { title: r.title, body: r.body },
          data: { path: r.path },
          android: { priority: 'HIGH', ttl: `${KEEP_SECONDS}s`, notification: { channel_id: 'reminders' } },
        },
      }),
    });
    const answer = await res.json().catch(() => null);
    if (res.ok) return 'sent';
    const code = answer?.error?.details?.find((d: { errorCode?: string }) => d.errorCode)?.errorCode;
    if (code === 'UNREGISTERED') return 'gone';
    throw new Error(`Firebase answered ${res.status}${code ? ` ${code}` : ''}`);
  };
}

// Browsers. `secret`: {"publicKey","privateKey"}. `subject`: who is sending, as the push services ask.
export function webSender(secret: string | undefined, subject: string, fetcher: typeof fetch): Send {
  return async (r) => {
    if (!secret) throw new Error('VAPID_KEYS is not set');
    let request;
    try {
      const { publicKey, privateKey } = JSON.parse(secret);
      request = webpush.generateRequestDetails(
        { endpoint: r.address, keys: r.web_keys! },
        JSON.stringify({ title: r.title, body: r.body, path: r.path }),
        { vapidDetails: { subject, publicKey, privateKey }, TTL: KEEP_SECONDS, urgency: 'high', contentEncoding: 'aes128gcm' },
      );
    } catch (e) {
      if (e instanceof SyntaxError) throw new Error('VAPID_KEYS is not a pair of keys');
      if (/vapid/i.test((e as Error).message)) throw new Error(`VAPID_KEYS or its subject is wrong: ${(e as Error).message}`);
      throw new Error('This browser\'s keys can\'t be used');
    }
    const headers: Record<string, string> = {};
    for (const [k, v] of Object.entries(request.headers)) if (k !== 'Content-Length') headers[k] = String(v);
    // no redirects: only the push services the database accepted are called
    const res = await call(fetcher, 'The push service', request.endpoint, { method: 'POST', headers, body: new Uint8Array(request.body!) });
    await res.body?.cancel();
    if (res.ok) return 'sent';
    if (res.status === 404 || res.status === 410) return 'gone';
    throw new Error(`The push service answered ${res.status}`);
  };
}
