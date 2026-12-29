import { useRef, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtMoney, todayInIndia } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { PAY_SOURCES, SOURCES, TEMPLATES, codeFrom, entryState, finalAmount, monthEnd, monthsAround, type AutoSource, type BonusEntry, type BonusInput, type BonusRound } from '../lib/bonus';
import { formulaCodes, parseFormula, type FormulaNode } from '../lib/formula';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, PageHeader, Select, StatusBadge, useToast } from '../components/ui';
import { navigate } from '../lib/router';

export const fmtPeriod = (r: Pick<BonusRound, 'period_from' | 'period_to'>) =>
  r.period_from.slice(0, 7) === r.period_to.slice(0, 7) ? fmtMonth(r.period_from) : `${fmtMonth(r.period_from)} to ${fmtMonth(r.period_to)}`;

export default function Bonuses() {
  const { org } = useOrg();
  const toast = useToast();
  const [adding, setAdding] = useState(false);
  const { data, error } = useLoad(() => run<(BonusRound & { bonus_entries: BonusEntry[] })[]>(
    sb.from('bonus_rounds').select('*, bonus_entries(*, payslips(payroll_runs(status)))').eq('organisation_id', org.id)
      .order('pay_month', { ascending: false }).order('created_at', { ascending: false })), [org.id]);
  return (
    <>
      <PageHeader title="Bonuses" subtitle="Work out a bonus with your own formula and pay it with the salary" actions={<Button onClick={() => setAdding(true)}>New bonus</Button>} />
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data} rowKey={r => r.id} onRowClick={r => navigate(`/bonuses/${r.id}`)} empty="No bonuses yet"
          columns={[
            { label: 'Bonus', render: r => <span className="font-medium">{r.name}</span> },
            { label: 'For', render: fmtPeriod },
            { label: 'Paid with', render: r => fmtMonth(r.pay_month) },
            { label: 'Staff', num: true, render: r => r.bonus_entries.filter(e => finalAmount(e)).length },
            { label: 'Total', num: true, render: r => fmtMoney(r.bonus_entries.reduce((s, e) => s + (finalAmount(e) ?? 0), 0)) },
            { label: 'Status', render: r => r.status === 'approved' && r.bonus_entries.every(e => ['none', 'paid', 'paid_outside'].includes(entryState(e)))
              ? <Badge tone="green">Paid</Badge> : <StatusBadge status={r.status} /> },
          ]} />
      )}
      {adding && <RoundModal round={null} onClose={() => setAdding(false)} onSaved={id => { toast('Bonus saved'); navigate(`/bonuses/${id}`); }} />}
    </>
  );
}

type InputRow = { key: number; code: string; label: string; from: AutoSource | 'typed'; usual: string; limit: string };

export function RoundModal({ round, onClose, onSaved }: { round: BonusRound | null; onClose: () => void; onSaved: (id: string) => void }) {
  const { org } = useOrg();
  const today = todayInIndia();
  const past = monthsAround(today, 36, 0);
  const keys = useRef(0);
  const rowsOf = (inputs: BonusInput[]): InputRow[] => inputs.map(i => ({
    key: keys.current++, code: i.code, label: i.label, from: i.kind === 'auto' ? i.source : 'typed', usual: i.kind === 'typed' && i.default !== null ? String(i.default) : '',
    limit: i.kind === 'auto' && i.limit ? String(i.limit) : '',
  }));
  const [template, setTemplate] = useState(TEMPLATES[0].key);
  const [f, setF] = useState({
    name: round?.name ?? '', from: round?.period_from ?? past[past.length - 13], to: round ? `${round.period_to.slice(0, 7)}-01` : past[past.length - 2],
    pay: round?.pay_month ?? past[past.length - 1],
  });
  const [rows, setRows] = useState<InputRow[]>(() => rowsOf(round?.inputs ?? TEMPLATES[0].inputs));
  const [text, setText] = useState(round?.formula_text ?? TEMPLATES[0].formula);
  const { busy, error, act } = useAction();
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const change = (key: number, v: Partial<InputRow>) => setRows(rs => rs.map(r => r.key === key ? { ...r, ...v } : r));
  const pickTemplate = (key: string) => {
    const t = TEMPLATES.find(x => x.key === key)!;
    setTemplate(key); setRows(rowsOf(t.inputs)); setText(t.formula);
  };

  let tree: FormulaNode | null = null;
  let problem = '';
  try {
    tree = parseFormula(text);
    const unknown = formulaCodes(tree).filter(c => !rows.some(r => r.code === c));
    if (unknown.length) problem = `${unknown.join(', ')} isn’t in the list above`;
  } catch (e) { problem = (e as Error).message; }

  const save = () => act(async () => {
    if (!f.name.trim()) throw new Error('Give the bonus a name');
    if (!tree || problem) throw new Error(`Check the formula: ${problem}`);
    const inputs: BonusInput[] = rows.map(r => {
      if (r.from !== 'typed') {
        const limit = PAY_SOURCES.includes(r.from) && r.limit !== '' ? { limit: Number(r.limit) } : {};
        return { code: r.code, label: r.label, kind: 'auto', source: r.from, ...limit };
      }
      if (r.usual !== '' && !Number.isFinite(Number(r.usual))) throw new Error(`The usual value of ${r.label} must be a number`);
      return { code: r.code, label: r.label, kind: 'typed', default: r.usual === '' ? null : Number(r.usual) };
    });
    onSaved(await run<string>(sb.rpc('save_bonus_round', {
      p_id: round?.id ?? null, p_organisation_id: org.id, p_name: f.name, p_from: f.from, p_to: monthEnd(f.to), p_pay_month: f.pay, p_inputs: inputs, p_formula: tree,
    })));
  });

  const months = (list: string[], keep: string) => Array.from(new Set([...list, keep])).sort().reverse().map(m => ({ value: m, label: fmtMonth(m) }));
  return (
    <Modal open size="lg" title={round ? 'Edit bonus' : 'New bonus'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save bonus</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Name"><input className="input" value={f.name} onChange={e => set('name')(e.target.value)} placeholder="Onam bonus 2027" /></Field>
        <Field label="Paid with the payroll of"><Select value={f.pay} onChange={set('pay')} options={months(monthsAround(today, 1, 12), f.pay)} /></Field>
        <Field label="For work from"><Select value={f.from} onChange={set('from')} options={months(past, f.from)} /></Field>
        <Field label="To"><Select value={f.to} onChange={set('to')} options={months(past, f.to)} /></Field>
        {!round && <Field label="Start from" className="sm:col-span-2" hint={TEMPLATES.find(t => t.key === template)!.help}>
          <Select value={template} onChange={pickTemplate} options={TEMPLATES.map(t => ({ value: t.key, label: t.label }))} />
        </Field>}
      </FormGrid>

      <h3 className="mt-5 text-sm font-semibold">What the formula can use</h3>
      <p className="mb-2 text-xs text-muted">A usual value is filled in for everyone. You can change it for one person later.</p>
      <div className="space-y-2">
        {rows.map(r => (
          <div key={r.key} className="grid grid-cols-2 items-end gap-2 rounded-md border border-line p-2 sm:grid-cols-[1.3fr_1fr_1.5fr_0.8fr_auto]">
            <Field label="Name"><input className="input" value={r.label} onChange={e => change(r.key, { label: e.target.value })}
              onBlur={() => { if (!r.code && r.label.trim()) change(r.key, { code: codeFrom(r.label, rows.map(x => x.code)) }); }} /></Field>
            <Field label="In the formula"><input className="input font-mono text-xs" maxLength={20} value={r.code} onChange={e => change(r.key, { code: e.target.value.toUpperCase().replace(/[^A-Z0-9_]/g, '_') })} /></Field>
            <Field label="Comes from"><Select value={r.from} onChange={v => change(r.key, { from: v as InputRow['from'] })} options={[{ value: 'typed', label: 'Typed in' }, ...SOURCES]} /></Field>
            {r.from === 'typed' ? <Field label="Usual value"><input className="input" type="number" step="any" inputMode="decimal" value={r.usual} onChange={e => change(r.key, { usual: e.target.value })} /></Field>
              : PAY_SOURCES.includes(r.from) ? <Field label="Limit a month"><input className="input" type="number" min={0} step="any" inputMode="decimal" placeholder="None" value={r.limit} onChange={e => change(r.key, { limit: e.target.value })} /></Field>
              : <span className="hidden sm:block" />}
            <Button size="sm" variant="ghost" aria-label={`Remove ${r.label || 'this line'}`} onClick={() => setRows(rs => rs.filter(x => x.key !== r.key))}>Remove</Button>
          </div>
        ))}
        <Button size="sm" variant="secondary" disabled={rows.length >= 20} onClick={() => setRows(rs => [...rs, { key: keys.current++, code: '', label: '', from: 'typed', usual: '', limit: '' }])}>Add a line</Button>
      </div>

      <div className="mt-5">
        <Field label="Formula" hint="+ − × ÷ % and brackets, also min(a, b), max(a, b), round(a) and if(a >= b, then, otherwise). The bonus is rounded to the rupee and never below zero.">
          <textarea className="input font-mono text-sm" rows={3} spellCheck={false} value={text} onChange={e => setText(e.target.value)} />
        </Field>
        <p className={`mt-1 text-xs ${problem ? 'text-red-700' : 'text-green-700'}`} role="status">{problem || 'The formula can be read'}</p>
      </div>
    </Modal>
  );
}
