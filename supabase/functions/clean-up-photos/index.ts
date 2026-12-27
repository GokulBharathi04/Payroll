import { createClient } from '@supabase/supabase-js';
import { type Deps, handle } from './handler.ts';

// Deletes attendance photos past the time their organisation keeps them. Called at night by private.request_photo_cleanup.
Deno.serve(async (req) => {
  const json = (status: number, body: Record<string, unknown>) => Response.json(body, { status });
  if (req.method !== 'POST') return json(405, { error: 'Use POST' });
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) {
    console.error('clean-up-photos: SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY is not set');
    return json(500, { error: 'Something went wrong' });
  }
  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

  const deps: Deps = {
    async listOld(token, limit, skip) {
      const { data, error } = await admin.rpc('admin_old_photos', { p_token: token, p_limit: limit, p_skip: skip });
      if (error) throw error;
      return data as string[];
    },
    async remove(names) {
      const { data, error } = await admin.storage.from('attendance-photos').remove(names);
      if (error) throw error;
      return data.map((f) => f.name);
    },
    async forget(token, names) {
      const { error } = await admin.rpc('admin_photos_deleted', { p_token: token, p_names: names });
      if (error) throw error;
    },
    logError: (message) => console.error(message),
  };
  const result = await handle(await req.json().catch(() => null), deps);
  return json(result.status, result.body);
});
