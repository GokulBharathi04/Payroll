import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtDate, fmtMoney, isoDay, toNum } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { chitMonth, monthNoOf, type ChitGroup, type FollowUpRow, type GroupMonth, type Person } from '../lib/chits';
import { personOptions } from '../lib/people';
import { Badge, Button, Checkbox, ErrorNote, Field, FormGrid, Loading, Modal, Notice, ReasonModal, Select, useToast } from '../components/ui';
import { ChitReceipt, type Receipt } from '../components/ChitReceipt';

// ---------------------------------------------------------------------------
// Who holds a ticket: an employee, or someone else with a name and phone number
// ---------------------------------------------------------------------------
export type Holder = { outside: boolean; employee: string; name: string; phone: string };
export const emptyHolder: Holder = { outside: false, employee: '', name: '', phone: '' };

export function holderArgs(h: Holder) {
  if (!h.outside && !h.employee) throw new Error('Choose an employee');
  if (h.outside && (!h.name.trim() || !h.phone.trim())) throw new Error('Enter their name and phone number');
  return h.outside ? { p_employee_id: null, p_name: h.name, p_phone: h.phone } : { p_employee_id: h.employee, p_name: null, p_phone: null };
}

export function HolderFields({ value: h, onChange, people }: { value: Holder; onChange: (h: Holder) => void; people: Person[] }) {
  return (
    <>
      <div className="flex gap-4 text-sm">
        <label className="inline-flex items-center gap-2"><input type="radio" checked={!h.outside} onChange={() => onChange({ ...h, outside: false })} /> Employee</label>
        <label className="inline-flex items-center gap-2"><input type="radio" checked={h.outside} onChange={() => onChange({ ...h, outside: true, employee: '' })} /> Someone else</label>
      </div>
      {h.outside ? (
        <FormGrid cols={2}>
          <Field label="Name"><input className="input" value={h.name} onChange={e => onChange({ ...h, name: e.target.value })} /></Field>
          <Field label="Contact number"><input className="input" inputMode="tel" value={h.phone} onChange={e => onChange({ ...h, phone: e.target.value })} /></Field>
        </FormGrid>
      ) : <Field label="Employee"><Select value={h.employee} onChange={v => onChange({ ...h, employee: v })} placeholder="Choose" options={personOptions(people)} /></Field>}
    </>
  );
}

// ---------------------------------------------------------------------------
// Giving out the chit
// ---------------------------------------------------------------------------
export function DrawModal({ group: g, tickets, months, monthNo, onClose, onSaved }: {
  group: ChitGroup; tickets: FollowUpRow[]; months: GroupMonth[]; monthNo: number; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const toast = useToast();
  const [f, setF] = useState({ month: String(monthNo), ticket: '', on: isoDay(), how: 'cash', reference: '' });
  const [anyway, setAnyway] = useState(false);
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const cash = toNum(months.find(m => m.month_no === monthNo)?.actual_cash);
  const amount = toNum(months.find(m => m.month_no === Number(f.month))?.chit_amount);
  const short = cash < amount;
  const save = () => act(async () => {
    if (!f.ticket) throw new Error('Choose the ticket that takes the chit');
    await run(sb.rpc('record_chit_draw', {
      p_group_id: g.id, p_month_no: Number(f.month), p_ticket_id: f.ticket, p_paid_on: f.on || null, p_paid_how: f.how, p_reference: f.reference, p_allow_short: anyway,
    }));
    toast('Chit recorded');
    await onSaved();
  });
  return (
    <Modal open title="Give out the chit" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} disabled={short && !anyway} onClick={save}>Record {fmtMoney(amount)}</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Month"><Select value={f.month} onChange={set('month')} options={months.filter(m => m.month_no <= monthNo).map(m => ({ value: String(m.month_no), label: `Month ${m.month_no} · ${fmtMonth(m.month)}` }))} /></Field>
        <Field label="Ticket"><Select value={f.ticket} onChange={set('ticket')} placeholder="Choose"
          options={tickets.filter(t => !t.chit_month && t.ticket_status === 'active').map(t => ({ value: t.ticket_id, label: `${t.ticket_no} · ${t.name}` }))} /></Field>
        <Field label="Paid on"><input className="input" type="date" max={isoDay()} value={f.on} onChange={e => set('on')(e.target.value)} /></Field>
        <Field label="Paid by"><Select value={f.how} onChange={set('how')} options={[{ value: 'cash', label: 'Cash' }, { value: 'bank', label: 'Bank transfer' }, { value: 'upi', label: 'UPI' }]} /></Field>
        <Field label="Reference" className="sm:col-span-2"><input className="input" value={f.reference} onChange={e => set('reference')(e.target.value)} /></Field>
      </FormGrid>
      <p className="mt-3 text-sm">Chit amount <span className="font-medium">{fmtMoney(amount)}</span> · cash in hand <span className="font-medium">{fmtMoney(cash)}</span></p>
      {short && <div className="mt-3"><Notice tone="warn">Cash in hand doesn’t cover this chit. <div className="mt-2"><Checkbox label="Record it anyway" checked={anyway} onChange={setAnyway} /></div></Notice></div>}
    </Modal>
  );
}

// ---------------------------------------------------------------------------
// One ticket: its EMIs, payments and holders
// ---------------------------------------------------------------------------
type Due = { id: string; month_no: number; due_month: string; amount: number; method: 'salary' | 'desk' };
type Payment = { id: string; due_id: string; holder_id: string; paid_on: string; amount: number; method: string; receipt_no: string | null; note: string | null; voided_at: string | null; void_reason: string | null };
type HolderRow = { id: string; employee_id: string | null; name: string | null; phone: string | null; from_month_no: number; to_month_no: number | null };
type Draw = { id: string; month_no: number; chit_amount: number; paid_on: string; paid_how: string; reference: string | null };
const HOW: Record<string, string> = { salary: 'Salary', cash: 'Cash', upi: 'UPI', bank: 'Bank transfer' };
type Doing = { kind: 'pay'; due: Due } | { kind: 'void'; payment: Payment } | { kind: 'undraw'; draw: Draw } | { kind: 'transfer' } | { kind: 'close' } | null;

export function TicketModal({ group: g, ticketId, people, onClose, onChanged }: {
  group: ChitGroup; ticketId: string; people: Person[]; onClose: () => void; onChanged: () => Promise<void>;
}) {
  const { org } = useOrg();
  const toast = useToast();
  const [doing, setDoing] = useState<Doing>(null);
  const [receipt, setReceipt] = useState<Receipt | null>(null);
  const [allMonths, setAllMonths] = useState(false);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [ticket, dues, payments, holders, draws] = await Promise.all([
      run<{ ticket_no: number; status: 'active' | 'closed'; closed_note: string | null }>(sb.from('chit_tickets').select('ticket_no, status, closed_note').eq('id', ticketId).single()),
      run<Due[]>(sb.from('chit_dues').select('*').eq('ticket_id', ticketId).order('month_no')),
      run<Payment[]>(sb.from('chit_payments').select('*').eq('ticket_id', ticketId).order('created_at')),
      run<HolderRow[]>(sb.from('chit_ticket_holders').select('*').eq('ticket_id', ticketId).order('from_month_no')),
      run<Draw[]>(sb.from('chit_draws').select('*').eq('ticket_id', ticketId).is('voided_at', null)),
    ]);
    return { ticket, dues, payments, holders, draw: draws[0] ?? null };
  }, [ticketId]);
  if (error) return <Modal open title="Ticket" onClose={onClose}><ErrorNote error={error} /></Modal>;
  if (!data) return <Modal open title="Ticket" onClose={onClose}><Loading /></Modal>;

  const nameOf = (h: HolderRow) => people.find(p => p.employee_id === h.employee_id)?.full_name ?? h.name ?? '—';
  const holder = data.holders[data.holders.length - 1];
  const holderFor = (month: number) => data.holders.find(h => h.from_month_no <= month && (h.to_month_no === null || h.to_month_no >= month)) ?? holder;
  const paid = (d: Due) => data.payments.filter(p => p.due_id === d.id && !p.voided_at).reduce((s, p) => s + toNum(p.amount), 0);
  const left = (d: Due) => toNum(d.amount) - paid(d);
  const open = g.status === 'running';
  const active = open && data.ticket.status === 'active';
  const now = monthNoOf(g.start_month, isoDay());
  const shown = allMonths ? data.dues : data.dues.filter(d => d.month_no <= now + 1 && (left(d) > 0 || d.month_no >= now - 2));
  const refresh = async (msg: string) => { setDoing(null); await Promise.all([reload(), onChanged()]); toast(msg); };
  const setMethod = (d: Due) => act(async () => {
    await run(sb.rpc('set_chit_method', { p_due_id: d.id, p_method: d.method === 'salary' ? 'desk' : 'salary' }));
    await refresh(d.method === 'salary' ? 'This EMI is paid at the desk' : 'This EMI comes off the salary');
  });
  const show = (p: Payment) => {
    const d = data.dues.find(x => x.id === p.due_id)!;
    setReceipt({ org: org.name, no: p.receipt_no!, date: p.paid_on, name: nameOf(data.holders.find(h => h.id === p.holder_id) ?? holder), group: g.name, ticket: data.ticket.ticket_no,
      month: `${d.month_no} of ${g.months} (${fmtMonth(d.due_month)})`, amount: toNum(p.amount), how: HOW[p.method] });
  };

  return (
    <Modal open size="lg" title={`Ticket ${data.ticket.ticket_no} · ${nameOf(holder)}`} onClose={onClose}
      footer={active ? <><Button variant="secondary" onClick={() => setDoing({ kind: 'transfer' })}>Hand over</Button><Button variant="danger" onClick={() => setDoing({ kind: 'close' })}>Close ticket</Button></> : undefined}>
      <ErrorNote error={actError} />
      {data.ticket.status === 'closed' && <Notice>Closed: {data.ticket.closed_note}</Notice>}
      {data.draw && (
        <Notice tone="ok">Took the chit of {fmtMoney(data.draw.chit_amount)} in month {data.draw.month_no}, paid {fmtDate(data.draw.paid_on)} by {HOW[data.draw.paid_how].toLowerCase()}{data.draw.reference && ` (${data.draw.reference})`}.
          {open && <> <button type="button" className="underline" onClick={() => setDoing({ kind: 'undraw', draw: data.draw! })}>Cancel this entry</button></>}</Notice>
      )}
      <div className="mb-2 flex items-center justify-between">
        <h3 className="text-xs font-semibold text-muted">EMIs</h3>
        <button type="button" className="text-xs text-teal-ink hover:underline" onClick={() => setAllMonths(a => !a)}>{allMonths ? 'Show only what’s due' : `Show all ${data.dues.length}`}</button>
      </div>
      <div className="table-wrap mb-4">
        <table className="table">
          <thead><tr><th className="num hidden sm:table-cell">Month</th><th></th><th className="num hidden sm:table-cell">Paid</th><th className="num">Left</th><th></th></tr></thead>
          <tbody>
            {shown.length === 0 && <tr><td colSpan={5} className="text-muted">Nothing is due</td></tr>}
            {shown.map(d => (
              <tr key={d.id}>
                <td className="num hidden sm:table-cell">{d.month_no}</td>
                <td className="sm:whitespace-nowrap">{fmtMonth(d.due_month)}{left(d) > 0 && <div className="text-xs text-muted">{d.method === 'salary' ? 'From the salary' : 'At the desk'}</div>}</td>
                <td className="num hidden sm:table-cell">{fmtMoney(paid(d))}</td>
                <td className="num">{left(d) > 0 ? fmtMoney(left(d)) : <Badge tone="green">Paid</Badge>}</td>
                <td className="text-right">
                  {open && left(d) > 0 && <div className="flex flex-col items-end gap-1 whitespace-nowrap sm:flex-row sm:justify-end">
                    {active && holderFor(d.month_no).employee_id && <Button size="sm" variant="ghost" busy={busy} onClick={() => setMethod(d)}>{d.method === 'salary' ? 'Pay at desk' : 'Take from salary'}</Button>}
                    <Button size="sm" variant="secondary" onClick={() => setDoing({ kind: 'pay', due: d })}>Record payment</Button>
                  </div>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {data.payments.length > 0 && <>
        <h3 className="mb-2 text-xs font-semibold text-muted">Payments</h3>
        <ul className="mb-4 divide-y divide-line/70 text-sm">
          {[...data.payments].reverse().map(p => (
            <li key={p.id} className="flex flex-wrap items-center justify-between gap-2 py-1.5">
              <span className={p.voided_at ? 'text-muted line-through' : undefined}>
                {fmtDate(p.paid_on)} · {fmtMoney(p.amount)} · {HOW[p.method]} · month {data.dues.find(d => d.id === p.due_id)?.month_no}{p.receipt_no && ` · ${p.receipt_no}`}{p.note && ` · ${p.note}`}
              </span>
              {p.voided_at ? <span className="text-xs text-muted">Cancelled: {p.void_reason}</span> : (
                <span>
                  {p.receipt_no && <Button size="sm" variant="ghost" onClick={() => show(p)}>Receipt</Button>}
                  {open && p.method !== 'salary' && <Button size="sm" variant="ghost" onClick={() => setDoing({ kind: 'void', payment: p })}>Cancel</Button>}
                </span>
              )}
            </li>
          ))}
        </ul>
      </>}
      {data.holders.length > 1 && <>
        <h3 className="mb-1 text-xs font-semibold text-muted">Held by</h3>
        <ul className="text-sm">{data.holders.map(h => <li key={h.id}>{nameOf(h)}, month {h.from_month_no} to {h.to_month_no ?? g.months}</li>)}</ul>
      </>}

      {doing?.kind === 'pay' && <PayModal due={doing.due} left={left(doing.due)} onClose={() => setDoing(null)} onSaved={no => refresh(`Payment saved, receipt ${no}`)} />}
      {doing?.kind === 'transfer' && <TransferModal group={g} ticketId={ticketId} people={people} first={holder.from_month_no + 1} now={now} onClose={() => setDoing(null)} onSaved={() => refresh('Ticket handed over')} />}
      <ReasonModal open={doing?.kind === 'void'} title="Cancel this payment?" confirmLabel="Cancel payment" danger onClose={() => setDoing(null)}
        onConfirm={async reason => { if (doing?.kind === 'void') { await run(sb.rpc('void_chit_payment', { p_payment_id: doing.payment.id, p_reason: reason })); await refresh('Payment cancelled'); } }} />
      <ReasonModal open={doing?.kind === 'undraw'} title="Cancel giving out this chit?" confirmLabel="Cancel entry" danger onClose={() => setDoing(null)}
        onConfirm={async reason => { if (doing?.kind === 'undraw') { await run(sb.rpc('void_chit_draw', { p_draw_id: doing.draw.id, p_reason: reason })); await refresh('Entry cancelled'); } }} />
      <ReasonModal open={doing?.kind === 'close'} title="Close this ticket?" confirmLabel="Close ticket" danger onClose={() => setDoing(null)}
        label={data.draw ? 'Reason. It has taken the chit, so every EMI stays owed.' : 'Reason. It hasn’t taken the chit, so future EMIs are dropped.'}
        onConfirm={async reason => { await run(sb.rpc('close_chit_ticket', { p_ticket_id: ticketId, p_note: reason })); await refresh('Ticket closed'); }} />
      {receipt && <ChitReceipt receipt={receipt} onClose={() => setReceipt(null)} />}
    </Modal>
  );
}

function PayModal({ due, left, onClose, onSaved }: { due: Due; left: number; onClose: () => void; onSaved: (receipt: string) => Promise<void> }) {
  const [f, setF] = useState({ amount: String(left), how: 'cash', on: isoDay(), note: '' });
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = () => act(async () => {
    await onSaved(await run<string>(sb.rpc('record_chit_payment', { p_due_id: due.id, p_amount: Number(f.amount) || null, p_method: f.how, p_paid_on: f.on || null, p_note: f.note })));
  });
  return (
    <Modal open title={`EMI for ${fmtMonth(due.due_month)}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Back</Button><Button busy={busy} onClick={save}>Save payment</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Amount (₹)" hint={`${fmtMoney(left)} left`}><input className="input" type="number" min={0} step="0.01" value={f.amount} onChange={e => set('amount')(e.target.value)} autoFocus /></Field>
        <Field label="Paid by"><Select value={f.how} onChange={set('how')} options={['cash', 'upi', 'bank'].map(v => ({ value: v, label: HOW[v] }))} /></Field>
        <Field label="Paid on"><input className="input" type="date" max={isoDay()} value={f.on} onChange={e => set('on')(e.target.value)} /></Field>
        <Field label="Note"><input className="input" value={f.note} onChange={e => set('note')(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}

function TransferModal({ group: g, ticketId, people, first, now, onClose, onSaved }: {
  group: ChitGroup; ticketId: string; people: Person[]; first: number; now: number; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const [h, setH] = useState(emptyHolder);
  const [month, setMonth] = useState(String(Math.min(Math.max(now, first), g.months)));
  const [note, setNote] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    await run(sb.rpc('transfer_chit_ticket', { p_ticket_id: ticketId, ...holderArgs(h), p_from_month_no: Number(month), p_note: note }));
    await onSaved();
  });
  return (
    <Modal open title="Hand over this ticket" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Back</Button><Button busy={busy} onClick={save}>Hand over</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">Unpaid EMIs stay with the ticket, so the new holder pays them, at the desk.</p>
      <div className="space-y-3">
        <HolderFields value={h} onChange={setH} people={people} />
        <FormGrid cols={2}>
          <Field label="From month"><Select value={month} onChange={setMonth}
            options={Array.from({ length: Math.max(g.months - first + 1, 0) }, (_, i) => first + i).map(n => ({ value: String(n), label: `${n} · ${fmtMonth(chitMonth(g.start_month, n))}` }))} /></Field>
          <Field label="Note"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
        </FormGrid>
      </div>
    </Modal>
  );
}
