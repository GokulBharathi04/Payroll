import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { manageUsers, removedMessage, removeLoginQuestion, resetQuestion, type RemoveResult } from '../lib/team';
import type { Employee } from '../lib/types';
import { Button, ErrorNote, Modal, Section, useToast } from '../components/ui';

type Shown = { username: string; pin: string };

// Create, reset or remove an employee's portal login. A PIN is shown once and dropped when dismissed.
export default function PortalLoginCard({ employee, onChanged }: { employee: Employee; onChanged: () => void }) {
  const { org } = useOrg();
  const toast = useToast();
  const [shown, setShown] = useState<Shown | null>(null);
  const [removing, setRemoving] = useState(false);
  const [confirmReset, setConfirmReset] = useState(false);
  const { busy, error, setError, act } = useAction();

  const userId = employee.user_id;
  // A login linked in Settings > Team keeps its own name.
  const { data: login, error: loginError } = useLoad(async () => (userId ? run<string | null>(sb.rpc('employee_login_name', { p_employee_id: employee.id })) : null), [employee.id, userId]);
  const username = login ?? '…';

  const create = () => act(async () => {
    const r = await manageUsers<{ username: string; pin: string }>({ action: 'create_employee_login', employee_id: employee.id });
    setShown({ username: r.username, pin: r.pin });
    onChanged();
  });
  const reset = () => act(async () => {
    if (!userId) return;
    const r = await manageUsers<{ temporary_password: string }>({ action: 'reset_password', organisation_id: org.id, user_id: userId });
    setConfirmReset(false);
    setShown({ username, pin: r.temporary_password });
  });
  const remove = () => act(async () => {
    if (!userId) return;
    const r = await manageUsers<RemoveResult>({ action: 'remove_access', organisation_id: org.id, user_id: userId });
    setRemoving(false);
    setShown(null);
    toast(removedMessage('Login removed', r));
    onChanged();
  });
  const copy = async (text: string) => {
    try { await navigator.clipboard.writeText(text); toast('Copied'); } catch { toast('Couldn’t copy. Select it and copy by hand.'); }
  };

  let body;
  if (!org.login_code && !userId) {
    body = <p className="text-sm text-muted">Set a login code in <a href="#/settings" className="text-teal-ink underline">Settings</a> before creating staff logins.</p>;
  } else if (!userId && !employee.is_active) {
    body = <p className="text-sm text-muted">This person has left, so they can’t have a login.</p>;
  } else if (!userId) {
    body = (
      <div className="flex flex-col items-start gap-3">
        <p className="text-sm text-muted">No portal login yet.</p>
        <Button size="sm" busy={busy} onClick={create}>Create login</Button>
      </div>
    );
  } else {
    body = (
      <div className="flex flex-col items-start gap-3">
        <p className="text-sm">Username: <span className="font-medium">{username}</span></p>
        <div className="flex gap-2">
          <Button size="sm" variant="secondary" onClick={() => { setError(null); setConfirmReset(true); }}>Reset PIN</Button>
          <Button size="sm" variant="ghost" onClick={() => { setError(null); setRemoving(true); }}>Remove login</Button>
        </div>
      </div>
    );
  }

  return (
    <Section title="Portal login" subtitle="Lets this person sign in to the staff portal">
      <div className="p-4">
        <ErrorNote error={removing || confirmReset ? null : error ?? loginError} />
        {shown && (
          <div className="mb-3 rounded-md border border-line bg-slate-50 p-3 text-sm">
            <p>Username: <span className="font-medium">{shown.username}</span></p>
            <p className="mt-1 flex items-center gap-2">PIN: <span className="font-mono font-medium">{shown.pin}</span>
              <Button size="sm" variant="secondary" onClick={() => void copy(shown.pin)}>Copy</Button></p>
            <p className="mt-2 text-muted">Shown once. They’ll choose their own PIN the first time they sign in.</p>
            <div className="mt-2"><Button size="sm" variant="ghost" onClick={() => setShown(null)}>Done</Button></div>
          </div>
        )}
        {body}
      </div>
      <Modal open={confirmReset} title="Reset PIN" onClose={() => setConfirmReset(false)}
        footer={<><Button variant="secondary" onClick={() => setConfirmReset(false)}>Cancel</Button><Button busy={busy} onClick={reset}>Reset PIN</Button></>}>
        <ErrorNote error={error} />
        <p className="text-sm">{resetQuestion(username, true)}</p>
      </Modal>
      <Modal open={removing} title="Remove login" onClose={() => setRemoving(false)}
        footer={<><Button variant="secondary" onClick={() => setRemoving(false)}>Cancel</Button><Button variant="danger" busy={busy} onClick={remove}>Remove login</Button></>}>
        <ErrorNote error={error} />
        <p className="text-sm">{removeLoginQuestion(employee.full_name)}</p>
      </Modal>
    </Section>
  );
}
