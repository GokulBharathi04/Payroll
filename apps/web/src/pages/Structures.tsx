import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtDate } from '../lib/format';
import type { Structure, StructureVersion } from '../lib/types';
import { navigate } from '../lib/router';
import { Badge, Button, DataTable, ErrorNote, Field, Loading, Modal, Notice, PageHeader } from '../components/ui';
import { PF_ESI_NOTE } from '../lib/payroll';

type Row = Structure & { structure_versions: StructureVersion[] };

export default function Structures() {
  const { org } = useOrg();
  const [open, setOpen] = useState(false);
  const { data, error, loading } = useLoad(() =>
    run<Row[]>(sb.from('salary_structures').select('*, structure_versions(*)').eq('organisation_id', org.id).order('name')), [org.id]);

  return (
    <>
      <PageHeader title="Salary structures" subtitle="The rules that turn a contract and the month’s attendance into a payslip"
        actions={<Button onClick={() => setOpen(true)}>New structure</Button>} />
      <Notice>
        Each structure is a list of rules worked out in order: earnings, then gross pay, then deductions, then net pay.
        Rules are versioned: change them in a draft and activate it, so earlier payrolls keep the rules they used. {PF_ESI_NOTE}
      </Notice>
      <ErrorNote error={error} />
      {loading && !data ? <Loading /> : (
        <DataTable rows={data ?? []} rowKey={s => s.id} onRowClick={s => navigate(`/structures/${s.id}`)}
          empty="No salary structures yet"
          columns={[
            { label: 'Name', render: s => <><div className="font-medium">{s.name}</div>{s.description && <div className="text-xs text-muted">{s.description}</div>}</> },
            { label: 'Active version', render: s => {
              const a = s.structure_versions.find(v => v.status === 'active');
              return a ? `Version ${a.version_no} from ${fmtDate(a.effective_from)}` : <Badge tone="amber">None yet</Badge>;
            } },
            { label: 'Draft', render: s => s.structure_versions.some(v => v.status === 'draft') ? <Badge tone="blue">Draft in progress</Badge> : '—' },
            { label: 'Status', render: s => s.is_active ? <Badge tone="green">In use</Badge> : <Badge>Not in use</Badge> },
          ]} />
      )}
      <NewStructureModal open={open} onClose={() => setOpen(false)} />
    </>
  );
}

function NewStructureModal({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { org } = useOrg();
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const { busy, error, act } = useAction();
  const create = () => act(async () => {
    if (!name.trim()) throw new Error('Give the structure a name');
    const id = await run<string>(sb.rpc('create_salary_structure', { p_organisation_id: org.id, p_name: name, p_description: description }));
    navigate(`/structures/${id}`);
  });
  return (
    <Modal open={open} title="New salary structure" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={create}>Create</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">It starts with Basic, DA, HRA, gross pay and net pay. Add the rest, then activate it.</p>
      <div className="flex flex-col gap-3">
        <Field label="Name"><input className="input" value={name} onChange={e => setName(e.target.value)} placeholder="Kitchen staff, managers…" autoFocus /></Field>
        <Field label="Description"><input className="input" value={description} onChange={e => setDescription(e.target.value)} /></Field>
      </div>
    </Modal>
  );
}
