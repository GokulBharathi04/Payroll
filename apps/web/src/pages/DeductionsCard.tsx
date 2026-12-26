import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { startOfMonth } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { deductionLabel, type DeductionState } from '../lib/deductions';
import { Badge, Button, ErrorNote, Field, Loading, Modal, Section, useToast } from '../components/ui';

// The deductions on for one employee this month.
export default function DeductionsCard({ employeeId }: { employeeId: string }) {
  const toast = useToast();
  const [changing, setChanging] = useState<DeductionState | null>(null);
  const { data, error, reload } = useLoad(() =>
    run<DeductionState[]>(sb.rpc('employee_deduction_state', { p_employee_id: employeeId, p_month: startOfMonth() })), [employeeId]);
  return (
    <Section title="Deductions" subtitle={`For ${fmtMonth(startOfMonth())}. Settings has the ones the organisation uses.`}>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : data.length === 0 ? <p className="text-sm text-muted">The organisation has every deduction switched off.</p> : (
        <ul className="divide-y divide-line/70 text-sm">
          {data.map(d => (
            <li key={d.code} className="flex items-center justify-between gap-3 py-2">
              <div>
                <span className="font-medium">{deductionLabel(d.code)}</span>
                {d.since && <div className="text-xs text-muted">{d.enabled ? 'On' : 'Off'} from {fmtMonth(d.since)}{d.note && ` · ${d.note}`}</div>}
              </div>
              <span className="flex items-center gap-2">
                {d.enabled ? <Badge tone="green">On</Badge> : <Badge>Off</Badge>}
                <Button size="sm" variant="ghost" onClick={() => setChanging(d)}>Switch {d.enabled ? 'off' : 'on'}</Button>
              </span>
            </li>
          ))}
        </ul>
      )}
      {changing && <SwitchModal state={changing} employeeId={employeeId} onClose={() => setChanging(null)}
        onSaved={async () => { setChanging(null); await reload(); toast('Saved'); }} />}
    </Section>
  );
}

function SwitchModal({ state, employeeId, onClose, onSaved }: {
  state: DeductionState; employeeId: string; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const [month, setMonth] = useState(startOfMonth().slice(0, 7));
  const [note, setNote] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!month) throw new Error('Choose the month it starts from');
    await run(sb.rpc('set_employee_deduction', {
      p_employee_id: employeeId, p_code: state.code, p_enabled: !state.enabled, p_from_month: `${month}-01`, p_note: note,
    }));
    await onSaved();
  });
  const verb = state.enabled ? 'off' : 'on';
  return (
    <Modal open title={`Switch ${verb} ${deductionLabel(state.code).toLowerCase()}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Switch {verb}</Button></>}>
      <ErrorNote error={error} />
      {state.enabled && <p className="mb-3 text-sm text-muted">Bills, advances and EMIs that are waiting stay unpaid until this is switched on again.</p>}
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="From payroll month"><input className="input" type="month" value={month} onChange={e => setMonth(e.target.value)} /></Field>
        <Field label="Note"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
      </div>
    </Modal>
  );
}
