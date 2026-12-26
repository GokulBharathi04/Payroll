import { createClient } from '@supabase/supabase-js';
import { type Deps, handle, Refusal } from './handler.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// Letters and digits without 0, O, 1, l, I.
const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';

function randomInts(count: number, below: number): number[] {
  // Rejection sampling keeps every value equally likely.
  const limit = Math.floor(0x100000000 / below) * below;
  const out: number[] = [];
  const buf = new Uint32Array(1);
  while (out.length < count) {
    crypto.getRandomValues(buf);
    if (buf[0] < limit) out.push(buf[0] % below);
  }
  return out;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json(405, { error: 'Use POST' });

  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) {
    console.error('manage-users: SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY is not set');
    return json(500, { error: 'Something went wrong. Try again.' });
  }
  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

  const deps: Deps = {
    async callerId() {
      const token = (req.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '');
      if (!token) return null;
      const { data, error } = await admin.auth.getUser(token);
      return error || !data.user ? null : data.user.id;
    },
    async rpc<T>(fn: string, args: Record<string, unknown>) {
      const { data, error } = await admin.rpc(fn, args);
      if (error) throw { message: error.message, code: error.code };
      return data as T;
    },
    async createUser(email, password, appMetadata) {
      const { data, error } = await admin.auth.admin.createUser({
        email, password, email_confirm: true, app_metadata: appMetadata,
      });
      if (error || !data.user) {
        if (error && /already|registered|exists/i.test(error.message)) {
          throw new Refusal('That login is already in use');
        }
        throw new Error(`createUser failed: ${error?.message ?? 'no user returned'}`);
      }
      return data.user.id;
    },
    async deleteUser(userId) {
      const { error } = await admin.auth.admin.deleteUser(userId);
      if (error) throw new Error(`deleteUser failed: ${error.message}`);
    },
    async setPassword(userId, password) {
      const { error } = await admin.auth.admin.updateUserById(userId, { password });
      if (error) throw new Error('setPassword failed');
    },
    async banUser(userId) {
      const { error } = await admin.auth.admin.updateUserById(userId, { ban_duration: '876000h' });
      if (error) throw new Error('banUser failed');
    },
    randomPin: () => randomInts(6, 10).join(''),
    randomPassword: () => randomInts(12, ALPHABET.length).map((i) => ALPHABET[i]).join(''),
    logError: (message) => console.error(message),
  };

  let body: unknown = null;
  try {
    body = await req.json();
  } catch {
    return json(400, { error: 'Send a JSON body' });
  }
  const result = await handle(body, deps);
  return json(result.status, result.body);
});
