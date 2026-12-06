import { createClient } from '@supabase/supabase-js';

// Vite fills these from apps/web/.env.local; the payroll dev project is the fallback.
// The publishable key is meant for browsers: row-level security decides access.
const env = ((import.meta as unknown as { env?: Record<string, string | undefined> }).env ?? {});

export const SUPABASE_URL: string = env.VITE_SUPABASE_URL || 'https://rfhiuyhnmtvovfpdgbjo.supabase.co';
export const SUPABASE_KEY: string = env.VITE_SUPABASE_PUBLISHABLE_KEY || 'sb_publishable_2JcAkW09V8_mKAjJLpYXEg_cdsX8QzM';

export const sb = createClient(SUPABASE_URL, SUPABASE_KEY, {
  auth: { persistSession: true, autoRefreshToken: true },
});

type DbError = { message?: string; code?: string };

// Turns a database or API error into a sentence for the screen.
export function errorText(e: unknown): string {
  if (!e) return 'Something went wrong. Try again.';
  if (typeof e === 'string') return e;
  const err = e as DbError;
  const msg = err.message ?? String(e);
  if (err.code === '42501') {
    return /permission denied|row-level security/i.test(msg) ? 'You don’t have permission to do this.' : msg;
  }
  if (err.code === '23505') {
    if (/name/i.test(msg)) return 'That name is already used.';
    if (/code/i.test(msg)) return 'That code is already used.';
    if (/sequence/i.test(msg)) return 'Another rule already has that order number.';
    if (/from_amount/i.test(msg)) return 'Another slab already starts at that amount.';
    return 'This already exists.';
  }
  if (err.code === '23514') return 'Some values aren’t allowed. Check the form and try again.';
  if (err.code === '23503') return 'This is linked to something that doesn’t exist or can’t be removed.';
  if (/Failed to fetch|NetworkError/i.test(msg)) return 'Can’t reach the server. Check your connection.';
  return msg;
}

type Result = { data: unknown; error: unknown };

// Awaits a Supabase call and throws its error, so screens can use try/catch.
export async function run<T>(call: PromiseLike<Result>): Promise<T> {
  const { data, error } = await call;
  if (error) throw error;
  return data as T;
}
