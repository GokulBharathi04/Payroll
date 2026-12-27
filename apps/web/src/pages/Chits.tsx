import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtMoney, startOfMonth } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { ChitGroup } from '../lib/chits';
import { OwnerCloseNotice, useWaitingCloses } from './ChitClosing';
import { navigate } from '../lib/router';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, PageHeader, Select } from '../components/ui';

export function GroupStatus({ status }: { status: ChitGroup['status'] }) {
  return status === 'running' ? <Badge tone="green">Running</Badge> : status === 'planned' ? <Badge tone="amber">Being set up</Badge> : <Badge>Closed</Badge>;
}

export default function Chits() {
  const { org } = useOrg();
  const [adding, setAdding] = useState(false);
  const { data, error } = useLoad(() =>
    run<ChitGroup[]>(sb.from('chit_groups').select('*').eq('organisation_id', org.id).order('start_month', { ascending: false }).order('name')), [org.id]);
  const waiting = useWaitingCloses();
  return (
    <>
      <PageHeader title="Chits" subtitle="Chit groups, EMIs and who has taken the chit" actions={<Button onClick={() => setAdding(true)}>New chit group</Button>} />
      <ErrorNote error={error ?? waiting.error} />
      <OwnerCloseNotice />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data} rowKey={g => g.id} onRowClick={g => navigate(`/chits/${g.id}`)} empty="No chit groups yet"
          columns={[
            { label: 'Group', render: g => <span className="font-medium">{g.name}</span> },
            { label: 'Starts', render: g => <span className="whitespace-nowrap">{fmtMonth(g.start_month)}</span> },
            { label: 'Months', num: true, render: g => g.months },
            { label: 'Tickets', num: true, render: g => g.tickets },
            { label: 'Chit value', num: true, render: g => fmtMoney(g.chit_value) },
            { label: 'EMI', num: true, render: g => fmtMoney(g.emi) },
            { label: 'Status', render: g => <span className="flex flex-wrap gap-1"><GroupStatus status={g.status} />{waiting.data?.some(r => r.group_id === g.id) && <Badge tone="amber">Waiting for the owner to close</Badge>}</span> },
          ]} />
      )}
      {adding && <GroupModal group={null} onClose={() => setAdding(false)} onSaved={id => navigate(`/chits/${id}`)} />}
    </>
  );
}

// Adds a group, or edits one. Once it runs, only the details that don't change an amount can be edited.
export function GroupModal({ group: g, onClose, onSaved }: { group: ChitGroup | null; onClose: () => void; onSaved: (id: string) => void }) {
  const { org } = useOrg();
  const [f, setF] = useState({
    name: g?.name ?? '', registration: g?.registration_no ?? '', value: g ? String(g.chit_value) : '', emi: g ? String(g.emi) : '',
    months: g ? String(g.months) : '', tickets: g ? String(g.tickets) : '', commissionType: g?.commission_type ?? 'amount',
    commission: g ? String(g.commission_value) : '', rate: g ? String(g.comparison_rate) : '2', start: (g?.start_month ?? startOfMonth()).slice(0, 7), notes: g?.notes ?? '',
  });
  const { busy, error, act } = useAction();
  const fixed = g !== null && g.status !== 'planned';
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = () => act(async () => {
    const need = (v: string, label: string, whole = false) => {
      const n = Number(v);
      if (v.trim() === '' || !(n > 0) || (whole && !Number.isInteger(n))) throw new Error(`${label}: enter a ${whole ? 'whole ' : ''}number above 0`);
      return n;
    };
    if (!f.name.trim()) throw new Error('Give the chit group a name');
    if (!f.start) throw new Error('Choose the month the chit starts');
    const commission = Number(f.commission || 0), rate = Number(f.rate || 0);
    if (!(commission >= 0) || !(rate >= 0)) throw new Error('The commission and comparison rate can’t be below 0');
    if (f.commissionType === 'percent' && commission > 100) throw new Error('The commission can’t be more than 100%');
    onSaved(await run<string>(sb.rpc('save_chit_group', {
      p_id: g?.id ?? null, p_organisation_id: org.id, p_name: f.name, p_registration_no: f.registration,
      p_chit_value: need(f.value, 'Chit value'), p_emi: need(f.emi, 'EMI'), p_months: need(f.months, 'Months', true), p_tickets: need(f.tickets, 'Tickets', true),
      p_commission_type: f.commissionType, p_commission_value: commission, p_comparison_rate: rate, p_start_month: `${f.start}-01`, p_notes: f.notes,
    })));
  });
  const input = (k: keyof typeof f, props: Record<string, unknown> = {}) =>
    <input className="input" value={f[k]} onChange={e => set(k)(e.target.value)} {...props} />;
  const amount = { type: 'number', min: 0, step: '0.01', disabled: fixed };
  return (
    <Modal open size="lg" title={g ? `Edit ${g.name}` : 'New chit group'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      {fixed && <p className="mb-3 text-sm text-muted">The chit has started, so its amounts, months and tickets are fixed.</p>}
      <FormGrid cols={3}>
        <Field label="Name">{input('name', { autoFocus: true })}</Field>
        <Field label="Registration number" hint="Under the Chit Funds Act">{input('registration')}</Field>
        <Field label="Starts">{input('start', { type: 'month', disabled: fixed })}</Field>
        <Field label="Chit value (₹)">{input('value', amount)}</Field>
        <Field label="EMI each month (₹)">{input('emi', amount)}</Field>
        <Field label="Months">{input('months', { type: 'number', min: 1, disabled: fixed })}</Field>
        <Field label="Tickets">{input('tickets', { type: 'number', min: 1, disabled: fixed })}</Field>
        <Field label="Commission each month">
          <div className="flex gap-2">
            {input('commission', amount)}
            <Select className="w-40" value={f.commissionType} onChange={set('commissionType')} disabled={fixed}
              options={[{ value: 'amount', label: '₹' }, { value: 'percent', label: '% of value' }]} />
          </div>
        </Field>
        <Field label="Comparison rate (% a month)" hint="For the comparison table only">{input('rate', { type: 'number', min: 0, step: '0.01' })}</Field>
        <Field label="Notes" className="sm:col-span-3">{input('notes')}</Field>
      </FormGrid>
    </Modal>
  );
}
