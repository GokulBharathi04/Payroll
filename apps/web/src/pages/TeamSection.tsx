import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';
import { manageUsers, type TeamLogin } from '../lib/team';
import type { Role } from '../lib/types';
import { Button, Checkbox, ErrorNote, Field, Loading, Modal, Section, useToast } from '../components/ui';

const OFFICE_ROLES: Role[] = ['owner', 'payroll', 'front_desk', 'supervisor'];

type Secret = { title: string; login: string; secret: string; label: string };

export default function TeamSection() {
  const { org, outlets } = useOrg();
  const [adding, setAdding] = useState(false);
  const [changing, setChanging] = useState<TeamLogin | null>(null);
  const [removing, setRemoving] = useState<TeamLogin | null>(null);
  const [secret, setSecret] = useState<Secret | null>(null);
  const { data, error, loading, reload } = useLoad(
    () => run<TeamLogin[]>(sb.rpc('team_logins', { p_organisation_id: org.id })), [org.id]);
  const { error: resetError, act } = useAction();
  const outletName = (id: string) => outlets.find(o => o.id === id)?.name ?? 'Unknown outlet';

  const reset = (t: TeamLogin) => act(async () => {
    const r = await manageUsers<{ temporary_password: string }>({ action: 'reset_password', organisation_id: org.id, user_id: t.user_id });
    setSecret({ title: t.employee_id ? 'New PIN' : 'New temporary password', login: t.login, secret: r.temporary_password, label: t.employee_id ? 'PIN' : 'Temporary password' });
  });

  return (
    <Section title="Team" subtitle="Everyone who can sign in to this organisation"
      actions={<Button size="sm" variant="secondary" onClick={() => setAdding(true)}>Add login</Button>}>
      <ErrorNote error={error ?? resetError} />
      {loading && !data ? <Loading /> : (data?.length ?? 0) === 0 ? (
        <p className="text-sm text-muted">No logins yet.</p>
      ) : (
        <div className="table-wrap">
          <table className="table">
            <thead><tr><th>Login</th><th>Roles</th><th>Outlets</th><th>Employee</th><th></th></tr></thead>
            <tbody>
              {data!.map(t => (
                <tr key={t.user_id}>
                  <td className="font-medium">{t.login}</td>
                  <td>{t.roles.map(r => ROLE_LABELS[r] ?? r).join(', ') || '—'}</td>
                  <td>{t.roles.includes('supervisor') ? (t.outlet_ids.map(outletName).join(', ') || 'None') : '—'}</td>
                  <td>{t.employee_id ? `${t.employee_name ?? ''} (${t.employee_no ?? ''})` : '—'}</td>
                  <td className="whitespace-nowrap text-right">
                    <Button size="sm" variant="ghost" onClick={() => setChanging(t)}>Change roles</Button>
                    <Button size="sm" variant="ghost" onClick={() => void reset(t)}>{t.employee_id ? 'Reset PIN' : 'Reset password'}</Button>
                    <Button size="sm" variant="ghost" onClick={() => setRemoving(t)}>Remove access</Button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <AddLoginModal open={adding} onClose={() => setAdding(false)} onDone={reload} />
      <ChangeRolesModal login={changing} onClose={() => setChanging(null)} onSaved={async () => { setChanging(null); await reload(); }} />
      <RemoveModal login={removing} onClose={() => setRemoving(null)} onRemoved={async () => { setRemoving(null); await reload(); }} />
      <SecretModal secret={secret} onClose={() => setSecret(null)} />
    </Section>
  );
}

function RoleChoices({ roles, outletIds, onRoles, onOutlets }: {
  roles: Role[]; outletIds: string[]; onRoles: (r: Role[]) => void; onOutlets: (o: string[]) => void;
}) {
  const { outlets } = useOrg();
  const toggle = <T,>(list: T[], v: T, on: boolean) => on ? [...list, v] : list.filter(x => x !== v);
  return (
    <>
      <Field label="Roles">
        <div className="flex flex-wrap gap-x-4 gap-y-2">
          {OFFICE_ROLES.map(r => <Checkbox key={r} label={ROLE_LABELS[r]} checked={roles.includes(r)} onChange={on => onRoles(toggle(roles, r, on))} />)}
        </div>
      </Field>
      {roles.includes('supervisor') && (
        <Field label="Outlets they supervise">
          <div className="flex flex-wrap gap-x-4 gap-y-2">
            {outlets.map(o => <Checkbox key={o.id} label={o.name} checked={outletIds.includes(o.id)} onChange={on => onOutlets(toggle(outletIds, o.id, on))} />)}
          </div>
        </Field>
      )}
    </>
  );
}

function checkRoles(roles: Role[], outletIds: string[]) {
  if (roles.length === 0) throw new Error('Pick at least one role');
  if (roles.includes('supervisor') && outletIds.length === 0) throw new Error('Pick the outlets this supervisor looks after');
}

function AddLoginModal({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => Promise<void> }) {
  const { org } = useOrg();
  const [kind, setKind] = useState<'email' | 'username'>('email');
  const [value, setValue] = useState('');
  const [roles, setRoles] = useState<Role[]>([]);
  const [outletIds, setOutletIds] = useState<string[]>([]);
  const [result, setResult] = useState<{ login: string; temporary_password: string } | null>(null);
  const { busy, error, setError, act } = useAction();
  const noCode = !org.login_code;

  const close = () => { setValue(''); setRoles([]); setOutletIds([]); setResult(null); setKind('email'); setError(null); onClose(); };
  const save = () => act(async () => {
    if (!value.trim()) throw new Error(kind === 'email' ? 'Enter an email' : 'Enter a username');
    checkRoles(roles, outletIds);
    const outlet_ids = roles.includes('supervisor') ? outletIds : [];
    const r = await manageUsers<{ login: string; temporary_password: string }>({
      action: 'create_office_login', organisation_id: org.id, roles, outlet_ids,
      ...(kind === 'email' ? { email: value.trim() } : { username: value.trim() }),
    });
    setResult(r);
    await onDone();
  });

  if (!open) return null;
  if (result) {
    return <SecretModal onClose={close} secret={{ title: 'Login created', login: result.login, secret: result.temporary_password, label: 'Temporary password' }} />;
  }
  return (
    <Modal open title="Add login" onClose={close}
      footer={<><Button variant="secondary" onClick={close}>Cancel</Button><Button busy={busy} onClick={save}>Add login</Button></>}>
      <ErrorNote error={error} />
      <div className="flex flex-col gap-3">
        <div className="flex gap-4 text-sm">
          <label className="inline-flex items-center gap-2"><input type="radio" name="login-kind" checked={kind === 'email'} onChange={() => setKind('email')} /> Email</label>
          <label className="inline-flex items-center gap-2"><input type="radio" name="login-kind" checked={kind === 'username'} onChange={() => setKind('username')} disabled={noCode} /> Username</label>
        </div>
        {noCode && <p className="text-xs text-muted">Set a login code in Organisation to use usernames.</p>}
        <Field label={kind === 'email' ? 'Email' : 'Username'}>
          {kind === 'email'
            ? <input className="input" type="email" value={value} onChange={e => setValue(e.target.value)} autoFocus />
            : <div className="flex items-center gap-1"><span className="text-sm text-muted">{org.login_code}-</span><input className="input" value={value} onChange={e => setValue(e.target.value)} autoFocus /></div>}
        </Field>
        <RoleChoices roles={roles} outletIds={outletIds} onRoles={setRoles} onOutlets={setOutletIds} />
      </div>
    </Modal>
  );
}

function ChangeRolesModal({ login, onClose, onSaved }: { login: TeamLogin | null; onClose: () => void; onSaved: () => Promise<void> }) {
  if (!login) return null;
  return <ChangeRolesForm key={login.user_id} login={login} onClose={onClose} onSaved={onSaved} />;
}

function ChangeRolesForm({ login, onClose, onSaved }: { login: TeamLogin; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const toast = useToast();
  const [roles, setRoles] = useState<Role[]>(login.roles.filter(r => OFFICE_ROLES.includes(r)));
  const [outletIds, setOutletIds] = useState<string[]>(login.outlet_ids);
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    checkRoles(roles, outletIds);
    await run(sb.rpc('set_member_roles', {
      p_organisation_id: org.id, p_user_id: login.user_id, p_roles: roles,
      p_outlet_ids: roles.includes('supervisor') ? outletIds : [],
    }));
    toast('Roles saved');
    await onSaved();
  });
  return (
    <Modal open title={`Change roles for ${login.login}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="flex flex-col gap-3">
        <RoleChoices roles={roles} outletIds={outletIds} onRoles={setRoles} onOutlets={setOutletIds} />
      </div>
    </Modal>
  );
}

function RemoveModal({ login, onClose, onRemoved }: { login: TeamLogin | null; onClose: () => void; onRemoved: () => Promise<void> }) {
  const { org } = useOrg();
  const toast = useToast();
  const { busy, error, setError, act } = useAction();
  if (!login) return null;
  const close = () => { setError(null); onClose(); };
  const remove = () => act(async () => {
    await manageUsers({ action: 'remove_access', organisation_id: org.id, user_id: login.user_id });
    toast('Access removed');
    await onRemoved();
  });
  return (
    <Modal open title="Remove access" onClose={close}
      footer={<><Button variant="secondary" onClick={close}>Cancel</Button><Button variant="danger" busy={busy} onClick={remove}>Remove access</Button></>}>
      <ErrorNote error={error} />
      <p className="text-sm">Remove {login.login}’s access to {org.name}?</p>
    </Modal>
  );
}

// Shows a temporary password or PIN once; nothing is kept after the modal closes.
function SecretModal({ secret, onClose }: { secret: Secret | null; onClose: () => void }) {
  const toast = useToast();
  if (!secret) return null;
  const copy = async () => {
    try { await navigator.clipboard.writeText(secret.secret); toast('Copied'); } catch { toast('Couldn’t copy. Select it and copy by hand.'); }
  };
  return (
    <Modal open title={secret.title} onClose={onClose} footer={<Button onClick={onClose}>Done</Button>}>
      <dl className="mb-3 grid grid-cols-[auto_1fr] gap-x-4 gap-y-2 text-sm">
        <dt className="text-muted">Login</dt><dd className="font-medium">{secret.login}</dd>
        <dt className="text-muted">{secret.label}</dt>
        <dd className="flex items-center gap-2"><span className="font-mono font-medium">{secret.secret}</span><Button size="sm" variant="secondary" onClick={() => void copy()}>Copy</Button></dd>
      </dl>
      <p className="text-sm text-muted">Shown once. They’ll choose a new password the first time they sign in.</p>
    </Modal>
  );
}
