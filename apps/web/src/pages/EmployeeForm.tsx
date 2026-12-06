import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { isoDay } from '../lib/format';
import { STATES } from '../lib/payroll';
import type { Employee } from '../lib/types';
import { Button, Checkbox, ErrorNote, Field, FormGrid, Modal, Select } from '../components/ui';

type Form = {
  full_name: string; designation: string; department: string; outlet_id: string; state_code: string;
  date_of_joining: string; date_of_leaving: string; phone: string; pan: string; uan: string; esi_no: string;
  bank_account: string; ifsc: string; is_active: boolean;
};

const blank = (outletId: string, state: string): Form => ({
  full_name: '', designation: '', department: '', outlet_id: outletId, state_code: state,
  date_of_joining: isoDay(), date_of_leaving: '', phone: '', pan: '', uan: '', esi_no: '', bank_account: '', ifsc: '', is_active: true,
});

// Adds an employee, or edits one when `employee` is given.
export function EmployeeForm({ open, onClose, onSaved, employee }: {
  open: boolean; onClose: () => void; onSaved: (id: string) => void; employee?: Employee;
}) {
  const { org, outlets } = useOrg();
  const [f, setF] = useState<Form>(blank('', org.state_code));
  const { busy, error, act } = useAction();

  useEffect(() => {
    if (!open) return;
    if (employee) {
      setF({
        full_name: employee.full_name, designation: employee.designation ?? '', department: employee.department ?? '',
        outlet_id: employee.outlet_id, state_code: employee.state_code, date_of_joining: employee.date_of_joining,
        date_of_leaving: employee.date_of_leaving ?? '', phone: employee.phone ?? '', pan: employee.pan ?? '',
        uan: employee.uan ?? '', esi_no: employee.esi_no ?? '', bank_account: employee.bank_account ?? '',
        ifsc: employee.ifsc ?? '', is_active: employee.is_active,
      });
    } else {
      const first = outlets.find(o => o.is_active);
      setF(blank(first?.id ?? '', first?.state_code ?? org.state_code));
    }
  }, [open, employee, outlets, org.state_code]);

  const set = <K extends keyof Form>(k: K, v: Form[K]) => setF(p => ({ ...p, [k]: v }));
  const opt = (s: string) => (s.trim() === '' ? null : s.trim());

  const save = () => act(async () => {
    if (!f.full_name.trim()) throw new Error('Enter the employee’s name');
    if (!f.outlet_id) throw new Error('Choose an outlet');
    const common = {
      full_name: f.full_name.trim(), designation: opt(f.designation), department: opt(f.department), outlet_id: f.outlet_id,
      state_code: f.state_code, date_of_joining: f.date_of_joining, phone: opt(f.phone), pan: opt(f.pan.toUpperCase()),
      uan: opt(f.uan), esi_no: opt(f.esi_no), bank_account: opt(f.bank_account), ifsc: opt(f.ifsc.toUpperCase()),
    };
    if (employee) {
      await run(sb.from('employees').update({ ...common, date_of_leaving: opt(f.date_of_leaving), is_active: f.is_active }).eq('id', employee.id));
      onSaved(employee.id);
    } else {
      const row = await run<{ id: string }>(sb.from('employees').insert({ ...common, organisation_id: org.id }).select('id').single());
      onSaved(row.id);
    }
  });

  return (
    <Modal open={open} size="lg" title={employee ? `Edit ${employee.full_name}` : 'Add employee'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>{employee ? 'Save' : 'Add and set pay'}</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Full name"><input className="input" value={f.full_name} onChange={e => set('full_name', e.target.value)} autoFocus /></Field>
        <Field label="Outlet">
          <Select value={f.outlet_id} onChange={v => set('outlet_id', v)} placeholder="Choose"
            options={outlets.filter(o => o.is_active || o.id === f.outlet_id).map(o => ({ value: o.id, label: o.name }))} />
        </Field>
        <Field label="Designation"><input className="input" value={f.designation} onChange={e => set('designation', e.target.value)} placeholder="Cook, steward, cashier…" /></Field>
        <Field label="Department"><input className="input" value={f.department} onChange={e => set('department', e.target.value)} placeholder="Kitchen, service…" /></Field>
        <Field label="Date of joining"><input className="input" type="date" value={f.date_of_joining} onChange={e => set('date_of_joining', e.target.value)} /></Field>
        <Field label="State of work" hint="Decides Professional tax">
          <Select value={f.state_code} onChange={v => set('state_code', v)} options={STATES.map(s => ({ value: s.code, label: s.name }))} />
        </Field>
        <Field label="Phone"><input className="input" value={f.phone} onChange={e => set('phone', e.target.value)} inputMode="tel" /></Field>
        <Field label="PAN"><input className="input uppercase" value={f.pan} onChange={e => set('pan', e.target.value)} maxLength={10} /></Field>
        <Field label="Bank account number"><input className="input" value={f.bank_account} onChange={e => set('bank_account', e.target.value)} inputMode="numeric" /></Field>
        <Field label="IFSC"><input className="input uppercase" value={f.ifsc} onChange={e => set('ifsc', e.target.value)} maxLength={11} /></Field>
        <Field label="UAN (PF)" hint="For reference: PF is worked out elsewhere"><input className="input" value={f.uan} onChange={e => set('uan', e.target.value)} /></Field>
        <Field label="ESI number" hint="For reference: ESI is worked out elsewhere"><input className="input" value={f.esi_no} onChange={e => set('esi_no', e.target.value)} /></Field>
        {employee && <>
          <Field label="Date of leaving" hint="Days after this are unpaid in that month"><input className="input" type="date" value={f.date_of_leaving} onChange={e => set('date_of_leaving', e.target.value)} /></Field>
          <div className="flex items-end pb-2"><Checkbox label="Still working here" checked={f.is_active} onChange={v => set('is_active', v)} /></div>
        </>}
      </FormGrid>
    </Modal>
  );
}
