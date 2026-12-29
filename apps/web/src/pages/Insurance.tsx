import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtMoney, fmtNum, todayInIndia, toNum } from '../lib/format';
import { downloadCsv } from '../lib/payroll';
import { ID_CARD_TYPES, checkFile, removeEmployeeFile, uploadEmployeeFile, useFileUrl } from '../lib/files';
import { KINDS, coverState, kindLabel, notCovered, policyState, type Cover, type Policy, type PolicyKind } from '../lib/insurance';
import type { Employee } from '../lib/types';
import { Badge, Button, Checkbox, DataTable, ErrorNote, Field, FormGrid, Loading, Menu, Modal, Notice, PageHeader, Section, Select, Stat, useToast } from '../components/ui';
import { navigate } from '../lib/router';
import { FilePick } from './EmployeeForm';

type Staff = Pick<Employee, 'id' | 'employee_no' | 'full_name' | 'outlet_id' | 'is_active' | 'date_of_joining'>;

export default function Insurance() {
  const { org } = useOrg();
  const toast = useToast();
  const today = todayInIndia();
  const [adding, setAdding] = useState(false);
  const { data, error } = useLoad(() => run<(Policy & { insurance_covers: Cover[] })[]>(
    sb.from('insurance_policies').select('*, insurance_covers(*)').eq('organisation_id', org.id).order('period_to', { ascending: false })), [org.id]);
  return (
    <>
      <PageHeader title="Insurance" subtitle="Group policies for your staff. Employees don’t see this" actions={<Button onClick={() => setAdding(true)}>Add policy</Button>} />
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data} rowKey={p => p.id} onRowClick={p => navigate(`/insurance/${p.id}`)} empty="No policies yet"
          columns={[
            { label: 'Insurer', render: p => <><span className="font-medium">{p.insurer}</span> <span className="text-xs text-muted">{p.policy_no}</span></> },
            { label: 'Kind', render: p => kindLabel(p.kind) },
            { label: 'Period', render: p => <span className="whitespace-nowrap">{fmtDate(p.period_from)} to {fmtDate(p.period_to)}</span> },
            { label: 'Covered now', num: true, render: p => p.insurance_covers.filter(c => coverState(c, p, today) === 'current').length },
            { label: 'Premium', num: true, render: p => fmtMoney(p.premium) },
            { label: 'Status', render: p => { const s = policyState(p, today); return <Badge tone={s.tone}>{s.label}</Badge>; } },
          ]} />
      )}
      {adding && <PolicyModal policy={null} onClose={() => setAdding(false)} onSaved={id => { toast('Policy saved'); navigate(`/insurance/${id}`); }} />}
    </>
  );
}

export function PolicyPage({ id }: { id: string }) {
  const { outlets } = useOrg();
  const toast = useToast();
  const today = todayInIndia();
  const [open, setOpen] = useState<'edit' | 'delete' | 'add' | null>(null);
  const [editing, setEditing] = useState<Cover | null>(null);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const policy = await run<Policy>(sb.from('insurance_policies').select('*').eq('id', id).single());
    const [covers, staff] = await Promise.all([
      run<Cover[]>(sb.from('insurance_covers').select('*').eq('policy_id', id).order('covered_from')),
      run<Staff[]>(sb.from('employees').select('id, employee_no, full_name, outlet_id, is_active, date_of_joining')
        .eq('organisation_id', policy.organisation_id).order('employee_no')),
    ]);
    const no = (c: Cover) => staff.find(e => e.id === c.employee_id)?.employee_no ?? '';
    covers.sort((a, b) => no(a).localeCompare(no(b)));   // one person's covers stay in order of date
    return { policy, covers, staff };
  }, [id]);
  const fileUrl = useFileUrl(data?.policy.document_path);

  if (!data) return error ? <ErrorNote error={error} /> : <Loading />;
  const { policy: p, covers, staff } = data;
  const person = (c: Cover) => staff.find(e => e.id === c.employee_id);
  const state = policyState(p, today);
  const ended = p.period_to < today;
  const without = ended ? [] : notCovered(staff, covers, p, today);
  const left = covers.filter(c => person(c)?.is_active === false && coverState(c, p, today) !== 'past');

  const remove = () => act(async () => {
    await run(sb.rpc('delete_insurance_policy', { p_id: id }));
    if (p.document_path) await removeEmployeeFile(p.document_path);
    navigate('/insurance');
  });
  const exportCsv = () => downloadCsv(`insurance-${p.period_from.slice(0, 7)}.csv`, [
    ['Employee no', 'Name', 'Outlet', 'Covered from', 'Covered to', 'Sum insured', 'Member number', 'Nominee', 'Relation'],
    ...covers.map(c => [person(c)?.employee_no, person(c)?.full_name, outletName(outlets, person(c)?.outlet_id), c.covered_from, c.covered_to ?? p.period_to,
      c.sum_insured ?? p.sum_insured, c.member_no, c.nominee_name, c.nominee_relation]),
  ]);

  return (
    <>
      <PageHeader back={{ to: '/insurance', label: 'Insurance' }}
        title={<span className="flex flex-wrap items-center gap-2">{p.insurer} <Badge tone={state.tone}>{state.label}</Badge></span>}
        subtitle={[kindLabel(p.kind), p.policy_no, `${fmtDate(p.period_from)} to ${fmtDate(p.period_to)}`].filter(Boolean).join(' · ')}
        actions={<>
          <Button variant="secondary" onClick={() => setOpen('edit')}>Edit policy</Button>
          <Button onClick={() => setOpen('add')}>Add people</Button>
          <Menu label="More" items={[...(covers.length ? [{ label: 'Download as CSV', onClick: exportCsv }] : []), { label: 'Delete policy', onClick: () => setOpen('delete') }]} />
        </>} />
      <ErrorNote error={actError ?? error} />
      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label="Covered now" value={covers.filter(c => coverState(c, p, today) === 'current').length} />
        <Stat label="Staff without cover" value={without.length} tone={without.length ? 'warn' : undefined} />
        <Stat label="Premium" value={fmtMoney(p.premium)} />
        <Stat label="Sum insured per person" value={p.sum_insured === null ? '—' : `₹${fmtNum(p.sum_insured)}`} />
      </div>
      {without.length > 0 && covers.length > 0 && <Notice tone="warn">Not covered: {without.map(e => e.full_name).join(', ')}.</Notice>}
      {left.length > 0 && <Notice tone="warn">Left, but still covered: {left.map(c => person(c)!.full_name).join(', ')}. Give their cover a last day.</Notice>}
      {(p.notes || p.document_path) && <Section title="Policy">
        {p.notes && <p className="whitespace-pre-wrap text-sm">{p.notes}</p>}
        {p.document_path && <p className="mt-1 text-sm">{fileUrl ? <a href={fileUrl} target="_blank" rel="noreferrer" className="text-teal-ink underline">Open the policy document</a> : 'Policy document'}</p>}
      </Section>}
      <DataTable rows={covers} rowKey={c => c.id} onRowClick={setEditing} empty="Nobody is covered yet. Add people to start."
        columns={[
          { label: 'Employee', render: c => <><span className="font-medium">{person(c)?.full_name}</span> <span className="text-xs text-muted">{person(c)?.employee_no}</span></> },
          { label: 'Outlet', render: c => outletName(outlets, person(c)?.outlet_id) },
          { label: 'Covered', render: c => <span className="whitespace-nowrap">{fmtDate(c.covered_from)} to {fmtDate(c.covered_to ?? p.period_to)}{coverState(c, p, today) === 'past' && !ended && <span className="text-muted"> (ended)</span>}</span> },
          { label: 'Member number', render: c => c.member_no ?? '—' },
          { label: 'Nominee', render: c => c.nominee_name ? `${c.nominee_name}${c.nominee_relation ? ` (${c.nominee_relation})` : ''}` : '—' },
          { label: 'Sum insured', num: true, render: c => (c.sum_insured ?? p.sum_insured) === null ? '—' : fmtMoney(c.sum_insured ?? p.sum_insured) },
          { label: '', className: 'text-right', render: c => <Button size="sm" variant="ghost" onClick={() => setEditing(c)}>Edit</Button> },
        ]} />
      <p className="mt-3 text-xs text-muted">The premium is part of the labour cost by outlet on the overview, spread over the days of the policy. Days when nobody is covered aren’t counted. It is never on a payslip.</p>

      {open === 'edit' && <PolicyModal policy={p} onClose={() => setOpen(null)} onSaved={() => { setOpen(null); toast('Policy saved'); void reload(); }} />}
      {open === 'add' && <AddPeople policy={p} staff={notCovered(staff, covers, p, today)} onClose={() => setOpen(null)}
        onAdded={async n => { setOpen(null); await reload(); toast(`${n} ${n === 1 ? 'person' : 'people'} added`); }} />}
      {editing && <CoverModal cover={editing} policy={p} name={person(editing)?.full_name ?? 'Cover'} onClose={() => setEditing(null)}
        onSaved={async text => { setEditing(null); await reload(); toast(text); }} />}
      <Modal open={open === 'delete'} title="Delete this policy?" onClose={() => setOpen(null)}
        footer={<><Button variant="secondary" onClick={() => setOpen(null)}>Back</Button><Button variant="danger" busy={busy} onClick={remove}>Delete policy</Button></>}>
        <ErrorNote error={actError} />
        <p className="text-sm">The policy, its document and the {covers.length} {covers.length === 1 ? 'cover' : 'covers'} in it will be removed. Its premium leaves the labour cost of past months too.</p>
      </Modal>
    </>
  );
}

const numOrNull = (v: string) => v === '' ? null : Number(v);

function PolicyModal({ policy, onClose, onSaved }: { policy: Policy | null; onClose: () => void; onSaved: (id: string) => void }) {
  const { org } = useOrg();
  const [f, setF] = useState({
    insurer: policy?.insurer ?? '', no: policy?.policy_no ?? '', kind: policy?.kind ?? 'group_health', sum: policy?.sum_insured == null ? '' : String(policy.sum_insured),
    premium: policy ? String(policy.premium) : '', from: policy?.period_from ?? '', to: policy?.period_to ?? '', notes: policy?.notes ?? '',
  });
  const [file, setFile] = useState<File | null>(null);
  const [removed, setRemoved] = useState(false);
  const { busy, error, setError, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const saved = policy?.document_path ?? null;
  const save = () => act(async () => {
    const path = file ? await uploadEmployeeFile(org.id, 'insurance', 'policy', file) : removed ? null : saved;
    let id: string;
    try {
      id = await run<string>(sb.rpc('save_insurance_policy', {
        p_id: policy?.id ?? null, p_organisation_id: org.id, p_insurer: f.insurer, p_policy_no: f.no, p_kind: f.kind, p_sum_insured: numOrNull(f.sum),
        p_premium: numOrNull(f.premium), p_from: f.from || null, p_to: f.to || null, p_notes: f.notes, p_document_path: path,
      }));
    } catch (e) {
      if (file && path) await removeEmployeeFile(path);
      throw e;
    }
    if (saved && saved !== path) await removeEmployeeFile(saved);
    onSaved(id);
  });
  return (
    <Modal open title={policy ? 'Edit policy' : 'Add policy'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save policy</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Insurer"><input className="input" value={f.insurer} onChange={e => set('insurer')(e.target.value)} /></Field>
        <Field label="Policy number"><input className="input" value={f.no} onChange={e => set('no')(e.target.value)} /></Field>
        <Field label="Kind"><Select value={f.kind} onChange={v => setF(p => ({ ...p, kind: v as PolicyKind }))} options={KINDS} /></Field>
        <Field label="Sum insured per person (₹)"><input className="input" type="number" min={0} inputMode="decimal" value={f.sum} onChange={e => set('sum')(e.target.value)} /></Field>
        <Field label="First day"><input className="input" type="date" value={f.from} onChange={e => set('from')(e.target.value)} /></Field>
        <Field label="Last day"><input className="input" type="date" min={f.from} value={f.to} onChange={e => set('to')(e.target.value)} /></Field>
        <Field label="Premium for the whole policy (₹)" className="sm:col-span-2"><input className="input" type="number" min={0} step="0.01" inputMode="decimal" value={f.premium} onChange={e => set('premium')(e.target.value)} /></Field>
        <Field label="Notes" className="sm:col-span-2"><textarea className="input" rows={2} value={f.notes} onChange={e => set('notes')(e.target.value)} /></Field>
        <FilePick label="Policy document" hint="Picture or PDF, up to 5 MB" accept={ID_CARD_TYPES} file={file} savedPath={removed ? null : saved}
          onPick={x => { if (!x) return; const bad = checkFile(x, ID_CARD_TYPES); setError(bad); if (!bad) { setFile(x); setRemoved(false); } }}
          onRemove={() => { setFile(null); setRemoved(true); }} />
      </FormGrid>
    </Modal>
  );
}

function AddPeople({ policy, staff, onClose, onAdded }: { policy: Policy; staff: Staff[]; onClose: () => void; onAdded: (n: number) => Promise<void> }) {
  const { outlets } = useOrg();
  const today = todayInIndia();
  const [picked, setPicked] = useState(() => new Set(staff.map(e => e.id)));
  const [from, setFrom] = useState(today > policy.period_from && today <= policy.period_to ? today : policy.period_from);
  const { busy, error, act } = useAction();
  const toggle = (id: string, on: boolean) => setPicked(p => { const n = new Set(p); if (on) n.add(id); else n.delete(id); return n; });
  const add = () => act(async () => {
    if (!from) throw new Error('Choose the first day');
    await onAdded(await run<number>(sb.rpc('add_insurance_covers', { p_policy_id: policy.id, p_employee_ids: [...picked], p_from: from })));
  });
  return (
    <Modal open title="Add people" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} disabled={picked.size === 0} onClick={add}>Add {picked.size || ''}</Button></>}>
      <ErrorNote error={error} />
      {staff.length === 0 ? <p className="text-sm">Everyone who works here is covered.</p> : <>
        <div className="mb-3 flex flex-wrap items-end justify-between gap-3">
          <Field label="Covered from"><input className="input" type="date" min={policy.period_from} max={policy.period_to} value={from} onChange={e => setFrom(e.target.value)} /></Field>
          <div className="pb-2"><Checkbox label="Everyone" checked={picked.size === staff.length} onChange={on => setPicked(new Set(on ? staff.map(e => e.id) : []))} /></div>
        </div>
        <ul className="divide-y divide-line rounded-md border border-line">
          {staff.map(e => (
            <li key={e.id} className="flex items-center justify-between gap-3 px-3 py-2 text-sm">
              <Checkbox label={<>{e.full_name} <span className="text-xs text-muted">{e.employee_no}</span></>} checked={picked.has(e.id)} onChange={on => toggle(e.id, on)} />
              <span className="text-xs text-muted">{outletName(outlets, e.outlet_id)}</span>
            </li>
          ))}
        </ul>
      </>}
    </Modal>
  );
}

function CoverModal({ cover, policy, name, onClose, onSaved }: { cover: Cover; policy: Policy; name: string; onClose: () => void; onSaved: (text: string) => Promise<void> }) {
  const [f, setF] = useState({
    from: cover.covered_from, to: cover.covered_to ?? '', sum: cover.sum_insured === null ? '' : String(cover.sum_insured), member: cover.member_no ?? '',
    nominee: cover.nominee_name ?? '', relation: cover.nominee_relation ?? '', share: cover.premium_share === null ? '' : String(cover.premium_share),
  });
  const [removing, setRemoving] = useState(false);
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = () => act(async () => {
    await run(sb.rpc('save_insurance_cover', {
      p_id: cover.id, p_from: f.from || null, p_to: f.to || null, p_sum_insured: numOrNull(f.sum), p_member_no: f.member,
      p_nominee_name: f.nominee, p_nominee_relation: f.relation, p_premium_share: numOrNull(f.share),
    }));
    await onSaved('Cover saved');
  });
  const remove = () => act(async () => {
    await run(sb.rpc('delete_insurance_cover', { p_id: cover.id }));
    await onSaved('Cover removed');
  });
  return (
    <Modal open title={name} onClose={onClose}
      footer={removing
        ? <><Button variant="secondary" onClick={() => setRemoving(false)}>Back</Button><Button variant="danger" busy={busy} onClick={remove}>Remove cover</Button></>
        : <><Button variant="ghost" onClick={() => setRemoving(true)}>Remove</Button><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save cover</Button></>}>
      <ErrorNote error={error} />
      {removing ? <p className="text-sm">Remove this only if it was added by mistake. If {name} left, go back and give the cover a last day.</p> : (
        <FormGrid cols={2}>
          <Field label="Covered from"><input className="input" type="date" min={policy.period_from} max={policy.period_to} value={f.from} onChange={e => set('from')(e.target.value)} /></Field>
          <Field label="Last day" hint={`Empty: until ${fmtDate(policy.period_to)}`}><input className="input" type="date" min={f.from} max={policy.period_to} value={f.to} onChange={e => set('to')(e.target.value)} /></Field>
          <Field label="Member number"><input className="input" value={f.member} onChange={e => set('member')(e.target.value)} /></Field>
          <Field label="Sum insured (₹)" hint={policy.sum_insured === null ? undefined : `Empty: ${fmtMoney(policy.sum_insured)}`}><input className="input" type="number" min={0} inputMode="decimal" value={f.sum} onChange={e => set('sum')(e.target.value)} /></Field>
          <Field label="Nominee"><input className="input" value={f.nominee} onChange={e => set('nominee')(e.target.value)} /></Field>
          <Field label="Relation"><input className="input" value={f.relation} onChange={e => set('relation')(e.target.value)} placeholder="Wife, father" /></Field>
          <Field label="Own share of the premium (₹)" className="sm:col-span-2" hint={toNum(policy.premium) ? 'Empty: an equal part of the premium' : undefined}><input className="input" type="number" min={0} step="0.01" inputMode="decimal" value={f.share} onChange={e => set('share')(e.target.value)} /></Field>
        </FormGrid>
      )}
    </Modal>
  );
}
