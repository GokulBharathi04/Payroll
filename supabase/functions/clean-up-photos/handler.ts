export type Deps = {
  // Names of photos past their time, oldest first, after the first `skip`. Throws { message, code } when the token is refused.
  listOld(token: string, limit: number, skip: number): Promise<string[]>;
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
  let stuck = 0; // photos that couldn't be deleted: they are listed first again, so step over them
  try {
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const names = await deps.listOld(token, batch, stuck);
      if (names.length === 0) break;
      const gone = await deps.remove(names);
      if (gone.length > 0) await deps.forget(token, gone);
      deleted += gone.length;
      stuck += names.length - gone.length;
      if (names.length < batch) break;
    }
    if (stuck > 0) deps.logError(`clean-up-photos: ${stuck} photos couldn't be deleted`);
    return { status: 200, body: { deleted } };
  } catch (e) {
    const { code, message } = (e ?? {}) as { code?: unknown; message?: unknown };
    if (code === '42501') return { status: 403, body: { error: 'Not allowed' } };
    deps.logError(`clean-up-photos: ${typeof message === 'string' ? message : 'unknown error'}, after ${deleted} deleted`);
    return { status: 500, body: { error: 'Something went wrong' } };
  }
}
