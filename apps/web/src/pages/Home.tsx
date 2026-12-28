import { outletName, useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';
import { latestPayslip } from '../lib/employee';
import { loadMyPayslips } from '../lib/myPayslips';
import { useLoad } from '../lib/hooks';
import { Link } from '../lib/router';
import { fmtMoney } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { canSeeAttendance } from '../lib/attendance';
import MarkAttendance from './MarkAttendance';
import WaitingNote from '../components/Waiting';
import Reminders from '../components/Reminders';
import { ErrorNote, Loading } from '../components/ui';
import { NoPayslips } from './MyPayslips';

// Landing page for people without payroll access: managers, supervisors, front desk, outlet devices and employees.
export default function Home() {
  const { org, roles, employee, outlets, userEmail } = useOrg();
  return (
    <div className="space-y-3">
      <h1 className="text-xl font-semibold">Welcome, {employee?.full_name ?? userEmail}</h1>
      <WaitingNote />
      {employee && <MarkAttendance employee={employee} />}
      {(employee || roles.includes('supervisor')) && <Reminders employee={!!employee} supervisor={roles.includes('supervisor')} />}
      {employee && <LatestPayslip employeeId={employee.id} />}
      {roles.length > 0 && (
        <p>Your access in {org.name}: {roles.map(r => ROLE_LABELS[r]).join(', ')}.</p>
      )}
      {(canSeeAttendance(roles) || roles.includes('front_desk')) && (
        <p className="flex flex-wrap gap-x-4 gap-y-1">
          {canSeeAttendance(roles) && <Link to="/attendance" className="font-medium text-teal-ink hover:underline">Attendance</Link>}
          {roles.includes('manager') && <Link to="/staff" className="font-medium text-teal-ink hover:underline">Staff at your outlets</Link>}
          {roles.includes('front_desk') && <Link to="/chits" className="font-medium text-teal-ink hover:underline">Chits</Link>}
          {roles.includes('front_desk') && <Link to="/parcel-bills" className="font-medium text-teal-ink hover:underline">Parcel bills</Link>}
        </p>
      )}
      {employee && (
        <p>Employee number {employee.employee_no} · {outletName(outlets, employee.outlet_id)}.{' '}
          <Link to="/my/attendance" className="font-medium text-teal-ink hover:underline">Attendance and leave</Link></p>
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
