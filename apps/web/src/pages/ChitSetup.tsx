import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { fmtMoney } from '../lib/format';
import { downloadCsv } from '../lib/payroll';
import { parseCsv } from '../lib/csv';
import { parseSchedule, readSheet, type ChitGroup, type GroupMonth, type Person } from '../lib/chits';
import { navigate } from '../lib/router';
import { Button, DataTable, ErrorNote, Field, Loading, Modal, Notice, Section, useToast } from '../components/ui';
import { emptyHolder, HolderFields, holderArgs } from './ChitActions';
import { MonthsTable } from './ChitGroup';

type Ticket = { id: string; ticket_no: number; default_method: 'salary' | 'desk'; chit_ticket_holders: { employee_id: string | null; name: string | null; phone: string | null }[] };

// Before a group starts: the month-by-month amounts, who holds each ticket, then start.
export default function ChitSetup({ group: g, people, onChanged }: { group: ChitGroup; people: Person[]; onChanged: () => Promise<void> }) {
  const toast = useToast();
  const [adding, setAdding] = useState(false);
  const [confirm, setConfirm] = useState<'start' | 'delete' | null>(null);
  const { busy, error: actError, setError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [tickets, months] = await Promise.all([
      run<Ticket[]>(sb.from('chit_tickets').select('id, ticket_no, default_method, chit_ticket_holders(employee_id, name, phone)').eq('group_id', g.id).order('ticket_no')),
      run<GroupMonth[]>(sb.rpc('chit_group_months', { p_group_id: g.id })),
    ]);
    return { tickets, months };
  }, [g.id, g.months, g.tickets, g.emi, g.chit_value, g.commission_value, g.commission_type]);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;

  const person = (id: string | null) => people.find(p => p.employee_id === id);
  const free = Array.from({ length: g.tickets }, (_, i) => i + 1).filter(n => !data.tickets.some(t => t.ticket_no === n));
  const ready = data.months.length === g.months && data.tickets.length === g.tickets;
  const start = () => act(async () => { await run(sb.rpc('start_chit_group', { p_group_id: g.id })); toast('The chit has started'); await onChanged(); });
  const del = () => act(async () => { await run(sb.rpc('delete_chit_group', { p_group_id: g.id })); navigate('/chits'); });
  const remove = (t: Ticket) => act(async () => { await run(sb.rpc('remove_chit_ticket', { p_ticket_id: t.id })); await reload(); });
  const template = () => downloadCsv(`${g.name}-tickets.csv`, [['ticket', 'name', 'contact_number', 'employee_no', 'method', 'chit_month', 'paid'],
    ...free.map(n => [n, '', '', '', 'desk', '', 0])]);
  const importFile = (file: File | null) => act(async () => {
    if (!file) return;
    const rows = readSheet(parseCsv(await file.text()), g.start_month);
    const n = await run<number>(sb.rpc('import_chit_sheet', { p_group_id: g.id, p_rows: rows }));
    toast(`${n} tickets brought in. The chit is running.`);
    await onChanged();
  });

  return (
    <>
      <ErrorNote error={actError} />
      <Schedule group={g} months={data.months} onSaved={reload} />
      <Section title="Tickets" subtitle={`${data.tickets.length} of ${g.tickets} filled`}
        actions={<Button size="sm" variant="secondary" onClick={() => setAdding(true)} disabled={free.length === 0}>Add ticket</Button>}>
        {data.tickets.length > 0 ? (
          <DataTable rows={data.tickets} rowKey={t => t.id}
            columns={[
              { label: 'Ticket', num: true, render: t => t.ticket_no },
              { label: 'Name', render: t => { const h = t.chit_ticket_holders[0]; const p = person(h?.employee_id ?? null); return <><span className="font-medium">{p?.full_name ?? h?.name ?? '—'}</span> <span className="text-xs text-muted">{p?.employee_no}</span></>; } },
              { label: 'Contact number', render: t => t.chit_ticket_holders[0]?.phone ?? person(t.chit_ticket_holders[0]?.employee_id ?? null)?.phone ?? '—' },
              { label: 'Pays', render: t => t.default_method === 'salary' ? 'From the salary' : 'At the desk' },
              { label: '', className: 'text-right', render: t => <Button size="sm" variant="ghost" onClick={() => remove(t)}>Remove</Button> },
            ]} />
        ) : (
          <div className="space-y-3 text-sm">
            <p className="text-muted">Add the tickets one by one. If this chit is already running, bring in the front desk’s sheet as a CSV file instead: it adds the tickets, what has been paid and who has taken the chit, and starts the group. Fill in the chit amounts first.</p>
            <div className="flex flex-wrap items-center gap-3">
              <label className={data.months.length === g.months && !busy ? 'cursor-pointer' : 'pointer-events-none opacity-50'}>
                <span className="inline-flex rounded-md border border-line bg-white px-3 py-2 font-medium hover:bg-slate-50">Bring in a sheet (CSV)</span>
                <input type="file" accept=".csv,text/csv" className="sr-only" disabled={data.months.length !== g.months || busy}
                  onChange={e => { setError(null); void importFile(e.target.files?.[0] ?? null); e.target.value = ''; }} />
              </label>
              <Button variant="ghost" onClick={template}>Download template</Button>
            </div>
          </div>
        )}
      </Section>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <Button variant="danger" size="sm" onClick={() => setConfirm('delete')}>Delete this group</Button>
        <div className="flex items-center gap-3">
          {!ready && <span className="text-sm text-muted">Fill in every month and ticket to start</span>}
          <Button disabled={!ready} onClick={() => setConfirm('start')}>Start the chit</Button>
        </div>
      </div>
      {adding && <AddTicket group={g} free={free} people={people} onClose={() => setAdding(false)} onSaved={reload} />}
      <Modal open={confirm !== null} title={confirm === 'start' ? 'Start the chit?' : 'Delete this group?'} onClose={() => setConfirm(null)}
        footer={<><Button variant="secondary" onClick={() => setConfirm(null)}>Back</Button>
          {confirm === 'start' ? <Button busy={busy} onClick={start}>Start</Button> : <Button variant="danger" busy={busy} onClick={del}>Delete group</Button>}</>}>
        <ErrorNote error={actError} />
        <p className="text-sm">{confirm === 'start'
          ? `This creates ${g.tickets * g.months} EMIs of ${fmtMoney(g.emi)}. The amounts, months and number of tickets can’t change after that.`
          : 'The amounts and tickets entered so far are deleted.'}</p>
      </Modal>
    </>
  );
}

function Schedule({ group: g, months, onSaved }: { group: ChitGroup; months: GroupMonth[]; onSaved: () => Promise<void> }) {
  const full = months.length === g.months;
  const [open, setOpen] = useState(false);
  const [text, setText] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    const rows = parseSchedule(text);
    if (rows.length !== g.months) throw new Error(`There are ${rows.length} amounts, but the chit runs for ${g.months} months`);
    await run(sb.rpc('set_chit_schedule', { p_group_id: g.id, p_rows: rows }));
    setOpen(false);
    await onSaved();
  });
  const given = months.reduce((s, m) => s + m.planned_chits, 0);
  const last = months[months.length - 1];
  return (
    <Section title="Chit amount each month"
      actions={<Button size="sm" variant="secondary" onClick={() => { setText(months.map(m => m.chit_amount).join('\n')); setOpen(true); }}>{months.length ? 'Change amounts' : 'Enter amounts'}</Button>}>
      {!full && <Notice tone="warn">{months.length === 0 ? 'Enter what the chit pays out in each month.' : `${months.length} of ${g.months} months have an amount.`}</Notice>}
      {full && (given === g.tickets
        ? <Notice tone="ok">With every EMI paid on time, all {g.tickets} chits go out and {fmtMoney(last.planned_cash)} is left at the end.</Notice>
        : <Notice tone="warn">With these amounts only {given} of {g.tickets} chits can go out by the last month. Check the amounts, EMI and commission.</Notice>)}
      {months.length > 0 && <MonthsTable months={months} />}
      <Modal open={open} title="Chit amount each month" onClose={() => setOpen(false)}
        footer={<><Button variant="secondary" onClick={() => setOpen(false)}>Cancel</Button><Button busy={busy} onClick={save}>Save amounts</Button></>}>
        <ErrorNote error={error} />
        <Field label={`${g.months} amounts, one on each line`} hint="You can copy the column from a spreadsheet and paste it here">
          <textarea className="input font-mono" rows={12} value={text} onChange={e => setText(e.target.value)} placeholder={'1,55,000\n1,58,000'} />
        </Field>
      </Modal>
    </Section>
  );
}

function AddTicket({ group: g, free, people, onClose, onSaved }: { group: ChitGroup; free: number[]; people: Person[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const [no, setNo] = useState(String(free[0] ?? ''));
  const [h, setH] = useState(emptyHolder);
  const [salary, setSalary] = useState(false);
  const { busy, error, act } = useAction();
  const save = (again: boolean) => act(async () => {
    await run(sb.rpc('add_chit_ticket', { p_group_id: g.id, p_ticket_no: Number(no), ...holderArgs(h), p_default_method: h.employee && salary ? 'salary' : 'desk' }));
    await onSaved();
    toast(`Ticket ${no} added`);
    const next = free.find(n => n !== Number(no));
    if (again && next) { setNo(String(next)); setH(emptyHolder); } else onClose();
  });
  return (
    <Modal open title="Add ticket" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button variant="secondary" busy={busy} onClick={() => save(true)}>Save and add another</Button><Button busy={busy} onClick={() => save(false)}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="space-y-3">
        <Field label="Ticket number" className="w-32"><input className="input" type="number" min={1} max={g.tickets} value={no} onChange={e => setNo(e.target.value)} /></Field>
        <HolderFields value={h} onChange={setH} people={people} />
        {h.employee && <label className="flex items-center gap-2 text-sm"><input type="checkbox" className="h-4 w-4 accent-teal" checked={salary} onChange={e => setSalary(e.target.checked)} /> Take the EMI from their salary each month</label>}
      </div>
    </Modal>
  );
}
