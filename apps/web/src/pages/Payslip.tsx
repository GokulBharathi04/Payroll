import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtMoney, fmtNum } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { Employee, Payslip, PayslipLine, PayrollRun, WorkedDay } from '../lib/types';
import { Button, ErrorNote, Loading, PageHeader, StatusBadge } from '../components/ui';
import { PayslipDocument } from '../components/PayslipDocument';
import type { LineItem } from '../lib/deductions';
import { isNativeApp } from '../lib/platform';

type Data = {
  slip: Payslip & { employees: Employee; payroll_runs: PayrollRun };
  lines: PayslipLine[];
  worked: WorkedDay[];
  items: LineItem[];
};

export default function PayslipPage({ id }: { id: string }) {
  const { org, outlets } = useOrg();
  const [showWorking, setShowWorking] = useState(false);
  const { data, error, loading } = useLoad<Data>(async () => {
    const [slip, lines, worked, items] = await Promise.all([
      run<Data['slip']>(sb.from('payslips').select('*, employees(*), payroll_runs(*)').eq('id', id).single()),
      run<PayslipLine[]>(sb.from('payslip_lines').select('*').eq('payslip_id', id).order('sequence')),
      run<WorkedDay[]>(sb.from('payslip_worked_days').select('*').eq('payslip_id', id)),
      run<LineItem[]>(sb.from('payslip_line_items').select('*').eq('payslip_id', id)),
    ]);
    return { slip, lines, worked, items };
  }, [id]);

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;

  const { slip, lines, worked, items } = data;
  const e = slip.employees;
  const runRow = slip.payroll_runs;

  return (
    <>
      <div className="print:hidden">
        <PageHeader back={{ to: `/payroll/${slip.run_id}`, label: `Payroll for ${fmtMonth(slip.period_month)}` }}
          title={e.full_name} subtitle={<span className="inline-flex items-center gap-2">Payslip for {fmtMonth(slip.period_month)} <StatusBadge status={runRow.status} /></span>}
          actions={!isNativeApp() && <Button variant="secondary" onClick={() => window.print()}>Print or save as PDF</Button>} />
        {runRow.status === 'draft' && (
          <div className="mb-3 rounded-md bg-amber-50 px-3 py-2 text-sm text-amber-900">Attendance or amounts changed after this was worked out. Calculate the payroll again.</div>
        )}
      </div>

      <PayslipDocument orgName={org.name} outletName={outletName(outlets, slip.outlet_id)} employee={e} slip={slip} lines={lines} worked={worked} items={items} />

      <div className="mx-auto mt-5 max-w-3xl print:hidden">
        <button type="button" className="text-sm font-medium text-teal-ink hover:underline" onClick={() => setShowWorking(s => !s)}>
          {showWorking ? 'Hide' : 'Show'} how this was worked out
        </button>
        {showWorking && slip.deduction_limit !== null && (
          <p className="mt-2 text-sm text-muted">
            Wages for the deduction limit: {fmtMoney(slip.statutory_wages)}. Deductions can take up to {fmtMoney(slip.deduction_limit)}; what doesn’t fit is carried to the next month.
          </p>
        )}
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
