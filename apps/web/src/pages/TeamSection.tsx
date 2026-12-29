import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';
import {
  canLinkLogin, canManageLogin, canUnlinkLogin, hasLeft, isOutletPhone, manageUsers, OFFICE_ROLES, removedMessage, resetQuestion, roleChoices, rolesError,
  type RemoveResult, type TeamLogin, needsOutlets,
} from '../lib/team';
import type { Employee, Role } from '../lib/types';
import { Badge, Button, Checkbox, ErrorNote, Field, Loading, Modal, Section, Select, useToast } from '../components/ui';

type Secret = { title: string; login: string; secret: string; label: string; phone?: boolean };

export default function TeamSection() {
  const { org, outlets, userId } = useOrg();
  const [adding, setAdding] = useState<'login' | 'phone' | null>(null);
  const [changing, setChanging] = useState<TeamLogin | null>(null);
  const [resetting, setResetting] = useState<TeamLogin | null>(null);
  const [removing, setRemoving] = useState<TeamLogin | null>(null);
  const [linking, setLinking] = useState<TeamLogin | null>(null);
  const [unlinking, setUnlinking] = useState<TeamLogin | null>(null);
  const [secret, setSecret] = useState<Secret | null>(null);
  const { data, error, loading, reload } = useLoad(
    () => run<TeamLogin[]>(sb.rpc('team_logins', { p_organisation_id: org.id })), [org.id]);
  const outletName = (id: string) => outlets.find(o => o.id === id)?.name ?? 'Unknown outlet';

  return (
    <Section title="Team" subtitle="Everyone who can sign in to this organisation"
      actions={<><Button size="sm" variant="secondary" onClick={() => setAdding('phone')}>Add outlet phone</Button>
        <Button size="sm" variant="secondary" onClick={() => setAdding('login')}>Add login</Button></>}>
      <ErrorNote error={error} />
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
                  <td>{needsOutlets(t.roles) || isOutletPhone(t) ? (t.outlet_ids.map(outletName).join(', ') || 'None') : '—'}</td>
                  <td>
                    {t.employee_id ? `${t.employee_name ?? ''} (${t.employee_no ?? ''})` : canLinkLogin(t) ? <Button size="sm" variant="ghost" onClick={() => setLinking(t)}>Link</Button> : '—'}
                    {hasLeft(t) && <span className="ml-2"><Badge>Left</Badge></span>}
                    {canUnlinkLogin(t, org.login_code) && <Button size="sm" variant="ghost" onClick={() => setUnlinking(t)}>Unlink</Button>}
                  </td>
                  <td className="whitespace-nowrap text-right">
                    {!isOutletPhone(t) && <Button size="sm" variant="ghost" onClick={() => setChanging(t)}>Change roles</Button>}
                    {canManageLogin(t, userId) && (
                      <>
                        <Button size="sm" variant="ghost" onClick={() => setResetting(t)}>{t.employee_id ? 'Reset PIN' : 'Reset password'}</Button>
                        <Button size="sm" variant="ghost" onClick={() => setRemoving(t)}>Remove access</Button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <AddLoginModal open={adding === 'login'} onClose={() => setAdding(null)} onDone={reload} />
      {adding === 'phone' && <AddPhoneModal onClose={() => setAdding(null)} onAdded={async s => { setAdding(null); setSecret(s); await reload(); }} />}
      <ChangeRolesModal login={changing} onClose={() => setChanging(null)} onSaved={async () => { setChanging(null); await reload(); }} />
      {linking && <LinkModal login={linking} onClose={() => setLinking(null)} onSaved={async () => { setLinking(null); await reload(); }} />}
      {unlinking && <UnlinkModal login={unlinking} onClose={() => setUnlinking(null)} onSaved={async () => { setUnlinking(null); await reload(); }} />}
      <ResetModal login={resetting} onClose={() => setResetting(null)} onReset={s => { setResetting(null); setSecret(s); }} />
      <RemoveModal login={removing} onClose={() => setRemoving(null)} onRemoved={async () => { setRemoving(null); await reload(); }} />
      <SecretModal secret={secret} onClose={() => setSecret(null)} />
    </Section>
  );
}

function RoleChoices({ choices, roles, outletIds, onRoles, onOutlets }: {
  choices: Role[]; roles: Role[]; outletIds: string[]; onRoles: (r: Role[]) => void; onOutlets: (o: string[]) => void;
}) {
  const { outlets } = useOrg();
  const toggle = <T,>(list: T[], v: T, on: boolean) => on ? [...list, v] : list.filter(x => x !== v);
  return (
    <>
      <Field label="Roles">
        <div className="flex flex-wrap gap-x-4 gap-y-2">
          {choices.map(r => <Checkbox key={r} label={ROLE_LABELS[r]} checked={roles.includes(r)} onChange={on => onRoles(toggle(roles, r, on))} />)}
        </div>
      </Field>
      {needsOutlets(roles) && (
        <Field label="Outlets they look after">
          <div className="flex flex-wrap gap-x-4 gap-y-2">
            {outlets.map(o => <Checkbox key={o.id} label={o.name} checked={outletIds.includes(o.id)} onChange={on => onOutlets(toggle(outletIds, o.id, on))} />)}
          </div>
        </Field>
      )}
    </>
  );
}

function checkRoles(roles: Role[], outletIds: string[], staff: boolean) {
  const problem = rolesError(roles, outletIds, staff);
  if (problem) throw new Error(problem);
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
    checkRoles(roles, outletIds, false);
    const outlet_ids = needsOutlets(roles) ? outletIds : [];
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
        <RoleChoices choices={OFFICE_ROLES} roles={roles} outletIds={outletIds} onRoles={setRoles} onOutlets={setOutletIds} />
      </div>
    </Modal>
  );
}

// A phone or tablet kept at an outlet, where staff mark attendance with their number and PIN.
function AddPhoneModal({ onClose, onAdded }: { onClose: () => void; onAdded: (s: Secret) => Promise<void> }) {
  const { org, outlets } = useOrg();
  const choices = outlets.filter(o => o.is_active).map(o => ({ value: o.id, label: o.name }));
  const [outlet, setOutlet] = useState(choices.length === 1 ? choices[0].value : '');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!outlet) throw new Error('Choose the outlet');
    const r = await manageUsers<{ login: string; temporary_password: string }>({ action: 'create_device_login', organisation_id: org.id, outlet_id: outlet });
    await onAdded({ title: 'Outlet phone added', login: r.login, secret: r.temporary_password, label: 'Password', phone: true });
  });
  return (
    <Modal open title="Add outlet phone" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} disabled={!org.login_code} onClick={save}>Add phone</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm">A phone or tablet that stays at the outlet. Staff mark in and out on it with their employee number and attendance PIN. It shows nothing else.</p>
      {org.login_code ? <Field label="Outlet"><Select value={outlet} onChange={setOutlet} placeholder="Choose" options={choices} /></Field>
        : <p className="text-sm text-muted">Set a login code in Organisation first.</p>}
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
  // A staff login (linked to an employee) can only be front desk, a manager or a supervisor, or have no role.
  const staff = login.employee_id !== null;
  const choices = roleChoices(login);
  const [roles, setRoles] = useState<Role[]>(login.roles.filter(r => choices.includes(r)));
  const [outletIds, setOutletIds] = useState<string[]>(login.outlet_ids);
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    checkRoles(roles, outletIds, staff);
    await run(sb.rpc('set_member_roles', {
      p_organisation_id: org.id, p_user_id: login.user_id, p_roles: roles,
      p_outlet_ids: needsOutlets(roles) ? outletIds : [],
    }));
    toast('Roles saved');
    await onSaved();
  });
  return (
    <Modal open title={`Change roles for ${login.login}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="flex flex-col gap-3">
        {staff && <p className="text-sm text-muted">This is an employee login: it can be front desk, a manager or a supervisor. With no role ticked they keep their employee login.</p>}
        <RoleChoices choices={choices} roles={roles} outletIds={outletIds} onRoles={setRoles} onOutlets={setOutletIds} />
      </div>
    </Modal>
  );
}

// Links an office login to the person's employee record. They then see their own salary, chit amount, attendance and leave.
function LinkModal({ login, onClose, onSaved }: { login: TeamLogin; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const toast = useToast();
  const [person, setPerson] = useState('');
  const { busy, error: actError, act } = useAction();
  const { data, error } = useLoad(() => run<Pick<Employee, 'id' | 'employee_no' | 'full_name'>[]>(sb.from('employees').select('id, employee_no, full_name')
    .eq('organisation_id', org.id).eq('is_active', true).is('user_id', null).order('full_name')), [org.id]);
  const save = () => act(async () => {
    if (!person) throw new Error('Choose the person');
    await run(sb.rpc('link_login', { p_organisation_id: org.id, p_user_id: login.user_id, p_employee_id: person }));
    toast('Login linked');
    await onSaved();
  });
  return (
    <Modal open title={`Link ${login.login} to an employee`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Link</Button></>}>
      <ErrorNote error={error ?? actError} />
      <p className="mb-3 text-sm">Whoever uses this login will see this person’s salary, chit amount, attendance and leave, so choose their own record.</p>
      <Field label="Employee" hint="Only people without a login are listed">
        <Select value={person} onChange={setPerson} placeholder="Choose" options={(data ?? []).map(e => ({ value: e.id, label: `${e.full_name} (${e.employee_no})` }))} />
      </Field>
    </Modal>
  );
}

function UnlinkModal({ login, onClose, onSaved }: { login: TeamLogin; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const toast = useToast();
  const { busy, error, act } = useAction();
  const save = () => act(async () => { await run(sb.rpc('unlink_login', { p_organisation_id: org.id, p_user_id: login.user_id })); toast('Login unlinked'); await onSaved(); });
  return (
    <Modal open title="Unlink login" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Unlink</Button></>}>
      <ErrorNote error={error} />
      <p className="text-sm">{login.login} keeps its roles but no longer shows {login.employee_name}’s salary and attendance.</p>
    </Modal>
  );
}

function ResetModal({ login, onClose, onReset }: { login: TeamLogin | null; onClose: () => void; onReset: (s: Secret) => void }) {
  const { org } = useOrg();
  const { busy, error, setError, act } = useAction();
  if (!login) return null;
  const pin = login.employee_id !== null;
  const phone = isOutletPhone(login);
  const close = () => { setError(null); onClose(); };
  const reset = () => act(async () => {
    const r = await manageUsers<{ temporary_password: string }>({ action: 'reset_password', organisation_id: org.id, user_id: login.user_id });
    onReset({ title: pin ? 'New PIN' : phone ? 'New password' : 'New temporary password', login: login.login, secret: r.temporary_password, label: pin ? 'PIN' : phone ? 'Password' : 'Temporary password', phone });
  });
  return (
    <Modal open title={pin ? 'Reset PIN' : 'Reset password'} onClose={close}
      footer={<><Button variant="secondary" onClick={close}>Cancel</Button><Button busy={busy} onClick={reset}>{pin ? 'Reset PIN' : 'Reset password'}</Button></>}>
      <ErrorNote error={error} />
      <p className="text-sm">{resetQuestion(login.login, pin)}</p>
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
    const r = await manageUsers<RemoveResult>({ action: 'remove_access', organisation_id: org.id, user_id: login.user_id });
    toast(removedMessage('Access removed', r));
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
      <p className="text-sm text-muted">{secret.phone ? 'Shown once. Sign in with it on the phone that stays at the outlet, then give staff a PIN under Attendance > PINs.'
        : 'Shown once. They’ll choose a new password the first time they sign in.'}</p>
    </Modal>
  );
}
