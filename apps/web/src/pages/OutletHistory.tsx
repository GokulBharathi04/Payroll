import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { addDays, fmtDate, todayInIndia } from '../lib/format';
import { assignmentState, canCancelTransfer, type Assignment } from '../lib/assignments';
import type { Employee } from '../lib/types';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Section, Select, useToast } from '../components/ui';

type Action = 'transfer' | 'reassign' | { cancel: Assignment } | { end: Assignment };

// Where one employee has worked, with transfers and days at another outlet.
export default function OutletHistory({ employee, onChanged }: { employee: Employee; onChanged: () => Promise<void> }) {
  const { outlets } = useOrg();
  const toast = useToast();
  const [action, setAction] = useState<Action | null>(null);
  const { data, error, reload } = useLoad(() =>
    run<Assignment[]>(sb.from('employee_assignments').select('*').eq('employee_id', employee.id).order('effective_from', { ascending: false })),
    [employee.id, employee.date_of_joining]);
  const today = todayInIndia();
  const done = (msg: string) => async () => { setAction(null); await Promise.all([reload(), onChanged()]); toast(msg); };
  const status = (a: Assignment) => {
    const s = assignmentState(a, today);
    return s === 'current' ? <Badge tone="green">Now</Badge> : s === 'future' ? <Badge tone="amber">Coming</Badge> : <Badge>Past</Badge>;
  };
  return (
    <Section title="Outlets" subtitle="The home outlet decides which outlet the payslip belongs to"
      actions={employee.is_active && <div className="flex flex-wrap gap-2">
        <Button size="sm" variant="secondary" onClick={() => setAction('reassign')}>Send for some days</Button>
        <Button size="sm" variant="secondary" onClick={() => setAction('transfer')}>Transfer</Button>
      </div>}>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data} rowKey={a => a.id}
          columns={[
            { label: 'Outlet', render: a => <span className="font-medium">{outletName(outlets, a.outlet_id)}</span> },
            { label: 'Type', render: a => a.kind === 'home' ? 'Home outlet' : 'Some days' },
            { label: 'From', render: a => fmtDate(a.effective_from) },
            { label: 'To', render: a => a.effective_to ? fmtDate(a.effective_to) : '—' },
            { label: 'Reason', render: a => a.reason ?? '—' },
            { label: 'Status', render: status },
            { label: '', render: a => canCancelTransfer(a, data)
              ? <Button size="sm" variant="ghost" onClick={() => setAction({ cancel: a })}>Cancel transfer</Button>
              : a.kind === 'temporary' && a.effective_to! > today
                ? <Button size="sm" variant="ghost" onClick={() => setAction({ end: a })}>{assignmentState(a, today) === 'future' ? 'Cancel' : 'End early'}</Button> : null },
          ]} />
      )}
      {(action === 'transfer' || action === 'reassign') &&
        <MoveModal temporary={action === 'reassign'} employee={employee} onClose={() => setAction(null)} onSaved={done(action === 'transfer' ? 'Transfer saved' : 'Saved')} />}
      {action && typeof action === 'object' && 'cancel' in action &&
        <CancelModal a={action.cancel} onClose={() => setAction(null)} onSaved={done('Transfer cancelled')} />}
      {action && typeof action === 'object' && 'end' in action &&
        <EndModal a={action.end} onClose={() => setAction(null)} onSaved={done('Saved')} />}
    </Section>
  );
}

function MoveModal({ temporary, employee, onClose, onSaved }: { temporary: boolean; employee: Employee; onClose: () => void; onSaved: () => Promise<void> }) {
  const { outlets } = useOrg();
  const [outlet, setOutlet] = useState('');
  const [from, setFrom] = useState(todayInIndia());
  const [to, setTo] = useState('');
  const [reason, setReason] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!outlet) throw new Error('Choose an outlet');
    if (!from) throw new Error('Give the date it starts');
    const common = { p_employee_id: employee.id, p_outlet_id: outlet, p_from: from, p_reason: reason };
    if (temporary) {
      if (!to) throw new Error('Give the last day');
      await run(sb.rpc('reassign_employee', { ...common, p_to: to }));
    } else await run(sb.rpc('transfer_employee', common));
    await onSaved();
  });
  return (
    <Modal open title={temporary ? `Send ${employee.full_name} for some days` : `Transfer ${employee.full_name}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>{temporary ? 'Save' : 'Transfer'}</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">{temporary
        ? 'They work at the other outlet on these days. Their home outlet and payslip stay the same.'
        : 'Their payslip belongs to the outlet they are at on the last day of the month. Their state of work changes to the new outlet’s.'}</p>
      <FormGrid cols={2}>
        <Field label="Outlet" className="sm:col-span-2">
          <Select value={outlet} onChange={setOutlet} placeholder="Choose"
            options={outlets.filter(o => o.is_active).map(o => ({ value: o.id, label: o.name }))} />
        </Field>
        <Field label={temporary ? 'First day' : 'From'}><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
        {temporary && <Field label="Last day"><input className="input" type="date" min={from} value={to} onChange={e => setTo(e.target.value)} /></Field>}
        <Field label="Reason" className="sm:col-span-2"><input className="input" value={reason} onChange={e => setReason(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}

function CancelModal({ a, onClose, onSaved }: { a: Assignment; onClose: () => void; onSaved: () => Promise<void> }) {
  const { outlets } = useOrg();
  const { busy, error, act } = useAction();
  const save = () => act(async () => { await run(sb.rpc('cancel_transfer', { p_assignment_id: a.id })); await onSaved(); });
  return (
    <Modal open title="Cancel this transfer?" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Keep it</Button><Button variant="danger" busy={busy} onClick={save}>Cancel transfer</Button></>}>
      <ErrorNote error={error} />
      <p className="text-sm">The move to {outletName(outlets, a.outlet_id)} from {fmtDate(a.effective_from)} is removed, as if it never happened. They go back to the outlet before it.</p>
    </Modal>
  );
}

function EndModal({ a, onClose, onSaved }: { a: Assignment; onClose: () => void; onSaved: () => Promise<void> }) {
  const { outlets } = useOrg();
  const future = assignmentState(a, todayInIndia()) === 'future';
  const [on, setOn] = useState(todayInIndia());
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    await run(sb.rpc('end_assignment', { p_assignment_id: a.id, p_on: future ? addDays(a.effective_from, -1) : on || null }));
    await onSaved();
  });
  return (
    <Modal open title={future ? 'Cancel these days?' : 'End early'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>{future ? 'Keep them' : 'Back'}</Button><Button variant={future ? 'danger' : 'primary'} busy={busy} onClick={save}>{future ? 'Cancel the days' : 'Save'}</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm">{outletName(outlets, a.outlet_id)}, {fmtDate(a.effective_from)} to {fmtDate(a.effective_to)}</p>
      {!future && <Field label="Last day there"><input className="input" type="date" value={on} onChange={e => setOn(e.target.value)} /></Field>}
    </Modal>
  );
}
