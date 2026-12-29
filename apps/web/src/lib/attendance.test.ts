import { expect, test } from 'vitest';
import { attendanceTabs, canChangeLeave, canRequestOt, dayLabel, fmtClock, fmtMinutes, indiaDate, indiaTime, leaveStep, monthDays, needsAttention, nextMark, parsePlace, unpaidDays, waitingForMe, waitingText, weekStart, workTimes, type AttendanceDay, type LeaveWaiting } from './attendance';

const day = (o: Partial<AttendanceDay>): AttendanceDay => ({
  employee_id: 'e1', work_date: '2027-02-03', outlet_id: 'o1', shift_id: 's1', status: 'present', first_in: null, last_out: null, worked_minutes: null,
  late_minutes: 0, extra_minutes: 0, ot_minutes: 0, pending_reviews: 0, on_off_day: false, no_out: false, is_corrected: false, ...o,
});

test('minutes as hours and minutes', () => {
  expect(fmtMinutes(565)).toBe('9 h 25 min');
  expect(fmtMinutes(60)).toBe('1 h');
  expect(fmtMinutes(25)).toBe('25 min');
  expect(fmtMinutes(0)).toBe('0 min');
  expect(fmtMinutes(null)).toBe('—');
});
test('times are shown in India time', () => {
  expect(fmtClock('2027-02-01T03:35:00+00:00')).toBe('9:05 am');
  expect(fmtClock('2027-02-01T18:45:00+00:00')).toBe('12:15 am');
  expect(fmtClock(null)).toBe('—');
});
test('a typed time becomes a moment in India', () => {
  expect(indiaTime('2027-02-28', '18:00')).toBe('2027-02-28T18:00:00+05:30');
  expect(indiaTime('2027-02-28', '02:30', true)).toBe('2027-03-01T02:30:00+05:30');
});
test('an out earlier than the in is the next morning', () => {
  expect(workTimes('2027-02-28', '18:00', '02:30')).toEqual({ first: '2027-02-28T18:00:00+05:30', last: '2027-03-01T02:30:00+05:30' });
  expect(workTimes('2027-02-28', '09:00', '18:00')).toEqual({ first: '2027-02-28T09:00:00+05:30', last: '2027-02-28T18:00:00+05:30' });
  expect(workTimes('2027-02-28', '', '')).toEqual({ first: null, last: null });
  expect(() => workTimes('2027-02-28', '09:00', '')).toThrow('Give both times');
});
test('weeks start on Monday', () => {
  expect(weekStart('2027-02-28')).toBe('2027-02-22');
  expect(weekStart('2027-03-01')).toBe('2027-03-01');
});
test('the days of a month', () => {
  expect(monthDays('2027-02-01')).toHaveLength(28);
  expect(monthDays('2027-02-01')[27]).toBe('2027-02-28');
});
test('time off from Friday to Sunday is highlighted', () => {
  expect(needsAttention(day({ status: 'weekly_off', work_date: '2027-02-05' }))).toBe(true);
  expect(needsAttention(day({ status: 'absent', work_date: '2027-02-07' }))).toBe(true);
  expect(needsAttention(day({ status: 'weekly_off', work_date: '2027-02-04' }))).toBe(false);
  expect(needsAttention(day({ status: 'present', work_date: '2027-02-06' }))).toBe(false);
  expect(needsAttention(day({ status: 'holiday', work_date: '2027-02-06' }))).toBe(false);
});
test('labels', () => {
  expect(dayLabel(day({ status: 'half_day' }))).toBe('Half day');
  expect(dayLabel(day({ status: 'present', on_off_day: true }))).toBe('Present on a day off');
});
test('unpaid days of a month', () => expect(unpaidDays([day({}), day({ status: 'half_day' }), day({ status: 'absent' }), day({ status: 'unpaid_leave' }), day({ status: 'weekly_off' })])).toBe(2.5));
test('the next mark follows the last one', () => {
  const now = Date.parse('2027-02-02T12:00:00+05:30');
  const m = (kind: 'in' | 'out', marked_at: string, review_status = 'ok') => ({ kind, marked_at, review_status });
  expect(nextMark([], now)).toBe('in');
  expect(nextMark([m('in', '2027-02-02T09:00:00+05:30')], now)).toBe('out');
  expect(nextMark([m('out', '2027-02-02T11:00:00+05:30'), m('in', '2027-02-02T09:00:00+05:30')], now)).toBe('in');
  expect(nextMark([m('in', '2027-02-02T09:00:00+05:30', 'rejected')], now)).toBe('in');
  expect(nextMark([m('in', '2027-02-01T09:00:00+05:30')], now)).toBe('in');     // forgotten yesterday
});
test('tabs by role', () => {
  const t = (r: Parameters<typeof attendanceTabs>[0]) => attendanceTabs(r).map(x => x.id);
  expect(t(['owner'])).toEqual(['today', 'month', 'requests', 'plan', 'pins', 'overtime']);
  expect(t(['supervisor'])).toEqual(['today', 'month', 'requests', 'plan', 'pins']);
  expect(t(['manager'])).toEqual(['today', 'month', 'requests']);
  expect(t(['front_desk'])).toEqual([]);
});

test('a short day on a day off isn’t unpaid', () => {
  expect(unpaidDays([day({ status: 'half_day', on_off_day: true }), day({ status: 'half_day' })])).toBe(0.5);
});

test('a location copied from a map', () => {
  expect(parsePlace(' 11.6643, 78.146 ')).toEqual({ latitude: 11.6643, longitude: 78.146 });
  expect(parsePlace('')).toEqual({ latitude: null, longitude: null });
  for (const bad of ['11.6643', '11.6643,', '95, 78', '11, 78, 3', 'here, there']) expect(() => parsePlace(bad)).toThrow('latitude, longitude');
});

test('the day in India', () => {
  expect(indiaDate('2027-02-02T19:00:00Z')).toBe('2027-02-03');
  expect(indiaDate('2027-02-02T18:00:00Z')).toBe('2027-02-02');
});
test('managers and supervisors ask for overtime', () => {
  expect(canRequestOt(['supervisor'])).toBe(true);
  expect(canRequestOt(['manager'])).toBe(true);
  expect(canRequestOt(['payroll'])).toBe(true);
  expect(canRequestOt(['front_desk'])).toBe(false);
});
test('leave says whom it waits for', () => {
  expect(leaveStep({ status: 'requested', outlet_step: 'waiting' }, 'outlet')).toBe('With the manager or supervisor');
  expect(leaveStep({ status: 'requested', outlet_step: 'approved' }, 'payroll')).toBe('Approved at the outlet, now with the owner or payroll');
  expect(leaveStep({ status: 'requested', outlet_step: 'waiting' }, 'payroll')).toBe('With the owner or payroll');
  expect(leaveStep({ status: 'rejected', outlet_step: 'refused' }, undefined)).toBe('Refused at the outlet');
  expect(leaveStep({ status: 'rejected', outlet_step: 'approved' }, undefined)).toBeNull();
  expect(leaveStep({ status: 'approved', outlet_step: 'approved' }, undefined)).toBeNull();
});
test('a refusal can be changed only when the outlet had its say or wasn’t needed', () => {
  expect(canChangeLeave({ status: 'approved', outlet_step: 'waiting' })).toBe(true);
  expect(canChangeLeave({ status: 'rejected', outlet_step: 'approved' })).toBe(true);
  expect(canChangeLeave({ status: 'rejected', outlet_step: 'not_needed' })).toBe(true);
  expect(canChangeLeave({ status: 'rejected', outlet_step: 'waiting' })).toBe(false);
  expect(canChangeLeave({ status: 'rejected', outlet_step: 'refused' })).toBe(false);
  expect(canChangeLeave({ status: 'cancelled', outlet_step: 'approved' })).toBe(false);
});
test('what waits for each person', () => {
  const requests = {
    leaves: [{ id: 'a', employee_id: 'arun' }, { id: 'b', employee_id: 'bala' }, { id: 'c', employee_id: 'chitra' }],
    waiting: [{ id: 'a', waits_for: 'outlet', can_review: true }, { id: 'b', waits_for: 'payroll', can_review: false }, { id: 'c', waits_for: 'outlet', can_review: false }] as LeaveWaiting[],
    ots: [{ id: 'x', employee_id: 'arun' }, { id: 'y', employee_id: 'bala' }, { id: 'z', employee_id: 'chitra' }],
    otWaiting: [{ id: 'x', waits_for: 'payroll', can_review: false }, { id: 'y', waits_for: 'payroll', can_review: false }, { id: 'z', waits_for: 'outlet', can_review: true }] as LeaveWaiting[],
    marks: [{ employee_id: 'arun' }],
  };
  expect(waitingForMe(['manager'], null, requests)).toEqual({ leave: 1, ot: 1, marks: 0 });
  expect(waitingForMe(['supervisor'], null, requests)).toEqual({ leave: 1, ot: 1, marks: 1 });
  expect(waitingForMe(['supervisor'], 'arun', requests)).toEqual({ leave: 1, ot: 1, marks: 0 });
  expect(waitingForMe(['payroll'], 'bala', requests)).toEqual({ leave: 1, ot: 2, marks: 1 });   // both steps are theirs for a and z, b and y are their own
  expect(waitingForMe(['payroll'], null, { ...requests, otWaiting: requests.otWaiting.map(w => ({ ...w, can_review: false })) }).ot).toBe(2);   // z waits for its outlet
  expect(waitingForMe(['front_desk'], null, requests)).toEqual({ leave: 0, ot: 0, marks: 0 });
});
test('the note about waiting requests', () => {
  expect(waitingText({ leave: 1, ot: 0, marks: 0 })).toBe('1 leave request');
  expect(waitingText({ leave: 2, ot: 1, marks: 0 })).toBe('2 leave requests and 1 overtime request');
  expect(waitingText({ leave: 1, ot: 2, marks: 3 })).toBe('1 leave request, 2 overtime requests and 3 marks to check');
  expect(waitingText({ leave: 0, ot: 0, marks: 0 })).toBeNull();
});
