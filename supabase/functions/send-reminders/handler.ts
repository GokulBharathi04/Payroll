export type Reminder = {
  id: string;
  platform: 'android' | 'web';
  address: string;
  web_keys: { p256dh: string; auth: string } | null;
  title: string;
  body: string;
  path: string;
};

// 'gone': the phone or browser doesn't exist any more. Anything else that goes wrong throws, without the address in the message.
export type Send = (r: Reminder) => Promise<'sent' | 'gone'>;

export type Deps = {
  // Loads the keys for browsers, and makes them the first time. Throws like take.
  prepare(token: string): Promise<void>;
  // What is waiting, one for each device. Taken once. Throws { message, code } when the token is refused.
  take(token: string): Promise<Reminder[]>;
  android: Send;
  web: Send;
  report(token: string, taken: string[], sent: string[], gone: string[]): Promise<void>;
  logError(message: string): void;
};

export type Result = { status: number; body: Record<string, unknown> };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const AT_ONCE = 40;

export async function handle(body: unknown, deps: Deps): Promise<Result> {
  const token = body && typeof body === 'object' ? (body as { token?: unknown }).token : undefined;
  if (typeof token !== 'string' || !UUID.test(token)) return { status: 400, body: { error: 'Send the token' } };
  try {
    await deps.prepare(token);
    const list = await deps.take(token);
    if (list.length === 0) return { status: 200, body: { sent: 0, failed: 0 } };
    const sent = new Set<string>();
    const gone: string[] = [];
    const trouble = new Set<string>();
    let accepted = 0;
    for (let i = 0; i < list.length; i += AT_ONCE) {
      await Promise.all(list.slice(i, i + AT_ONCE).map(async (r) => {
        try {
          if (await deps[r.platform](r) === 'gone') return void gone.push(r.address);
          accepted++;
          sent.add(r.id);
        } catch (e) {
          trouble.add(`${r.platform}: ${e instanceof Error ? e.message : 'unknown error'}`);
        }
      }));
    }
    for (const t of trouble) deps.logError(`send-reminders: ${t}`);
    await deps.report(token, [...new Set(list.map((r) => r.id))], [...sent], gone);
    return { status: 200, body: { sent: accepted, failed: list.length - accepted } };
  } catch (e) {
    const { code, message } = (e ?? {}) as { code?: unknown; message?: unknown };
    if (code === '42501') return { status: 403, body: { error: 'Not allowed' } };
    deps.logError(`send-reminders: ${typeof message === 'string' ? message : 'unknown error'}`);
    return { status: 500, body: { error: 'Something went wrong' } };
  }
}
