import { outletName, useOrg } from '../lib/org';
import { ROLE_LABELS } from '../lib/access';

// Landing page for people without payroll access: supervisors, front desk, outlet devices and employees.
export default function Home() {
  const { org, roles, employee, outlets, userEmail } = useOrg();
  return (
    <div className="space-y-3">
      <h1 className="text-xl font-semibold">Welcome, {employee?.full_name ?? userEmail}</h1>
      {roles.length > 0 && (
        <p>Your access in {org.name}: {roles.map(r => ROLE_LABELS[r]).join(', ')}.</p>
      )}
      {roles.includes('supervisor') && <p className="text-muted">Attendance and overtime tools for your outlets will appear here.</p>}
      {roles.includes('front_desk') && <p className="text-muted">Chit and parcel bill tools will appear here.</p>}
      {employee && (
        <>
          <p>Employee number {employee.employee_no} · {outletName(outlets, employee.outlet_id)}</p>
          <p className="text-muted">Your attendance, payslips and chits will appear here.</p>
        </>
      )}
    </div>
  );
}
