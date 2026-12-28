import { useEffect, useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction, usePayrollWindow } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDateTime, fmtMoney, fmtNum, toNum } from '../lib/format';
import { downloadCsv, fmtMonth, PF_ESI_NOTE } from '../lib/payroll';
import { canChangeMonth, canDeleteRun, windowNotice, type OrgSettings } from '../lib/deductions';
import type { Employee, Payslip, PayslipInput, PayslipLine, PayrollRun, Rule, WorkedDay } from '../lib/types';
import { Link, navigate } from '../lib/router';
import { Button, ErrorNote, Field, Loading, Modal, Notice, PageHeader, Stat, StatusBadge, useToast } from '../components/ui';

type Missing = { employee_id: string; full_name: string; outlet_id: string };
type Slip = Payslip & { employees: Pick<Employee, 'full_name' | 'employee_no' | 'designation' | 'bank_account' | 'ifsc'> };
type Note = { payslip_id: string; kind: 'marks' | 'overtime' | 'leave' | 'no_out' | 'part_shift' | 'typed' | 'no_shift'; n: number };
type InputDef = { code: string; name: string; hint?: string };
type Warning = { payslip_id: string; kind: 'over_limit' | 'carried' | 'switched_off' | 'no_parcel_rule' | 'no_chit_rule' | 'no_bonus_rule'; amount: number };

const WARNINGS: Record<Warning['kind'], string> = {
  over_limit: 'Deductions that can’t be cut are more than half of wages',
  carried: 'Some deductions didn’t fit the limit and wait for the next month',
  switched_off: 'Entered for the month but switched off, so not deducted. It waits until the deduction is on again',
  no_parcel_rule: 'Parcel bills are waiting, but the salary structure has no rule to deduct them',
  no_chit_rule: 'Chit EMIs are set to come off the salary, but the salary structure has no chit rule',
  no_bonus_rule: 'A bonus is approved for this month, but the salary structure has no bonus rule. Add one, or pay it from the bonus page',
};

// Inputs that fill themselves; typing the same amount again would count it twice.
const OWN_ENTRIES: Record<string, string | undefined> = {
  PARCEL: 'Entered bills are added by themselves. Only type what isn’t there.',
  BONUS: 'Approved bonuses are added by themselves. Only type what isn’t there.',
};

const NOTES: Record<Note['kind'], string> = {
  marks: 'Attendance marks waiting for a check',
  overtime: 'Overtime requests waiting',
  leave: 'Leave requests waiting',
  no_out: 'Days without an out mark, counted as worked',
  part_shift: 'Days without a shift, all counted as paid. Check them and type the unpaid days if needed',
  typed: 'Unpaid days typed in or uploaded, not from attendance',
  no_shift: 'No shift, so unpaid days are not from attendance',
};

export default function RunPage({ id }: { id: string }) {
  const { org, outlets } = useOrg();
  const { win, winError } = usePayrollWindow();
  const toast = useToast();
  const { busy, error: actError, act } = useAction();
  const [editing, setEditing] = useState<Slip | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);

  const { data, error, loading, reload } = useLoad(async () => {
    const runRow = await run<PayrollRun>(sb.from('payroll_runs').select('*').eq('id', id).single());
    const slips = await run<Slip[]>(sb.from('payslips')
      .select('*, employees(full_name, employee_no, designation, bank_account, ifsc)').eq('run_id', id));
    slips.sort((a, b) => a.employees.employee_no.localeCompare(b.employees.employee_no));
    const ids = slips.map(s => s.id);
    const versionIds = Array.from(new Set(slips.map(s => s.version_id)));
    const [worked, inputs, rules, lines, warnings, missing, settings, notes] = await Promise.all([
      ids.length ? run<WorkedDay[]>(sb.from('payslip_worked_days').select('*').in('payslip_id', ids)) : Promise.resolve([]),
      ids.length ? run<PayslipInput[]>(sb.from('payslip_inputs').select('*').in('payslip_id', ids)) : Promise.resolve([]),
      versionIds.length ? run<Rule[]>(sb.from('salary_rules').select('*').in('version_id', versionIds).order('sequence')) : Promise.resolve([]),
      ids.length ? run<PayslipLine[]>(sb.from('payslip_lines').select('*').in('payslip_id', ids)) : Promise.resolve([]),
      run<Warning[]>(sb.rpc('payroll_run_warnings', { p_run_id: id })),
      run<Missing[]>(sb.rpc('payroll_run_missing', { p_run_id: id })),
      run<OrgSettings>(sb.from('organisation_settings').select('*').eq('organisation_id', org.id).single()),
      run<Note[]>(sb.rpc('payroll_attendance_notes', { p_run_id: id })),
    ]);
    return { run: runRow, slips, worked, inputs, rules, lines, warnings, missing, settings, notes };
  }, [id, org.id]);

  // Amounts typed in each month, per salary structure version. Deductions the organisation has switched off are left out.
  const inputDefs = useMemo(() => {
    const m = new Map<string, InputDef[]>();
    for (const r of data?.rules ?? []) {
      if (r.amount_type !== 'input' || !r.input_code) continue;
      if (r.employee_switch && !data?.settings.deductions_enabled.includes(r.employee_switch)) continue;
      const list = m.get(r.version_id) ?? [];
      if (!list.some(d => d.code === r.input_code)) {
        list.push({ code: r.input_code, name: r.name, hint: OWN_ENTRIES[r.input_code] });
      }
      m.set(r.version_id, list);
    }
    return m;
  }, [data?.rules, data?.settings]);

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;

  const r = data.run;
  const wd = (slip: string, code: string) => data.worked.find(w => w.payslip_id === slip && w.code === code);
  const total = (k: 'gross' | 'total_deductions' | 'net_pay') => data.slips.reduce((s, p) => s + toNum(p[k]), 0);
  const unfinished = r.status === 'draft' || r.status === 'calculated';
  const inDates = win !== null && canChangeMonth(win, r.period_month);
  const canEdit = unfinished && inDates;

  const rpc = (fn: string, msg: string) => act(async () => {
    await run(sb.rpc(fn, { p_run_id: id }));
    await reload();
    toast(msg);
  });
  const refresh = () => act(async () => {
    const n = await run<number>(sb.rpc('refresh_payroll_run', { p_run_id: id }));
    await reload();
    toast(n ? `${n} employee${n === 1 ? '' : 's'} added` : 'Everyone is already on this payroll');
  });
  const remove = () => act(async () => {
    await run(sb.rpc('delete_payroll_run', { p_run_id: id }));
    navigate('/payroll');
  });

  const exportRegister = () => {
    const codes = Array.from(new Set(data.lines.map(l => l.rule_code)));
    const order = new Map(data.lines.map(l => [l.rule_code, l.sequence]));
    codes.sort((a, b) => (order.get(a) ?? 0) - (order.get(b) ?? 0));
    const names = new Map(data.lines.map(l => [l.rule_code, l.name]));
    downloadCsv(`salary-register-${r.period_month.slice(0, 7)}.csv`, [
      ['Employee no', 'Name', 'Designation', 'Outlet', 'Days in month', 'Paid days', 'LOP days', 'OT hours', ...codes.map(c => names.get(c) ?? c)],
      ...data.slips.map(s => [
        s.employees.employee_no, s.employees.full_name, s.employees.designation, outletName(outlets, s.outlet_id),
        s.month_days, s.paid_days, wd(s.id, 'LOP')?.days ?? 0, wd(s.id, 'OT_HOURS')?.hours ?? 0,
        ...codes.map(c => data.lines.find(l => l.payslip_id === s.id && l.rule_code === c)?.amount ?? 0),
      ]),
    ]);
  };
  const exportBank = () => downloadCsv(`bank-transfer-${r.period_month.slice(0, 7)}.csv`, [
    ['Employee no', 'Name', 'Account number', 'IFSC', 'Amount', 'Narration'],
    ...data.slips.filter(s => toNum(s.net_pay) > 0).map(s => [
      s.employees.employee_no, s.employees.full_name, s.employees.bank_account, s.employees.ifsc,
      toNum(s.net_pay).toFixed(2), `Salary ${fmtMonth(r.period_month)}`,
    ]),
  ]);

  return (
    <>
      <PageHeader back={{ to: '/payroll', label: 'Payroll runs' }}
        title={<span className="flex flex-wrap items-center gap-2">{fmtMonth(r.period_month)} <StatusBadge status={r.status} /></span>}
        subtitle={`${r.run_no} · ${outletName(outlets, r.outlet_id)}`}
        actions={<>
          {canEdit && <Button variant="secondary" busy={busy} onClick={refresh}>Add new employees</Button>}
          {canEdit && <Button variant="secondary" onClick={() => navigate(`/uploads?run=${id}`)}>Upload attendance</Button>}
          {canEdit && <Button variant="secondary" onClick={() => navigate(`/uploads?run=${id}&type=advances`)}>Upload advances</Button>}
          {unfinished && <Button variant={r.status === 'draft' ? 'primary' : 'secondary'} busy={busy} onClick={() => rpc('calculate_payroll_run', 'Payroll calculated')}>
            {r.status === 'draft' ? 'Calculate' : 'Recalculate'}
          </Button>}
          {r.status === 'calculated' && <Button busy={busy} onClick={() => rpc('approve_payroll_run', 'Payroll approved')}>Approve</Button>}
          {r.status === 'approved' && inDates && <Button variant="secondary" busy={busy} onClick={() => rpc('reopen_payroll_run', 'Payroll reopened')}>Reopen</Button>}
          {r.status === 'approved' && <Button busy={busy} onClick={() => rpc('lock_payroll_run', 'Payroll locked')}>Lock</Button>}
        </>} />
      <ErrorNote error={actError ?? winError} />

      {win && !inDates && r.status !== 'locked' && <Notice tone="warn">{windowNotice(win, r.period_month)}</Notice>}
      {r.status === 'draft' && <Notice tone="warn">Something has changed since this was worked out. Calculate it again before approving.</Notice>}
      {r.status === 'approved' && <Notice tone="ok">Approved {fmtDateTime(r.approved_at)}. Lock it once salaries are paid{inDates ? '; reopen it to make changes' : ''}. Locking also settles parcel bills and chit EMIs.</Notice>}
      {r.status === 'locked' && <Notice>Locked {fmtDateTime(r.locked_at)}. A locked payroll can’t change: correct mistakes in next month’s payroll as arrears.</Notice>}

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label="Staff" value={data.slips.length} />
        <Stat label="Gross pay" value={fmtMoney(total('gross'))} />
        <Stat label="Deductions" value={fmtMoney(total('total_deductions'))} />
        <Stat label="Net pay" value={fmtMoney(total('net_pay'))} tone="ok" />
      </div>

      <Warnings rows={data.warnings} slips={data.slips} />
      {r.status !== 'locked' && <AttendanceNotes rows={data.notes} slips={data.slips} />}
      {data.missing.length > 0 && (
        <div className="mb-4"><Notice tone="warn">
          Not in any payroll for {fmtMonth(r.period_month)}: {data.missing.map(m => `${m.full_name} (${outletName(outlets, m.outlet_id)})`).join(', ')}.
          Open the payroll for that outlet and use “Add new employees”. If it is approved, reopen it first; if it is locked, pay them next month as arrears.
        </Notice></div>
      )}

      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <p className="text-xs text-muted">{PF_ESI_NOTE}</p>
        <div className="flex flex-wrap gap-2">
          <Button size="sm" variant="secondary" onClick={exportRegister}>Salary register (CSV)</Button>
          <Button size="sm" variant="secondary" onClick={exportBank} disabled={r.status === 'draft'}>Bank transfer file (CSV)</Button>
        </div>
      </div>

      <div className="table-wrap">
        <table className="table">
          <thead>
            <tr>
              <th>Employee</th><th>Outlet</th><th className="num">Paid days</th><th className="num">LOP</th><th className="num">OT hours</th>
              <th className="num">Gross</th><th className="num">Deductions</th><th className="num">Net pay</th><th></th>
            </tr>
          </thead>
          <tbody>
            {data.slips.map(s => (
              <tr key={s.id}>
                <td>
                  <Link to={`/payslips/${s.id}`} className="font-medium text-teal-ink hover:underline">{s.employees.full_name}</Link>
                  <div className="text-xs text-muted">{s.employees.employee_no} · {s.employees.designation ?? '—'}</div>
                </td>
                <td>{outletName(outlets, s.outlet_id)}</td>
                <td className="num">{fmtNum(s.paid_days)} / {s.month_days}</td>
                <td className="num">{fmtNum(wd(s.id, 'LOP')?.days ?? 0)}</td>
                <td className="num">{fmtNum(wd(s.id, 'OT_HOURS')?.hours ?? 0)}</td>
                <td className="num">{fmtMoney(s.gross)}</td>
                <td className="num">{fmtMoney(s.total_deductions)}</td>
                <td className="num font-medium">{fmtMoney(s.net_pay)}</td>
                <td className="text-right whitespace-nowrap">
                  {canEdit && <Button size="sm" variant="ghost" onClick={() => setEditing(s)}>Edit</Button>}
                  <Button size="sm" variant="ghost" onClick={() => navigate(`/payslips/${s.id}`)}>Payslip</Button>
                </td>
              </tr>
            ))}
          </tbody>
          <tfoot>
            <tr className="font-semibold">
              <td colSpan={5} className="border-t border-line px-3 py-2">Total</td>
              <td className="num border-t border-line px-3 py-2">{fmtMoney(total('gross'))}</td>
              <td className="num border-t border-line px-3 py-2">{fmtMoney(total('total_deductions'))}</td>
              <td className="num border-t border-line px-3 py-2">{fmtMoney(total('net_pay'))}</td>
              <td className="border-t border-line" />
            </tr>
          </tfoot>
        </table>
      </div>

      {win && canDeleteRun(win, r) && (
        <div className="mt-6">
          <Button variant="danger" size="sm" onClick={() => setConfirmDelete(true)}>Delete this payroll</Button>
        </div>
      )}

      <EditSlipModal slip={editing} usesAttendance={data.settings.attendance_from !== null && data.settings.attendance_from <= r.period_month} onClose={() => setEditing(null)}
        worked={data.worked} inputs={data.inputs} defs={editing ? inputDefs.get(editing.version_id) ?? [] : []}
        onSaved={async () => { setEditing(null); await reload(); toast('Saved. Calculate again to update the amounts.'); }} />

      <Modal open={confirmDelete} title="Delete this payroll?" onClose={() => setConfirmDelete(false)}
        footer={<><Button variant="secondary" onClick={() => setConfirmDelete(false)}>Back</Button><Button variant="danger" busy={busy} onClick={remove}>Delete payroll</Button></>}>
        <p className="text-sm">All {data.slips.length} payslips for {fmtMonth(r.period_month)}, with the attendance and amounts entered, will be deleted.</p>
      </Modal>
    </>
  );
}

function Warnings({ rows, slips }: { rows: Warning[]; slips: Slip[] }) {
  if (rows.length === 0) return null;
  const kinds = (Object.keys(WARNINGS) as Warning['kind'][]).filter(k => rows.some(r => r.kind === k));
  return (
    <Notice tone="warn">
      <ul className="space-y-1.5">
        {kinds.map(k => (
          <li key={k}>
            <span className="font-medium">{WARNINGS[k]}:</span>{' '}
            {rows.filter(r => r.kind === k).map((r, i) => {
              const s = slips.find(x => x.id === r.payslip_id);
              return <span key={r.payslip_id}>{i > 0 && ', '}<Link to={`/payslips/${r.payslip_id}`} className="underline">{s?.employees.full_name ?? 'Employee'}</Link> {fmtMoney(r.amount)}</span>;
            })}
          </li>
        ))}
      </ul>
    </Notice>
  );
}

function AttendanceNotes({ rows, slips }: { rows: Note[]; slips: Slip[] }) {
  if (rows.length === 0) return null;
  const waiting = rows.some(r => ['marks', 'overtime', 'leave'].includes(r.kind));
  return (
    <Notice tone={waiting || rows.some(r => r.kind === 'part_shift') ? 'warn' : 'info'}>
      {waiting && <p className="mb-1.5">Finish what is waiting before you approve. <Link to="/attendance/requests" className="underline">Open requests</Link></p>}
      <ul className="space-y-1.5">
        {(Object.keys(NOTES) as Note['kind'][]).filter(k => rows.some(r => r.kind === k)).map(k => (
          <li key={k}>
            <span className="font-medium">{NOTES[k]}:</span>{' '}
            {rows.filter(r => r.kind === k).map(r => `${slips.find(s => s.id === r.payslip_id)?.employees.full_name ?? 'Employee'}${r.n > 1 ? ` (${r.n})` : ''}`).join(', ')}
          </li>
        ))}
      </ul>
    </Notice>
  );
}

function EditSlipModal({ slip, usesAttendance, onClose, worked, inputs, defs, onSaved }: {
  slip: Slip | null; usesAttendance: boolean; onClose: () => void; worked: WorkedDay[]; inputs: PayslipInput[]; defs: InputDef[]; onSaved: () => Promise<void>;
}) {
  const [lop, setLop] = useState('0');
  const [ot, setOt] = useState('0');
  const [vals, setVals] = useState<Record<string, string>>({});
  const { busy, error, act } = useAction();

  useEffect(() => {
    if (!slip) return;
    setLop(String(worked.find(w => w.payslip_id === slip.id && w.code === 'LOP')?.days ?? 0));
    setOt(String(worked.find(w => w.payslip_id === slip.id && w.code === 'OT_HOURS')?.hours ?? 0));
    const v: Record<string, string> = {};
    for (const d of defs) v[d.code] = String(inputs.find(i => i.payslip_id === slip.id && i.code === d.code)?.amount ?? '');
    setVals(v);
  }, [slip, worked, inputs, defs]);

  if (!slip) return null;
  const mine = worked.filter(w => w.payslip_id === slip.id);
  const typed = usesAttendance && mine.some(w => w.source === 'manual');
  const fromAttendance = !typed && mine.some(w => w.source === 'attendance');
  const takeAttendance = () => act(async () => { await run(sb.rpc('use_attendance', { p_payslip_id: slip.id })); await onSaved(); });

  const save = () => act(async () => {
    const lopN = Number(lop || 0);
    const otN = Number(ot || 0);
    if (!(lopN >= 0 && lopN <= slip.month_days)) throw new Error(`Unpaid days must be between 0 and ${slip.month_days}`);
    if (!(otN >= 0)) throw new Error('Overtime hours can’t be negative');
    const amounts: Record<string, number> = {};
    for (const d of defs) {
      const raw = (vals[d.code] ?? '').trim();
      const n = raw === '' ? 0 : Number(raw);
      if (!Number.isFinite(n)) throw new Error(`${d.name}: enter an amount`);
      amounts[d.code] = n;
    }
    await run(sb.rpc('save_payslip_entries', { p_payslip_id: slip.id, p_lop_days: lopN, p_ot_hours: otN, p_inputs: amounts }));
    await onSaved();
  });

  return (
    <Modal open title={`${slip.employees.full_name}: ${fmtMonth(slip.period_month)}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <h3 className="mb-2 text-xs font-semibold text-muted">Attendance</h3>
      {fromAttendance && <p className="mb-2 text-xs text-muted">Taken from attendance. What you type here is kept instead.</p>}
      {typed && <p className="mb-2 text-xs text-muted">Typed in or uploaded.{' '}
        <button type="button" className="text-teal-ink underline" disabled={busy} onClick={takeAttendance}>Use attendance instead</button></p>}
      <div className="mb-4 grid gap-3 sm:grid-cols-2">
        <Field label="Unpaid days (LOP)" hint={`Out of ${slip.month_days} days in the month`}>
          <input className="input" type="number" min={0} max={slip.month_days} step="0.5" value={lop} onChange={e => setLop(e.target.value)} />
        </Field>
        <Field label="Overtime hours">
          <input className="input" type="number" min={0} step="0.5" value={ot} onChange={e => setOt(e.target.value)} />
        </Field>
      </div>
      {defs.length > 0 && <>
        <h3 className="mb-2 text-xs font-semibold text-muted">Amounts for the month (₹)</h3>
        <div className="grid gap-3 sm:grid-cols-2">
          {defs.map(d => (
            <Field key={d.code} label={d.name} hint={d.hint}>
              <input className="input" type="number" step="0.01" inputMode="decimal" value={vals[d.code] ?? ''} placeholder="0"
                onChange={e => setVals(v => ({ ...v, [d.code]: e.target.value }))} />
            </Field>
          ))}
        </div>
      </>}
    </Modal>
  );
}
