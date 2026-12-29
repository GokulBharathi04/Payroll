import { loadMySalaries, type MonthSalary } from '../lib/mySalary';
import { useLoad } from '../lib/hooks';
import { fmtMoney } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { EmployeeLink } from '../lib/types';
import { Empty, ErrorNote, Loading, PageHeader } from '../components/ui';

export function NoSalary() {
  return <Empty title="No salary yet">It appears here once your payroll is approved.</Empty>;
}

export function SalaryAmounts({ month: m }: { month: MonthSalary }) {
  return (
    <dl className="mt-2 grid grid-cols-2 gap-3">
      <div><dt className="text-xs text-muted">Salary</dt><dd className="text-xl font-semibold tabular-nums">{fmtMoney(m.salary)}</dd></div>
      <div><dt className="text-xs text-muted">Chit</dt><dd className="text-xl font-semibold tabular-nums">{fmtMoney(m.chit)}</dd></div>
    </dl>
  );
}

// The signed-in employee's salary and chit amount for each month, newest first.
export default function MySalary({ employee }: { employee: EmployeeLink }) {
  const { data, error, loading } = useLoad(() => loadMySalaries(employee.id), [employee.id]);
  return (
    <>
      <PageHeader title="Salary" subtitle="Salary is what you’re paid, after the chit amount and other deductions" />
      <ErrorNote error={error} />
      {loading && !data && <Loading />}
      {data?.length === 0 && <NoSalary />}
      {data && data.length > 0 && (
        <ul className="divide-y divide-line overflow-hidden rounded-lg border border-line bg-white">
          {data.map(m => <li key={m.period_month} className="px-4 py-3"><span className="font-medium">{fmtMonth(m.period_month)}</span><SalaryAmounts month={m} /></li>)}
        </ul>
      )}
    </>
  );
}
