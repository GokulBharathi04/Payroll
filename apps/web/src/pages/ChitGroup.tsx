import { useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtMoney, fmtNum, isoDay, toNum } from '../lib/format';
import { downloadCsv, fmtMonth } from '../lib/payroll';
import { chitMonth, monthNoOf, type BalanceRow, type ChitGroup, type ComparisonRow, type FollowUpRow, type GroupMonth, type Person } from '../lib/chits';
import { Badge, Button, DataTable, ErrorNote, Field, Loading, PageHeader, Select, Stat, Tabs, Toolbar, useToast } from '../components/ui';
import { GroupModal, GroupStatus } from './Chits';
import { useChitClosing } from './ChitClosing';
import ChitSetup from './ChitSetup';
import { DrawModal, TicketModal } from './ChitActions';

const fail = <T,>(r: { error: string | null; data: T | null }) => r.error;

export default function ChitGroupPage({ id }: { id: string }) {
  const { org } = useOrg();
  const toast = useToast();
  const [editing, setEditing] = useState(false);
  const { data, error, reload } = useLoad(async () => {
    const [group, people] = await Promise.all([
      run<ChitGroup>(sb.from('chit_groups').select('*').eq('id', id).single()),
      run<Person[]>(sb.rpc('people_directory', { p_organisation_id: org.id })),
    ]);
    return { group, people };
  }, [id, org.id]);
  const closing = useChitClosing(data?.group, reload);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  const g = data.group;
  return (
    <>
      <PageHeader back={{ to: '/chits', label: 'Chits' }} title={<span className="flex items-center gap-2">{g.name} <GroupStatus status={g.status} /></span>}
        subtitle={`${fmtMoney(g.chit_value)} · ${g.tickets} tickets · ${fmtMoney(g.emi)} a month for ${g.months} months from ${fmtMonth(g.start_month)}`}
        actions={<><Button variant="secondary" onClick={() => setEditing(true)}>Edit details</Button>{closing.menu}</>} />
      {closing.notice}
      {g.status === 'planned' ? <ChitSetup group={g} people={data.people} onChanged={reload} /> : <Running group={g} people={data.people} onClosed={reload} />}
      {closing.dialogs}
      {editing && <GroupModal group={g} onClose={() => setEditing(false)} onSaved={async () => { setEditing(false); await reload(); toast('Saved'); }} />}
    </>
  );
}

type Tab = 'follow-up' | 'balances' | 'months' | 'comparison';

function Running({ group: g, people, onClosed }: { group: ChitGroup; people: Person[]; onClosed: () => Promise<void> }) {
  const thisMonth = Math.min(Math.max(monthNoOf(g.start_month, isoDay()), 1), g.months);
  const [tab, setTab] = useState<Tab>('follow-up');
  const [month, setMonth] = useState(thisMonth);
  const [onlyOverdue, setOnlyOverdue] = useState(false);
  const [ticket, setTicket] = useState<string | null>(null);
  const [drawing, setDrawing] = useState(false);

  const follow = useLoad(() => run<FollowUpRow[]>(sb.rpc('chit_follow_up', { p_group_id: g.id, p_month_no: month })), [g.id, month]);
  const months = useLoad(() => run<GroupMonth[]>(sb.rpc('chit_group_months', { p_group_id: g.id })), [g.id]);
  const balances = useLoad(() => run<BalanceRow[]>(sb.rpc('chit_ticket_balances', { p_group_id: g.id })), [g.id]);
  const comparison = useLoad(() => run<ComparisonRow[]>(sb.rpc('chit_comparison', { p_group_id: g.id })), [g.id]);
  const reload = async () => { await Promise.all([follow.reload(), months.reload(), balances.reload(), onClosed()]); };

  const now = months.data?.find(m => m.month_no === thisMonth);
  const cash = toNum(now?.actual_cash);
  const overdue = (follow.data ?? []).reduce((s, r) => s + toNum(r.overdue), 0);
  const monthOptions = Array.from({ length: g.months }, (_, i) => ({ value: String(i + 1), label: `Month ${i + 1} · ${fmtMonth(chitMonth(g.start_month, i + 1))}` }));
  const rows = useMemo(() => (follow.data ?? []).filter(r => !onlyOverdue || toNum(r.overdue) > 0), [follow.data, onlyOverdue]);

  return (
    <>
      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label="Month" value={`${thisMonth} of ${g.months}`} hint={fmtMonth(chitMonth(g.start_month, thisMonth))} />
        <Stat label="Cash in hand" value={fmtMoney(cash)} tone={cash < 0 ? 'bad' : undefined}
          hint={now ? `This month’s chit is ${fmtMoney(now.chit_amount)}` : undefined} />
        <Stat label="Overdue" value={fmtMoney(overdue)} tone={overdue > 0 ? 'warn' : undefined} hint={`${(follow.data ?? []).filter(r => toNum(r.overdue) > 0).length} tickets`} />
        <Stat label="Chits given" value={`${(months.data ?? []).reduce((s, m) => s + m.actual_chits, 0)} of ${g.tickets}`} />
      </div>
      <Tabs value={tab} onChange={k => setTab(k as Tab)} tabs={[
        { key: 'follow-up', label: 'Follow-up' }, { key: 'balances', label: 'Balances' }, { key: 'months', label: 'Month by month' }, { key: 'comparison', label: 'Comparison' },
      ]} />

      {tab === 'follow-up' && <>
        <Toolbar>
          <Field label="EMI for" className="w-60"><Select value={String(month)} onChange={v => setMonth(Number(v))} options={monthOptions} /></Field>
          <label className="flex items-center gap-2 pb-2 text-sm"><input type="checkbox" className="h-4 w-4 accent-teal" checked={onlyOverdue} onChange={e => setOnlyOverdue(e.target.checked)} /> Only overdue</label>
          <div className="ml-auto flex gap-2">
            <Button variant="secondary" onClick={() => downloadCsv(`${g.name}-month-${month}.csv`, [
              ['S.No', 'Name', 'Employee no', 'Month', 'Chit month', 'Contact number', 'Instalments paid', 'EMI', 'Paid', 'Pays by', 'Overdue'],
              ...rows.map(r => [r.ticket_no, r.name, r.employee_no, fmtMonth(chitMonth(g.start_month, month)), r.chit_month ? fmtMonth(r.chit_month) : '', r.phone, r.instalments_paid, r.emi_due, r.paid, r.method, r.overdue]),
            ])}>Download CSV</Button>
            {g.status === 'running' && <Button onClick={() => setDrawing(true)}>Give out the chit</Button>}
          </div>
        </Toolbar>
        <ErrorNote error={fail(follow)} />
        {!follow.data ? <Loading /> : (
          <DataTable rows={rows} rowKey={r => r.ticket_id} onRowClick={r => setTicket(r.ticket_id)} empty={onlyOverdue ? 'Nothing is overdue' : 'No tickets'}
            columns={[
              { label: 'Ticket', num: true, render: r => r.ticket_no },
              { label: 'Name', render: r => <><span className="font-medium">{r.name}</span>{r.ticket_status === 'closed' && <span className="ml-1"><Badge>Closed</Badge></span>}<div className="text-xs text-muted">{r.employee_no ?? 'Not an employee'}</div></> },
              { label: 'Contact number', render: r => r.phone ? <a className="whitespace-nowrap text-teal-ink hover:underline" href={`tel:${r.phone.replace(/\s/g, '')}`} onClick={e => e.stopPropagation()}>{r.phone}</a> : '—' },
              { label: 'Chit month', render: r => <span className="whitespace-nowrap">{r.chit_month ? fmtMonth(r.chit_month) : '—'}</span> },
              { label: 'Instalments paid', num: true, render: r => `${r.instalments_paid} / ${g.months}` },
              { label: 'EMI', render: r => !r.due_id ? '—' : toNum(r.paid) >= toNum(r.emi_due) ? <Badge tone="green">Paid</Badge>
                : <><span className="whitespace-nowrap">{fmtMoney(toNum(r.emi_due) - toNum(r.paid))} due</span><div className="text-xs text-muted">{r.method === 'salary' ? `From ${fmtMonth(chitMonth(g.start_month, month - 1))} salary` : 'At the desk'}</div></> },
              { label: 'Overdue', num: true, render: r => toNum(r.overdue) > 0 ? <span className="font-medium text-red-700">{fmtMoney(r.overdue)}</span> : '—' },
            ]} />
        )}
      </>}

      {tab === 'balances' && <>
        <ErrorNote error={fail(balances)} />
        {!balances.data ? <Loading /> : (
          <DataTable rows={balances.data} rowKey={r => r.ticket_id} onRowClick={r => setTicket(r.ticket_id)}
            columns={[
              { label: 'Ticket', num: true, render: r => r.ticket_no },
              { label: 'Name', render: r => <span className="font-medium">{r.name}</span> },
              { label: 'Received', num: true, render: r => r.received === null ? '—' : fmtMoney(r.received) },
              { label: 'Total payable', num: true, render: r => fmtMoney(r.total_payable) },
              { label: 'Paid to date', num: true, render: r => fmtMoney(r.paid_to_date) },
              { label: 'EMIs left', num: true, render: r => r.payments_left },
              { label: 'Opening balance', num: true, render: r => fmtMoney(r.opening_balance) },
              { label: 'Paid this month', num: true, render: r => fmtMoney(r.paid_this_month) },
              { label: 'Closing balance', num: true, render: r => <span className="font-medium">{fmtMoney(r.closing_balance)}</span> },
            ]} />
        )}
      </>}

      {tab === 'months' && <>
        <p className="mb-3 text-sm text-muted">Planned assumes every EMI is paid on time and gives out two chits whenever cash in hand covers them.</p>
        <ErrorNote error={fail(months)} />
        {months.data && <MonthsTable months={months.data} current={thisMonth} />}
      </>}

      {tab === 'comparison' && <>
        <p className="mb-3 text-sm text-muted">What taking the chit in each month is worth if it earned {fmtNum(g.comparison_rate)}% a month until the end, against the {fmtMoney(g.months * g.emi)} paid in.</p>
        <ErrorNote error={fail(comparison)} />
        {!comparison.data ? <Loading /> : (
          <DataTable rows={comparison.data} rowKey={r => String(r.month_no)}
            columns={[
              { label: 'Month', num: true, render: r => r.month_no },
              { label: 'Chit amount', num: true, render: r => fmtMoney(r.chit_amount) },
              { label: 'Interest a month', num: true, render: r => fmtMoney(r.interest) },
              { label: 'Total interest', num: true, render: r => fmtMoney(r.total_interest) },
              { label: 'Total', num: true, render: r => fmtMoney(r.total) },
              { label: 'Difference', num: true, render: r => <span className="font-medium">{fmtMoney(r.difference)}</span> },
            ]} />
        )}
      </>}

      {ticket && <TicketModal key={ticket} group={g} ticketId={ticket} people={people} onClose={() => setTicket(null)} onChanged={reload} />}
      {drawing && follow.data && <DrawModal group={g} tickets={follow.data} months={months.data ?? []} monthNo={thisMonth} onClose={() => setDrawing(false)}
        onSaved={async () => { setDrawing(false); await reload(); }} />}
    </>
  );
}

export function MonthsTable({ months, current }: { months: GroupMonth[]; current?: number }) {
  const live = current !== undefined;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr><th className="num">Month</th><th></th><th className="num">Chit amount</th><th className="num">Planned chits</th><th className="num">Planned cash in hand</th>
            {live && <><th className="num">Collected</th><th className="num">Commission</th><th className="num">Chits given</th><th className="num">Paid out</th><th className="num">Cash in hand</th></>}</tr>
        </thead>
        <tbody>
          {months.map(m => {
            const later = live && m.month_no > current;
            const cell = (v: string | number) => (later ? '—' : v);
            return (
              <tr key={m.month_no} className={m.month_no === current ? 'bg-teal-wash/60' : undefined}>
                <td className="num">{m.month_no}</td><td className="whitespace-nowrap">{fmtMonth(m.month)}</td><td className="num">{fmtMoney(m.chit_amount)}</td>
                <td className="num">{m.planned_chits}</td><td className="num">{fmtMoney(m.planned_cash)}</td>
                {live && <><td className="num">{cell(fmtMoney(m.actual_collection))}</td><td className="num">{cell(fmtMoney(m.actual_commission))}</td><td className="num">{cell(m.actual_chits)}</td>
                  <td className="num">{cell(fmtMoney(m.actual_payout))}</td><td className="num font-medium">{cell(fmtMoney(m.actual_cash))}</td></>}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
