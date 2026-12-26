import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, isoDay } from '../lib/format';
import { Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, PageHeader, Select, useToast } from '../components/ui';

type StaffRow = {
  employee_id: string; employee_no: string; full_name: string; designation: string | null; department: string | null;
  phone: string | null; outlet_id: string; date_of_joining: string;
};

// A manager's page: who works at their outlets, and adding someone new. No pay anywhere.
export default function Staff() {
  const { org, outlets, userId } = useOrg();
  const toast = useToast();
  const [adding, setAdding] = useState(false);
  const { data, error, reload } = useLoad(async () => {
    const [staff, mine] = await Promise.all([
      run<StaffRow[]>(sb.rpc('outlet_staff', { p_organisation_id: org.id })),
      run<{ outlet_id: string }[]>(sb.from('member_outlets').select('outlet_id').eq('organisation_id', org.id).eq('user_id', userId)),
    ]);
    return { staff, mine: mine.map(m => m.outlet_id) };
  }, [org.id, userId]);
  const open = outlets.filter(o => o.is_active && data?.mine.includes(o.id));
  return (
    <>
      <PageHeader title="Staff" subtitle="Who works at your outlets"
        actions={<Button onClick={() => setAdding(true)} disabled={open.length === 0}>Add employee</Button>} />
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.staff} rowKey={s => s.employee_id} empty="No staff at your outlets yet"
          columns={[
            { label: 'No', render: s => <span className="text-muted">{s.employee_no}</span> },
            { label: 'Name', render: s => <span className="font-medium">{s.full_name}</span> },
            { label: 'Designation', render: s => s.designation ?? '—' },
            { label: 'Department', render: s => s.department ?? '—' },
            { label: 'Outlet', render: s => outletName(outlets, s.outlet_id) },
            { label: 'Phone', render: s => s.phone ?? '—' },
            { label: 'Joined', render: s => fmtDate(s.date_of_joining) },
          ]} />
      )}
      {adding && <AddModal outlets={open.map(o => ({ value: o.id, label: o.name }))} onClose={() => setAdding(false)}
        onSaved={async no => { setAdding(false); await reload(); toast(`${no} added. Payroll sets their pay next.`); }} />}
    </>
  );
}

function AddModal({ outlets, onClose, onSaved }: { outlets: { value: string; label: string }[]; onClose: () => void; onSaved: (no: string) => Promise<void> }) {
  const [f, setF] = useState({ name: '', outlet: outlets[0]?.value ?? '', designation: '', department: '', joined: isoDay(), phone: '' });
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = () => act(async () => {
    if (!f.name.trim()) throw new Error('Enter the employee’s name');
    if (!f.joined) throw new Error('Give the date of joining');
    await onSaved(await run<string>(sb.rpc('add_employee', {
      p_outlet_id: f.outlet, p_full_name: f.name, p_designation: f.designation, p_department: f.department, p_date_of_joining: f.joined, p_phone: f.phone,
    })));
  });
  return (
    <Modal open title="Add employee" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Add employee</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Full name"><input className="input" value={f.name} onChange={e => set('name')(e.target.value)} autoFocus /></Field>
        <Field label="Outlet"><Select value={f.outlet} onChange={set('outlet')} options={outlets} /></Field>
        <Field label="Designation"><input className="input" value={f.designation} onChange={e => set('designation')(e.target.value)} placeholder="Cook, steward, cashier…" /></Field>
        <Field label="Department"><input className="input" value={f.department} onChange={e => set('department')(e.target.value)} placeholder="Kitchen, service…" /></Field>
        <Field label="Date of joining"><input className="input" type="date" value={f.joined} onChange={e => set('joined')(e.target.value)} /></Field>
        <Field label="Phone"><input className="input" inputMode="tel" value={f.phone} onChange={e => set('phone')(e.target.value)} /></Field>
      </FormGrid>
      <p className="mt-3 text-xs text-muted">Pay, bank and ID details are filled in by the owner or payroll.</p>
    </Modal>
  );
}
