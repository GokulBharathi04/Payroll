import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useFileUrl } from '../lib/files';
import { useOrg, outletName } from '../lib/org';
import { lastFour } from '../lib/employee';
import { fmtDate } from '../lib/format';
import type { Employee, EmployeeLink } from '../lib/types';
import { ErrorNote, Loading, PageHeader } from '../components/ui';

// The employee's own details, read only.
export default function MyProfile({ employee }: { employee: EmployeeLink }) {
  const { outlets } = useOrg();
  const { data: e, error, loading } = useLoad(
    () => run<Employee>(sb.from('employees').select('*').eq('id', employee.id).single()), [employee.id]);
  const photo = useFileUrl(e?.photo_path);

  if (loading && !e) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!e) return null;

  const rows: [string, string][] = [
    ['Name', e.full_name],
    ['Employee no', e.employee_no],
    ['Outlet', outletName(outlets, e.outlet_id)],
    ['Designation', e.designation || '—'],
    ['Department', e.department || '—'],
    ['Date of joining', fmtDate(e.date_of_joining)],
    ['Phone', e.phone || '—'],
    ['Bank account', lastFour(e.bank_account)],
    ['IFSC', e.ifsc || '—'],
    ['PAN', lastFour(e.pan)],
    ['UAN (PF)', e.uan || '—'],
    ['ESI number', e.esi_no || '—'],
  ];
  return (
    <>
      <PageHeader title="Profile" />
      <div className="rounded-lg border border-line bg-white p-4">
        {photo && <img src={photo} alt={e.full_name} className="mb-4 h-20 w-20 rounded-full object-cover ring-1 ring-line" />}
        <dl className="grid gap-x-6 gap-y-3 text-sm sm:grid-cols-2">
          {rows.map(([label, value]) => (
            <div key={label}>
              <dt className="text-xs text-muted">{label}</dt>
              <dd className="font-medium break-words">{value}</dd>
            </div>
          ))}
        </dl>
      </div>
      <p className="mt-4 text-sm text-muted">To change any of these, ask your payroll team.</p>
    </>
  );
}
