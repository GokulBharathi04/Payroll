import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtMoney } from '../lib/format';
import { STATES, stateName, PF_ESI_NOTE } from '../lib/payroll';
import { LOGIN_CODE_RE } from '../lib/team';
import TeamSection from './TeamSection';
import JobRoles from './JobRoles';
import DeductionSettings from './DeductionSettings';
import AttendanceSettings from './AttendanceSettings';
import { currentPosition } from '../lib/marking';
import { parsePlace } from '../lib/attendance';
import type { Outlet, SlabRow, SlabTable } from '../lib/types';
import { Badge, Button, Checkbox, ErrorNote, Field, FormGrid, Loading, Modal, Notice, PageHeader, Section, Select, useToast } from '../components/ui';

export default function Settings() {
  const { roles } = useOrg();
  return (
    <>
      <PageHeader title="Settings" />
      <OrganisationSection />
      <OutletsSection />
      <JobRoles />
      {roles.includes('owner') && <TeamSection />}
      <AttendanceSettings />
      <DeductionSettings />
      <SlabsSection />
      <Notice>{PF_ESI_NOTE}</Notice>
    </>
  );
}

function OrganisationSection() {
  const { org, roles, reloadOrg } = useOrg();
  const toast = useToast();
  const [name, setName] = useState(org.name);
  const [state, setState] = useState(org.state_code);
  const { busy, error, act } = useAction();
  const [code, setCode] = useState(org.login_code ?? '');
  useEffect(() => { setName(org.name); setState(org.state_code); setCode(org.login_code ?? ''); }, [org]);
  const codeBad = code !== '' && !LOGIN_CODE_RE.test(code);
  const save = () => act(async () => {
    if (codeBad) throw new Error('Login code: lowercase letters and digits, 3 to 20.');
    try {
      await run(sb.from('organisations').update({ name: name.trim(), state_code: state, login_code: code === '' ? null : code }).eq('id', org.id));
    } catch (e) {
      if ((e as { code?: string }).code === '23505') throw new Error('That code is already used.');
      throw e;
    }
    await reloadOrg();
    toast('Saved');
  });
  const owner = roles.includes('owner');
  return (
    <Section title="Organisation" subtitle={owner ? undefined : 'Only the owner can change these'}>
      <ErrorNote error={error} />
      <FormGrid cols={3}>
        <Field label="Name"><input className="input" value={name} onChange={e => setName(e.target.value)} disabled={!owner} /></Field>
        <Field label="State"><Select value={state} onChange={setState} disabled={!owner} options={STATES.map(s => ({ value: s.code, label: s.name }))} /></Field>
        {owner && (
          <Field label="Login code" className="sm:col-span-3"
            hint={<span className={codeBad ? 'text-red-700' : undefined}>Short code staff type before their employee number, like aasife-e0007. Lowercase letters and digits, 3 to 20.</span>}>
            <input className="input" value={code} onChange={e => setCode(e.target.value.trim())} />
          </Field>
        )}
        {owner && <div className="flex items-end"><Button busy={busy} onClick={save}>Save</Button></div>}
      </FormGrid>
    </Section>
  );
}

function OutletsSection() {
  const { org, outlets, reloadOrg } = useOrg();
  const [editing, setEditing] = useState<Outlet | 'new' | null>(null);
  return (
    <Section title="Outlets" actions={<Button size="sm" variant="secondary" onClick={() => setEditing('new')}>Add outlet</Button>}>
      {outlets.length === 0 ? <p className="text-sm text-muted">No outlets yet.</p> : (
        <div className="table-wrap">
          <table className="table">
            <thead><tr><th>Name</th><th>State</th><th>Location</th><th>Status</th><th></th></tr></thead>
            <tbody>
              {outlets.map(o => (
                <tr key={o.id}>
                  <td className="font-medium">{o.name}</td>
                  <td>{stateName(o.state_code)}</td>
                  <td>{o.latitude === null ? <span className="text-muted">Not set</span> : `Within ${o.radius_m} m`}</td>
                  <td>{o.is_active ? <Badge tone="green">Open</Badge> : <Badge>Closed</Badge>}</td>
                  <td className="text-right"><Button size="sm" variant="ghost" onClick={() => setEditing(o)}>Edit</Button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <OutletModal outlet={editing} orgId={org.id} defaultState={org.state_code} onClose={() => setEditing(null)}
        onSaved={async () => { setEditing(null); await reloadOrg(); }} />
    </Section>
  );
}

function OutletModal({ outlet, orgId, defaultState, onClose, onSaved }: {
  outlet: Outlet | 'new' | null; orgId: string; defaultState: string; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const [name, setName] = useState('');
  const [state, setState] = useState(defaultState);
  const [open, setOpen] = useState(true);
  const [place, setPlace] = useState('');
  const [radius, setRadius] = useState('150');
  const [found, setFound] = useState<string | null>(null);
  const { busy, error, act } = useAction();
  useEffect(() => {
    if (!outlet) return;
    setName(outlet === 'new' ? '' : outlet.name);
    setState(outlet === 'new' ? defaultState : outlet.state_code);
    setOpen(outlet === 'new' ? true : outlet.is_active);
    setPlace(outlet === 'new' || outlet.latitude === null ? '' : `${outlet.latitude}, ${outlet.longitude}`);
    setRadius(String(outlet === 'new' ? 150 : outlet.radius_m));
    setFound(null);
  }, [outlet, defaultState]);
  if (!outlet) return null;
  const save = () => act(async () => {
    if (!name.trim()) throw new Error('Give the outlet a name');
    const radius_m = Number(radius);
    if (!Number.isInteger(radius_m) || radius_m < 20 || radius_m > 5000) throw new Error('The outlet area is 20 to 5,000 metres');
    const row = { name: name.trim(), state_code: state, radius_m, ...parsePlace(place) };
    if (outlet === 'new') await run(sb.from('outlets').insert({ organisation_id: orgId, ...row }));
    else await run(sb.from('outlets').update({ ...row, is_active: open }).eq('id', outlet.id));
    await onSaved();
  });
  const here = () => act(async () => {
    setFound(null);
    const p = await currentPosition();
    if (!p) throw new Error('Your location didn’t come through. Allow location for this site and try again.');
    setPlace(`${p.latitude.toFixed(6)}, ${p.longitude.toFixed(6)}`);
    setFound(`Exact to ${Math.round(p.accuracy)} m.${p.accuracy > 50 ? ' Try again on a phone near the door for a better one.' : ''}`);
  });
  return (
    <Modal open title={outlet === 'new' ? 'Add outlet' : 'Edit outlet'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="flex flex-col gap-3">
        <Field label="Name"><input className="input" value={name} onChange={e => setName(e.target.value)} autoFocus /></Field>
        <Field label="State"><Select value={state} onChange={setState} options={STATES.map(s => ({ value: s.code, label: s.name }))} /></Field>
        <Field label="Location" hint={found ?? 'Latitude and longitude, as copied from Google Maps. Used to check attendance marks.'}>
          <input className="input" value={place} onChange={e => setPlace(e.target.value)} placeholder="11.664300, 78.146000" />
        </Field>
        <div><Button size="sm" variant="secondary" busy={busy} onClick={here}>I’m at the outlet, use my location</Button></div>
        <Field label="Outlet area (metres around it)"><input className="input" type="number" min={20} max={5000} value={radius} onChange={e => setRadius(e.target.value)} /></Field>
        {outlet !== 'new' && <Checkbox label="Open" checked={open} onChange={setOpen} />}
      </div>
    </Modal>
  );
}

function SlabsSection() {
  const { org } = useOrg();
  const [adding, setAdding] = useState(false);
  const { data, error, loading, reload } = useLoad(async () => {
    const tables = await run<SlabTable[]>(sb.from('slab_tables').select('*').eq('organisation_id', org.id).order('code').order('effective_from', { ascending: false }));
    const rows = tables.length ? await run<SlabRow[]>(sb.from('slab_rows').select('*').in('slab_table_id', tables.map(t => t.id)).order('from_amount')) : [];
    return { tables, rows };
  }, [org.id]);
  return (
    <Section title="Slab tables" subtitle="Professional tax and other amounts that depend on a range of pay"
      actions={<Button size="sm" variant="secondary" onClick={() => setAdding(true)}>Add slab table</Button>}>
      <ErrorNote error={error} />
      {loading && !data ? <Loading /> : (data?.tables.length ?? 0) === 0 ? (
        <p className="text-sm text-muted">No slab tables yet. Add your state’s Professional tax slabs.</p>
      ) : (
        <div className="grid gap-4 lg:grid-cols-2">
          {data!.tables.map(t => <SlabCard key={t.id} table={t} rows={data!.rows.filter(r => r.slab_table_id === t.id)} onChanged={reload} />)}
        </div>
      )}
      <NewSlabModal open={adding} onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await reload(); }} />
    </Section>
  );
}

function SlabCard({ table, rows, onChanged }: { table: SlabTable; rows: SlabRow[]; onChanged: () => Promise<void> }) {
  const [from, setFrom] = useState('');
  const [amount, setAmount] = useState('');
  const { busy, error, act } = useAction();
  const add = () => act(async () => {
    const f = Number(from), a = Number(amount);
    if (from === '' || !(f >= 0)) throw new Error('Enter the pay the slab starts from');
    if (amount === '' || !(a >= 0)) throw new Error('Enter the amount');
    await run(sb.from('slab_rows').insert({ organisation_id: table.organisation_id, slab_table_id: table.id, from_amount: f, amount: a }));
    setFrom(''); setAmount('');
    await onChanged();
  });
  const remove = (r: SlabRow) => act(async () => { await run(sb.from('slab_rows').delete().eq('id', r.id)); await onChanged(); });
  return (
    <div className="rounded-lg border border-line">
      <div className="border-b border-line px-3 py-2">
        <div className="text-sm font-semibold"><span className="font-mono text-xs text-muted">{table.code}</span> {table.name}</div>
        <div className="text-xs text-muted">{table.state_code ? stateName(table.state_code) : 'All states'}</div>
      </div>
      <div className="p-3">
        <ErrorNote error={error} />
        <table className="mb-3 w-full text-sm">
          <thead><tr className="text-xs text-muted"><th className="text-left font-medium">Pay from</th><th className="text-left font-medium">Up to</th><th className="text-right font-medium">Amount</th><th></th></tr></thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={r.id} className="border-t border-line/70">
                <td className="py-1.5 tabular-nums">{fmtMoney(r.from_amount)}</td>
                <td className="py-1.5 tabular-nums text-muted">{rows[i + 1] ? `below ${fmtMoney(rows[i + 1].from_amount)}` : 'and above'}</td>
                <td className="py-1.5 text-right tabular-nums">{fmtMoney(r.amount)}</td>
                <td className="py-1.5 text-right"><button type="button" className="text-xs text-red-700 hover:underline" onClick={() => remove(r)}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
        <div className="flex items-end gap-2">
          <Field label="Pay from (₹)"><input className="input" type="number" min={0} value={from} onChange={e => setFrom(e.target.value)} /></Field>
          <Field label="Amount (₹)"><input className="input" type="number" min={0} value={amount} onChange={e => setAmount(e.target.value)} /></Field>
          <Button size="md" variant="secondary" busy={busy} onClick={add}>Add</Button>
        </div>
      </div>
    </div>
  );
}

function NewSlabModal({ open, onClose, onSaved }: { open: boolean; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const [code, setCode] = useState('PT');
  const [name, setName] = useState('Professional tax');
  const [state, setState] = useState(org.state_code);
  const [from, setFrom] = useState('2000-01-01');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    const c = code.trim().toUpperCase();
    if (!/^[A-Z][A-Z0-9_]{0,19}$/.test(c)) throw new Error('The code is capital letters, numbers and _');
    await run(sb.from('slab_tables').insert({ organisation_id: org.id, code: c, name: name.trim(), state_code: state || null, effective_from: from }));
    await onSaved();
  });
  return (
    <Modal open={open} title="Add slab table" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Add</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">Salary rules use a slab table by its code. To change the slabs from a date, add a table with the same code and a later start date.</p>
      <FormGrid cols={2}>
        <Field label="Code"><input className="input font-mono uppercase" value={code} onChange={e => setCode(e.target.value)} /></Field>
        <Field label="Name"><input className="input" value={name} onChange={e => setName(e.target.value)} /></Field>
        <Field label="State"><Select value={state} onChange={setState} placeholder="All states" options={STATES.map(s => ({ value: s.code, label: s.name }))} /></Field>
        <Field label="Applies from"><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}
