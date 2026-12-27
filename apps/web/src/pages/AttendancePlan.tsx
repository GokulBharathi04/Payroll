import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { addDays, fmtDate, todayInIndia } from '../lib/format';
import { canRunPayroll } from '../lib/access';
import { fmtMinutes, loadStaff, shiftLabel, WEEKDAYS, weekday, weekStart, type Holiday, type Shift, type StaffMember } from '../lib/attendance';
import { OutletPicker } from './Attendance';
import { Badge, Button, Checkbox, cx, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Section, Select, useToast } from '../components/ui';

// The outlets the signed-in person plans for: all of them for the owner and payroll, their own for a supervisor.
function usePlannedOutlets() {
  const { org, outlets, roles, userId } = useOrg();
  const all = canRunPayroll(roles);
  const { data } = useLoad(async () => all ? null
    : (await run<{ outlet_id: string }[]>(sb.from('member_outlets').select('outlet_id').eq('organisation_id', org.id).eq('user_id', userId))).map(m => m.outlet_id), [org.id, userId, all]);
  const options = outlets.filter(o => o.is_active && (all || data?.includes(o.id))).map(o => ({ value: o.id, label: o.name }));
  return { options: all ? [{ value: '', label: 'All outlets' }, ...options] : options, canPlan: (id: string | null) => all || (id !== null && !!data?.includes(id)) };
}

export default function AttendancePlan() {
  const { org } = useOrg();
  const { data: shifts, error, reload } = useLoad(() => run<Shift[]>(sb.from('shifts').select('*').eq('organisation_id', org.id).order('name')), [org.id]);
  return (
    <>
      <ErrorNote error={error} />
      {!shifts ? !error && <Loading /> : <>
        <WeekPlan shifts={shifts} />
        <Shifts shifts={shifts} onChanged={reload} />
        <Holidays />
      </>}
    </>
  );
}

function WeekPlan({ shifts }: { shifts: Shift[] }) {
  const { org, outlets } = useOrg();
  const toast = useToast();
  const [week, setWeek] = useState(weekStart(todayInIndia()));
  const [outlet, setOutlet] = useState('');
  const [editing, setEditing] = useState<StaffMember | null>(null);
  const { busy, error: actError, act } = useAction();
  const { data: loaded, error, reload } = useLoad(async () => {
    const end = addDays(week, 6);
    const [staff, offs] = await Promise.all([
      loadStaff(org.id, week, end),
      run<{ employee_id: string; off_date: string }[]>(sb.from('off_days').select('employee_id, off_date').eq('organisation_id', org.id).gte('off_date', week).lte('off_date', end)),
    ]);
    return { week, staff, offs: new Map(offs.map(o => [o.employee_id, o.off_date])) };
  }, [org.id, week]);
  const data = loaded?.week === week ? loaded : null;
  const byId = new Map(shifts.map(s => [s.id, s]));
  const setOff = (s: StaffMember, day: string) => act(async () => {
    await run(sb.rpc('set_week_off', { p_employee_id: s.employee_id, p_week: week, p_off_date: day || null }));
    await reload();
    toast(day ? `${s.full_name} is off on ${WEEKDAYS[weekday(day)]}` : 'Plan taken away');
  });
  return (
    <Section title={`Week of ${fmtDate(week)}`} subtitle="Who works which shift, and their weekly off"
      actions={<>
        {data && <OutletPicker staff={data.staff} value={outlet} onChange={setOutlet} />}
        <Button size="sm" variant="secondary" onClick={() => setWeek(addDays(week, -7))}>Week before</Button>
        <Button size="sm" variant="secondary" onClick={() => setWeek(addDays(week, 7))}>Week after</Button>
      </>}>
      <ErrorNote error={error ?? actError} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.staff.filter(s => !outlet || s.outlet_id === outlet)} rowKey={s => s.employee_id} empty="No staff at your outlets"
          columns={[
            { label: 'Name', render: s => <><span className="font-medium">{s.full_name}</span><div className="text-xs text-muted">{s.employee_no} · {outletName(outlets, s.outlet_id)}</div></> },
            { label: 'Shift', render: s => { const sh = s.shift_id && byId.get(s.shift_id); return sh ? shiftLabel(sh) : <span className="text-muted">No shift, so not tracked</span>; } },
            { label: 'Usual day off', render: s => s.usual_off_day === null ? '—' : WEEKDAYS[s.usual_off_day] },
            { label: 'Off this week', render: s => {
              const off = data.offs.get(s.employee_id) ?? '';
              const busyDay = off && [5, 6, 0].includes(weekday(off));
              return <>
                <select className={cx('input w-44', busyDay && 'border-amber-400')} aria-label={`Day off for ${s.full_name}`} value={off} disabled={busy || !s.shift_id || s.is_me} onChange={e => void setOff(s, e.target.value)}>
                  <option value="">{s.usual_off_day === null ? 'Not planned' : `Usual (${WEEKDAYS[s.usual_off_day]})`}</option>
                  {Array.from({ length: 7 }, (_, i) => addDays(week, i)).map(d => <option key={d} value={d}>{WEEKDAYS[weekday(d)]} {Number(d.slice(8))}</option>)}
                </select>
                {busyDay && <div className="mt-1 text-xs text-amber-900">A busy day</div>}
              </>;
            } },
            { label: '', className: 'text-right', render: s => !s.is_me && <Button size="sm" variant="ghost" onClick={() => setEditing(s)}>{s.shift_id ? 'Change shift' : 'Give a shift'}</Button> },
          ]} />
      )}
      <p className="mt-2 text-xs text-muted">With no day off planned and no usual one, the first day a person doesn’t come in the week counts as their weekly off.</p>
      {editing && <ScheduleModal person={editing} shifts={shifts.filter(s => s.is_active && (!s.outlet_id || s.outlet_id === editing.outlet_id))} onClose={() => setEditing(null)}
        onSaved={async () => { setEditing(null); await reload(); toast('Shift saved'); }} />}
    </Section>
  );
}

function ScheduleModal({ person, shifts, onClose, onSaved }: { person: StaffMember; shifts: Shift[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const today = todayInIndia();
  const [shift, setShift] = useState(shifts.some(s => s.id === person.shift_id) ? person.shift_id! : '');
  const stop = shift === 'none';
  const [off, setOff] = useState(person.usual_off_day === null ? '' : String(person.usual_off_day));
  const [from, setFrom] = useState(person.date_of_joining > today ? person.date_of_joining : today);
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!shift) throw new Error('Choose a shift');
    if (!from) throw new Error('Give the date it starts');
    await run(sb.rpc('set_schedule', { p_employee_id: person.employee_id, p_shift_id: stop ? null : shift, p_from: from, p_usual_off_day: stop || off === '' ? null : Number(off) }));
    await onSaved();
  });
  return (
    <Modal open title={`Shift for ${person.full_name}`} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      {shifts.length === 0 && !person.shift_id ? <p className="text-sm">Add a shift for this outlet first.</p> : (
        <FormGrid cols={2}>
          <Field label="Shift" className="sm:col-span-2"><Select value={shift} onChange={setShift} placeholder="Choose" options={[...shifts.map(s => ({ value: s.id, label: shiftLabel(s) })), ...(person.shift_id ? [{ value: 'none', label: 'No shift, stop tracking' }] : [])]} /></Field>
          {!stop && <Field label="Usual day off"><Select value={off} onChange={setOff} placeholder="Changes every week" options={WEEKDAYS.map((d, i) => ({ value: String(i), label: d }))} /></Field>}
          <Field label="From" hint={stop ? 'From this date their unpaid days are typed in' : 'Days without a mark from this date count as absent'}><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
        </FormGrid>
      )}
    </Modal>
  );
}

function Shifts({ shifts, onChanged }: { shifts: Shift[]; onChanged: () => Promise<void> }) {
  const { outlets } = useOrg();
  const toast = useToast();
  const { options, canPlan } = usePlannedOutlets();
  const [editing, setEditing] = useState<Shift | 'new' | null>(null);
  return (
    <Section title="Shifts" actions={<Button size="sm" variant="secondary" disabled={!options.length} onClick={() => setEditing('new')}>Add shift</Button>}>
      <DataTable rows={shifts} rowKey={s => s.id} empty="No shifts yet. Add one, then give it to your staff."
        columns={[
          { label: 'Shift', render: s => <span className="font-medium">{shiftLabel(s)}</span> },
          { label: 'Outlet', render: s => outletName(outlets, s.outlet_id) },
          { label: 'Break', num: true, render: s => fmtMinutes(s.break_minutes) },
          { label: 'Late after', num: true, render: s => fmtMinutes(s.grace_minutes) },
          { label: 'Half day below', num: true, render: s => fmtMinutes(s.half_day_minutes) },
          { label: 'Status', render: s => s.is_active ? <Badge tone="green">In use</Badge> : <Badge>Stopped</Badge> },
          { label: '', className: 'text-right', render: s => canPlan(s.outlet_id) && <Button size="sm" variant="ghost" onClick={() => setEditing(s)}>Edit</Button> },
        ]} />
      {editing && <ShiftModal shift={editing === 'new' ? null : editing} outlets={options} onClose={() => setEditing(null)}
        onSaved={async () => { setEditing(null); await onChanged(); toast('Shift saved'); }} />}
    </Section>
  );
}

function ShiftModal({ shift, outlets, onClose, onSaved }: { shift: Shift | null; outlets: { value: string; label: string }[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const [f, setF] = useState({
    name: shift?.name ?? '', outlet: shift ? shift.outlet_id ?? '' : outlets[0].value, start: shift?.start_time.slice(0, 5) ?? '', end: shift?.end_time.slice(0, 5) ?? '',
    rest: String(shift?.break_minutes ?? 0), grace: String(shift?.grace_minutes ?? 10), half: shift?.half_day_minutes ? String(shift.half_day_minutes / 60) : '',
  });
  const [active, setActive] = useState(shift?.is_active ?? true);
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!f.name.trim()) throw new Error('Give the shift a name');
    if (!f.start || !f.end) throw new Error('Give the start and end times');
    const [rest, grace, half] = [Number(f.rest), Number(f.grace), f.half === '' ? null : Math.round(Number(f.half) * 60)];
    if (!Number.isInteger(rest) || rest < 0 || rest > 600) throw new Error('The break is 0 to 600 minutes');
    if (!Number.isInteger(grace) || grace < 0 || grace > 240) throw new Error('Late after is 0 to 240 minutes');
    if (half !== null && !(half >= 1 && half <= 1440)) throw new Error('Half day is a number of hours up to 24');
    await run(sb.rpc('save_shift', {
      p_id: shift?.id ?? null, p_organisation_id: org.id, p_outlet_id: f.outlet || null, p_name: f.name, p_start: f.start, p_end: f.end,
      p_break_minutes: rest, p_grace_minutes: grace, p_half_day_minutes: half, p_is_active: active,
    }));
    await onSaved();
  });
  return (
    <Modal open title={shift ? 'Edit shift' : 'Add shift'} onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Name"><input className="input" value={f.name} onChange={e => set('name')(e.target.value)} placeholder="Evening" autoFocus /></Field>
        <Field label="Outlet"><Select value={f.outlet} onChange={set('outlet')} options={outlets} /></Field>
        <Field label="Starts"><input className="input" type="time" value={f.start} onChange={e => set('start')(e.target.value)} /></Field>
        <Field label="Ends" hint={f.start && f.end && f.end < f.start ? 'The next morning' : undefined}><input className="input" type="time" value={f.end} onChange={e => set('end')(e.target.value)} /></Field>
        <Field label="Break (minutes)" hint="Taken off the hours worked"><input className="input" type="number" min={0} value={f.rest} onChange={e => set('rest')(e.target.value)} /></Field>
        <Field label="Late after (minutes)"><input className="input" type="number" min={0} value={f.grace} onChange={e => set('grace')(e.target.value)} /></Field>
        <Field label="Half day below (hours)" hint="Leave empty to never count half days"><input className="input" type="number" min={0} step="0.5" value={f.half} onChange={e => set('half')(e.target.value)} /></Field>
        {shift && <div className="flex items-center"><Checkbox label="In use" checked={active} onChange={setActive} /></div>}
      </FormGrid>
    </Modal>
  );
}

function Holidays() {
  const { org, outlets } = useOrg();
  const toast = useToast();
  const { options, canPlan } = usePlannedOutlets();
  const [adding, setAdding] = useState(false);
  const [removing, setRemoving] = useState<Holiday | null>(null);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(() => run<Holiday[]>(sb.from('holidays').select('id, outlet_id, holiday_date, name').eq('organisation_id', org.id)
    .gte('holiday_date', addDays(todayInIndia(), -62)).order('holiday_date')), [org.id]);
  const remove = (h: Holiday) => act(async () => { await run(sb.rpc('delete_holiday', { p_id: h.id })); setRemoving(null); await reload(); toast('Holiday removed'); });
  return (
    <Section title="Holidays" actions={<Button size="sm" variant="secondary" disabled={!options.length} onClick={() => setAdding(true)}>Add holiday</Button>}>
      <ErrorNote error={error ?? (removing ? null : actError)} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data} rowKey={h => h.id} empty="No holidays added"
          columns={[
            { label: 'Date', render: h => <><span className="font-medium">{fmtDate(h.holiday_date)}</span><div className="text-xs text-muted">{WEEKDAYS[weekday(h.holiday_date)]}</div></> },
            { label: 'Holiday', render: h => h.name },
            { label: 'Outlet', render: h => outletName(outlets, h.outlet_id) },
            { label: '', className: 'text-right', render: h => canPlan(h.outlet_id) && <Button size="sm" variant="ghost" onClick={() => setRemoving(h)}>Remove</Button> },
          ]} />
      )}
      {adding && <HolidayModal outlets={options} onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await reload(); toast('Holiday added'); }} />}
      {removing && <Modal open title={`Remove ${removing.name}?`} onClose={() => setRemoving(null)}
        footer={<><Button variant="secondary" onClick={() => setRemoving(null)}>Back</Button><Button variant="danger" busy={busy} onClick={() => remove(removing)}>Remove holiday</Button></>}>
        <ErrorNote error={actError} />
        <p className="text-sm">People who didn’t work on {fmtDate(removing.holiday_date)} will count as absent or on their weekly off.</p>
      </Modal>}
    </Section>
  );
}

function HolidayModal({ outlets, onClose, onSaved }: { outlets: { value: string; label: string }[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const { org } = useOrg();
  const [date, setDate] = useState('');
  const [name, setName] = useState('');
  const [outlet, setOutlet] = useState(outlets[0].value);
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!date) throw new Error('Give the date');
    if (!name.trim()) throw new Error('Give the holiday a name');
    await run(sb.rpc('save_holiday', { p_organisation_id: org.id, p_outlet_id: outlet || null, p_date: date, p_name: name }));
    await onSaved();
  });
  return (
    <Modal open title="Add holiday" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Add</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="Date"><input className="input" type="date" value={date} onChange={e => setDate(e.target.value)} /></Field>
        <Field label="Outlet"><Select value={outlet} onChange={setOutlet} options={outlets} /></Field>
        <Field label="Name" className="sm:col-span-2"><input className="input" value={name} onChange={e => setName(e.target.value)} placeholder="Pongal" /></Field>
      </FormGrid>
    </Modal>
  );
}
