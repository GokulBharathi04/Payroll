import { useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { Link } from '../lib/router';
import { addDays, fmtDate, fmtMoney, fmtNum, todayInIndia, toNum } from '../lib/format';
import { downloadCsv, fmtMonth } from '../lib/payroll';
import {
  attendanceTabs, canFixAttendance, dayLabel, fmtClock, fmtMinutes, indiaTime, leaveStep, loadDays, loadStaff, monthDays, needsAttention, REVIEW_REASONS,
  shiftLabel, STATUS, unpaidDays, waitingTotal, WEEKDAYS, weekday, workTimes, type AttendanceDay, type AttendanceTab, type DayStatus, type LeaveRequest, type LeaveWaiting, type Mark, type OtRequest, type Shift, type StaffMember,
} from '../lib/attendance';
import { canRunPayroll } from '../lib/access';
import { useAttendancePhoto } from '../lib/marking';
import AttendanceRequests from './AttendanceRequests';
import AttendancePlan from './AttendancePlan';
import AttendancePins from './AttendancePins';
import { WaitingCount } from '../components/Waiting';
import { Badge, Button, cx, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Notice, PageHeader, Section, Select, useToast } from '../components/ui';

export function MonthPicker({ value, onChange }: { value: string; onChange: (m: string) => void }) {
  const months = useMemo(() => {
    const [y, m] = todayInIndia().split('-').map(Number);
    return Array.from({ length: 12 }, (_, i) => { const d = new Date(Date.UTC(y, m - 1 - i, 1)); return d.toISOString().slice(0, 10); });
  }, []);
  return <Select className="w-44" value={value} onChange={onChange} options={months.map(m => ({ value: m, label: fmtMonth(m) }))} />;
}

export function RequestStatus({ status }: { status: 'requested' | 'approved' | 'rejected' | 'cancelled' }) {
  const s = { requested: ['amber', 'Waiting'], approved: ['green', 'Approved'], rejected: ['red', 'Not approved'], cancelled: ['grey', 'Cancelled'] } as const;
  return <Badge tone={s[status][0]}>{s[status][1]}</Badge>;
}

// How a leave request stands, with whom it waits for and any notes.
// Leave and overtime go through the same two steps.
export function LeaveStatus({ leave: l, waitsFor }: { leave: LeaveRequest | OtRequest; waitsFor?: LeaveWaiting['waits_for'] }) {
  const step = leaveStep(l, waitsFor);
  const granted = 'is_paid' in l ? (l.is_paid ? 'Paid' : 'Unpaid') : fmtMinutes(l.decided_minutes);
  return (
    <>
      <RequestStatus status={l.status} />{l.status === 'approved' && <span className="ml-2 inline-block whitespace-nowrap text-xs text-muted">{granted}</span>}
      {step && <div className="mt-1 text-xs text-muted">{step}</div>}
      {l.outlet_step_note && <div className="mt-1 text-xs text-muted">Outlet: {l.outlet_step_note}</div>}
      {l.decision_note && <div className="mt-1 text-xs text-muted">{l.decision_note}</div>}
    </>
  );
}

// The outlets a person can choose between, with "all" when there is more than one.
export function OutletPicker({ staff, value, onChange }: { staff: StaffMember[]; value: string; onChange: (v: string) => void }) {
  const { outlets } = useOrg();
  const ids = Array.from(new Set(staff.map(s => s.outlet_id)));
  if (ids.length < 2) return null;
  return <Select className="w-48" value={value} onChange={onChange} placeholder="All outlets" options={outlets.filter(o => ids.includes(o.id)).map(o => ({ value: o.id, label: o.name }))} />;
}

export default function Attendance({ tab }: { tab?: string }) {
  const { roles, waiting } = useOrg();
  const tabs = attendanceTabs(roles);
  const current: AttendanceTab = tabs.find(t => t.id === tab)?.id ?? 'today';
  return (
    <>
      <PageHeader title="Attendance" subtitle={canRunPayroll(roles) ? undefined : 'For your outlets'} />
      <nav className="mb-4 flex gap-1 overflow-x-auto border-b border-line">
        {tabs.map(t => (
          <Link key={t.id} to={t.id === 'today' ? '/attendance' : `/attendance/${t.id}`}
            className={cx('border-b-2 px-3 py-2 text-sm whitespace-nowrap', t.id === current ? 'border-teal font-medium text-ink' : 'border-transparent text-muted hover:text-ink')}>{t.label}{t.id === 'requests' && <WaitingCount n={waiting ? waitingTotal(waiting) : 0} />}</Link>
        ))}
      </nav>
      {current === 'today' && <DayView />}
      {current === 'month' && <MonthView />}
      {current === 'requests' && <AttendanceRequests />}
      {current === 'plan' && <AttendancePlan />}
      {current === 'pins' && <AttendancePins />}
      {current === 'overtime' && <OvertimeReport />}
    </>
  );
}

type Selected = { person: StaffMember; date: string };

function DayView() {
  const { org, outlets } = useOrg();
  const today = todayInIndia();
  const [date, setDate] = useState(today);
  const [outlet, setOutlet] = useState('');
  const [open, setOpen] = useState<Selected | null>(null);
  const { data: loaded, error, reload } = useLoad(async () => {
    const [staff, days, shifts] = await Promise.all([loadStaff(org.id, date, date), loadDays(org.id, date, date),
      run<Shift[]>(sb.from('shifts').select('*').eq('organisation_id', org.id))]);
    return { date, staff, days: new Map(days.map(d => [d.employee_id, d])), shifts: new Map(shifts.map(s => [s.id, s])) };
  }, [org.id, date]);
  const data = loaded?.date === date ? loaded : null;
  const staff = data?.staff.filter(s => !outlet || s.outlet_id === outlet) ?? [];
  const state = (s: StaffMember) => {
    const d = data?.days.get(s.employee_id);
    if (d) return <Badge tone={STATUS[d.status].tone}>{dayLabel(d)}</Badge>;
    return <span className="text-sm text-muted">{!s.shift_id ? 'No shift' : date >= today ? 'Not marked yet' : '—'}</span>;
  };
  const count = (f: (d: AttendanceDay | undefined) => boolean) => staff.filter(s => f(data?.days.get(s.employee_id))).length;
  return (
    <>
      <div className="mb-3 flex flex-wrap items-end gap-2">
        <Button variant="secondary" onClick={() => setDate(addDays(date, -1))} aria-label="Day before">‹</Button>
        <input className="input w-40" type="date" max={today} value={date} onChange={e => e.target.value && setDate(e.target.value)} aria-label="Day" />
        <Button variant="secondary" disabled={date >= today} onClick={() => setDate(addDays(date, 1))} aria-label="Day after">›</Button>
        {data && <OutletPicker staff={data.staff} value={outlet} onChange={setOutlet} />}
        {data && <p className="ml-auto text-sm text-muted">
          {count(d => d?.status === 'present' || d?.status === 'half_day')} present · {count(d => (d?.late_minutes ?? 0) > 0)} late · {count(d => (d?.pending_reviews ?? 0) > 0)} to review
        </p>}
      </div>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={staff} rowKey={s => s.employee_id} empty="No staff at your outlets" onRowClick={person => setOpen({ person, date })}
          columns={[
            { label: 'Name', render: s => <><span className="font-medium">{s.full_name}</span><div className="text-xs text-muted">{s.employee_no} · {s.designation ?? '—'}</div></> },
            { label: 'Status', render: s => { const d = data.days.get(s.employee_id); return <>{state(s)}
              {!!d?.pending_reviews && <div className="mt-1 text-xs text-amber-900">Needs a review</div>}{d?.no_out && <div className="mt-1 text-xs text-amber-900">No out mark</div>}</>; } },
            { label: 'In', render: s => fmtClock(data.days.get(s.employee_id)?.first_in ?? null) },
            { label: 'Out', render: s => fmtClock(data.days.get(s.employee_id)?.last_out ?? null) },
            { label: 'Late', num: true, render: s => { const m = data.days.get(s.employee_id)?.late_minutes; return m ? fmtMinutes(m) : '—'; } },
            { label: 'Shift', render: s => { const sh = s.shift_id && data.shifts.get(s.shift_id); return sh ? shiftLabel(sh) : '—'; } },
            { label: 'Outlet', render: s => outletName(outlets, s.outlet_id) },
          ]} />
      )}
      {open && <DayModal {...open} onClose={() => setOpen(null)} onChanged={reload} />}
    </>
  );
}

const CELL: Record<DayStatus, string> = {
  present: 'bg-green-50 text-green-800', half_day: 'bg-amber-50 text-amber-900', absent: 'bg-red-50 text-red-800', weekly_off: 'bg-slate-100 text-slate-700',
  holiday: 'bg-teal-wash text-teal-ink', paid_leave: 'bg-sky-50 text-sky-800', unpaid_leave: 'bg-red-50 text-red-800',
};

function MonthView() {
  const { org } = useOrg();
  const today = todayInIndia();
  const [month, setMonth] = useState(`${today.slice(0, 7)}-01`);
  const [outlet, setOutlet] = useState('');
  const [open, setOpen] = useState<Selected | null>(null);
  const dates = monthDays(month);
  const { data: loaded, error, reload } = useLoad(async () => {
    const last = dates[dates.length - 1];
    const [staff, days] = await Promise.all([loadStaff(org.id, month, last), loadDays(org.id, month, last)]);
    const byPerson = new Map<string, Map<string, AttendanceDay>>();
    for (const d of days) {
      if (!byPerson.has(d.employee_id)) byPerson.set(d.employee_id, new Map());
      byPerson.get(d.employee_id)!.set(d.work_date, d);
    }
    return { month, staff, days: byPerson };
  }, [org.id, month]);
  const data = loaded?.month === month ? loaded : null;
  const staff = data?.staff.filter(s => !outlet || s.outlet_id === outlet) ?? [];
  return (
    <>
      <div className="mb-3 flex flex-wrap items-end gap-2">
        <MonthPicker value={month} onChange={setMonth} />
        {data && <OutletPicker staff={data.staff} value={outlet} onChange={setOutlet} />}
      </div>
      <p className="mb-3 flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted">
        {(Object.keys(STATUS) as DayStatus[]).map(k => <span key={k}><span className={cx('mr-1 inline-block w-5 rounded text-center font-medium', CELL[k])}>{STATUS[k].short}</span>{STATUS[k].label}</span>)}
        <span><span className="mr-1 inline-block w-5 rounded bg-slate-100 text-center font-medium ring-2 ring-amber-400">O</span>Time off from Friday to Sunday</span>
        <span><span className="mr-1 font-semibold text-amber-900">!</span>Needs a check</span>
      </p>
      <ErrorNote error={error} />
      {!data ? !error && <Loading /> : staff.length === 0 ? <p className="text-sm text-muted">No staff at your outlets this month.</p> : (
        <div className="table-wrap">
          <table className="w-full border-separate border-spacing-0.5 p-1 text-xs">
            <thead>
              <tr>
                <th className="sticky left-0 z-10 bg-white px-2 text-left font-medium">Name</th>
                {dates.map(d => <th key={d} className={cx('min-w-5 font-medium', [5, 6, 0].includes(weekday(d)) ? 'text-ink' : 'text-muted')}><div>{WEEKDAYS[weekday(d)][0]}</div>{Number(d.slice(8))}</th>)}
                <th className="pr-3 pl-2 text-right font-medium">Unpaid</th>
              </tr>
            </thead>
            <tbody>
              {staff.map(s => {
                const days = data.days.get(s.employee_id);
                return (
                  <tr key={s.employee_id}>
                    <th className="sticky left-0 z-10 max-w-36 truncate bg-white px-2 text-left font-medium" title={s.full_name}>{s.full_name}</th>
                    {dates.map(date => {
                      const d = days?.get(date);
                      const flag = d && (d.pending_reviews > 0 || d.no_out);
                      const text = `${s.full_name}, ${fmtDate(date)}: ${d ? dayLabel(d) : 'nothing yet'}${flag ? ', needs a check' : ''}`;
                      return (
                        <td key={date} className="p-0">
                          <button type="button" title={text} aria-label={text} disabled={date > today || date < s.date_of_joining} onClick={() => setOpen({ person: s, date })}
                            className={cx('h-7 w-full min-w-5 rounded font-medium disabled:opacity-40', d ? CELL[d.status] : 'text-muted hover:bg-slate-50', d && needsAttention(d) && 'ring-2 ring-amber-400')}>
                            {d ? STATUS[d.status].short : '·'}{flag && <span className="text-amber-900">!</span>}
                          </button>
                        </td>
                      );
                    })}
                    <td className="pr-3 pl-2 text-right tabular-nums">{days ? fmtNum(unpaidDays([...days.values()])) : '—'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="mt-2 text-xs text-muted">Unpaid counts absences, unpaid leave and half of half days. Daily-wage staff are also not paid for weekly offs.</p>
      {open && <DayModal {...open} onClose={() => setOpen(null)} onChanged={reload} />}
    </>
  );
}

// One person's day: the marks with photo and place, a review, and corrections.
function DayModal({ person, date, onClose, onChanged }: Selected & { onClose: () => void; onChanged: () => Promise<void> }) {
  const { org, outlets, roles } = useOrg();
  const toast = useToast();
  const [form, setForm] = useState<'correct' | 'mark' | null>(null);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [days, marks, corrections] = await Promise.all([
      run<AttendanceDay[]>(sb.from('attendance_days').select('*').eq('employee_id', person.employee_id).eq('work_date', date)),
      run<Mark[]>(sb.from('attendance_marks').select('*').eq('employee_id', person.employee_id).eq('work_date', date).order('marked_at')),
      run<{ status: DayStatus; reason: string }[]>(sb.from('attendance_corrections').select('status, reason').eq('employee_id', person.employee_id).eq('work_date', date)),
    ]);
    return { day: days[0] as AttendanceDay | undefined, marks, correction: corrections[0] as { status: DayStatus; reason: string } | undefined };
  }, [org.id, person.employee_id, date]);
  const canFix = canFixAttendance(roles) && !person.is_me;
  const changed = async (msg: string) => { setForm(null); await Promise.all([reload(), onChanged()]); toast(msg); };
  const undo = () => act(async () => {
    await run(sb.rpc('correct_attendance_day', { p_employee_id: person.employee_id, p_date: date, p_status: null, p_first_in: null, p_last_out: null, p_reason: 'Correction taken back' }));
    await changed('Correction taken back');
  });
  const d = data?.day;
  return (
    <Modal open size="lg" title={`${person.full_name}, ${WEEKDAYS[weekday(date)]} ${fmtDate(date)}`} onClose={onClose}
      footer={canFix && !form ? <><Button variant="secondary" onClick={() => setForm('mark')}>Mark for them</Button><Button onClick={() => setForm('correct')}>Correct the day</Button></> : undefined}>
      <ErrorNote error={error ?? actError} />
      {!data ? !error && <Loading /> : <>
        {d ? (
          <p className="mb-3 flex flex-wrap items-center gap-2 text-sm">
            <Badge tone={STATUS[d.status].tone}>{dayLabel(d)}</Badge>
            {d.first_in && <span>{fmtClock(d.first_in)} to {fmtClock(d.last_out)}</span>}
            {d.worked_minutes !== null && <span>{fmtMinutes(d.worked_minutes)} worked</span>}
            {d.late_minutes > 0 && <span>{fmtMinutes(d.late_minutes)} late</span>}
            {d.extra_minutes > 0 && <span>{fmtMinutes(d.extra_minutes)} past the shift</span>}
            {d.ot_minutes > 0 && <span>{fmtMinutes(d.ot_minutes)} overtime approved</span>}
            <span className="text-muted">{outletName(outlets, d.outlet_id)}</span>
          </p>
        ) : <p className="mb-3 text-sm text-muted">Nothing for this day yet.</p>}
        {data.correction && <Notice>Corrected to {STATUS[data.correction.status].label.toLowerCase()}: {data.correction.reason}
          {canFix && <button type="button" className="ml-2 underline" disabled={busy} onClick={undo}>Take it back</button>}</Notice>}
        {d?.no_out && <Notice tone="warn">There is no out mark. Correct the day if they left early.</Notice>}
        {data.marks.length > 0 && <ul className="mb-3 divide-y divide-line rounded-lg border border-line">
          {data.marks.map(m => <MarkRow key={m.id} mark={m} canFix={canFix} onReviewed={() => changed('Saved')} />)}
        </ul>}
        {form === 'correct' && <CorrectForm person={person} date={date} onCancel={() => setForm(null)} onSaved={() => changed('Day corrected')} />}
        {form === 'mark' && <MarkForForm person={person} date={date} onCancel={() => setForm(null)} onSaved={() => changed('Marked')} />}
      </>}
    </Modal>
  );
}

export function MarkRow({ mark, canFix, name, onReviewed }: { mark: Mark; canFix: boolean; name?: string; onReviewed: () => Promise<void> }) {
  const { outlets, roles } = useOrg();
  const photo = useAttendancePhoto(canFixAttendance(roles) ? mark.photo_path : null);   // managers can’t open photos
  const [rejecting, setRejecting] = useState(false);
  const [reason, setReason] = useState('');
  const { busy, error, act } = useAction();
  const review = (approve: boolean) => act(async () => { await run(sb.rpc('review_mark', { p_mark_id: mark.id, p_approve: approve, p_reason: reason })); await onReviewed(); });
  const waiting = mark.review_status === 'needs_review';
  return (
    <li className="flex flex-wrap items-start gap-3 p-3 text-sm">
      {photo ? <a href={photo} target="_blank" rel="noreferrer"><img src={photo} alt={`Photo at ${fmtClock(mark.marked_at)}`} className="h-16 w-16 rounded object-cover" /></a>
        : <div className="flex h-16 w-16 items-center justify-center rounded bg-slate-100 text-center text-xs text-muted">{mark.photo_path ? 'Photo hidden' : 'No photo'}</div>}
      <div className="min-w-0 flex-1">
        {name && <p className="font-medium">{name}</p>}
        <p className={name ? undefined : 'font-medium'}>{mark.kind === 'in' ? 'In' : 'Out'} at {fmtClock(mark.marked_at)}{name && `, ${fmtDate(mark.work_date)}`}</p>
        <p className="text-muted">{outletName(outlets, mark.outlet_id)}
          {mark.distance_m !== null && `, ${fmtNum(mark.distance_m, 0)} m away`}{mark.accuracy_m !== null && `, exact to ${fmtNum(mark.accuracy_m, 0)} m`}
          {mark.source === 'device' && '. On the outlet phone'}{mark.source === 'supervisor' && `. Marked for them: ${mark.note}`}</p>
        {mark.review_reason && <p className={waiting ? 'text-amber-900' : 'text-muted'}>{REVIEW_REASONS[mark.review_reason]}
          {!waiting && `. ${mark.review_status === 'approved' ? 'Approved' : 'Rejected'}${mark.review_note ? `: ${mark.review_note}` : ''}`}</p>}
        <ErrorNote error={error} />
        {rejecting && <div className="mt-2 flex flex-wrap gap-2">
          <input className="input w-56" placeholder="Why it is rejected" aria-label="Why it is rejected" value={reason} onChange={e => setReason(e.target.value)} autoFocus />
          <Button size="sm" variant="danger" busy={busy} onClick={() => review(false)}>Reject</Button>
          <Button size="sm" variant="secondary" onClick={() => setRejecting(false)}>Back</Button>
        </div>}
      </div>
      {waiting && canFix && !rejecting && <div className="flex gap-2">
        <Button size="sm" variant="secondary" onClick={() => setRejecting(true)}>Reject</Button>
        <Button size="sm" busy={busy} onClick={() => review(true)}>Approve</Button>
      </div>}
    </li>
  );
}

type FormProps = { person: StaffMember; date: string; onCancel: () => void; onSaved: () => Promise<void> };

function CorrectForm({ person, date, onCancel, onSaved }: FormProps) {
  const { roles } = useOrg();
  const statuses: DayStatus[] = ['present', 'half_day', 'absent', ...(canRunPayroll(roles) ? ['paid_leave' as const, 'unpaid_leave' as const] : [])];
  const [status, setStatus] = useState<DayStatus>('present');
  const [first, setFirst] = useState('');
  const [last, setLast] = useState('');
  const [reason, setReason] = useState('');
  const { busy, error, act } = useAction();
  const worked = status === 'present' || status === 'half_day';
  const save = () => act(async () => {
    const t = worked ? workTimes(date, first, last) : { first: null, last: null };
    if (!reason.trim()) throw new Error('Give the reason');
    await run(sb.rpc('correct_attendance_day', { p_employee_id: person.employee_id, p_date: date, p_status: status, p_first_in: t.first, p_last_out: t.last, p_reason: reason }));
    await onSaved();
  });
  return (
    <div className="rounded-lg border border-line p-3">
      <h3 className="mb-2 text-sm font-semibold">Correct the day</h3>
      <ErrorNote error={error} />
      <FormGrid cols={3}>
        <Field label="Counts as"><Select value={status} onChange={v => setStatus(v as DayStatus)} options={statuses.map(s => ({ value: s, label: STATUS[s].label }))} /></Field>
        {worked && <><Field label="In (optional)"><input className="input" type="time" value={first} onChange={e => setFirst(e.target.value)} /></Field>
          <Field label="Out (optional)"><input className="input" type="time" value={last} onChange={e => setLast(e.target.value)} /></Field></>}
        <Field label="Reason" className="sm:col-span-3"><input className="input" value={reason} onChange={e => setReason(e.target.value)} /></Field>
      </FormGrid>
      <div className="mt-3 flex justify-end gap-2"><Button variant="secondary" onClick={onCancel}>Back</Button><Button busy={busy} onClick={save}>Save</Button></div>
    </div>
  );
}

function MarkForForm({ person, date, onCancel, onSaved }: FormProps) {
  const [kind, setKind] = useState('in');
  const [time, setTime] = useState('');
  const [nextDay, setNextDay] = useState('no');
  const [note, setNote] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!time) throw new Error('Give the time');
    await run(sb.rpc('supervisor_mark_attendance', { p_employee_id: person.employee_id, p_kind: kind, p_at: indiaTime(date, time, nextDay === 'yes'), p_note: note }));
    await onSaved();
  });
  return (
    <div className="rounded-lg border border-line p-3">
      <h3 className="mb-2 text-sm font-semibold">Mark for them</h3>
      <ErrorNote error={error} />
      <FormGrid cols={3}>
        <Field label="Mark"><Select value={kind} onChange={setKind} options={[{ value: 'in', label: 'In' }, { value: 'out', label: 'Out' }]} /></Field>
        <Field label="Time"><input className="input" type="time" value={time} onChange={e => setTime(e.target.value)} /></Field>
        <Field label="On"><Select value={nextDay} onChange={setNextDay} options={[{ value: 'no', label: fmtDate(date) }, { value: 'yes', label: `${fmtDate(addDays(date, 1))} (after midnight)` }]} /></Field>
        <Field label="Why they couldn’t mark" className="sm:col-span-3"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
      </FormGrid>
      <div className="mt-3 flex justify-end gap-2"><Button variant="secondary" onClick={onCancel}>Back</Button><Button busy={busy} onClick={save}>Save</Button></div>
    </div>
  );
}

type OvertimeRow = { employee_id: string; employee_no: string; full_name: string; outlet_id: string; ot_minutes: number; extra_days: number; hourly_rate: number | null; amount: number | null };

function OvertimeReport() {
  const { org, outlets } = useOrg();
  const [month, setMonth] = useState(`${todayInIndia().slice(0, 7)}-01`);
  const { data: loaded, error } = useLoad(async () => {
    const [rows, settings] = await Promise.all([
      run<OvertimeRow[]>(sb.rpc('overtime_report', { p_organisation_id: org.id, p_month: month })),
      run<{ ot_in_payroll: boolean; attendance_from: string | null }>(sb.from('organisation_settings').select('ot_in_payroll, attendance_from').eq('organisation_id', org.id).single()),
    ]);
    return { month, rows, onPayslips: settings.ot_in_payroll && settings.attendance_from !== null && settings.attendance_from <= month };
  }, [org.id, month]);
  const data = loaded?.month === month ? loaded : null;
  const save = () => data && downloadCsv(`overtime-${month.slice(0, 7)}.csv`, [
    ['Employee no', 'Name', 'Outlet', 'Overtime hours', 'Days worked on a day off', 'Rate an hour', 'Overtime amount'],
    ...data.rows.map(r => [r.employee_no, r.full_name, outletName(outlets, r.outlet_id), (r.ot_minutes / 60).toFixed(2), r.extra_days, r.hourly_rate, r.amount]),
  ]);
  return (
    <Section title={`Overtime in ${fmtMonth(month)}`} subtitle="Approved overtime, and days worked on a weekly off or holiday"
      actions={<><MonthPicker value={month} onChange={setMonth} /><Button variant="secondary" disabled={!data?.rows.length} onClick={save}>Download CSV</Button></>}>
      <ErrorNote error={error} />
      {data && <Notice>{data.onPayslips ? 'Approved overtime also goes on the payslips, unless other hours were typed in there.' : 'This overtime isn’t on the payslips. Pay it separately.'} Days worked on a day off are listed, not paid.</Notice>}
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.rows} rowKey={r => r.employee_id} empty="No overtime this month"
          columns={[
            { label: 'Name', render: r => <><span className="font-medium">{r.full_name}</span><div className="text-xs text-muted">{r.employee_no}</div></> },
            { label: 'Outlet', render: r => outletName(outlets, r.outlet_id) },
            { label: 'Overtime', num: true, render: r => fmtMinutes(r.ot_minutes) },
            { label: 'Days on a day off', num: true, render: r => r.extra_days },
            { label: 'Rate an hour', num: true, render: r => r.hourly_rate === null ? 'No rate set' : fmtMoney(r.hourly_rate) },
            { label: 'Amount', num: true, render: r => r.amount === null ? '—' : fmtMoney(r.amount) },
          ]}
          footer={<tr className="font-semibold"><td colSpan={5}>Total</td><td className="num">{fmtMoney(data.rows.reduce((n, r) => n + toNum(r.amount), 0))}</td></tr>} />
      )}
    </Section>
  );
}
