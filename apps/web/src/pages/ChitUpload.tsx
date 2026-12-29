import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtMoney, todayInIndia, toNum } from '../lib/format';
import { downloadCsv, fmtMonth } from '../lib/payroll';
import { parseCsv } from '../lib/csv';
import { chitMonth, checkSheet, monthAmountsTemplate, readAmounts, readSheet, ticketsTemplate, type ChitGroup, type Person, type SheetRow } from '../lib/chits';
import { Link, navigate } from '../lib/router';
import { Badge, Button, DataTable, ErrorNote, Field, Loading, Notice, Section, Select, useToast } from '../components/ui';

const TICKET_COLUMNS: [string, string][] = [
  ['ticket', 'Ticket number, from 1. Every ticket of the chit needs a row.'],
  ['name, contact_number', 'Needed when the person isn’t an employee.'],
  ['employee_no', 'For employees, such as E0004. The name and number can stay empty.'],
  ['method', 'salary (EMI taken from the pay) or desk (paid at the front desk).'],
  ['chit_month', 'The month they took the chit: 3 or Mar 2026. Empty if they haven’t.'],
  ['paid', 'How many EMIs are paid so far. 0 for a new chit.'],
];

function CsvPicker({ label, disabled, onFile }: { label: string; disabled?: boolean; onFile: (table: string[][]) => void }) {
  const { error, act } = useAction();
  const read = (file: File | null) => act(async () => {
    if (!file) return;
    if (!/\.csv$/i.test(file.name) && file.type !== 'text/csv') throw new Error('Choose a CSV file. In Excel, use File → Save as → CSV (comma delimited).');
    const table = parseCsv(await file.text());
    if (table.length < 2) throw new Error('The file has no rows under the heading row.');
    onFile(table);
  });
  return (
    <>
      <ErrorNote error={error} />
      <label className={disabled ? 'pointer-events-none opacity-50' : 'cursor-pointer'}>
        <span className="inline-flex rounded-md border border-line bg-white px-3 py-2 text-sm font-medium hover:bg-slate-50">{label}</span>
        <input type="file" accept=".csv,text/csv" className="sr-only" disabled={disabled} onChange={e => { void read(e.target.files?.[0] ?? null); e.target.value = ''; }} />
      </label>
    </>
  );
}

// The front desk's sheet: template, file, every row checked, then saved. It starts the chit.
export function TicketSheet({ group: g, people, ready, onSaved }: { group: ChitGroup; people: Person[]; ready: boolean; onSaved: () => Promise<void> | void }) {
  const toast = useToast();
  const [rows, setRows] = useState<SheetRow[] | null>(null);
  const { busy, error, act } = useAction();
  const problems = rows ? checkSheet(rows, g, people, todayInIndia()) : [];
  const bad = problems.filter(Boolean).length;
  const missing = rows ? Array.from({ length: g.tickets }, (_, i) => i + 1).filter(n => !rows.some(r => r.ticket_no === n)) : [];
  const save = () => act(async () => {
    const n = await run<number>(sb.rpc('import_chit_sheet', { p_group_id: g.id, p_rows: rows }));
    toast(`${n} tickets brought in. The chit is running.`);
    await onSaved();
  });
  return (
    <div className="space-y-3 text-sm">
      <dl className="grid gap-x-4 gap-y-1 sm:grid-cols-[auto_1fr]">
        {TICKET_COLUMNS.map(([c, what]) => <div key={c} className="contents"><dt className="font-mono text-xs leading-5">{c}</dt><dd className="mb-1 text-muted sm:mb-0">{what}</dd></div>)}
      </dl>
      {!ready && <Notice tone="warn">Fill in the chit amount of each month first.</Notice>}
      <div className="flex flex-wrap items-center gap-3">
        <Button variant="secondary" onClick={() => downloadCsv(`${g.name}-tickets.csv`, ticketsTemplate(g.tickets))}>Download template</Button>
        <CsvPicker label="Choose CSV file" disabled={!ready || busy} onFile={t => { setRows(null); setRows(readSheet(t, g.start_month)); }} />
      </div>
      <ErrorNote error={error} />
      {rows && (
        <>
          {bad > 0 || missing.length > 0
            ? <Notice tone="warn">{bad > 0 && `${bad} ${bad === 1 ? 'row needs' : 'rows need'} fixing. `}{missing.length > 0 && `No row for ticket ${missing.slice(0, 10).join(', ')}${missing.length > 10 ? ` and ${missing.length - 10} more` : ''}. `}Correct the file and choose it again; nothing has been saved.</Notice>
            : <Notice tone="ok">All {rows.length} tickets look right. Saving adds them and starts the chit. The amounts, months and tickets can’t change after that.</Notice>}
          <DataTable rows={rows.map((r, i) => ({ ...r, i, problem: problems[i] }))} rowKey={r => String(r.i)}
            columns={[
              { label: 'Ticket', num: true, render: r => r.ticket_no },
              { label: 'Name', render: r => <><span className="font-medium">{people.find(p => p.employee_no === r.employee_no)?.full_name ?? (r.name || '—')}</span>{r.employee_no && <span className="text-muted"> · {r.employee_no}</span>}</> },
              { label: '', render: r => r.problem ? <Badge tone="red">{r.problem}</Badge> : <Badge tone="green">OK</Badge> },
              { label: 'Pays', render: r => r.method === 'salary' ? 'From the salary' : 'At the desk' },
              { label: 'Took the chit', render: r => r.chit_month ? fmtMonth(chitMonth(g.start_month, r.chit_month)) : '—' },
              { label: 'EMIs paid', num: true, render: r => r.paid },
            ]} />
          <div className="flex justify-end gap-2">
            <Button variant="secondary" onClick={() => setRows(null)}>Clear</Button>
            <Button busy={busy} disabled={bad > 0 || missing.length > 0} onClick={save}>Save and start the chit</Button>
          </div>
        </>
      )}
    </div>
  );
}

function MonthAmounts({ group: g, saved, onSaved }: { group: ChitGroup; saved: number[]; onSaved: () => Promise<void> }) {
  const toast = useToast();
  const [amounts, setAmounts] = useState<number[] | null>(null);
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    await run(sb.rpc('set_chit_schedule', { p_group_id: g.id, p_rows: amounts }));
    toast('Chit amounts saved');
    setAmounts(null);
    await onSaved();
  });
  return (
    <Section title="1. Chit amount each month" subtitle="Columns: month_no, month (for your reference), chit_amount (what the chit pays out that month)"
      actions={saved.length === g.months ? <Badge tone="green">Filled in</Badge> : <Badge tone="amber">Not filled in</Badge>}>
      <div className="flex flex-wrap items-center gap-3">
        <Button variant="secondary" onClick={() => downloadCsv(`${g.name}-monthly-amounts.csv`, monthAmountsTemplate(g, saved))}>Download template</Button>
        <CsvPicker label="Choose CSV file" disabled={busy} onFile={t => { setAmounts(null); setAmounts(readAmounts(t, g.months)); }} />
      </div>
      <ErrorNote error={error} />
      {amounts && (
        <div className="mt-3 space-y-3">
          <DataTable rows={amounts.map((amount, i) => ({ amount, no: i + 1 }))} rowKey={r => String(r.no)}
            columns={[
              { label: 'Month', render: r => <>{r.no} · {fmtMonth(chitMonth(g.start_month, r.no))}</> },
              { label: 'Chit amount', num: true, render: r => fmtMoney(r.amount) },
              { label: 'Saved now', num: true, render: r => <span className="text-muted">{saved[r.no - 1] === undefined ? '—' : fmtMoney(saved[r.no - 1])}</span> },
            ]} />
          <div className="flex justify-end gap-2">
            <Button variant="secondary" onClick={() => setAmounts(null)}>Clear</Button>
            <Button busy={busy} onClick={save}>Save amounts</Button>
          </div>
        </div>
      )}
    </Section>
  );
}

// The Chits tab of the Uploads page: a chit that is still being set up is filled in from two files.
export default function ChitUpload() {
  const { org } = useOrg();
  const [groupId, setGroupId] = useState('');
  const { data, error, reload } = useLoad(async () => {
    const [groups, people] = await Promise.all([
      run<ChitGroup[]>(sb.from('chit_groups').select('*').eq('organisation_id', org.id).eq('status', 'planned').order('name')),
      run<Person[]>(sb.rpc('people_directory', { p_organisation_id: org.id })),
    ]);
    return { groups, people };
  }, [org.id]);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  const g = data.groups.find(x => x.id === groupId) ?? data.groups[0];
  return (
    <>
      <Section>
        {g ? (
          <Field label="Chit group" hint="Only chits that haven’t started are listed. Add a new one on the Chits page.">
            <Select value={g.id} onChange={setGroupId} options={data.groups.map(x => ({ value: x.id, label: `${x.name} · ${x.tickets} tickets · ${x.months} months` }))} />
          </Field>
        ) : (
          <div className="space-y-3 text-sm">
            <p>Uploads go into a chit group that hasn’t started yet, and there is none now. <Link to="/chits" className="text-teal-ink underline">Add the chit group</Link> with its value, EMI, months and tickets, then come back here.</p>
            <p className="text-muted">You can already fill in the ticket list. This template has 20 tickets; add or remove rows to match your chit.</p>
            <Button variant="secondary" onClick={() => downloadCsv('chit-tickets.csv', ticketsTemplate(20))}>Download template</Button>
          </div>
        )}
      </Section>
      {g && <GroupFiles key={g.id} group={g} people={data.people} onGone={reload} />}
    </>
  );
}

function GroupFiles({ group: g, people, onGone }: { group: ChitGroup; people: Person[]; onGone: () => Promise<void> }) {
  const { data, error, reload } = useLoad(async () => {
    const [months, tickets] = await Promise.all([
      run<{ chit_amount: number }[]>(sb.from('chit_schedule').select('chit_amount').eq('group_id', g.id).order('month_no')),
      run<{ id: string }[]>(sb.from('chit_tickets').select('id').eq('group_id', g.id)),
    ]);
    return { saved: months.map(m => toNum(m.chit_amount)), tickets: tickets.length };
  }, [g.id]);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  return (
    <>
      <MonthAmounts group={g} saved={data.saved} onSaved={reload} />
      <Section title="2. Tickets" subtitle="Who holds each ticket, what they have paid and who has taken the chit">
        {data.tickets > 0
          ? <Notice tone="warn">{data.tickets} {data.tickets === 1 ? 'ticket was' : 'tickets were'} already added by hand. <Link to={`/chits/${g.id}`} className="underline">Remove them</Link> to use a file, or add the rest there.</Notice>
          : <TicketSheet group={g} people={people} ready={data.saved.length === g.months} onSaved={async () => { await onGone(); navigate(`/chits/${g.id}`); }} />}
      </Section>
    </>
  );
}
