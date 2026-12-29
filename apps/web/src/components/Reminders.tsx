import { useAction, useLoad } from '../lib/hooks';
import { reminderState, turnOffReminders, turnOnReminders } from '../lib/reminders';
import { isNativeApp } from '../lib/platform';
import { Button, ErrorNote } from './ui';

// Turning reminders on or off for this phone or browser.
export default function Reminders({ employee, supervisor, owner = false }: { employee: boolean; supervisor: boolean; owner?: boolean }) {
  const { data: state, error, reload } = useLoad(reminderState, []);
  const { busy, error: actError, act } = useAction();
  if (!state || state === 'none') return error ? <ErrorNote error={error} /> : null;
  const change = (fn: () => Promise<void>) => act(async () => { try { await fn(); } finally { await reload(); } });
  const here = isNativeApp() ? 'on this phone' : 'in this browser';
  const about = [
    employee && 'before your shift, if you forget to mark in or out, and when your overtime is decided',
    supervisor && 'when someone at your outlets hasn’t marked in',
    owner && 'when the staff insurance is about to end',
  ].filter(Boolean).join(', and ');
  return (
    <section className="rounded-lg border border-line bg-white p-4">
      <h2 className="text-sm font-semibold">Reminders</h2>
      <ErrorNote error={actError ?? error} />
      {state === 'on' ? (
        <p className="mt-1 text-sm text-muted">
          Reminders are on {here}.{' '}
          <button type="button" className="font-medium text-teal-ink hover:underline" disabled={busy} onClick={() => change(turnOffReminders)}>Turn off</button>
        </p>
      ) : (
        <>
          <p className="mt-1 text-sm text-muted">Get a message {about}.</p>
          {state === 'off' && <Button className="mt-3" variant="secondary" busy={busy} onClick={() => change(turnOnReminders)}>Turn on reminders</Button>}
          {state === 'blocked' && <p className="mt-2 text-sm">Notifications are blocked {here}. Allow them for Payroll in your {isNativeApp() ? 'phone' : 'browser'} settings, then open this page again.</p>}
          {state === 'home_screen' && <p className="mt-2 text-sm">On an iPhone or iPad, tap Share, then Add to Home Screen. Open Payroll from there to turn reminders on.</p>}
        </>
      )}
    </section>
  );
}
