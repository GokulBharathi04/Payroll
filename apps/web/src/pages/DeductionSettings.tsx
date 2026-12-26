import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { COMMON_DEDUCTIONS, deductionLabel, type OrgSettings } from '../lib/deductions';
import { Button, Checkbox, ErrorNote, Field, Loading, Section, useToast } from '../components/ui';

// Which deductions the organisation uses. Off here means off for everyone.
export default function DeductionSettings() {
  const { org, roles } = useOrg();
  const toast = useToast();
  const owner = roles.includes('owner');
  const [on, setOn] = useState<string[]>([]);
  const [dueDay, setDueDay] = useState('10');
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [settings, rules] = await Promise.all([
      run<OrgSettings>(sb.from('organisation_settings').select('*').eq('organisation_id', org.id).single()),
      run<{ employee_switch: string }[]>(sb.from('salary_rules').select('employee_switch').eq('organisation_id', org.id).not('employee_switch', 'is', null)),
    ]);
    return { settings, codes: Array.from(new Set([...COMMON_DEDUCTIONS, ...settings.deductions_enabled, ...rules.map(r => r.employee_switch)])) };
  }, [org.id]);
  useEffect(() => {
    if (data) { setOn(data.settings.deductions_enabled); setDueDay(String(data.settings.chit_desk_due_day)); }
  }, [data]);

  const save = () => act(async () => {
    const day = Number(dueDay);
    if (!Number.isInteger(day) || day < 1 || day > 28) throw new Error('The chit due day is a number from 1 to 28');
    await run(sb.from('organisation_settings').update({ deductions_enabled: on, chit_desk_due_day: day }).eq('organisation_id', org.id));
    await reload();
    toast('Saved. Payrolls that aren’t approved need calculating again.');
  });

  return (
    <Section title="Deductions" subtitle={owner ? 'Switch off what you don’t deduct from salaries. Single employees can be switched off on their own page.' : 'Only the owner can change these'}>
      <ErrorNote error={error ?? actError} />
      {!data ? !error && <Loading /> : (
        <div className="space-y-4">
          <div className="flex flex-wrap gap-x-5 gap-y-2">
            {data.codes.map(c => (
              <Checkbox key={c} label={deductionLabel(c)} checked={on.includes(c)} disabled={!owner}
                onChange={v => setOn(list => (v ? [...list, c] : list.filter(x => x !== c)))} />
            ))}
          </div>
          <Field label="Chit EMIs are due by day" hint="EMIs not paid by this day of the month show as overdue" className="w-56">
            <input className="input" type="number" min={1} max={28} value={dueDay} disabled={!owner} onChange={e => setDueDay(e.target.value)} />
          </Field>
          {owner && <Button busy={busy} onClick={save}>Save</Button>}
        </div>
      )}
    </Section>
  );
}
