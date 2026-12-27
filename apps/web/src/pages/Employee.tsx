import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtMoney, isoDay, toNum } from '../lib/format';
import { fmtMonth, stateName } from '../lib/payroll';
import type { Contract, Employee, JobRole, Payslip, PayrollRun, Rule, Structure, StructureVersion } from '../lib/types';
import { navigate } from '../lib/router';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Notice, PageHeader, Section, Select, StatusBadge, useToast } from '../components/ui';
import { EmployeeForm } from './EmployeeForm';
import PortalLoginCard from './PortalLoginCard';
import OutletHistory from './OutletHistory';
import DeductionsCard from './DeductionsCard';
import { canRunPayroll } from '../lib/access';
import { idCardLabel, useFileUrl } from '../lib/files';

type Slip = Pick<Payslip, 'id' | 'period_month' | 'paid_days' | 'month_days' | 'gross' | 'net_pay'> & { payroll_runs: Pick<PayrollRun, 'status'> };
type StructureWithRules = Structure & { structure_versions: (StructureVersion & { salary_rules: Rule[] })[] };

export default function EmployeePage({ id }: { id: string }) {
  const { org, outlets, roles } = useOrg();
  const toast = useToast();
  const [editing, setEditing] = useState(false);
  const [contractOpen, setContractOpen] = useState(false);

  const { data, error, loading, reload } = useLoad(async () => {
    const [emp, contracts, slips, structures] = await Promise.all([
      run<Employee & { job_roles: Pick<JobRole, 'default_structure_id'> | null }>(sb.from('employees').select('*, job_roles(default_structure_id)').eq('id', id).single()),
      run<Contract[]>(sb.from('employee_contracts').select('*, contract_components(rule_code, amount)').eq('employee_id', id).order('effective_from', { ascending: false })),
      run<Slip[]>(sb.from('payslips').select('id, period_month, paid_days, month_days, gross, net_pay, payroll_runs(status)').eq('employee_id', id).order('period_month', { ascending: false })),
      run<StructureWithRules[]>(sb.from('salary_structures').select('*, structure_versions(*, salary_rules(*))').eq('organisation_id', org.id).order('name')),
    ]);
    return { emp, contracts, slips, structures };
  }, [id, org.id]);

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;
  const { emp, contracts, slips, structures } = data;
  const current = contracts.find(c => !c.effective_to) ?? null;
  const structureName = (sid: string) => structures.find(s => s.id === sid)?.name ?? '—';
  const ruleName = (sid: string, code: string) => {
    const v = structures.find(s => s.id === sid)?.structure_versions.find(x => x.status === 'active');
    return v?.salary_rules.find(r => r.code === code)?.name ?? code;
  };
  const total = (c: Contract) => c.contract_components.reduce((s, x) => s + toNum(x.amount), 0);

  // 2025 Labour Codes: wages (basic + DA) should be at least half of total pay.
  const wageShare = current && current.pay_basis === 'monthly' && total(current) > 0
    ? current.contract_components.filter(c => c.rule_code === 'BASIC' || c.rule_code === 'DA').reduce((s, x) => s + toNum(x.amount), 0) / total(current)
    : null;

  return (
    <>
      <PageHeader back={{ to: '/employees', label: 'Employees' }}
        title={<span className="flex items-center gap-3"><Avatar path={emp.photo_path} name={emp.full_name} />{emp.full_name} {emp.is_active ? <Badge tone="green">Active</Badge> : <Badge>Left</Badge>}</span>}
        subtitle={`${emp.employee_no} · ${emp.designation ?? 'No designation'} · ${outletName(outlets, emp.outlet_id)}`}
        actions={<><Button variant="secondary" onClick={() => setEditing(true)}>Edit details</Button><Button onClick={() => setContractOpen(true)}>{current ? 'Change pay' : 'Set pay'}</Button></>} />

      <div className="grid gap-5 lg:grid-cols-2">
        <Section title="Pay">
          {!current ? (
            <p className="text-sm text-muted">No pay set yet. Set a salary structure and amounts so this person is included in payroll.</p>
          ) : (
            <>
              <dl className="mb-3 grid grid-cols-2 gap-2 text-sm">
                <div><dt className="text-xs text-muted">Salary structure</dt><dd className="font-medium">{structureName(current.structure_id)}</dd></div>
                <div><dt className="text-xs text-muted">Paid</dt><dd className="font-medium">{current.pay_basis === 'daily' ? 'By the day' : 'By the month'}</dd></div>
                <div><dt className="text-xs text-muted">From</dt><dd className="font-medium">{fmtDate(current.effective_from)}</dd></div>
              </dl>
              <table className="w-full text-sm">
                <tbody>
                  {current.contract_components.map(c => (
                    <tr key={c.rule_code} className="border-b border-line/70">
                      <td className="py-1.5">{ruleName(current.structure_id, c.rule_code)}</td>
                      <td className="py-1.5 text-right tabular-nums">{fmtMoney(c.amount)}</td>
                    </tr>
                  ))}
                  <tr className="font-semibold">
                    <td className="pt-2">Total {current.pay_basis === 'daily' ? 'per day' : 'per month'}</td>
                    <td className="pt-2 text-right tabular-nums">{fmtMoney(total(current))}</td>
                  </tr>
                </tbody>
              </table>
              {wageShare !== null && wageShare < 0.5 && (
                <div className="mt-3"><Notice tone="warn">
                  Basic + DA is {Math.round(wageShare * 100)}% of pay. The 2025 Labour Codes expect wages to be at least 50% of total pay.
                </Notice></div>
              )}
            </>
          )}
        </Section>

        <Section title="Details">
          <dl className="grid grid-cols-2 gap-x-4 gap-y-2 text-sm">
            <Item label="Department" value={emp.department} />
            <Item label="State of work" value={stateName(emp.state_code)} />
            <Item label="Joined" value={fmtDate(emp.date_of_joining)} />
            <Item label="Left" value={emp.date_of_leaving ? fmtDate(emp.date_of_leaving) : null} />
            <Item label="Phone" value={emp.phone} />
            <Item label="PAN" value={emp.pan} />
            <Item label="Bank account" value={emp.bank_account} />
            <Item label="IFSC" value={emp.ifsc} />
            <Item label="UAN (PF)" value={emp.uan} />
            <Item label="ESI number" value={emp.esi_no} />
            <div><dt className="text-xs text-muted">ID card</dt><dd className="font-medium"><IdCardLink emp={emp} /></dd></div>
          </dl>
        </Section>

        <DeductionsCard employeeId={emp.id} />
        {canRunPayroll(roles) && <PortalLoginCard employee={emp} onChanged={() => void reload()} />}
      </div>

      <OutletHistory employee={emp} onChanged={reload} />

      <Section title="Pay history" subtitle="A pay change starts a new contract; the old one ends the day before">
        <DataTable rows={contracts} rowKey={c => c.id} empty="No contracts yet"
          columns={[
            { label: 'From', render: c => fmtDate(c.effective_from) },
            { label: 'To', render: c => c.effective_to ? fmtDate(c.effective_to) : <Badge tone="green">Current</Badge> },
            { label: 'Structure', render: c => structureName(c.structure_id) },
            { label: 'Paid', render: c => c.pay_basis === 'daily' ? 'By the day' : 'By the month' },
            { label: 'Total', num: true, render: c => fmtMoney(total(c)) },
          ]} />
      </Section>

      <Section title="Payslips">
        <DataTable rows={slips} rowKey={s => s.id} onRowClick={s => navigate(`/payslips/${s.id}`)} empty="No payslips yet"
          columns={[
            { label: 'Month', render: s => <span className="font-medium">{fmtMonth(s.period_month)}</span> },
            { label: 'Paid days', num: true, render: s => `${toNum(s.paid_days)} / ${s.month_days}` },
            { label: 'Gross', num: true, render: s => fmtMoney(s.gross) },
            { label: 'Net pay', num: true, render: s => <span className="font-medium">{fmtMoney(s.net_pay)}</span> },
            { label: 'Status', render: s => <StatusBadge status={s.payroll_runs.status} /> },
          ]} />
      </Section>

      <EmployeeForm open={editing} employee={emp} onClose={() => setEditing(false)}
        onSaved={async () => { setEditing(false); await reload(); toast('Details saved'); }} />
      <ContractModal open={contractOpen} onClose={() => setContractOpen(false)} employee={emp} current={current} usual={emp.job_roles?.default_structure_id ?? null}
        structures={structures} onSaved={async () => { setContractOpen(false); await reload(); toast('Pay saved'); }} />
    </>
  );
}

function Item({ label, value }: { label: string; value: string | null }) {
  return <div><dt className="text-xs text-muted">{label}</dt><dd className="font-medium">{value || '—'}</dd></div>;
}

function ContractModal({ open, onClose, employee, current, usual, structures, onSaved }: {
  open: boolean; onClose: () => void; employee: Employee; current: Contract | null; usual: string | null; structures: StructureWithRules[]; onSaved: () => Promise<void>;
}) {
  const [structureId, setStructureId] = useState('');
  const [from, setFrom] = useState('');
  const [basis, setBasis] = useState<'monthly' | 'daily'>('monthly');
  const [amounts, setAmounts] = useState<Record<string, string>>({});
  const { busy, error, act } = useAction();

  useEffect(() => {
    if (!open) return;
    setStructureId(current?.structure_id ?? structures.find(s => s.is_active && s.id === usual)?.id ?? structures.find(s => s.is_active)?.id ?? '');
    setFrom(current ? isoDay() : employee.date_of_joining);
    setBasis(current?.pay_basis ?? 'monthly');
    const a: Record<string, string> = {};
    for (const c of current?.contract_components ?? []) a[c.rule_code] = String(c.amount);
    setAmounts(a);
  }, [open, current, usual, structures, employee.date_of_joining]);

  const structure = structures.find(s => s.id === structureId);
  const active = structure?.structure_versions.find(v => v.status === 'active');
  const contractRules = (active?.salary_rules ?? []).filter(r => r.amount_type === 'contract').sort((a, b) => a.sequence - b.sequence);

  const save = () => act(async () => {
    if (!structureId) throw new Error('Choose a salary structure');
    if (!active) throw new Error('This salary structure has no active version yet. Activate it first.');
    const comps: Record<string, number> = {};
    for (const r of contractRules) {
      const n = Number(amounts[r.code] || 0);
      if (!Number.isFinite(n) || n < 0) throw new Error(`${r.name}: enter an amount`);
      comps[r.code] = n;
    }
    if (Object.values(comps).every(n => n === 0)) throw new Error('Enter at least one amount');
    await run(sb.rpc('save_contract', {
      p_employee_id: employee.id, p_structure_id: structureId, p_effective_from: from, p_pay_basis: basis, p_components: comps,
    }));
    await onSaved();
  });

  return (
    <Modal open={open} title={current ? 'Change pay' : 'Set pay'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save pay</Button></>}>
      <ErrorNote error={error} />
      {current && <p className="mb-3 text-sm text-muted">The new pay starts on the date below. The current pay ends the day before. Payrolls already worked out keep the old pay.</p>}
      <FormGrid cols={2}>
        <Field label="Salary structure">
          <Select value={structureId} onChange={setStructureId} placeholder="Choose"
            options={structures.filter(s => s.is_active).map(s => ({ value: s.id, label: s.name }))} />
        </Field>
        <Field label="Starts on"><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
        <Field label="Paid">
          <Select value={basis} onChange={v => setBasis(v as 'monthly' | 'daily')}
            options={[{ value: 'monthly', label: 'By the month' }, { value: 'daily', label: 'By the day (casual staff)' }]} />
        </Field>
      </FormGrid>
      {structure && !active && <div className="mt-3"><Notice tone="warn">This structure has no active version yet.</Notice></div>}
      {contractRules.length > 0 && (
        <>
          <h3 className="mt-4 mb-2 text-xs font-semibold text-muted">Amounts {basis === 'daily' ? 'per day' : 'per month'} (₹)</h3>
          <FormGrid cols={2}>
            {contractRules.map(r => (
              <Field key={r.code} label={r.name}>
                <input className="input" type="number" min={0} step="1" inputMode="numeric" value={amounts[r.code] ?? ''} placeholder="0"
                  onChange={e => setAmounts(a => ({ ...a, [r.code]: e.target.value }))} />
              </Field>
            ))}
          </FormGrid>
        </>
      )}
    </Modal>
  );
}

function Avatar({ path, name }: { path: string | null; name: string }) {
  const url = useFileUrl(path);
  if (!path) {
    return <span className="flex h-12 w-12 items-center justify-center rounded-full bg-slate-200 text-base font-semibold text-muted">{name.trim().charAt(0).toUpperCase()}</span>;
  }
  return url ? <a href={url} target="_blank" rel="noreferrer" title="Open photo"><img src={url} alt={name} className="h-12 w-12 rounded-full object-cover ring-1 ring-line" /></a>
    : <span className="h-12 w-12 rounded-full bg-slate-100" />;
}

function IdCardLink({ emp }: { emp: Employee }) {
  const url = useFileUrl(emp.id_card_path);
  const label = idCardLabel(emp.id_card_type);
  if (!emp.id_card_path) return <span className="text-muted">{emp.id_card_type ? `${label}, not uploaded` : '—'}</span>;
  return url ? <a href={url} target="_blank" rel="noreferrer" className="text-teal-ink underline">View {label}</a> : <span>{label}</span>;
}
