import type { Role } from './types';
import type { Tone } from '../components/ui';
import { canRunPayroll } from './access';
import { addDays } from './format';
import { sb, run } from './supabase';

export type DayStatus = 'present' | 'half_day' | 'absent' | 'weekly_off' | 'holiday' | 'paid_leave' | 'unpaid_leave';
export type AttendanceDay = {
  employee_id: string; work_date: string; outlet_id: string; shift_id: string | null; status: DayStatus;
  first_in: string | null; last_out: string | null; worked_minutes: number | null; late_minutes: number; extra_minutes: number;
  ot_minutes: number; pending_reviews: number; on_off_day: boolean; no_out: boolean; is_corrected: boolean;
};
export type ReviewReason = 'no_location' | 'outlet_not_set' | 'weak_gps' | 'outside_area' | 'other_outlet';
export type Mark = {
  id: string; employee_id: string; outlet_id: string; work_date: string; kind: 'in' | 'out'; marked_at: string; source: 'web' | 'supervisor' | 'device';
  accuracy_m: number | null; distance_m: number | null; photo_path: string | null;
  review_status: 'ok' | 'needs_review' | 'approved' | 'rejected'; review_reason: ReviewReason | null; review_note: string | null; note: string | null;
};
export type Shift = {
  id: string; outlet_id: string | null; name: string; start_time: string; end_time: string; break_minutes: number; grace_minutes: number;
  half_day_minutes: number | null; is_active: boolean;
};
export type StaffMember = {
  employee_id: string; employee_no: string; full_name: string; designation: string | null; outlet_id: string; is_me: boolean;
  date_of_joining: string; date_of_leaving: string | null; shift_id: string | null; usual_off_day: number | null; schedule_from: string | null;
};
export type Holiday = { id: string; outlet_id: string | null; holiday_date: string; name: string };
type RequestStatus = 'requested' | 'approved' | 'rejected' | 'cancelled';
// A manager or supervisor of the outlet answers first, then the owner or payroll. For overtime they asked for themselves: not_needed.
type OutletStep = { outlet_step: 'waiting' | 'approved' | 'refused' | 'not_needed'; outlet_step_note: string | null };
export type OtRequest = OutletStep & {
  id: string; employee_id: string; outlet_id: string; work_date: string; minutes: number; reason: string; status: RequestStatus;
  requested_by: string | null; decided_minutes: number | null; decision_note: string | null;
};
export type LeaveRequest = OutletStep & {
  id: string; employee_id: string; outlet_id: string; from_date: string; to_date: string; reason: string; status: RequestStatus;
  is_paid: boolean | null; decision_note: string | null;
};
// From leave_waiting and ot_waiting: whom a waiting request waits for, and whether the signed-in person can take the outlet's step.
export type LeaveWaiting = { id: string; waits_for: 'outlet' | 'payroll'; can_review: boolean };
type LeaveState = Pick<LeaveRequest, 'status' | 'outlet_step'>;

export function leaveStep(l: LeaveState, waitsFor: LeaveWaiting['waits_for'] | undefined): string | null {
  if (l.status === 'rejected' && l.outlet_step === 'refused') return 'Refused at the outlet';
  if (l.status !== 'requested' || !waitsFor) return null;
  if (waitsFor === 'outlet') return 'With the manager or supervisor';
  return l.outlet_step === 'approved' ? 'Approved at the outlet, now with the owner or payroll' : 'With the owner or payroll';
}
// Payroll can't turn a refusal into a yes when the outlet refused it or never answered.
export const canChangeLeave = (l: LeaveState) =>
  l.status === 'approved' || (l.status === 'rejected' && (l.outlet_step === 'approved' || l.outlet_step === 'not_needed'));

const whoAnswers = (fn: 'leave_waiting' | 'ot_waiting', orgId: string) => run<LeaveWaiting[]>(sb.rpc(fn, { p_organisation_id: orgId }));
export const loadWaiting = async (fn: 'leave_waiting' | 'ot_waiting', orgId: string) => new Map((await whoAnswers(fn, orgId)).map(w => [w.id, w]));

// How many requests and marks the signed-in person can answer now, for the menu and the home page. Nobody answers their own.
export type WaitingForMe = { leave: number; ot: number; marks: number };
type OpenRequests = {
  leaves: Pick<LeaveRequest, 'id' | 'employee_id'>[]; waiting: LeaveWaiting[];
  ots: Pick<OtRequest, 'id' | 'employee_id'>[]; otWaiting: LeaveWaiting[]; marks: Pick<Mark, 'employee_id'>[];
};
export function waitingForMe(roles: Role[], myEmployeeId: string | null, r: OpenRequests): WaitingForMe {
  const notMine = (x: { employee_id: string }) => x.employee_id !== myEmployeeId;
  const payroll = canRunPayroll(roles);
  const mine = (requests: { id: string; employee_id: string }[], waiting: LeaveWaiting[]) => {
    const answer = new Set(waiting.filter(w => w.can_review || (payroll && w.waits_for === 'payroll')).map(w => w.id));
    return canSeeAttendance(roles) ? requests.filter(x => answer.has(x.id) && (!payroll || notMine(x))).length : 0;
  };
  return {
    leave: mine(r.leaves, r.waiting),
    ot: mine(r.ots, r.otWaiting),
    marks: canFixAttendance(roles) ? r.marks.filter(notMine).length : 0,
  };
}
export const waitingTotal = (w: WaitingForMe) => w.leave + w.ot + w.marks;
export function waitingText(w: WaitingForMe): string | null {
  const parts = [
    w.leave && `${w.leave} leave request${w.leave === 1 ? '' : 's'}`,
    w.ot && `${w.ot} overtime request${w.ot === 1 ? '' : 's'}`,
    w.marks && `${w.marks} mark${w.marks === 1 ? '' : 's'} to check`,
  ].filter(Boolean);
  return parts.length === 0 ? null : parts.length === 1 ? String(parts[0]) : `${parts.slice(0, -1).join(', ')} and ${parts[parts.length - 1]}`;
}
export async function loadWaitingForMe(orgId: string, roles: Role[], myEmployeeId: string | null): Promise<WaitingForMe> {
  if (!canSeeAttendance(roles)) return { leave: 0, ot: 0, marks: 0 };
  const [leaves, waiting, ots, otWaiting, marks] = await Promise.all([
    run<OpenRequests['leaves']>(sb.from('leave_requests').select('id, employee_id').eq('organisation_id', orgId).eq('status', 'requested')),
    whoAnswers('leave_waiting', orgId),
    run<OpenRequests['ots']>(sb.from('ot_requests').select('id, employee_id').eq('organisation_id', orgId).eq('status', 'requested')),
    whoAnswers('ot_waiting', orgId),
    run<OpenRequests['marks']>(sb.from('attendance_marks').select('employee_id').eq('organisation_id', orgId).eq('review_status', 'needs_review')),
  ]);
  return waitingForMe(roles, myEmployeeId, { leaves, waiting, ots, otWaiting, marks });
}

export const STATUS: Record<DayStatus, { label: string; short: string; tone: Tone }> = {
  present: { label: 'Present', short: 'P', tone: 'green' },
  half_day: { label: 'Half day', short: '½', tone: 'amber' },
  absent: { label: 'Absent', short: 'A', tone: 'red' },
  weekly_off: { label: 'Weekly off', short: 'O', tone: 'grey' },
  holiday: { label: 'Holiday', short: 'H', tone: 'teal' },
  paid_leave: { label: 'Paid leave', short: 'L', tone: 'blue' },
  unpaid_leave: { label: 'Unpaid leave', short: 'U', tone: 'red' },
};
export const REVIEW_REASONS: Record<ReviewReason, string> = {
  no_location: 'Location was off',
  outlet_not_set: 'The outlet has no location set',
  weak_gps: 'The location wasn’t exact enough',
  outside_area: 'Outside the outlet area',
  other_outlet: 'Not working at this outlet that day',
};
export const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

export const dayLabel = (d: AttendanceDay) => (d.on_off_day ? `${STATUS[d.status].label} on a day off` : STATUS[d.status].label);

export function fmtMinutes(m: number | null): string {
  if (m === null) return '—';
  const h = Math.floor(m / 60);
  return [h ? `${h} h` : '', m % 60 || !h ? `${m % 60} min` : ''].filter(Boolean).join(' ');
}

// 9:05 am, in India time whatever the device's time zone
export const fmtClock = (v: string | null) =>
  v ? new Date(v).toLocaleTimeString('en-US', { timeZone: 'Asia/Kolkata', hour: 'numeric', minute: '2-digit' }).replace(/\s/g, ' ').toLowerCase() : '—';
// The day in India of a moment, as yyyy-mm-dd
export const indiaDate = (v: string) => new Date(v).toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' });
// "18:00:00" → "6:00 pm"
export const fmtShiftTime = (t: string) => fmtClock(`2027-01-01T${t.slice(0, 5)}:00+05:30`);
export const shiftLabel = (s: Shift) => `${s.name} (${fmtShiftTime(s.start_time)} to ${fmtShiftTime(s.end_time)})`;

export const indiaTime = (day: string, time: string, nextDay = false) => `${nextDay ? addDays(day, 1) : day}T${time}:00+05:30`;

// Typed in and out times of one day. An out before the in is the next morning.
export function workTimes(day: string, first: string, last: string): { first: string | null; last: string | null } {
  if (!first && !last) return { first: null, last: null };
  if (!first || !last) throw new Error('Give both times, or neither');
  return { first: indiaTime(day, first), last: indiaTime(day, last, last <= first) };
}

export const weekday = (day: string) => new Date(`${day}T00:00:00Z`).getUTCDay();
export const weekStart = (day: string) => addDays(day, -((weekday(day) + 6) % 7));
export function monthDays(month: string): string[] {
  const [y, m] = month.split('-').map(Number);
  return Array.from({ length: new Date(y, m, 0).getDate() }, (_, i) => `${month.slice(0, 7)}-${String(i + 1).padStart(2, '0')}`);
}

// Friday to Sunday are the busy days, so time off then is pointed out.
export const needsAttention = (d: AttendanceDay) =>
  ['weekly_off', 'absent', 'paid_leave', 'unpaid_leave'].includes(d.status) && [5, 6, 0].includes(weekday(d.work_date));

export const unpaidDays = (days: AttendanceDay[]) =>
  days.reduce((n, d) => n + (d.status === 'absent' || d.status === 'unpaid_leave' ? 1 : d.status === 'half_day' && !d.on_off_day ? 0.5 : 0), 0);

// "11.6643, 78.146" as copied from a map. Empty takes the location away.
export function parsePlace(text: string): { latitude: number | null; longitude: number | null } {
  if (!text.trim()) return { latitude: null, longitude: null };
  const parts = text.split(',').map(p => p.trim());
  const [latitude, longitude] = parts.map(Number);
  if (parts.length !== 2 || parts.includes('') || !(Math.abs(latitude) <= 90) || !(Math.abs(longitude) <= 180)) throw new Error('Give the location as latitude, longitude');
  return { latitude, longitude };
}

// In or out, from the newest marks first. An "in" older than 14 hours was forgotten; the database uses the same limit.
export function nextMark(marks: { kind: 'in' | 'out'; marked_at: string; review_status: string }[], now: number = Date.now()): 'in' | 'out' {
  const last = marks.find(m => m.review_status !== 'rejected');
  return last?.kind === 'in' && now - Date.parse(last.marked_at) < 14 * 3600_000 ? 'out' : 'in';
}

export type AttendanceTab = 'today' | 'month' | 'requests' | 'plan' | 'pins' | 'overtime';
export const canSeeAttendance = (roles: Role[]) => canRunPayroll(roles) || roles.includes('supervisor') || roles.includes('manager');
export const canFixAttendance = (roles: Role[]) => canRunPayroll(roles) || roles.includes('supervisor');
export const canRequestOt = (roles: Role[]) => canSeeAttendance(roles);
export function attendanceTabs(roles: Role[]): { id: AttendanceTab; label: string }[] {
  if (!canSeeAttendance(roles)) return [];
  return [
    { id: 'today', label: 'Day' }, { id: 'month', label: 'Month' }, { id: 'requests', label: 'Requests' },
    ...(canFixAttendance(roles) ? [{ id: 'plan' as const, label: 'Shifts and days off' }, { id: 'pins' as const, label: 'PINs' }] : []),
    ...(canRunPayroll(roles) ? [{ id: 'overtime' as const, label: 'Overtime report' }] : []),
  ];
}

// The API returns at most 1,000 rows at a time, and a month of days is more.
export async function loadDays(orgId: string, from: string, to: string): Promise<AttendanceDay[]> {
  const all: AttendanceDay[] = [];
  for (let at = 0; ; at += 1000) {
    const page = await run<AttendanceDay[]>(sb.from('attendance_days').select('*').eq('organisation_id', orgId)
      .gte('work_date', from).lte('work_date', to).order('employee_id').order('work_date').range(at, at + 999));
    all.push(...page);
    if (page.length < 1000) return all;
  }
}
export const loadStaff = (orgId: string, from: string, to: string) =>
  run<StaffMember[]>(sb.rpc('attendance_staff', { p_organisation_id: orgId, p_from: from, p_to: to }));
