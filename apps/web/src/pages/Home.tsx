import { outletName, useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';
import { latestPayslip } from '../lib/employee';
import { loadMyPayslips } from '../lib/myPayslips';
import { useLoad } from '../lib/hooks';
import { Link } from '../lib/router';
import { fmtMoney } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { ErrorNote, Loading } from '../components/ui';
import { NoPayslips } from './MyPayslips';

// Landing page for people without payroll access: supervisors, front desk, outlet devices and employees.
export default function Home() {
  const { org, roles, employee, outlets, userEmail } = useOrg();
  return (
    <div className="space-y-3">
      <h1 className="text-xl font-semibold">Welcome, {employee?.full_name ?? userEmail}</h1>
      {employee && <LatestPayslip employeeId={employee.id} />}
      {roles.length > 0 && (
        <p>Your access in {org.name}: {roles.map(r => ROLE_LABELS[r]).join(', ')}.</p>
      )}
      {roles.includes('supervisor') && <p className="text-muted">Attendance and overtime tools for your outlets will appear here.</p>}
      {roles.includes('front_desk') && <p className="text-muted">Chit and parcel bill tools will appear here.</p>}
      {employee && (
        <>
          <p>Employee number {employee.employee_no} · {outletName(outlets, employee.outlet_id)}</p>
          <p className="text-muted">Your attendance and chits will appear here.</p>
        </>
      )}
    </div>
  );
}

function LatestPayslip({ employeeId }: { employeeId: string }) {
  const { data, error } = useLoad(() => loadMyPayslips(employeeId), [employeeId]);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  const latest = latestPayslip(data);
  if (!latest) return <NoPayslips />;
  return (
    <section className="rounded-lg border border-line bg-white p-4">
      <h2 className="text-xs font-medium text-muted">Latest payslip</h2>
      <p className="mt-1 font-medium">{fmtMonth(latest.period_month)}</p>
      <p className="text-2xl font-semibold tabular-nums">{fmtMoney(latest.net_pay)}</p>
      <Link to={`/my/payslips/${latest.id}`} className="mt-2 inline-block text-sm font-medium text-teal-ink hover:underline">View payslip</Link>
    </section>
  );
}
