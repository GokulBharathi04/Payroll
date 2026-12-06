import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtMoney, fmtNum, toNum } from '../lib/format';
import { fmtMonth, PF_ESI_NOTE } from '../lib/payroll';
import type { Employee, Payslip, PayrollRun } from '../lib/types';
import { Button, ErrorNote, Loading, Notice, PageHeader, Section, Stat, StatusBadge, useToast } from '../components/ui';
import { Link, navigate } from '../lib/router';

type RunWithSlips = PayrollRun & { payslips: Pick<Payslip, 'gross' | 'net_pay' | 'total_deductions'>[] };

export default function Overview() {
  const { org, outlets, reloadOrg } = useOrg();
  const toast = useToast();
  const { busy, error: actError, act } = useAction();

  const { data, error, loading, reload } = useLoad(async () => {
    const [employees, runs] = await Promise.all([
      run<Pick<Employee, 'id' | 'outlet_id' | 'is_active'>[]>(sb.from('employees').select('id, outlet_id, is_active').eq('organisation_id', org.id)),
      run<RunWithSlips[]>(sb.from('payroll_runs').select('*, payslips(gross, net_pay, total_deductions)')
        .eq('organisation_id', org.id).order('period_month', { ascending: false }).limit(6)),
    ]);
    return { employees, runs };
  }, [org.id]);

  const loadSample = () => act(async () => {
    await run(sb.rpc('load_sample_data', { p_organisation_id: org.id }));
    await reloadOrg();
    await reload();
    toast('Sample data loaded');
  });

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;

  const active = data.employees.filter(e => e.is_active);
  const latest = data.runs[0];
  const sum = (r: RunWithSlips, k: 'gross' | 'net_pay' | 'total_deductions') => r.payslips.reduce((s, p) => s + toNum(p[k]), 0);

  return (
    <>
      <PageHeader title="Overview" subtitle={org.name} />
      <ErrorNote error={actError} />

      {data.employees.length === 0 && (
        <Section title="Get started">
          <p className="mb-3 text-sm text-muted">
            Add your outlets in Settings, set up a salary structure, then add employees with their pay. Or load sample data
            (two outlets, ten staff and two months of payroll) to see how it works.
          </p>
          <div className="flex flex-wrap gap-2">
            <Button busy={busy} onClick={loadSample}>Load sample data</Button>
            <Button variant="secondary" onClick={() => navigate('/settings')}>Add outlets</Button>
            <Button variant="secondary" onClick={() => navigate('/structures')}>Set up salary structures</Button>
          </div>
        </Section>
      )}

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label="Active employees" value={fmtNum(active.length)} hint={`${outlets.filter(o => o.is_active).length} outlets`} to="/employees" />
        <Stat label="Latest payroll" value={latest ? fmtMonth(latest.period_month) : '—'}
          hint={latest ? <StatusBadge status={latest.status} /> : 'None yet'} to={latest ? `/payroll/${latest.id}` : '/payroll'} />
        <Stat label="Gross pay" value={latest ? fmtMoney(sum(latest, 'gross')) : '—'} hint={latest ? fmtMonth(latest.period_month) : undefined} />
        <Stat label="Net pay" value={latest ? fmtMoney(sum(latest, 'net_pay')) : '—'} hint={latest ? `${latest.payslips.length} payslips` : undefined} />
      </div>

      {data.runs.length > 0 && (
        <Section title="Recent payrolls" actions={<Link to="/payroll" className="text-sm text-teal-ink hover:underline">All payrolls</Link>}>
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th>Month</th><th>Outlet</th><th className="num">Staff</th><th className="num">Gross</th><th className="num">Deductions</th><th className="num">Net pay</th><th>Status</th></tr></thead>
              <tbody>
                {data.runs.map(r => (
                  <tr key={r.id} className="clickable" onClick={() => navigate(`/payroll/${r.id}`)}>
                    <td className="font-medium">{fmtMonth(r.period_month)}</td>
                    <td>{outletName(outlets, r.outlet_id)}</td>
                    <td className="num">{r.payslips.length}</td>
                    <td className="num">{fmtMoney(sum(r, 'gross'))}</td>
                    <td className="num">{fmtMoney(sum(r, 'total_deductions'))}</td>
                    <td className="num font-medium">{fmtMoney(sum(r, 'net_pay'))}</td>
                    <td><StatusBadge status={r.status} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Section>
      )}

      <Notice>{PF_ESI_NOTE}</Notice>
    </>
  );
}
