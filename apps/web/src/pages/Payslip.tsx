import { useState, type ReactNode } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtMoney, fmtNum } from '../lib/format';
import { fmtMonth, PF_ESI_NOTE, rupeesInWords } from '../lib/payroll';
import type { Employee, Payslip, PayslipLine, PayrollRun, WorkedDay } from '../lib/types';
import { Button, ErrorNote, Loading, PageHeader, StatusBadge } from '../components/ui';

type Data = {
  slip: Payslip & { employees: Employee; payroll_runs: PayrollRun };
  lines: PayslipLine[];
  worked: WorkedDay[];
};

const EARNING = new Set(['BASIC', 'DA', 'ALW']);

export default function PayslipPage({ id }: { id: string }) {
  const { org, outlets } = useOrg();
  const [showWorking, setShowWorking] = useState(false);
  const { data, error, loading } = useLoad<Data>(async () => {
    const [slip, lines, worked] = await Promise.all([
      run<Data['slip']>(sb.from('payslips').select('*, employees(*), payroll_runs(*)').eq('id', id).single()),
      run<PayslipLine[]>(sb.from('payslip_lines').select('*').eq('payslip_id', id).order('sequence')),
      run<WorkedDay[]>(sb.from('payslip_worked_days').select('*').eq('payslip_id', id)),
    ]);
    return { slip, lines, worked };
  }, [id]);

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;

  const { slip, lines, worked } = data;
  const e = slip.employees;
  const runRow = slip.payroll_runs;
  const shown = lines.filter(l => l.on_payslip);
  const earnings = shown.filter(l => EARNING.has(l.category_code));
  const deductions = shown.filter(l => l.category_code === 'DED');
  const lop = worked.find(w => w.code === 'LOP')?.days ?? 0;
  const ot = worked.find(w => w.code === 'OT_HOURS')?.hours ?? 0;
  const masked = (s: string | null) => (s ? '•••• ' + s.slice(-4) : '—');

  return (
    <>
      <div className="print:hidden">
        <PageHeader back={{ to: `/payroll/${slip.run_id}`, label: `Payroll for ${fmtMonth(slip.period_month)}` }}
          title={e.full_name} subtitle={<span className="inline-flex items-center gap-2">Payslip for {fmtMonth(slip.period_month)} <StatusBadge status={runRow.status} /></span>}
          actions={<Button variant="secondary" onClick={() => window.print()}>Print or save as PDF</Button>} />
        {runRow.status === 'draft' && (
          <div className="mb-3 rounded-md bg-amber-50 px-3 py-2 text-sm text-amber-900">Attendance or amounts changed after this was worked out. Calculate the payroll again.</div>
        )}
      </div>

      <article className="mx-auto max-w-3xl rounded-lg border border-line bg-white p-6 print:max-w-none print:border-0 print:p-0">
        <header className="mb-5 flex flex-wrap items-start justify-between gap-3 border-b border-line pb-4">
          <div>
            <h2 className="text-lg font-semibold text-navy">{org.name}</h2>
            <p className="text-sm text-muted">{outletName(outlets, e.outlet_id)}</p>
          </div>
          <div className="text-right">
            <div className="text-sm font-semibold">Payslip</div>
            <div className="text-sm text-muted">{fmtMonth(slip.period_month)}</div>
          </div>
        </header>

        <dl className="mb-5 grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-3">
          <Item label="Name" value={e.full_name} />
          <Item label="Employee no" value={e.employee_no} />
          <Item label="Designation" value={e.designation ?? '—'} />
          <Item label="Department" value={e.department ?? '—'} />
          <Item label="Date of joining" value={fmtDate(e.date_of_joining)} />
          <Item label="PAN" value={e.pan ?? '—'} />
          <Item label="Bank account" value={masked(e.bank_account)} />
          <Item label="UAN (PF)" value={e.uan ?? '—'} />
          <Item label="ESI number" value={e.esi_no ?? '—'} />
        </dl>

        <div className="mb-5 grid grid-cols-2 gap-3 rounded-md bg-slate-50 p-3 text-sm sm:grid-cols-4">
          <Item label="Days in month" value={slip.month_days} />
          <Item label="Unpaid days (LOP)" value={fmtNum(lop)} />
          <Item label="Paid days" value={fmtNum(slip.paid_days)} />
          <Item label="Overtime hours" value={fmtNum(ot)} />
        </div>

        <div className="grid gap-5 sm:grid-cols-2">
          <AmountTable title="Earnings" rows={earnings} totalLabel="Gross pay" total={slip.gross} />
          <AmountTable title="Deductions" rows={deductions} totalLabel="Total deductions" total={slip.total_deductions}
            note="PF and ESI: worked out in a separate system" />
        </div>

        <div className="mt-5 flex flex-wrap items-end justify-between gap-2 rounded-md bg-teal-wash px-4 py-3">
          <div>
            <div className="text-xs font-medium text-teal-ink">Net pay</div>
            <div className="text-xs text-teal-ink/80">{rupeesInWords(Number(slip.net_pay ?? 0))}</div>
          </div>
          <div className="text-2xl font-semibold tabular-nums text-teal-ink">{fmtMoney(slip.net_pay)}</div>
        </div>

        <p className="mt-4 text-xs text-muted">{PF_ESI_NOTE} This payslip is computer generated.</p>
      </article>

      <div className="mx-auto mt-5 max-w-3xl print:hidden">
        <button type="button" className="text-sm font-medium text-teal-ink hover:underline" onClick={() => setShowWorking(s => !s)}>
          {showWorking ? 'Hide' : 'Show'} how this was worked out
        </button>
        {showWorking && (
          <div className="table-wrap mt-2">
            <table className="table">
              <thead><tr><th>#</th><th>Rule</th><th className="num">Worked out on</th><th className="num">Rate</th><th className="num">Days or hours</th><th className="num">Amount</th></tr></thead>
              <tbody>
                {lines.map(l => (
                  <tr key={l.rule_code}>
                    <td className="text-muted">{l.sequence}</td>
                    <td>{l.name} <span className="text-xs text-muted">{l.rule_code}{l.on_payslip ? '' : ' · not on payslip'}</span></td>
                    <td className="num">{l.base === null ? '—' : fmtMoney(l.base)}</td>
                    <td className="num">{l.rate === null ? '—' : fmtNum(l.rate, 4)}</td>
                    <td className="num">{l.quantity === null ? '—' : fmtNum(l.quantity)}</td>
                    <td className="num font-medium">{l.category_code === 'DED' ? '− ' : ''}{fmtMoney(l.amount)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </>
  );
}

function Item({ label, value }: { label: string; value: ReactNode }) {
  return (
    <div>
      <dt className="text-xs text-muted">{label}</dt>
      <dd className="font-medium">{value}</dd>
    </div>
  );
}

function AmountTable({ title, rows, totalLabel, total, note }: {
  title: string; rows: PayslipLine[]; totalLabel: string; total: number | null; note?: string;
}) {
  return (
    <div>
      <h3 className="mb-1 text-xs font-semibold text-muted">{title}</h3>
      <table className="w-full text-sm">
        <tbody>
          {rows.length === 0 && <tr><td className="py-1 text-muted">None</td></tr>}
          {rows.map(l => (
            <tr key={l.rule_code} className="border-b border-line/70">
              <td className="py-1.5">{l.name}</td>
              <td className="py-1.5 text-right tabular-nums">{fmtMoney(l.amount)}</td>
            </tr>
          ))}
          {note && <tr className="border-b border-line/70"><td className="py-1.5 text-xs text-muted" colSpan={2}>{note}</td></tr>}
          <tr className="font-semibold">
            <td className="pt-2">{totalLabel}</td>
            <td className="pt-2 text-right tabular-nums">{fmtMoney(total)}</td>
          </tr>
        </tbody>
      </table>
    </div>
  );
}
