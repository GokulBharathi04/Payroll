import { loadMyPayslips } from '../lib/myPayslips';
import { useLoad } from '../lib/hooks';
import { Link } from '../lib/router';
import { fmtMoney, fmtNum } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { EmployeeLink } from '../lib/types';
import { Empty, ErrorNote, Loading, PageHeader } from '../components/ui';

export function NoPayslips() {
  return <Empty title="No payslips yet">They appear here once your payroll is approved.</Empty>;
}

// The signed-in employee's payslips, newest first.
export default function MyPayslips({ employee }: { employee: EmployeeLink }) {
  const { data, error, loading } = useLoad(() => loadMyPayslips(employee.id), [employee.id]);
  return (
    <>
      <PageHeader title="Payslips" />
      <ErrorNote error={error} />
      {loading && !data && <Loading />}
      {data?.length === 0 && <NoPayslips />}
      {data && data.length > 0 && (
        <ul className="divide-y divide-line overflow-hidden rounded-lg border border-line bg-white">
          {data.map(p => (
            <li key={p.id}>
              <Link to={`/my/payslips/${p.id}`} className="flex items-center justify-between gap-3 px-4 py-3 hover:bg-slate-50">
                <span>
                  <span className="block font-medium">{fmtMonth(p.period_month)}</span>
                  <span className="block text-xs text-muted">{fmtNum(p.paid_days)} of {fmtNum(p.month_days)} days paid</span>
                </span>
                <span className="font-semibold tabular-nums">{fmtMoney(p.net_pay)}</span>
              </Link>
            </li>
          ))}
        </ul>
      )}
    </>
  );
}
