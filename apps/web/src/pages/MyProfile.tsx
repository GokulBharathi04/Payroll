import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useFileUrl } from '../lib/files';
import { useOrg, outletName } from '../lib/org';
import { lastFour } from '../lib/employee';
import { fmtDate } from '../lib/format';
import type { OutletMove } from '../lib/assignments';
import type { Employee, EmployeeLink, JobRole } from '../lib/types';
import { MyAttendancePin } from './AttendancePins';
import { ErrorNote, Loading, PageHeader, Section } from '../components/ui';

// The employee's own details, read only.
export default function MyProfile({ employee }: { employee: EmployeeLink }) {
  const { outlets } = useOrg();
  const { data, error, loading } = useLoad(async () => {
    const [e, moves] = await Promise.all([
      run<Employee & { job_roles: Pick<JobRole, 'description' | 'responsibilities'> | null }>(
        sb.from('employees').select('*, job_roles(description, responsibilities)').eq('id', employee.id).single()),
      run<OutletMove[]>(sb.rpc('my_outlet_moves')),
    ]);
    return { e, moves };
  }, [employee.id]);
  const e = data?.e;
  const photo = useFileUrl(e?.photo_path);

  if (loading && !e) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data || !e) return null;
  const duties = e.job_roles?.responsibilities?.split('\n').map(s => s.trim()).filter(Boolean) ?? [];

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
      {data.moves.length > 0 && (
        <Section title="Other outlets" className="mt-4">
          <ul className="flex flex-col gap-1 text-sm">
            {data.moves.map((m, i) => (
              <li key={i}>{m.kind === 'home' ? `You move to ${outletName(outlets, m.outlet_id)} on ${fmtDate(m.effective_from)}`
                : `You work at ${outletName(outlets, m.outlet_id)} from ${fmtDate(m.effective_from)} to ${fmtDate(m.effective_to)}`}</li>
            ))}
          </ul>
        </Section>
      )}
      {(e.job_roles?.description || duties.length > 0) && (
        <Section title="Your job" className="mt-4">
          {e.job_roles?.description && <p className="text-sm whitespace-pre-line">{e.job_roles.description}</p>}
          {duties.length > 0 && <ul className="mt-2 list-disc pl-5 text-sm">{duties.map((d, i) => <li key={i}>{d}</li>)}</ul>}
        </Section>
      )}
      <MyAttendancePin employeeId={employee.id} />
      <p className="mt-4 text-sm text-muted">To change any of these, ask your payroll team.</p>
    </>
  );
}
