import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtMoney, fmtNum, toNum } from '../lib/format';
import { fmtMonth, PF_ESI_NOTE } from '../lib/payroll';
import { withInsurance, type OutletCost } from '../lib/insurance';
import type { Employee, Payslip, PayrollRun } from '../lib/types';
import { Badge, Button, DataTable, ErrorNote, Loading, Notice, PageHeader, Section, Select, Stat, StatusBadge, useToast } from '../components/ui';
import { OwnerCloseNotice } from './ChitClosing';
import WaitingNote from '../components/Waiting';
import Reminders from '../components/Reminders';
import { Link, navigate } from '../lib/router';

type RunWithSlips = PayrollRun & { payslips: Pick<Payslip, 'gross' | 'net_pay' | 'total_deductions'>[] };

export default function Overview() {
  const { org, outlets, reloadOrg, roles, employee } = useOrg();
  const toast = useToast();
  const { busy, error: actError, act } = useAction();

  const { data, error, loading, reload } = useLoad(async () => {
    const [employees, runs, months] = await Promise.all([
      run<Pick<Employee, 'id' | 'outlet_id' | 'is_active'>[]>(sb.from('employees').select('id, outlet_id, is_active').eq('organisation_id', org.id)),
      run<RunWithSlips[]>(sb.from('payroll_runs').select('*, payslips(gross, net_pay, total_deductions)')
        .eq('organisation_id', org.id).order('period_month', { ascending: false }).limit(6)),
      run<{ period_month: string }[]>(sb.from('payroll_runs').select('period_month').eq('organisation_id', org.id).order('period_month', { ascending: false }).limit(500)),
    ]);
    return { employees, runs, months: Array.from(new Set(months.map(m => m.period_month))) };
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
      <WaitingNote />
      <OwnerCloseNotice />
      {(employee || roles.includes('supervisor') || roles.includes('owner')) && <div className="mb-4"><Reminders employee={!!employee} supervisor={roles.includes('supervisor')} owner={roles.includes('owner')} /></div>}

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

      {data.runs.length > 0 && <LabourCost key={data.runs[0].id} months={data.months} />}

      <Notice>{PF_ESI_NOTE}</Notice>
    </>
  );
}

// What each outlet's staff cost in a month, by the outlet each person worked at.
function LabourCost({ months }: { months: string[] }) {
  const { org, outlets } = useOrg();
  const [month, setMonth] = useState(months[0]);
  const { data: loaded, error } = useLoad(async () => {
    const [costs, premiums] = await Promise.all([
      run<OutletCost[]>(sb.rpc('labour_cost_by_outlet', { p_organisation_id: org.id, p_month: month })),
      run<{ outlet_id: string; people: number; cost: number }[]>(sb.rpc('insurance_cost_by_outlet', { p_organisation_id: org.id, p_month: month })),
    ]);
    return { month, rows: withInsurance(costs, premiums) };
  }, [org.id, month]);
  const data = loaded?.month === month ? loaded.rows : null;   // never one month's costs under another
  const cost = (r: { employer_cost: number; insurance: number }) => toNum(r.employer_cost) + r.insurance;
  const rows = [...(data ?? [])].sort((a, b) => cost(b) - cost(a));
  const insured = rows.some(r => r.insurance > 0);
  const total = (k: 'gross' | 'insurance') => rows.reduce((s, r) => s + toNum(r[k]), 0);
  return (
    <Section title="Labour cost by outlet" subtitle="By the days worked at each outlet, or the home outlet for months without attendance"
      actions={<Select className="w-44" value={month} onChange={setMonth} options={months.map(m => ({ value: m, label: fmtMonth(m) }))} />}>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={rows} rowKey={r => r.outlet_id} empty="No payslips for this month"
          columns={[
            { label: 'Outlet', render: r => <span className="font-medium">{outletName(outlets, r.outlet_id)}</span> },
            { label: 'Staff', num: true, render: r => r.payslips },
            { label: 'Gross', num: true, render: r => fmtMoney(r.gross) },
            ...(insured ? [{ label: 'Insurance', num: true, render: (r: (typeof rows)[number]) => fmtMoney(r.insurance) }] : []),
            { label: 'Cost', num: true, render: r => <span className="font-medium">{fmtMoney(cost(r))}</span> },
            { label: 'Status', render: r => r.is_final === null ? <Badge>No payslips</Badge> : r.is_final ? <Badge tone="green">Final</Badge> : <Badge tone="amber">Not approved yet</Badge> },
          ]}
          footer={<tr className="font-semibold"><td>Total</td><td /><td className="num">{fmtMoney(total('gross'))}</td>{insured && <td className="num">{fmtMoney(total('insurance'))}</td>}<td className="num">{fmtMoney(rows.reduce((s, r) => s + cost(r), 0))}</td><td /></tr>} />
      )}
    </Section>
  );
}
