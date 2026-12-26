import { useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtDate, fmtMoney, isoDay, toNum } from '../lib/format';
import { personOptions } from '../lib/people';
import type { Person } from '../lib/chits';
import { Badge, Button, Checkbox, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, PageHeader, Select, Toolbar, useToast } from '../components/ui';

type Bill = { id: string; employee_id: string; bill_date: string; bill_no: string | null; amount: number; note: string | null; payslip_id: string | null };

export default function ParcelBills() {
  const { org } = useOrg();
  const toast = useToast();
  const [q, setQ] = useState('');
  const [showSettled, setShowSettled] = useState(false);
  const [editing, setEditing] = useState<Bill | 'new' | null>(null);
  const [deleting, setDeleting] = useState<Bill | null>(null);
  const del = useAction();
  const { data, error, reload } = useLoad(async () => {
    let bills = sb.from('parcel_bills').select('*').eq('organisation_id', org.id);
    if (!showSettled) bills = bills.is('payslip_id', null);
    const [rows, people] = await Promise.all([
      run<Bill[]>(bills.order('bill_date', { ascending: false }).order('entered_at', { ascending: false }).limit(500)),
      run<Person[]>(sb.rpc('people_directory', { p_organisation_id: org.id })),
    ]);
    return { rows, people: new Map(people.map(p => [p.employee_id, p])) };
  }, [org.id, showSettled]);

  const rows = useMemo(() => {
    const s = q.trim().toLowerCase();
    return (data?.rows ?? []).filter(b => {
      const p = data?.people.get(b.employee_id);
      return !s || [p?.full_name, p?.employee_no, b.bill_no].some(v => v?.toLowerCase().includes(s));
    });
  }, [data, q]);
  const waiting = rows.filter(b => !b.payslip_id).reduce((t, b) => t + toNum(b.amount), 0);

  const remove = () => del.act(async () => {
    await run(sb.rpc('delete_parcel_bill', { p_id: deleting!.id }));
    setDeleting(null);
    await reload();
    toast('Bill deleted');
  });

  return (
    <>
      <PageHeader title="Parcel bills" subtitle="Each bill comes off the salary of the month it is dated in, or the next one"
        actions={<Button onClick={() => setEditing('new')} disabled={!data?.people.size}>Add bill</Button>} />
      <ErrorNote error={error} />
      <Toolbar>
        <Field label="Search" className="w-56"><input className="input" value={q} onChange={e => setQ(e.target.value)} placeholder="Name, number, bill" /></Field>
        <div className="pb-2"><Checkbox label="Show bills already deducted" checked={showSettled} onChange={setShowSettled} /></div>
      </Toolbar>
      {!data ? !error && <Loading /> : <>
        <DataTable rows={rows} rowKey={b => b.id} empty={showSettled || q ? 'No bills match' : 'No bills waiting to be deducted'}
          columns={[
            { label: 'Date', render: b => <span className="whitespace-nowrap">{fmtDate(b.bill_date)}</span> },
            { label: 'Employee', render: b => <><span className="font-medium">{data.people.get(b.employee_id)?.full_name ?? '—'}</span> <span className="text-xs text-muted">{data.people.get(b.employee_id)?.employee_no}</span></> },
            { label: 'Bill no', render: b => b.bill_no ?? '—' },
            { label: 'Note', render: b => b.note ?? '' },
            { label: 'Amount', num: true, render: b => fmtMoney(b.amount) },
            { label: '', className: 'text-right whitespace-nowrap', render: b => b.payslip_id ? <Badge>Deducted</Badge> : <>
              <Button size="sm" variant="ghost" onClick={() => setEditing(b)}>Edit</Button>
              <Button size="sm" variant="ghost" onClick={() => { del.setError(null); setDeleting(b); }}>Delete</Button>
            </> },
          ]} />
        {rows.length > 0 && <p className="mt-3 text-right text-sm">Waiting to be deducted: <span className="font-semibold tabular-nums">{fmtMoney(waiting)}</span></p>}
      </>}
      {editing && data && <BillModal bill={editing === 'new' ? null : editing} people={[...data.people.values()]} onClose={() => setEditing(null)}
        onSaved={async again => { if (!again) setEditing(null); await reload(); toast('Bill saved'); }} />}
      <Modal open={deleting !== null} title="Delete this bill?" onClose={() => setDeleting(null)}
        footer={<><Button variant="secondary" onClick={() => setDeleting(null)}>Back</Button><Button variant="danger" busy={del.busy} onClick={remove}>Delete bill</Button></>}>
        <ErrorNote error={del.error} />
        {deleting && <p className="text-sm">{data?.people.get(deleting.employee_id)?.full_name}: {fmtMoney(deleting.amount)}, {fmtDate(deleting.bill_date)}</p>}
      </Modal>
    </>
  );
}

function BillModal({ bill, people, onClose, onSaved }: {
  bill: Bill | null; people: Person[]; onClose: () => void; onSaved: (again: boolean) => Promise<void>;
}) {
  const { org } = useOrg();
  const [f, setF] = useState({
    employee: bill?.employee_id ?? '', date: bill?.bill_date ?? isoDay(), no: bill?.bill_no ?? '', amount: bill ? String(bill.amount) : '', note: bill?.note ?? '',
  });
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = (again: boolean) => act(async () => {
    if (!f.employee) throw new Error('Choose an employee');
    if (!(Number(f.amount) > 0)) throw new Error('Enter an amount above 0');
    await run(sb.rpc('save_parcel_bill', {
      p_id: bill?.id ?? null, p_organisation_id: org.id, p_employee_id: f.employee, p_bill_date: f.date || null, p_bill_no: f.no, p_amount: Number(f.amount), p_note: f.note,
    }));
    if (again) setF(p => ({ ...p, employee: '', no: '', amount: '', note: '' }));
    await onSaved(again);
  });
  return (
    <Modal open title={bill ? 'Edit bill' : 'Add bill'} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        {!bill && <Button variant="secondary" busy={busy} onClick={() => save(true)}>Save and add another</Button>}
        <Button busy={busy} onClick={() => save(false)}>Save bill</Button>
      </>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Employee" className="sm:col-span-2"><Select value={f.employee} onChange={set('employee')} placeholder="Choose" options={personOptions(people, f.employee)} /></Field>
        <Field label="Bill date"><input className="input" type="date" max={isoDay()} value={f.date} onChange={e => set('date')(e.target.value)} /></Field>
        <Field label="Amount (₹)"><input className="input" type="number" min={0} step="0.01" inputMode="decimal" value={f.amount} onChange={e => set('amount')(e.target.value)} /></Field>
        <Field label="Bill number"><input className="input" value={f.no} onChange={e => set('no')(e.target.value)} /></Field>
        <Field label="Note"><input className="input" value={f.note} onChange={e => set('note')(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}
