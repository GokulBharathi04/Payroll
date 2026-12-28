import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad, usePayrollWindow } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtMoney, fmtNum, todayInIndia } from '../lib/format';
import { downloadCsv, fmtMonth } from '../lib/payroll';
import { canChangeMonth, windowNotice } from '../lib/deductions';
import { SOURCES, entryState, finalAmount, monthsWithoutPayroll, paidOutside, type BonusEntry, type BonusRound, type EntryState } from '../lib/bonus';
import type { Employee } from '../lib/types';
import { Badge, Button, Checkbox, DataTable, ErrorNote, Field, Loading, Menu, Modal, Notice, PageHeader, StatusBadge, useToast, type Column, type Tone } from '../components/ui';
import { PrintSlip } from '../components/PrintSlip';
import { Link, navigate } from '../lib/router';
import { RoundModal, fmtPeriod } from './Bonuses';

type Row = BonusEntry & { employees: Pick<Employee, 'full_name' | 'employee_no' | 'outlet_id' | 'date_of_leaving' | 'bank_account' | 'ifsc'> };

const STATES: Record<EntryState, { label: string; tone: Tone }> = {
  none: { label: 'No bonus', tone: 'grey' }, waiting: { label: 'Not in a payroll yet', tone: 'amber' }, in_payroll: { label: 'In the payroll', tone: 'blue' },
  approved: { label: 'Payroll approved', tone: 'blue' }, paid: { label: 'Paid with salary', tone: 'green' }, paid_outside: { label: 'Paid', tone: 'green' },
};

export default function BonusRoundPage({ id }: { id: string }) {
  const { org, outlets } = useOrg();
  const toast = useToast();
  const { win } = usePayrollWindow();
  const { busy, error: actError, act } = useAction();
  const [open, setOpen] = useState<'edit' | 'delete' | 'approve' | 'pay' | null>(null);
  const [person, setPerson] = useState<Row | null>(null);
  const [slip, setSlip] = useState<Row | null>(null);
  const { data, error, reload } = useLoad(async () => {
    const round = await run<BonusRound>(sb.from('bonus_rounds').select('*').eq('id', id).single());
    const [rows, runs, payRuns, outdated] = await Promise.all([
      run<Row[]>(sb.from('bonus_entries')
        .select('*, employees(full_name, employee_no, outlet_id, date_of_leaving, bank_account, ifsc), payslips(payroll_runs(status))').eq('round_id', id)),
      run<{ period_month: string; status: string }[]>(sb.from('payroll_runs').select('period_month, status').eq('organisation_id', round.organisation_id)
        .gte('period_month', round.period_from).lte('period_month', round.period_to)),
      run<{ status: string }[]>(sb.from('payroll_runs').select('status').eq('organisation_id', round.organisation_id).eq('period_month', round.pay_month)),
      round.status === 'draft' ? run<boolean>(sb.rpc('bonus_round_outdated', { p_id: id })) : Promise.resolve(false),
    ]);
    rows.sort((a, b) => a.employees.employee_no.localeCompare(b.employees.employee_no));
    return { round, rows, runs, payRuns, outdated };
  }, [id]);

  if (!data) return error ? <ErrorNote error={error} /> : <Loading />;
  const { round: r, rows } = data;
  const draft = r.status === 'draft';
  const total = rows.reduce((s, e) => s + (finalAmount(e) ?? 0), 0);
  const unpaid = rows.filter(e => ['waiting', 'in_payroll'].includes(entryState(e)));
  const leavers = unpaid.filter(e => paidOutside(e.employees.date_of_leaving, r.pay_month));
  const waiting = unpaid.filter(e => entryState(e) === 'waiting' && !leavers.includes(e));
  const payrollDone = data.payRuns.some(x => x.status !== 'draft');
  const missing = rows.filter(e => finalAmount(e) === null);
  const usesPay = r.inputs.some(i => i.kind === 'auto' && ['PAID_DAYS', 'WAGES_EARNED', 'GROSS_EARNED', 'BASIC_DA_EARNED'].includes(i.source));
  const unpaidMonths = draft && usesPay ? monthsWithoutPayroll(r.period_from, r.period_to, data.runs) : [];
  const canChange = win !== null && canChangeMonth(win, r.pay_month);

  const call = (fn: string, done: string) => act(async () => {
    await run(sb.rpc(fn, { p_id: id }));
    setOpen(null);
    await reload();
    toast(done);
  });
  const remove = () => act(async () => { await run(sb.rpc('delete_bonus_round', { p_id: id })); navigate('/bonuses'); });
  const saveEntry = async (e: Row, v: { inputs?: Record<string, number | null>; included?: boolean; override?: number | null; note?: string | null }) => {
    await run(sb.rpc('save_bonus_entry', {
      p_round_id: id, p_employee_id: e.employee_id, p_inputs: v.inputs ?? {}, p_included: v.included ?? e.included,
      p_override: v.override === undefined ? e.override_amount : v.override, p_note: v.note === undefined ? e.override_note : v.note,
    }));
    await reload();
  };
  const unpay = (e: Row) => act(async () => {
    await run(sb.rpc('set_bonus_paid', { p_round_id: id, p_employee_id: e.employee_id, p_paid_on: null }));
    await reload();
    toast('Marked as not paid');
  });
  const exportCsv = () => downloadCsv(`bonus-${r.pay_month.slice(0, 7)}.csv`, [
    ['Employee no', 'Name', 'Outlet', ...r.inputs.map(i => i.label), 'Worked out', 'Bonus', 'Note', ...(draft ? [] : ['Status', 'Paid on'])],
    ...rows.map(e => [e.employees.employee_no, e.employees.full_name, outletName(outlets, e.employees.outlet_id), ...r.inputs.map(i => e.inputs[i.code]),
      e.amount, finalAmount(e), e.override_note, ...(draft ? [] : [STATES[entryState(e)].label, e.paid_on])]),
  ]);

  const columns: Column<Row>[] = [
    { label: 'Employee', render: e => <><span className="whitespace-nowrap font-medium">{e.employees.full_name}</span> <span className="text-xs text-muted">{e.employees.employee_no}</span></> },
    { label: 'Bonus', num: true, render: e => <>
      <span className="font-medium">{finalAmount(e) === null ? 'Missing input' : fmtMoney(finalAmount(e))}</span>
      {!e.included ? <span className="block text-xs text-muted">Left out</span>
        : e.override_amount !== null && <span className="block max-w-48 truncate text-xs text-muted" title={e.override_note ?? ''}>Changed: {e.override_note}</span>}
    </> },
    ...(draft ? [] : [{ label: 'Status', render: (e: Row) => <>
      <Badge tone={STATES[entryState(e)].tone}>{STATES[entryState(e)].label}{e.paid_on ? ` ${fmtDate(e.paid_on)}` : ''}</Badge>
      {entryState(e) === 'paid_outside' && <span className="mt-1 block whitespace-nowrap text-xs">
        <button type="button" className="mr-3 text-teal-ink underline" onClick={() => setSlip(e)}>Slip</button>
        <button type="button" className="text-teal-ink underline" disabled={busy} onClick={() => unpay(e)}>Mark as not paid</button>
      </span>}
    </> }]),
    ...(draft && r.calculated_at ? [{ label: '', className: 'text-right', render: (e: Row) => <Button size="sm" variant="ghost" onClick={() => setPerson(e)}>Change</Button> }] : []),
    ...r.inputs.map((i): Column<Row> => ({
      label: i.label, num: true, render: e => i.kind === 'typed' && draft && r.calculated_at
        ? <TypedCell label={`${i.label} for ${e.employees.full_name}`} value={e.inputs[i.code] ?? null} onSave={v => saveEntry(e, { inputs: { [i.code]: v } })} />
        : e.inputs[i.code] === null || e.inputs[i.code] === undefined ? '—' : fmtNum(e.inputs[i.code]),
    })),
  ];

  return (
    <>
      <PageHeader back={{ to: '/bonuses', label: 'Bonuses' }}
        title={<span className="flex flex-wrap items-center gap-2">{r.name} <StatusBadge status={r.status} /></span>}
        subtitle={`For ${fmtPeriod(r)}, paid with ${fmtMonth(r.pay_month)}`}
        actions={<>
          {draft && <Button variant="secondary" onClick={() => setOpen('edit')}>Edit</Button>}
          {draft && <Button variant={r.calculated_at && !data.outdated ? 'secondary' : 'primary'} busy={busy} onClick={() => call('calculate_bonus_round', 'Amounts worked out')}>Work out amounts</Button>}
          {draft && r.calculated_at && <Button disabled={!canChange || data.outdated || missing.length > 0 || total === 0} onClick={() => setOpen('approve')}>Approve</Button>}
          {!draft && unpaid.length > 0 && <Button variant="secondary" onClick={() => setOpen('pay')}>Pay outside payroll</Button>}
          {(rows.length > 0 || draft || canChange) && <Menu label="More" items={[
            ...(rows.length > 0 ? [{ label: 'Download as CSV', onClick: exportCsv }] : []),
            ...(!draft && canChange ? [{ label: 'Reopen', onClick: () => { void call('reopen_bonus_round', 'Bonus reopened'); } }] : []),
            ...(draft ? [{ label: 'Delete', onClick: () => setOpen('delete') }] : []),
          ]} />}
        </>} />
      <ErrorNote error={actError ?? error} />
      <p className="mb-3 rounded-md border border-line bg-white px-3 py-2 text-sm"><span className="text-muted">Formula:</span> <code>{r.formula_text}</code></p>
      {draft && win && !canChange && <Notice>
        {r.pay_month > win.last_month ? `This can be approved from ${fmtDate(r.pay_month)}, when ${fmtMonth(r.pay_month)} starts.` : windowNotice(win, r.pay_month)}
      </Notice>}
      {unpaidMonths.length > 0 && <Notice tone="warn">Pay counts only from approved payrolls. Not approved yet, or no payroll: {unpaidMonths.map(fmtMonth).join(', ')}.</Notice>}
      {draft && !r.calculated_at && <Notice>{rows.length ? 'The bonus was changed. Work out the amounts again.' : 'Work out the amounts to see everyone who worked in these months.'}</Notice>}
      {data.outdated && <Notice tone="warn">Pay, attendance or staff changed since the amounts were worked out. Work them out again.</Notice>}
      {missing.length > 0 && r.calculated_at && <Notice tone="warn">Fill in the missing inputs for {missing.map(e => e.employees.full_name).join(', ')}.</Notice>}
      {!draft && leavers.length > 0 && <Notice tone="warn">
        {leavers.map(e => e.employees.full_name).join(', ')} left before {fmtMonth(r.pay_month)}, so this isn’t paid with the salary. Use “Pay outside payroll”.
      </Notice>}
      {!draft && waiting.length > 0 && payrollDone && <Notice tone="warn">
        Not on a {fmtMonth(r.pay_month)} payslip: {waiting.map(e => e.employees.full_name).join(', ')}. Check that their salary structure has a bonus rule and calculate their payroll again, or use “Pay outside payroll”.
      </Notice>}
      {!draft && waiting.length > 0 && !payrollDone && <Notice>
        The bonus goes on the payslips when the {fmtMonth(r.pay_month)} payroll is calculated. <Link to="/payroll" className="underline">Open payrolls</Link>
      </Notice>}
      {rows.length > 0 && <DataTable rows={rows} rowKey={e => e.employee_id} columns={columns}
        footer={<tr className="font-semibold"><td>Total for {rows.filter(e => finalAmount(e)).length} staff</td><td className="num">{fmtMoney(total)}</td>{columns.slice(2).map((_, n) => <td key={n} />)}</tr>} />}
      {r.inputs.some(i => i.kind === 'auto') && <p className="mt-3 text-xs text-muted">
        {r.inputs.flatMap(i => i.kind === 'auto' ? [`${i.label}: ${SOURCES.find(s => s.value === i.source)!.label.toLowerCase()}${i.limit ? `, up to ${fmtMoney(i.limit)} a month` : ''}`] : []).join('. ')}.
      </p>}

      {open === 'edit' && <RoundModal round={r} onClose={() => setOpen(null)} onSaved={() => { setOpen(null); toast('Bonus saved'); void reload(); }} />}
      {person && <PersonModal row={person} onClose={() => setPerson(null)} onSave={async v => { await saveEntry(person, v); setPerson(null); }} />}
      {open === 'pay' && <PayModal round={r} rows={unpaid} onClose={() => { setOpen(null); void reload(); }} onPaid={async () => { setOpen(null); await reload(); toast('Marked as paid'); }} />}
      {slip && <PrintSlip org={org.name} title="Bonus slip" date={slip.paid_on!} amount={finalAmount(slip)!} signature="Signature" onClose={() => setSlip(null)}
        rows={[['Paid to', `${slip.employees.full_name} (${slip.employees.employee_no})`], ['Bonus', r.name], ['For', fmtPeriod(r)]]} />}
      <Modal open={open === 'approve'} title="Approve this bonus?" onClose={() => setOpen(null)}
        footer={<><Button variant="secondary" onClick={() => setOpen(null)}>Back</Button><Button busy={busy} onClick={() => call('approve_bonus_round', 'Bonus approved')}>Approve</Button></>}>
        <ErrorNote error={actError} />
        <p className="text-sm">{fmtMoney(total)} for {rows.filter(e => finalAmount(e)).length} staff goes on the {fmtMonth(r.pay_month)} payslips. A payroll already calculated for that month has to be calculated again.</p>
      </Modal>
      <Modal open={open === 'delete'} title="Delete this bonus?" onClose={() => setOpen(null)}
        footer={<><Button variant="secondary" onClick={() => setOpen(null)}>Back</Button><Button variant="danger" busy={busy} onClick={remove}>Delete bonus</Button></>}>
        <ErrorNote error={actError} />
        <p className="text-sm">{r.name} and everything typed in it will be removed.</p>
      </Modal>
    </>
  );
}

// Saved when the person leaves the box or presses Enter.
function TypedCell({ label, value, onSave }: { label: string; value: number | null; onSave: (v: number | null) => Promise<void> }) {
  const shown = value === null ? '' : String(value);
  const [text, setText] = useState(shown);
  const { busy, error, act } = useAction();
  useEffect(() => setText(shown), [shown]);
  const save = () => { if (text !== shown) void act(() => onSave(text === '' ? null : Number(text))); };
  return <>
    <input className="input w-24 text-right" type="number" step="any" inputMode="decimal" aria-label={label} value={text} disabled={busy}
      onChange={e => setText(e.target.value)} onBlur={save} onKeyDown={e => { if (e.key === 'Enter') e.currentTarget.blur(); }} />
    {error && <span role="alert" className="block text-xs text-red-700">{error}</span>}
  </>;
}

function PersonModal({ row, onClose, onSave }: {
  row: Row; onClose: () => void; onSave: (v: { included: boolean; override: number | null; note: string | null }) => Promise<void>;
}) {
  const [included, setIncluded] = useState(row.included);
  const [amount, setAmount] = useState(row.override_amount === null ? '' : String(row.override_amount));
  const [note, setNote] = useState(row.override_note ?? '');
  const { busy, error, act } = useAction();
  return (
    <Modal open title={row.employees.full_name} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy}
        onClick={() => act(() => onSave({ included, override: included && amount !== '' ? Number(amount) : null, note: included && amount !== '' ? note : null }))}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="space-y-3">
        <Checkbox label="Gets this bonus" checked={included} onChange={setIncluded} />
        {included && <>
          <Field label="Different amount (₹)" hint={row.amount === null ? 'Empty: worked out by the formula' : `Empty: ${fmtMoney(row.amount)} by the formula`}>
            <input className="input" type="number" min={0} step="0.01" inputMode="decimal" value={amount} onChange={e => setAmount(e.target.value)} />
          </Field>
          {amount !== '' && <Field label="Why"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>}
        </>}
      </div>
    </Modal>
  );
}

function PayModal({ round, rows, onClose, onPaid }: { round: BonusRound; rows: Row[]; onClose: () => void; onPaid: () => Promise<void> }) {
  const [picked, setPicked] = useState(() => new Set(rows.filter(e => paidOutside(e.employees.date_of_leaving, round.pay_month)).map(e => e.employee_id)));
  const [date, setDate] = useState(todayInIndia());
  const { busy, error, act } = useAction();
  const chosen = rows.filter(e => picked.has(e.employee_id));
  const toggle = (id: string, on: boolean) => setPicked(p => { const n = new Set(p); if (on) n.add(id); else n.delete(id); return n; });
  const bank = () => downloadCsv(`bonus-bank-transfer-${round.pay_month.slice(0, 7)}.csv`, [
    ['Employee no', 'Name', 'Account number', 'IFSC', 'Amount', 'Narration'],
    ...chosen.map(e => [e.employees.employee_no, e.employees.full_name, e.employees.bank_account, e.employees.ifsc, finalAmount(e)!.toFixed(2), round.name]),
  ]);
  const pay = () => act(async () => {
    if (!date) throw new Error('Choose the date');
    for (const e of chosen) await run(sb.rpc('set_bonus_paid', { p_round_id: round.id, p_employee_id: e.employee_id, p_paid_on: date }));
    await onPaid();
  });
  return (
    <Modal open title="Pay outside payroll" onClose={onClose}
      footer={<>
        <Button variant="secondary" disabled={chosen.length === 0} onClick={bank}>Download bank file</Button>
        <Button busy={busy} disabled={chosen.length === 0} onClick={pay}>Mark {chosen.length || ''} as paid</Button>
      </>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">For people who left, or when you pay the bonus separately. Those marked as paid here don’t get it with their salary.</p>
      <ul className="mb-4 divide-y divide-line rounded-md border border-line">
        {rows.map(e => (
          <li key={e.employee_id} className="flex items-center justify-between gap-3 px-3 py-2 text-sm">
            <Checkbox label={<>{e.employees.full_name} <span className="text-xs text-muted">{e.employees.employee_no}</span></>} checked={picked.has(e.employee_id)} onChange={on => toggle(e.employee_id, on)} />
            <span className="tabular-nums">{fmtMoney(finalAmount(e))}</span>
          </li>
        ))}
      </ul>
      <div className="flex flex-wrap items-end justify-between gap-3">
        <Field label="Paid on"><input className="input" type="date" max={todayInIndia()} value={date} onChange={e => setDate(e.target.value)} /></Field>
        <p className="pb-2 text-sm">Total: <span className="font-semibold tabular-nums">{fmtMoney(chosen.reduce((s, e) => s + finalAmount(e)!, 0))}</span></p>
      </div>
    </Modal>
  );
}
