import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import type { JobRole, Structure } from '../lib/types';
import { Badge, Button, Checkbox, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Section, Select, useToast } from '../components/ui';

type Row = JobRole & { employees: { count: number }[] };

// Settings: the job roles people are given, with what each one does.
export default function JobRoles() {
  const { org } = useOrg();
  const toast = useToast();
  const [editing, setEditing] = useState<Row | 'new' | null>(null);
  const { data, error, reload } = useLoad(async () => {
    const [roles, structures] = await Promise.all([
      run<Row[]>(sb.from('job_roles').select('*, employees(count)').eq('organisation_id', org.id).eq('employees.is_active', true).order('title')),
      run<Structure[]>(sb.from('salary_structures').select('*').eq('organisation_id', org.id).order('name')),
    ]);
    return { roles, structures };
  }, [org.id]);
  return (
    <Section title="Job roles" subtitle="The designations people can have, and what each one does"
      actions={<Button size="sm" variant="secondary" onClick={() => setEditing('new')}>Add job role</Button>}>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.roles} rowKey={r => r.id} empty="No job roles yet"
          columns={[
            { label: 'Title', render: r => <span className="font-medium">{r.title}</span> },
            { label: 'Department', render: r => r.department ?? '—' },
            { label: 'Usual salary structure', render: r => data.structures.find(s => s.id === r.default_structure_id)?.name ?? '—' },
            { label: 'Staff', num: true, render: r => r.employees[0]?.count ?? 0 },
            { label: 'Status', render: r => r.is_active ? <Badge tone="green">In use</Badge> : <Badge>Off</Badge> },
            { label: '', render: r => <Button size="sm" variant="ghost" onClick={() => setEditing(r)}>Edit</Button> },
          ]} />
      )}
      {editing && data && <RoleModal role={editing === 'new' ? null : editing} structures={data.structures} onClose={() => setEditing(null)}
        onSaved={async () => { setEditing(null); await reload(); toast('Job role saved'); }} />}
    </Section>
  );
}

function RoleModal({ role, structures, onClose, onSaved }: { role: Row | null; structures: Structure[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const [f, setF] = useState({
    title: role?.title ?? '', department: role?.department ?? '', description: role?.description ?? '',
    responsibilities: role?.responsibilities ?? '', structure: role?.default_structure_id ?? '',
  });
  const [active, setActive] = useState(role?.is_active ?? true);
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const save = () => act(async () => {
    if (!f.title.trim()) throw new Error('Give the job role a title');
    const row = {
      title: f.title.trim(), department: f.department.trim() || null, description: f.description.trim() || null,
      responsibilities: f.responsibilities.trim() || null, default_structure_id: f.structure || null,
    };
    try {
      if (role) {
        // Only what changed here, so an older open form doesn't undo someone else's rename.
        const changed = Object.fromEntries(Object.entries({ ...row, is_active: active }).filter(([k, v]) => role[k as keyof JobRole] !== v));
        if (Object.keys(changed).length) await run(sb.from('job_roles').update(changed).eq('id', role.id));
      }
      else await run(sb.from('job_roles').insert({ ...row, organisation_id: org.id }));
    } catch (e) {
      if ((e as { code?: string }).code === '23505') throw new Error('There is already a job role with this title');
      throw e;
    }
    await onSaved();
  });
  const staff = role?.employees[0]?.count ?? 0;
  return (
    <Modal open size="lg" title={role ? 'Edit job role' : 'Add job role'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      {staff > 0 && <p className="mb-3 text-sm text-muted">{staff === 1 ? '1 person has' : `${staff} people have`} this role. A new title or department shows for them everywhere, including on payslips.</p>}
      <FormGrid cols={2}>
        <Field label="Title"><input className="input" value={f.title} onChange={e => set('title')(e.target.value)} placeholder="Cook, steward, cashier…" autoFocus /></Field>
        <Field label="Department"><input className="input" value={f.department} onChange={e => set('department')(e.target.value)} placeholder="Kitchen, service…" /></Field>
        <Field label="Usual salary structure" hint="Chosen first when you set pay for someone new" className="sm:col-span-2">
          <Select value={f.structure} onChange={set('structure')} placeholder="None"
            options={structures.filter(s => s.is_active || s.id === f.structure).map(s => ({ value: s.id, label: s.name }))} />
        </Field>
        <Field label="Job description" hint="Staff see this in their profile" className="sm:col-span-2">
          <textarea className="input" rows={3} value={f.description} onChange={e => set('description')(e.target.value)} />
        </Field>
        <Field label="Responsibilities" hint="One on each line. Staff see these too." className="sm:col-span-2">
          <textarea className="input" rows={4} value={f.responsibilities} onChange={e => set('responsibilities')(e.target.value)} />
        </Field>
        {role && <Checkbox label="Can be given to people" checked={active} onChange={setActive} />}
      </FormGrid>
    </Modal>
  );
}
