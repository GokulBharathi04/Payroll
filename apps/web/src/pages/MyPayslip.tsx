import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { Link } from '../lib/router';
import { fmtMonth } from '../lib/payroll';
import type { Employee, EmployeeLink, Payslip, PayslipLine, WorkedDay } from '../lib/types';
import { Button, ErrorNote, Loading, PageHeader } from '../components/ui';
import { PayslipDocument } from '../components/PayslipDocument';
import type { LineItem } from '../lib/deductions';
import { isNativeApp } from '../lib/platform';

type Slip = Pick<Payslip, 'id' | 'outlet_id' | 'period_month' | 'month_days' | 'paid_days' | 'gross' | 'total_deductions' | 'net_pay'>;
type Data = { slip: Slip; person: Employee; lines: PayslipLine[]; worked: WorkedDay[]; items: LineItem[] } | { slip: null };

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

// One of the employee's own payslips. Someone else's, or one from a payroll that isn't approved, isn't found.
export default function MyPayslip({ id, employee }: { id: string; employee: EmployeeLink }) {
  const { org, outlets } = useOrg();
  const { data, error, loading } = useLoad<Data>(async () => {
    if (!UUID.test(id)) return { slip: null };
    const slip = await run<Slip | null>(sb.from('payslips')
      .select('id, outlet_id, period_month, month_days, paid_days, gross, total_deductions, net_pay')
      .eq('id', id).eq('employee_id', employee.id).maybeSingle());
    if (!slip) return { slip: null };
    const [person, lines, worked, items] = await Promise.all([
      run<Employee>(sb.from('employees').select('*').eq('id', employee.id).single()),
      run<PayslipLine[]>(sb.from('payslip_lines').select('*').eq('payslip_id', id).order('sequence')),
      run<WorkedDay[]>(sb.from('payslip_worked_days').select('*').eq('payslip_id', id)),
      run<LineItem[]>(sb.from('payslip_line_items').select('*').eq('payslip_id', id)),
    ]);
    return { slip, person, lines, worked, items };
  }, [id, employee.id]);

  if (loading) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;
  if (!data.slip) {
    return <p className="text-muted">This payslip isn’t available. <Link to="/my/payslips" className="text-teal-ink underline">Go to payslips</Link>.</p>;
  }

  const { slip, person, lines, worked, items } = data;
  return (
    <>
      <div className="print:hidden">
        <PageHeader back={{ to: '/my/payslips', label: 'Payslips' }} title={`Payslip for ${fmtMonth(slip.period_month)}`}
          actions={!isNativeApp() && <Button variant="secondary" onClick={() => window.print()}>Print or save as PDF</Button>} />
      </div>
      <PayslipDocument orgName={org.name} outletName={outletName(outlets, slip.outlet_id)}
        employee={person} slip={slip} lines={lines} worked={worked} items={items} />
    </>
  );
}
