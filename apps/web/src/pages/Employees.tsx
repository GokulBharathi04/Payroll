import { useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtMoney, toNum } from '../lib/format';
import type { Contract, Employee, Structure } from '../lib/types';
import { navigate } from '../lib/router';
import { Badge, Button, Checkbox, DataTable, ErrorNote, Field, Loading, PageHeader, Select, Toolbar } from '../components/ui';
import { EmployeeForm } from './EmployeeForm';

type Row = Employee & { employee_contracts: Contract[] };

export default function Employees() {
  const { org, outlets } = useOrg();
  const [q, setQ] = useState('');
  const [outlet, setOutlet] = useState('');
  const [showInactive, setShowInactive] = useState(false);
  const [adding, setAdding] = useState(false);

  const { data, error, loading } = useLoad(async () => {
    const [emps, structures] = await Promise.all([
      run<Row[]>(sb.from('employees').select('*, employee_contracts(*, contract_components(rule_code, amount))')
        .eq('organisation_id', org.id).order('employee_no')),
      run<Structure[]>(sb.from('salary_structures').select('*').eq('organisation_id', org.id)),
    ]);
    return { emps, structures };
  }, [org.id]);

  const rows = useMemo(() => {
    const s = q.trim().toLowerCase();
    return (data?.emps ?? []).filter(e =>
      (showInactive || e.is_active) && (!outlet || e.outlet_id === outlet) &&
      (!s || [e.full_name, e.employee_no, e.designation, e.department].some(v => v?.toLowerCase().includes(s))));
  }, [data, q, outlet, showInactive]);

  const current = (e: Row) => e.employee_contracts.find(c => !c.effective_to) ?? null;

  return (
    <>
      <PageHeader title="Employees" subtitle="Staff, their outlet and their pay"
        actions={<Button onClick={() => setAdding(true)} disabled={outlets.length === 0}>Add employee</Button>} />
      {outlets.length === 0 && <p className="mb-3 text-sm text-amber-800">Add an outlet in Settings first.</p>}
      <ErrorNote error={error} />
      <Toolbar>
        <Field label="Search" className="w-56"><input className="input" value={q} onChange={e => setQ(e.target.value)} placeholder="Name, number, role" /></Field>
        <Field label="Outlet" className="w-48">
          <Select value={outlet} onChange={setOutlet} placeholder="All outlets" options={outlets.map(o => ({ value: o.id, label: o.name }))} />
        </Field>
        <div className="pb-2"><Checkbox label="Show people who have left" checked={showInactive} onChange={setShowInactive} /></div>
      </Toolbar>
      {loading && !data ? <Loading /> : (
        <DataTable rows={rows} rowKey={e => e.id} onRowClick={e => navigate(`/employees/${e.id}`)}
          empty="No employees match"
          columns={[
            { label: 'No', render: e => <span className="text-muted">{e.employee_no}</span> },
            { label: 'Name', render: e => <span className="font-medium">{e.full_name}</span> },
            { label: 'Designation', render: e => e.designation ?? '—' },
            { label: 'Outlet', render: e => outletName(outlets, e.outlet_id) },
            { label: 'Joined', render: e => fmtDate(e.date_of_joining) },
            { label: 'Salary structure', render: e => {
              const c = current(e);
              return c ? (data?.structures.find(s => s.id === c.structure_id)?.name ?? '—') : <Badge tone="amber">No pay set</Badge>;
            } },
            { label: 'Pay', num: true, render: e => {
              const c = current(e);
              if (!c) return '—';
              const t = c.contract_components.reduce((s, x) => s + toNum(x.amount), 0);
              return c.pay_basis === 'daily' ? `${fmtMoney(t)} / day` : `${fmtMoney(t)} / month`;
            } },
            { label: 'Status', render: e => e.is_active ? <Badge tone="green">Active</Badge> : <Badge>Left</Badge> },
          ]} />
      )}
      <EmployeeForm open={adding} onClose={() => setAdding(false)} onSaved={id => navigate(`/employees/${id}`)} />
    </>
  );
}
