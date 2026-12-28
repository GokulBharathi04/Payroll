import { useEffect, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { todayInIndia } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import type { OrgSettings } from '../lib/deductions';
import { Button, Checkbox, ErrorNote, Field, FormGrid, Loading, Section, Select, useToast } from '../components/ui';

type Form = Pick<OrgSettings, 'attendance_from' | 'photo_required' | 'review_accuracy_m' | 'daily_paid_holidays' | 'ot_in_payroll' | 'photo_retention_days' | 'remind_before_start_min' | 'remind_after_start_min' | 'remind_after_end_min'>;

// Reminder timings: [setting, label, longest]. Empty = off.
const REMINDERS = [
  ['remind_before_start_min', 'Before a shift starts', 60], ['remind_after_start_min', 'Not marked in after the start', 120], ['remind_after_end_min', 'Not marked out after the end', 180],
] as const;

// How attendance is taken and how it reaches payroll.
export default function AttendanceSettings() {
  const { org, roles, outlets } = useOrg();
  const toast = useToast();
  const owner = roles.includes('owner');
  const [f, setF] = useState<Form | null>(null);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(() => run<OrgSettings>(sb.from('organisation_settings').select('*').eq('organisation_id', org.id).single()), [org.id]);
  useEffect(() => {
    if (data) setF({ attendance_from: data.attendance_from, photo_required: data.photo_required, review_accuracy_m: data.review_accuracy_m, daily_paid_holidays: data.daily_paid_holidays, ot_in_payroll: data.ot_in_payroll, photo_retention_days: data.photo_retention_days,
      remind_before_start_min: data.remind_before_start_min, remind_after_start_min: data.remind_after_start_min, remind_after_end_min: data.remind_after_end_min });
  }, [data]);
  const set = (v: Partial<Form>) => setF(p => p && { ...p, ...v });
  const [y, m] = todayInIndia().split('-').map(Number);
  const months = [0, 1, 2].map(n => new Date(Date.UTC(y, m - 1 + n, 1)).toISOString().slice(0, 10));
  if (data?.attendance_from && !months.includes(data.attendance_from)) months.unshift(data.attendance_from);
  const noPlace = outlets.filter(o => o.is_active && o.latitude === null).map(o => o.name);
  const save = () => act(async () => {
    if (!f) return;
    if (!Number.isInteger(f.review_accuracy_m) || f.review_accuracy_m < 10 || f.review_accuracy_m > 1000) throw new Error('How exact the location must be is 10 to 1,000 metres');
    if (!Number.isInteger(f.photo_retention_days) || f.photo_retention_days < 60 || f.photo_retention_days > 365) throw new Error('Photos are kept for 60 to 365 days');
    for (const [k, label, max] of REMINDERS) {
      const v = f[k];
      if (v !== null && (!Number.isInteger(v) || v < 5 || v > max)) throw new Error(`${label}: 5 to ${max} minutes, or empty for no reminder`);
    }
    const changesPay = (['attendance_from', 'daily_paid_holidays', 'ot_in_payroll'] as const).some(k => f[k] !== data?.[k]);
    await run(sb.from('organisation_settings').update(f).eq('organisation_id', org.id));
    await reload();
    toast(changesPay ? 'Saved. Payrolls that aren’t approved need calculating again.' : 'Saved');
  });
  return (
    <Section title="Attendance" subtitle={owner ? 'Shifts, days off and holidays are on the Attendance page' : 'Only the owner can change these'}>
      <ErrorNote error={error ?? actError} />
      {!f ? !error && <Loading /> : (
        <div className="space-y-4">
          <FormGrid cols={2}>
            <Field label="Payroll uses attendance from" hint="Before this month, unpaid days and overtime are typed in or uploaded. People without a shift are always typed in.">
              <Select value={f.attendance_from ?? ''} disabled={!owner} onChange={v => set({ attendance_from: v || null })} placeholder="Not used" options={months.map(x => ({ value: x, label: fmtMonth(x) }))} />
            </Field>
            <Field label="Location must be exact to (metres)" hint="A weaker location waits for the supervisor">
              <input className="input" type="number" min={10} max={1000} value={f.review_accuracy_m} disabled={!owner} onChange={e => set({ review_accuracy_m: Number(e.target.value) })} />
            </Field>
            <Field label="Keep photos for (days)" hint="Older photos are deleted every night. The times stay.">
              <input className="input" type="number" min={60} max={365} value={f.photo_retention_days} disabled={!owner} onChange={e => set({ photo_retention_days: Number(e.target.value) })} />
            </Field>
          </FormGrid>
          <div className="flex flex-col gap-2">
            <Checkbox label="Take a photo with every mark" checked={f.photo_required} disabled={!owner} onChange={v => set({ photo_required: v })} />
            <Checkbox label="Pay daily-wage staff for holidays" checked={f.daily_paid_holidays} disabled={!owner} onChange={v => set({ daily_paid_holidays: v })} />
            <Checkbox label="Put approved overtime on payslips (off: pay it separately from the overtime report)" checked={f.ot_in_payroll} disabled={!owner} onChange={v => set({ ot_in_payroll: v })} />
          </div>
          <div>
            <h3 className="mb-1 text-sm font-semibold">Reminders (minutes)</h3>
            <p className="mb-2 text-sm text-muted">Sent to people who turned them on. Supervisors are told who hasn’t marked in. Leave one empty to switch it off.</p>
            <FormGrid cols={3}>
              {REMINDERS.map(([k, label, max]) => (
                <Field key={k} label={label}>
                  <input className="input" type="number" min={5} max={max} value={f[k] ?? ''} disabled={!owner} onChange={e => set({ [k]: e.target.value === '' ? null : Number(e.target.value) })} />
                </Field>
              ))}
            </FormGrid>
          </div>
          {noPlace.length > 0 && <p className="text-sm text-amber-900">No location set for {noPlace.join(', ')}. Until you add it under Outlets, every mark there waits for a check.</p>}
          {owner && <Button busy={busy} onClick={save}>Save</Button>}
        </div>
      )}
    </Section>
  );
}
