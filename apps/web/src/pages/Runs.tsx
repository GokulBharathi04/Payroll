import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtMoney, toNum } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { Payslip, PayrollRun } from '../lib/types';
import { navigate } from '../lib/router';
import { Button, DataTable, ErrorNote, Field, Loading, Modal, PageHeader, Select, StatusBadge } from '../components/ui';

type RunRow = PayrollRun & { payslips: Pick<Payslip, 'gross' | 'net_pay'>[] };

const lastMonth = () => {
  const d = new Date();
  d.setDate(1);
  d.setMonth(d.getMonth() - 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
};

export default function Runs() {
  const { org, outlets } = useOrg();
  const [open, setOpen] = useState(false);
  const { data, error, loading } = useLoad(() =>
    run<RunRow[]>(sb.from('payroll_runs').select('*, payslips(gross, net_pay)').eq('organisation_id', org.id)
      .order('period_month', { ascending: false }).order('run_no', { ascending: false })), [org.id]);

  return (
    <>
      <PageHeader title="Payroll runs" subtitle="One run per month, for all outlets or one outlet"
        actions={<Button onClick={() => setOpen(true)}>New payroll</Button>} />
      <ErrorNote error={error} />
      {loading && !data ? <Loading /> : (
        <DataTable rows={data ?? []} rowKey={r => r.id} onRowClick={r => navigate(`/payroll/${r.id}`)}
          empty="No payrolls yet. Start one for last month."
          columns={[
            { label: 'Month', render: r => <span className="font-medium">{fmtMonth(r.period_month)}</span> },
            { label: 'Run', render: r => <span className="text-muted">{r.run_no}</span> },
            { label: 'Outlet', render: r => outletName(outlets, r.outlet_id) },
            { label: 'Staff', num: true, render: r => r.payslips.length },
            { label: 'Gross', num: true, render: r => fmtMoney(r.payslips.reduce((s, p) => s + toNum(p.gross), 0)) },
            { label: 'Net pay', num: true, render: r => <span className="font-medium">{fmtMoney(r.payslips.reduce((s, p) => s + toNum(p.net_pay), 0))}</span> },
            { label: 'Status', render: r => <StatusBadge status={r.status} /> },
          ]} />
      )}
      <NewRunModal open={open} onClose={() => setOpen(false)} />
    </>
  );
}

function NewRunModal({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { org, outlets } = useOrg();
  const [month, setMonth] = useState(lastMonth());
  const [outlet, setOutlet] = useState('');
  const { busy, error, act } = useAction();

  const create = () => act(async () => {
    const id = await run<string>(sb.rpc('create_payroll_run', {
      p_organisation_id: org.id, p_outlet_id: outlet || null, p_period_month: `${month}-01`,
    }));
    navigate(`/payroll/${id}`);
  });

  return (
    <Modal open={open} title="New payroll" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={create}>Create and calculate</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">
        Everyone with a contract for the month gets a payslip. Days before joining or after leaving are counted as unpaid.
        You can enter leave, overtime and other amounts next.
      </p>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="Month"><input className="input" type="month" value={month} onChange={e => setMonth(e.target.value)} /></Field>
        <Field label="Outlet">
          <Select value={outlet} onChange={setOutlet} placeholder="All outlets"
            options={outlets.filter(o => o.is_active).map(o => ({ value: o.id, label: o.name }))} />
        </Field>
      </div>
    </Modal>
  );
}
