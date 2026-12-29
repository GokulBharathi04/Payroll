import { outletName, useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';
import { loadMySalaries } from '../lib/mySalary';
import { useLoad } from '../lib/hooks';
import { Link } from '../lib/router';
import { fmtMonth } from '../lib/payroll';
import { canSeeAttendance } from '../lib/attendance';
import MarkAttendance from './MarkAttendance';
import WaitingNote from '../components/Waiting';
import Reminders from '../components/Reminders';
import { ErrorNote, Loading } from '../components/ui';
import { NoSalary, SalaryAmounts } from './MySalary';

// Landing page for people without payroll access: managers, supervisors, front desk, outlet devices and employees.
export default function Home() {
  const { org, roles, employee, outlets, userEmail } = useOrg();
  return (
    <div className="space-y-3">
      <h1 className="text-xl font-semibold">Welcome, {employee?.full_name ?? userEmail}</h1>
      <WaitingNote />
      {employee && <MarkAttendance employee={employee} />}
      {(employee || roles.includes('supervisor')) && <Reminders employee={!!employee} supervisor={roles.includes('supervisor')} />}
      {employee && <LatestSalary employeeId={employee.id} />}
      {roles.length > 0 && (
        <p>Your access in {org.name}: {roles.map(r => ROLE_LABELS[r]).join(', ')}.</p>
      )}
      {!employee && roles.includes('manager') && (
        <p className="text-sm text-muted">Your own salary, chit amount and attendance show here once the owner links your login to your employee record, in Settings under Team.</p>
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
          <Link to="/my/attendance" className="font-medium text-teal-ink hover:underline">Attendance, overtime and leave</Link></p>
      )}
    </div>
  );
}

function LatestSalary({ employeeId }: { employeeId: string }) {
  const { data, error } = useLoad(() => loadMySalaries(employeeId), [employeeId]);
  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  const [latest] = data;
  if (!latest) return <NoSalary />;
  return (
    <section className="rounded-lg border border-line bg-white p-4">
      <h2 className="font-medium">{fmtMonth(latest.period_month)}</h2>
      <SalaryAmounts month={latest} />
      <Link to="/my/salary" className="mt-2 inline-block text-sm font-medium text-teal-ink hover:underline">All months</Link>
    </section>
  );
}
