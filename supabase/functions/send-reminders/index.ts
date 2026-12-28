import { createClient } from '@supabase/supabase-js';
import { type Deps, handle, type Reminder } from './handler.ts';
import { androidSender, webSender } from './push.ts';

// Sends the reminders that are due to phones and browsers. Called by private.send_reminders.
Deno.serve(async (req) => {
  const json = (status: number, body: Record<string, unknown>) => Response.json(body, { status });
  if (req.method !== 'POST') return json(405, { error: 'Use POST' });
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) {
    console.error('send-reminders: SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY is not set');
    return json(500, { error: 'Something went wrong' });
  }
  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

  const deps: Deps = {
    async take(token) {
      const { data, error } = await admin.rpc('admin_take_reminders', { p_token: token });
      if (error) throw error;
      return data as Reminder[];
    },
    android: androidSender(Deno.env.get('FCM_SERVICE_ACCOUNT'), fetch),
    web: webSender(Deno.env.get('VAPID_KEYS'), url, fetch),
    async report(token, taken, sent, gone) {
      const { error } = await admin.rpc('admin_reminders_sent', { p_token: token, p_taken: taken, p_sent: sent, p_gone: gone });
      if (error) throw error;
    },
    logError: (message) => console.error(message),
  };
  const result = await handle(await req.json().catch(() => null), deps);
  return json(result.status, result.body);
});
