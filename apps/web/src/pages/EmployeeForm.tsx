import { useEffect, useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { isoDay } from '../lib/format';
import { STATES } from '../lib/payroll';
import type { Employee, IdCardType, JobRole } from '../lib/types';
import { roleLabel } from '../lib/jobRoles';
import { checkFile, ID_CARD_OPTIONS, ID_CARD_TYPES, idCardLabel, PHOTO_TYPES, removeEmployeeFile, uploadEmployeeFile, useFileUrl } from '../lib/files';
import { Button, Checkbox, ErrorNote, Field, FormGrid, Modal, Select } from '../components/ui';

type Form = {
  full_name: string; job_role_id: string; outlet_id: string; state_code: string;
  date_of_joining: string; date_of_leaving: string; phone: string; pan: string; uan: string; esi_no: string;
  bank_account: string; ifsc: string; is_active: boolean; id_card_type: IdCardType | '';
};

const blank = (outletId: string, state: string): Form => ({
  full_name: '', job_role_id: '', outlet_id: outletId, state_code: state,
  date_of_joining: isoDay(), date_of_leaving: '', phone: '', pan: '', uan: '', esi_no: '', bank_account: '', ifsc: '', is_active: true, id_card_type: '',
});

// Adds an employee, or edits one when `employee` is given.
export function EmployeeForm({ open, onClose, onSaved, employee }: {
  open: boolean; onClose: () => void; onSaved: (id: string) => void; employee?: Employee;
}) {
  const { org, outlets } = useOrg();
  const [f, setF] = useState<Form>(blank('', org.state_code));
  const { busy, error, setError, act } = useAction();
  const { data: jobRoles, error: rolesError } = useLoad(async () => open
    ? run<JobRole[]>(sb.from('job_roles').select('*').eq('organisation_id', org.id).order('title')) : [], [open, org.id]);
  // Files chosen in this form; `remove…` clears the saved file.
  const [photo, setPhoto] = useState<File | null>(null);
  const [idCard, setIdCard] = useState<File | null>(null);
  const [removePhoto, setRemovePhoto] = useState(false);
  const [removeIdCard, setRemoveIdCard] = useState(false);

  useEffect(() => {
    if (!open) return;
    if (employee) {
      setF({
        full_name: employee.full_name, job_role_id: employee.job_role_id ?? '',
        outlet_id: employee.outlet_id, state_code: employee.state_code, date_of_joining: employee.date_of_joining,
        date_of_leaving: employee.date_of_leaving ?? '', phone: employee.phone ?? '', pan: employee.pan ?? '',
        uan: employee.uan ?? '', esi_no: employee.esi_no ?? '', bank_account: employee.bank_account ?? '',
        ifsc: employee.ifsc ?? '', is_active: employee.is_active, id_card_type: employee.id_card_type ?? '',
      });
    } else {
      const first = outlets.find(o => o.is_active);
      setF(blank(first?.id ?? '', first?.state_code ?? org.state_code));
    }
    setPhoto(null); setIdCard(null); setRemovePhoto(false); setRemoveIdCard(false);
  }, [open, employee, outlets, org.state_code]);

  const pick = (accept: string, setFile: (f: File | null) => void, clearRemove: () => void) => (file: File | null) => {
    if (file) {
      const problem = checkFile(file, accept);
      if (problem) { setError(problem); return; }
      setError(null);
    }
    setFile(file);
    clearRemove();
  };

  const set = <K extends keyof Form>(k: K, v: Form[K]) => setF(p => ({ ...p, [k]: v }));
  const opt = (s: string) => (s.trim() === '' ? null : s.trim());

  const save = () => act(async () => {
    if (!f.full_name.trim()) throw new Error('Enter the employee’s name');
    if (!f.outlet_id) throw new Error('Choose an outlet');
    const common = {
      full_name: f.full_name.trim(), job_role_id: f.job_role_id || null,
      date_of_joining: f.date_of_joining, phone: opt(f.phone), pan: opt(f.pan.toUpperCase()),
      uan: opt(f.uan), esi_no: opt(f.esi_no), bank_account: opt(f.bank_account), ifsc: opt(f.ifsc.toUpperCase()),
      id_card_type: f.id_card_type || null,
    };
    if (employee) {
      await run(sb.from('employees').update({ ...common, ...(f.state_code !== employee.state_code && { state_code: f.state_code }), date_of_leaving: opt(f.date_of_leaving), is_active: f.is_active }).eq('id', employee.id));
      await saveFiles(employee.id, employee);
      onSaved(employee.id);
    } else {
      const row = await run<{ id: string }>(sb.from('employees').insert({ ...common, outlet_id: f.outlet_id, state_code: f.state_code, organisation_id: org.id }).select('id').single());
      await saveFiles(row.id, null);
      onSaved(row.id);
    }
  });

  // Files are uploaded after the employee row exists, because their folder is the employee's id.
  const saveFiles = async (id: string, before: Employee | null) => {
    const patch: Partial<Pick<Employee, 'photo_path' | 'id_card_path'>> = {};
    if (photo) patch.photo_path = await uploadEmployeeFile(org.id, id, 'photo', photo, before?.photo_path);
    else if (removePhoto && before?.photo_path) { await removeEmployeeFile(before.photo_path); patch.photo_path = null; }
    if (idCard) patch.id_card_path = await uploadEmployeeFile(org.id, id, 'id-card', idCard, before?.id_card_path);
    else if (removeIdCard && before?.id_card_path) { await removeEmployeeFile(before.id_card_path); patch.id_card_path = null; }
    if (Object.keys(patch).length) await run(sb.from('employees').update(patch).eq('id', id));
  };

  return (
    <Modal open={open} size="lg" title={employee ? `Edit ${employee.full_name}` : 'Add employee'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>{employee ? 'Save' : 'Add and set pay'}</Button></>}>
      <ErrorNote error={error ?? rolesError} />
      <FormGrid cols={2}>
        <Field label="Full name"><input className="input" value={f.full_name} onChange={e => set('full_name', e.target.value)} autoFocus /></Field>
        <Field label="Outlet" hint={employee && 'To change it, use Transfer on their page'}>
          {employee ? <input className="input" value={outletName(outlets, employee.outlet_id)} disabled />
            : <Select value={f.outlet_id} onChange={v => set('outlet_id', v)} placeholder="Choose"
                options={outlets.filter(o => o.is_active).map(o => ({ value: o.id, label: o.name }))} />}
        </Field>
        <Field label="Job role" hint="Add or change roles in Settings">
          <Select value={f.job_role_id} onChange={v => set('job_role_id', v)} placeholder="None"
            options={(jobRoles ?? []).filter(r => r.is_active || r.id === f.job_role_id).map(r => ({ value: r.id, label: roleLabel(r) }))} />
        </Field>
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

      <h3 className="mt-5 mb-2 text-sm font-semibold">Photo and ID card</h3>
      <FormGrid cols={2}>
        <FilePick label="Photo" hint={`JPG, PNG or WebP, up to 5 MB`} accept={PHOTO_TYPES} image
          file={photo} savedPath={removePhoto ? null : employee?.photo_path}
          onPick={pick(PHOTO_TYPES, setPhoto, () => setRemovePhoto(false))}
          onRemove={() => { setPhoto(null); setRemovePhoto(true); }} />
        <div className="flex flex-col gap-3">
          <Field label="ID card type">
            <Select value={f.id_card_type} onChange={v => set('id_card_type', v as IdCardType | '')} placeholder="Choose"
              options={ID_CARD_OPTIONS} />
          </Field>
          <FilePick label={f.id_card_type ? idCardLabel(f.id_card_type) : 'ID card'} hint="Picture or PDF, up to 5 MB" accept={ID_CARD_TYPES}
            file={idCard} savedPath={removeIdCard ? null : employee?.id_card_path}
            onPick={pick(ID_CARD_TYPES, setIdCard, () => setRemoveIdCard(false))}
            onRemove={() => { setIdCard(null); setRemoveIdCard(true); }} />
        </div>
      </FormGrid>
    </Modal>
  );
}

// Chooses one file, showing a preview of the new or saved file.
export function FilePick({ label, hint, accept, image, file, savedPath, onPick, onRemove }: {
  label: string; hint: string; accept: string; image?: boolean; file: File | null; savedPath: string | null | undefined;
  onPick: (f: File | null) => void; onRemove: () => void;
}) {
  const localUrl = useMemo(() => (file && file.type.startsWith('image/') ? URL.createObjectURL(file) : null), [file]);
  useEffect(() => () => { if (localUrl) URL.revokeObjectURL(localUrl); }, [localUrl]);
  const savedUrl = useFileUrl(file ? null : savedPath);
  const savedIsPdf = !!savedPath && savedPath.toLowerCase().endsWith('.pdf');
  const preview = localUrl ?? (savedUrl && !savedIsPdf ? savedUrl : null);
  const has = !!file || !!savedPath;

  return (
    <Field label={label} hint={hint}>
      <div className="flex items-center gap-3">
        <div className={`flex shrink-0 items-center justify-center overflow-hidden border border-line bg-slate-50 text-xs text-muted ${image ? 'h-20 w-20 rounded-full' : 'h-20 w-28 rounded-md'}`}>
          {preview ? <img src={preview} alt={label} className="h-full w-full object-cover" />
            : file ? 'PDF' : savedIsPdf ? (savedUrl ? <a href={savedUrl} target="_blank" rel="noreferrer" className="text-teal-ink underline">PDF</a> : 'PDF')
            : 'None'}
        </div>
        <div className="flex flex-col gap-1 text-sm">
          <label className="cursor-pointer text-teal-ink underline">
            {has ? 'Replace' : 'Choose file'}
            <input type="file" className="sr-only" accept={accept}
              onChange={e => { onPick(e.target.files?.[0] ?? null); e.target.value = ''; }} />
          </label>
          {has && <button type="button" className="text-left text-muted underline hover:text-ink" onClick={onRemove}>Remove</button>}
          {file && <span className="max-w-40 truncate text-xs text-muted" title={file.name}>{file.name}</span>}
        </div>
      </div>
    </Field>
  );
}
