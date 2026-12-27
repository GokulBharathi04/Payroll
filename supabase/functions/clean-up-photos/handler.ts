export type Deps = {
  // Names of photos past their time. Throws { message, code } when the token is refused.
  listOld(token: string, limit: number): Promise<string[]>;
  // Deletes files and returns the names that are gone.
  remove(names: string[]): Promise<string[]>;
  // Takes deleted photos off their marks.
  forget(token: string, names: string[]): Promise<void>;
  logError(message: string): void;
};

export type Result = { status: number; body: Record<string, unknown> };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_ROUNDS = 40; // the rest goes the next night

export async function handle(body: unknown, deps: Deps, batch = 500): Promise<Result> {
  const token = body && typeof body === 'object' ? (body as { token?: unknown }).token : undefined;
  if (typeof token !== 'string' || !UUID.test(token)) return { status: 400, body: { error: 'Send the token' } };
  let deleted = 0;
  try {
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const names = await deps.listOld(token, batch);
      if (names.length === 0) break;
      const gone = await deps.remove(names);
      if (gone.length > 0) await deps.forget(token, gone);
      deleted += gone.length;
      if (gone.length < names.length) {
        // The ones left would be listed again and again, so stop until tomorrow.
        deps.logError(`clean-up-photos: ${names.length - gone.length} photos couldn't be deleted`);
        break;
      }
      if (names.length < batch) break;
    }
    return { status: 200, body: { deleted } };
  } catch (e) {
    const { code, message } = (e ?? {}) as { code?: unknown; message?: unknown };
    if (code === '42501') return { status: 403, body: { error: 'Not allowed' } };
    deps.logError(`clean-up-photos: ${typeof message === 'string' ? message : 'unknown error'}, after ${deleted} deleted`);
    return { status: 500, body: { error: 'Something went wrong' } };
  }
}
