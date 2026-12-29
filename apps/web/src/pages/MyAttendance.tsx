import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtDate, fmtNum, todayInIndia } from '../lib/format';
import { fmtMonth } from '../lib/payroll';
import { dayLabel, fmtClock, fmtMinutes, loadWaiting, monthDays, STATUS, unpaidDays, WEEKDAYS, weekday, type AttendanceDay, type LeaveRequest, type OtRequest } from '../lib/attendance';
import type { EmployeeLink } from '../lib/types';
import MarkAttendance from './MarkAttendance';
import { LeaveStatus, MonthPicker } from './Attendance';
import { OtModal } from './AttendanceRequests';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, PageHeader, Section, useToast } from '../components/ui';

// An employee's own days, overtime and leave.
export default function MyAttendance({ employee }: { employee: EmployeeLink }) {
  const { outlets } = useOrg();
  const [month, setMonth] = useState(`${todayInIndia().slice(0, 7)}-01`);
  const days = monthDays(month);
  const { data: loaded, error } = useLoad(async () => ({
    month, rows: await run<AttendanceDay[]>(sb.from('attendance_days').select('*').eq('employee_id', employee.id)
      .gte('work_date', days[0]).lte('work_date', days[days.length - 1]).order('work_date', { ascending: false })),
  }), [employee.id, month]);
  const rows = loaded?.month === month ? loaded.rows : null;
  const worked = rows?.filter(d => d.status === 'present' || d.status === 'half_day').length;
  return (
    <>
      <PageHeader title="My attendance" />
      <div className="mb-5"><MarkAttendance employee={employee} /></div>
      <Section title={fmtMonth(month)} actions={<MonthPicker value={month} onChange={setMonth} />}
        subtitle={rows ? `Worked: ${worked} ${worked === 1 ? 'day' : 'days'} · Unpaid: ${fmtNum(unpaidDays(rows))}` : undefined}>
        <ErrorNote error={error} />
        {!rows ? !error && <Loading /> : (
          <DataTable rows={rows} rowKey={d => d.work_date} empty="Nothing for this month yet"
            columns={[
              { label: 'Day', render: d => <><span className="font-medium">{fmtDate(d.work_date)}</span><div className="text-xs text-muted">{WEEKDAYS[weekday(d.work_date)]}</div></> },
              { label: 'Status', render: d => <><Badge tone={STATUS[d.status].tone}>{dayLabel(d)}</Badge>
                {d.pending_reviews > 0 && <div className="mt-1 text-xs text-amber-900">A mark is waiting for your supervisor</div>}
                {d.no_out && <div className="mt-1 text-xs text-amber-900">You didn’t mark out</div>}</> },
              { label: 'In and out', render: d => d.first_in ? `${fmtClock(d.first_in)} to ${fmtClock(d.last_out)}` : '—' },
              { label: 'Worked', num: true, render: d => fmtMinutes(d.worked_minutes) },
              { label: 'Late', num: true, render: d => d.late_minutes ? fmtMinutes(d.late_minutes) : '—' },
              { label: 'Overtime', num: true, render: d => d.ot_minutes ? fmtMinutes(d.ot_minutes) : '—' },
              { label: 'Outlet', render: d => outletName(outlets, d.outlet_id) },
            ]} />
        )}
        <p className="mt-2 text-xs text-muted">Daily-wage staff are also not paid for weekly offs.</p>
      </Section>
      <Overtime employee={employee} />
      <Leave employee={employee} />
    </>
  );
}

const STEPS = 'Your outlet’s manager or supervisor, if it has one, approves it first. Then the owner or payroll';

function Overtime({ employee }: { employee: EmployeeLink }) {
  const { userId } = useOrg();
  const toast = useToast();
  const [asking, setAsking] = useState(false);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [ots, waiting] = await Promise.all([
      run<OtRequest[]>(sb.from('ot_requests').select('*').eq('employee_id', employee.id).order('work_date', { ascending: false }).limit(50)),
      loadWaiting('ot_waiting', employee.organisation_id),
    ]);
    return { ots, waiting };
  }, [employee.id]);
  const cancel = (o: OtRequest) => act(async () => { await run(sb.rpc('cancel_ot', { p_id: o.id })); await reload(); toast('Request cancelled'); });
  return (
    <Section title="Overtime" subtitle={STEPS} actions={<Button size="sm" onClick={() => setAsking(true)}>Request overtime</Button>}>
      <ErrorNote error={error ?? actError} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.ots} rowKey={o => o.id} empty="No overtime requests yet"
          columns={[
            { label: 'Day', render: o => <><span className="font-medium">{fmtDate(o.work_date)}</span><div className="text-xs text-muted">{fmtMinutes(o.minutes)}</div></> },
            { label: 'Reason', render: o => <>{o.reason}{o.requested_by !== userId && <div className="text-xs text-muted">Asked for you</div>}</> },
            { label: 'Status', render: o => <LeaveStatus leave={o} waitsFor={data.waiting.get(o.id)?.waits_for} /> },
            { label: '', render: o => o.status === 'requested' && o.requested_by === userId && <Button size="sm" variant="ghost" busy={busy} onClick={() => cancel(o)}>Cancel</Button> },
          ]} />
      )}
      {asking && <OtModal onClose={() => setAsking(false)} onSaved={async () => { setAsking(false); await reload(); toast('Overtime requested'); }} />}
    </Section>
  );
}

function Leave({ employee }: { employee: EmployeeLink }) {
  const toast = useToast();
  const [asking, setAsking] = useState(false);
  const { busy, error: actError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const [leaves, waiting] = await Promise.all([
      run<LeaveRequest[]>(sb.from('leave_requests').select('*').eq('employee_id', employee.id).order('from_date', { ascending: false }).limit(50)),
      loadWaiting('leave_waiting', employee.organisation_id),
    ]);
    return { leaves, waiting };
  }, [employee.id]);
  const cancel = (l: LeaveRequest) => act(async () => { await run(sb.rpc('cancel_leave', { p_id: l.id })); await reload(); toast('Request cancelled'); });
  return (
    <Section title="Leave" subtitle={STEPS} actions={<Button size="sm" onClick={() => setAsking(true)}>Request leave</Button>}>
      <ErrorNote error={error ?? actError} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.leaves} rowKey={l => l.id} empty="No leave requests yet"
          columns={[
            { label: 'Days', render: l => <span className="font-medium">{l.from_date === l.to_date ? fmtDate(l.from_date) : `${fmtDate(l.from_date)} to ${fmtDate(l.to_date)}`}</span> },
            { label: 'Reason', render: l => l.reason },
            { label: 'Status', render: l => <LeaveStatus leave={l} waitsFor={data.waiting.get(l.id)?.waits_for} /> },
            { label: '', render: l => l.status === 'requested' && <Button size="sm" variant="ghost" busy={busy} onClick={() => cancel(l)}>Cancel</Button> },
          ]} />
      )}
      {asking && <LeaveModal onClose={() => setAsking(false)} onSaved={async () => { setAsking(false); await reload(); toast('Leave requested'); }} />}
    </Section>
  );
}

function LeaveModal({ onClose, onSaved }: { onClose: () => void; onSaved: () => Promise<void> }) {
  const [from, setFrom] = useState(todayInIndia());
  const [to, setTo] = useState('');
  const [reason, setReason] = useState('');
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!from) throw new Error('Give the first day');
    if (!reason.trim()) throw new Error('Give the reason');
    await run(sb.rpc('request_leave', { p_from: from, p_to: to || from, p_reason: reason }));
    await onSaved();
  });
  return (
    <Modal open title="Request leave" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Send request</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        <Field label="First day"><input className="input" type="date" value={from} onChange={e => setFrom(e.target.value)} /></Field>
        <Field label="Last day" hint="Leave empty for one day"><input className="input" type="date" min={from} value={to} onChange={e => setTo(e.target.value)} /></Field>
        <Field label="Reason" className="sm:col-span-2"><input className="input" value={reason} onChange={e => setReason(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}
