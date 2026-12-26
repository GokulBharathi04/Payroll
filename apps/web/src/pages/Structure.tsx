import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtDate, isoDay } from '../lib/format';
import { AMOUNT_TYPES, describeCondition, describeRule, parseCodes } from '../lib/payroll';
import { deductionLabel, TREATMENTS, treatmentOf, type OrgSettings } from '../lib/deductions';
import type { AmountType, Category, ConditionType, Rule, SlabTable, Structure, StructureVersion, WageTreatment } from '../lib/types';
import { Badge, Button, Checkbox, ErrorNote, Field, FormGrid, Loading, Modal, Notice, PageHeader, Select, StatusBadge, Tabs, useToast } from '../components/ui';

type Data = { structure: Structure; versions: StructureVersion[]; rules: Rule[]; categories: Category[]; slabs: SlabTable[]; settings: OrgSettings };

export default function StructurePage({ id }: { id: string }) {
  const { org } = useOrg();
  const toast = useToast();
  const { busy, error: actError, act } = useAction();
  const [versionId, setVersionId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Rule | 'new' | null>(null);
  const [activating, setActivating] = useState(false);
  const [renaming, setRenaming] = useState(false);

  const { data, error, loading, reload } = useLoad<Data>(async () => {
    const [structure, versions, categories, slabs, settings] = await Promise.all([
      run<Structure>(sb.from('salary_structures').select('*').eq('id', id).single()),
      run<StructureVersion[]>(sb.from('structure_versions').select('*').eq('structure_id', id).order('version_no', { ascending: false })),
      run<Category[]>(sb.from('salary_rule_categories').select('*').order('sort')),
      run<SlabTable[]>(sb.from('slab_tables').select('*').eq('organisation_id', org.id).order('code')),
      run<OrgSettings>(sb.from('organisation_settings').select('*').eq('organisation_id', org.id).single()),
    ]);
    const rules = versions.length
      ? await run<Rule[]>(sb.from('salary_rules').select('*').in('version_id', versions.map(v => v.id)).order('sequence'))
      : [];
    return { structure, versions, rules, categories, slabs, settings };
  }, [id, org.id]);

  useEffect(() => {
    if (!data) return;
    if (!versionId || !data.versions.some(v => v.id === versionId)) {
      const pick = data.versions.find(v => v.status === 'draft') ?? data.versions.find(v => v.status === 'active') ?? data.versions[0];
      setVersionId(pick?.id ?? null);
    }
  }, [data, versionId]);

  if (loading && !data) return <Loading />;
  if (error) return <ErrorNote error={error} />;
  if (!data) return null;

  const version = data.versions.find(v => v.id === versionId) ?? null;
  const rules = data.rules.filter(r => r.version_id === versionId);
  const isDraft = version?.status === 'draft';
  const hasDraft = data.versions.some(v => v.status === 'draft');
  const catName = (c: string) => data.categories.find(x => x.code === c)?.name ?? c;

  const newDraft = () => act(async () => {
    const v = await run<string>(sb.rpc('new_structure_version', { p_structure_id: id }));
    setVersionId(v);
    await reload();
    toast('Draft started. Change the rules, then activate it.');
  });
  const deleteDraft = () => act(async () => {
    await run(sb.rpc('delete_structure_draft', { p_version_id: versionId }));
    setVersionId(null);
    await reload();
    toast('Draft deleted');
  });
  const deleteRule = (r: Rule) => act(async () => {
    await run(sb.from('salary_rules').delete().eq('id', r.id));
    await reload();
  });

  return (
    <>
      <PageHeader back={{ to: '/structures', label: 'Salary structures' }}
        title={<span className="flex items-center gap-2">{data.structure.name} {!data.structure.is_active && <Badge>Not in use</Badge>}</span>}
        subtitle={data.structure.description ?? undefined}
        actions={<>
          <Button variant="secondary" onClick={() => setRenaming(true)}>Edit name</Button>
          {!hasDraft && <Button busy={busy} onClick={newDraft}>Change rules</Button>}
        </>} />
      <ErrorNote error={actError} />

      <Tabs value={versionId ?? ''} onChange={setVersionId}
        tabs={data.versions.map(v => ({ key: v.id, label: <span className="inline-flex items-center gap-1.5">Version {v.version_no} <StatusBadge status={v.status} /></span> }))} />

      {version && (
        <>
          <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
            <p className="text-sm text-muted">
              {version.status === 'active' && `In use from ${fmtDate(version.effective_from)}. To change it, start a new draft.`}
              {version.status === 'retired' && `Used from ${fmtDate(version.effective_from)} until a newer version was activated.`}
              {isDraft && 'Draft: change the rules, then activate it. Payrolls use the active version.'}
            </p>
            {isDraft && (
              <div className="flex flex-wrap gap-2">
                <Button variant="danger" size="sm" busy={busy} onClick={deleteDraft}>Delete draft</Button>
                <Button variant="secondary" size="sm" onClick={() => setEditing('new')}>Add rule</Button>
                <Button size="sm" onClick={() => setActivating(true)}>Activate</Button>
              </div>
            )}
          </div>

          <div className="table-wrap">
            <table className="table">
              <thead><tr><th className="num">#</th><th>Code</th><th>Name</th><th>Category</th><th>How it’s worked out</th><th>On payslip</th>{isDraft && <th></th>}</tr></thead>
              <tbody>
                {rules.map(r => {
                  const cond = describeCondition(r);
                  return (
                    <tr key={r.id}>
                      <td className="num text-muted">{r.sequence}</td>
                      <td className="font-mono text-xs">{r.code}</td>
                      <td className="font-medium">{r.name}</td>
                      <td>{catName(r.category_code)}{r.sign === -1 && <span className="ml-1 text-xs text-red-700">(deducted)</span>}<RuleNotes rule={r} enabled={data.settings.deductions_enabled} /></td>
                      <td>{describeRule(r)}{cond && <div className="text-xs text-muted">{cond}</div>}</td>
                      <td>{r.on_payslip ? 'Yes' : 'No'}</td>
                      {isDraft && (
                        <td className="text-right whitespace-nowrap">
                          <Button size="sm" variant="ghost" onClick={() => setEditing(r)}>Edit</Button>
                          <Button size="sm" variant="ghost" onClick={() => deleteRule(r)}>Delete</Button>
                        </td>
                      )}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <p className="mt-3 text-xs text-muted">PF and ESI aren’t rules here: they’re worked out in a separate system, and the payslip says so.</p>
        </>
      )}

      {version && isDraft && (
        <RuleModal rule={editing} onClose={() => setEditing(null)} version={version} rules={rules}
          categories={data.categories} slabs={data.slabs}
          onSaved={async () => { setEditing(null); await reload(); }} />
      )}
      {version && (
        <ActivateModal open={activating} onClose={() => setActivating(false)} version={version}
          onDone={async () => { setActivating(false); await reload(); toast('Version activated'); }} />
      )}
      <RenameModal open={renaming} onClose={() => setRenaming(false)} structure={data.structure}
        onSaved={async () => { setRenaming(false); await reload(); }} />
    </>
  );
}

function RuleNotes({ rule: r, enabled }: { rule: Rule; enabled: string[] }) {
  const off = r.employee_switch !== null && !enabled.includes(r.employee_switch);
  const treatment = treatmentOf(r);
  return (
    <>
      {off && <div className="mt-0.5"><Badge tone="amber">{deductionLabel(r.employee_switch!)} is off in Settings</Badge></div>}
      {treatment && <div className="text-xs text-muted">{TREATMENTS.find(t => t.value === treatment)?.label}</div>}
      {r.deduction_priority !== null && <div className="text-xs text-muted">Order {r.deduction_priority} under the limit</div>}
    </>
  );
}

type RuleForm = {
  sequence: string; code: string; name: string; category_code: string; on_payslip: boolean;
  amount_type: AmountType; base_codes: string; percent_value: string; fixed_amount: string; slab_code: string;
  employee_switch: boolean; wage_treatment: WageTreatment; deduction_priority: string;
  input_code: string; unit_divisor: string; prorate: boolean; rounding: 'rupee' | 'paise'; deducted: boolean;
  condition_type: ConditionType; condition_base: string; condition_value: string;
};

function toForm(r: Rule | null, nextSeq: number): RuleForm {
  return {
    sequence: String(r?.sequence ?? nextSeq), code: r?.code ?? '', name: r?.name ?? '', category_code: r?.category_code ?? 'ALW',
    on_payslip: r?.on_payslip ?? true, amount_type: r?.amount_type ?? 'input', base_codes: (r?.base_codes ?? []).join(', '),
    percent_value: r?.percent_value?.toString() ?? '', fixed_amount: r?.fixed_amount?.toString() ?? '', slab_code: r?.slab_code ?? '',
    input_code: r?.input_code ?? '', unit_divisor: r?.unit_divisor?.toString() ?? '', prorate: r?.prorate ?? false,
    rounding: r?.rounding ?? 'rupee', deducted: (r?.sign ?? 1) === -1, condition_type: r?.condition_type ?? 'always',
    employee_switch: r ? r.employee_switch !== null : true, wage_treatment: (r && treatmentOf(r)) ?? 'excluded_allowance',
    deduction_priority: r ? r.deduction_priority?.toString() ?? '' : '30',
    condition_base: (r?.condition_base ?? []).join(', '), condition_value: r?.condition_value?.toString() ?? '',
  };
}

function RuleModal({ rule, onClose, version, rules, categories, slabs, onSaved }: {
  rule: Rule | 'new' | null; onClose: () => void; version: StructureVersion; rules: Rule[];
  categories: Category[]; slabs: SlabTable[]; onSaved: () => Promise<void>;
}) {
  const { org } = useOrg();
  const [f, setF] = useState<RuleForm>(toForm(null, 10));
  const { busy, error, act } = useAction();

  useEffect(() => {
    if (!rule) return;
    const maxBelowGross = Math.max(0, ...rules.filter(r => r.category_code !== 'NET').map(r => r.sequence));
    setF(toForm(rule === 'new' ? null : rule, maxBelowGross + 5));
  }, [rule, rules]);

  if (!rule) return null;
  const set = <K extends keyof RuleForm>(k: K, v: RuleForm[K]) => setF(p => ({ ...p, [k]: v }));
  const t = f.amount_type;
  const deduction = f.category_code === 'DED' && f.deducted;
  const earning = ['BASIC', 'DA', 'ALW'].includes(f.category_code);
  const cuttable = t === 'input' || t === 'chit';
  const num = (s: string) => (s.trim() === '' ? null : Number(s));
  const earlier = rules.filter(r => r.sequence < Number(f.sequence || 0) && (rule === 'new' || r.id !== rule.id)).map(r => r.code);

  const save = () => act(async () => {
    const code = f.code.trim().toUpperCase();
    if (!/^[A-Z][A-Z0-9_]{0,19}$/.test(code)) throw new Error('The code is capital letters, numbers and _ (for example INCENTIVE)');
    if (!f.name.trim()) throw new Error('Give the rule a name');
    const seq = Number(f.sequence);
    if (!Number.isInteger(seq) || seq <= 0) throw new Error('The order is a whole number above 0');
    const input_code = ['input', 'per_unit'].includes(t) ? (f.input_code.trim().toUpperCase() || (t === 'input' ? code : null)) : null;
    const row = {
      sequence: seq, code, name: f.name.trim(), category_code: f.category_code, on_payslip: f.on_payslip,
      amount_type: t,
      base_codes: ['percent', 'slab', 'per_unit', 'sum'].includes(t) ? parseCodes(f.base_codes) : null,
      percent_value: ['percent', 'per_unit'].includes(t) ? num(f.percent_value) : null,
      fixed_amount: t === 'fixed' ? num(f.fixed_amount) : null,
      slab_code: t === 'slab' ? f.slab_code || null : null,
      input_code,
      employee_switch: !deduction || !f.employee_switch ? null : t === 'chit' ? 'CHIT' : input_code ?? (t === 'slab' ? f.slab_code || code : code),
      wage_treatment: earning ? f.wage_treatment : null,
      deduction_priority: deduction && cuttable ? num(f.deduction_priority) : null,
      unit_divisor: t === 'per_unit' ? num(f.unit_divisor) : null,
      prorate: ['contract', 'fixed'].includes(t) ? f.prorate : false,
      rounding: f.rounding, sign: f.deducted ? -1 : 1,
      condition_type: f.condition_type,
      condition_base: f.condition_type === 'always' ? null : parseCodes(f.condition_base),
      condition_value: f.condition_type === 'always' ? null : num(f.condition_value),
    };
    if (rule === 'new') {
      await run(sb.from('salary_rules').insert({ ...row, organisation_id: org.id, version_id: version.id }));
    } else {
      await run(sb.from('salary_rules').update(row).eq('id', rule.id));
    }
    await onSaved();
  });

  const help = AMOUNT_TYPES.find(a => a.value === t)?.help;
  return (
    <Modal open size="lg" title={rule === 'new' ? 'Add rule' : `Edit ${rule.name}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save rule</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={3}>
        <Field label="Name"><input className="input" value={f.name} onChange={e => set('name', e.target.value)} autoFocus /></Field>
        <Field label="Code" hint="Used by other rules"><input className="input font-mono uppercase" value={f.code} onChange={e => set('code', e.target.value)} /></Field>
        <Field label="Order" hint="Lower numbers are worked out first"><input className="input" type="number" min={1} value={f.sequence} onChange={e => set('sequence', e.target.value)} /></Field>
        <Field label="Category">
          <Select value={f.category_code} onChange={v => setF(p => ({ ...p, category_code: v, deducted: v === 'DED' ? true : p.category_code === 'DED' ? false : p.deducted,
              wage_treatment: treatmentOf({ category_code: v, wage_treatment: null }) ?? p.wage_treatment }))}
            options={categories.map(c => ({ value: c.code, label: c.name }))} />
        </Field>
        <Field label="Amount">
          <Select value={t} onChange={v => setF(p => ({ ...p, amount_type: v as AmountType, ...(v === 'chit' ? { category_code: 'DED', deducted: true, deduction_priority: '10' } : {}) }))} options={AMOUNT_TYPES.map(a => ({ value: a.value, label: a.label }))} />
        </Field>
        <Field label="Rounding">
          <Select value={f.rounding} onChange={v => set('rounding', v as 'rupee' | 'paise')} options={[{ value: 'rupee', label: 'Nearest rupee' }, { value: 'paise', label: 'To the paisa' }]} />
        </Field>
      </FormGrid>
      {help && <p className="mt-2 text-xs text-muted">{help}</p>}

      <div className="mt-3">
        <FormGrid cols={3}>
          {['percent', 'slab', 'per_unit', 'sum'].includes(t) && (
            <Field label={t === 'per_unit' ? 'Rate from contract amounts' : t === 'sum' ? 'Add up' : 'Worked out on'}
              hint={earlier.length ? `Earlier rules: ${earlier.join(', ')}. Categories: ${categories.map(c => c.code).join(', ')}` : undefined}>
              <input className="input font-mono uppercase" value={f.base_codes} onChange={e => set('base_codes', e.target.value)} placeholder="BASIC, DA" />
            </Field>
          )}
          {['percent', 'per_unit'].includes(t) && (
            <Field label={t === 'per_unit' ? 'Rate multiplier (%)' : 'Percentage'} hint={t === 'per_unit' ? '200 = double the ordinary rate' : undefined}>
              <input className="input" type="number" step="0.01" value={f.percent_value} onChange={e => set('percent_value', e.target.value)} />
            </Field>
          )}
          {t === 'per_unit' && (
            <Field label="Divide by" hint="Hours in a month: 26 days × 8 = 208; per day: 8">
              <input className="input" type="number" step="0.01" value={f.unit_divisor} onChange={e => set('unit_divisor', e.target.value)} />
            </Field>
          )}
          {['input', 'per_unit'].includes(t) && (
            <Field label={t === 'per_unit' ? 'Hours or days from attendance' : 'Entry code'} hint={t === 'per_unit' ? 'OT_HOURS for overtime' : 'Leave blank to use the rule code'}>
              <input className="input font-mono uppercase" value={f.input_code} onChange={e => set('input_code', e.target.value)} />
            </Field>
          )}
          {t === 'fixed' && (
            <Field label="Amount (₹)"><input className="input" type="number" step="0.01" value={f.fixed_amount} onChange={e => set('fixed_amount', e.target.value)} /></Field>
          )}
          {t === 'slab' && (
            <Field label="Slab table" hint={slabs.length ? undefined : 'Add a slab table in Settings first'}>
              <Select value={f.slab_code} onChange={v => set('slab_code', v)} placeholder="Choose"
                options={Array.from(new Set(slabs.map(s => s.code))).map(c => ({ value: c, label: `${c}: ${slabs.find(s => s.code === c)?.name}` }))} />
            </Field>
          )}
        </FormGrid>
      </div>

      <div className="mt-3 flex flex-wrap gap-4">
        {['contract', 'fixed'].includes(t) && <Checkbox label="Only for days paid (less for unpaid days)" checked={f.prorate} onChange={v => set('prorate', v)} />}
        <Checkbox label="Deducted from pay" checked={f.deducted} onChange={v => set('deducted', v)} />
        <Checkbox label="Show on the payslip" checked={f.on_payslip} onChange={v => set('on_payslip', v)} />
      </div>

      {(deduction || earning) && (
        <>
          <h3 className="mt-4 mb-2 text-xs font-semibold text-muted">{earning ? 'The limit on deductions' : 'Switch and limit'}</h3>
          {earning && (
            <Field label="For the deduction limit" hint="Deductions can’t take more than half of a month’s wages. Check these choices with your PF/ESI consultant.">
              <Select value={f.wage_treatment} onChange={v => set('wage_treatment', v as WageTreatment)} options={TREATMENTS} />
            </Field>
          )}
          {deduction && (
            <div className="grid gap-3 sm:grid-cols-2">
              {cuttable && (
                <Field label="Order when it doesn’t all fit" hint="Lower numbers are taken first: chits 10, advances 20, parcel bills 30. Blank = always taken in full.">
                  <input className="input" type="number" min={1} value={f.deduction_priority} onChange={e => set('deduction_priority', e.target.value)} />
                </Field>
              )}
              <div className="flex items-center"><Checkbox label="Can be switched off for the organisation or an employee" checked={f.employee_switch} onChange={v => set('employee_switch', v)} /></div>
            </div>
          )}
        </>
      )}

      <h3 className="mt-4 mb-2 text-xs font-semibold text-muted">When it applies</h3>
      <FormGrid cols={3}>
        <Field label="Applies">
          <Select value={f.condition_type} onChange={v => set('condition_type', v as ConditionType)}
            options={[{ value: 'always', label: 'Always' }, { value: 'base_at_most', label: 'Only when a total is at most' }, { value: 'base_above', label: 'Only when a total is above' }]} />
        </Field>
        {f.condition_type !== 'always' && <>
          <Field label="Total of"><input className="input font-mono uppercase" value={f.condition_base} onChange={e => set('condition_base', e.target.value)} placeholder="GROSS" /></Field>
          <Field label="Amount (₹)"><input className="input" type="number" step="0.01" value={f.condition_value} onChange={e => set('condition_value', e.target.value)} /></Field>
        </>}
      </FormGrid>
    </Modal>
  );
}

function ActivateModal({ open, onClose, version, onDone }: { open: boolean; onClose: () => void; version: StructureVersion; onDone: () => Promise<void> }) {
  const [from, setFrom] = useState(isoDay());
  const { busy, error, act } = useAction();
  const activate = () => act(async () => {
    await run(sb.rpc('activate_structure_version', { p_version_id: version.id, p_effective_from: from }));
    await onDone();
  });
  return (
    <Modal open={open} title={`Activate version ${version.version_no}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={activate}>Activate</Button></>}>
      <ErrorNote error={error} />
      <Notice>The rules are checked first: every rule must only use rules worked out before it. New payrolls then use this version. Locked payrolls keep the rules they used.</Notice>
      <Field label="In use from"><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
    </Modal>
  );
}

function RenameModal({ open, onClose, structure, onSaved }: { open: boolean; onClose: () => void; structure: Structure; onSaved: () => Promise<void> }) {
  const [name, setName] = useState(structure.name);
  const [description, setDescription] = useState(structure.description ?? '');
  const [inUse, setInUse] = useState(structure.is_active);
  const { busy, error, act } = useAction();
  useEffect(() => { if (open) { setName(structure.name); setDescription(structure.description ?? ''); setInUse(structure.is_active); } }, [open, structure]);
  const save = () => act(async () => {
    await run(sb.from('salary_structures').update({ name: name.trim(), description: description.trim() || null, is_active: inUse }).eq('id', structure.id));
    await onSaved();
  });
  return (
    <Modal open={open} title="Edit salary structure" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <div className="flex flex-col gap-3">
        <Field label="Name"><input className="input" value={name} onChange={e => setName(e.target.value)} /></Field>
        <Field label="Description"><input className="input" value={description} onChange={e => setDescription(e.target.value)} /></Field>
        <Checkbox label="In use (can be chosen for new contracts)" checked={inUse} onChange={setInUse} />
      </div>
    </Modal>
  );
}
