import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { addDays, fmtDate, fmtNum, todayInIndia } from '../lib/format';
import { canRunPayroll } from '../lib/access';
import { canChangeLeave, canFixAttendance, canRequestOt, fmtMinutes, loadStaff, loadWaiting, type LeaveRequest, type LeaveWaiting, type Mark, type OtRequest, type StaffMember } from '../lib/attendance';
import { LeaveStatus, MarkRow } from './Attendance';
import { Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Section, Select, useToast } from '../components/ui';

const dates = (l: LeaveRequest) => (l.from_date === l.to_date ? fmtDate(l.from_date) : `${fmtDate(l.from_date)} to ${fmtDate(l.to_date)}`);
// Waiting first, then the newest.
const waitingFirst = <T extends { status: string }>(rows: T[]) => [...rows.filter(r => r.status === 'requested'), ...rows.filter(r => r.status !== 'requested')];

// Marks to check, overtime and leave for the outlets a person looks after.
export default function AttendanceRequests() {
  const { org, outlets, roles, userId, reloadWaiting } = useOrg();
  const toast = useToast();
  const [asking, setAsking] = useState<'ot' | 'leave' | null>(null);
  const [ot, setOt] = useState<OtRequest | null>(null);
  const [leave, setLeave] = useState<LeaveRequest | null>(null);
  const { busy, error: actError, act } = useAction();
  const payroll = canRunPayroll(roles);
  const { data, error, reload } = useLoad(async () => {
    const today = todayInIndia();
    const since = addDays(today, -62);
    const [staff, marks, ots, leaves, waiting, otWaiting] = await Promise.all([
      loadStaff(org.id, addDays(today, -120), addDays(today, 90)),
      run<Mark[]>(sb.from('attendance_marks').select('*').eq('organisation_id', org.id).eq('review_status', 'needs_review').order('marked_at', { ascending: false }).limit(100)),
      run<OtRequest[]>(sb.from('ot_requests').select('*').eq('organisation_id', org.id).or(`status.eq.requested,work_date.gte.${since}`).order('work_date', { ascending: false })),
      run<LeaveRequest[]>(sb.from('leave_requests').select('*').eq('organisation_id', org.id).or(`status.eq.requested,to_date.gte.${since}`).order('from_date', { ascending: false })),
      loadWaiting('leave_waiting', org.id),
      loadWaiting('ot_waiting', org.id),
    ]);
    return { staff, people: new Map(staff.map(s => [s.employee_id, s])), marks, ots: waitingFirst(ots), leaves: waitingFirst(leaves), waiting, otWaiting };
  }, [org.id]);
  if (!data) return error ? <ErrorNote error={error} /> : <Loading />;
  const name = (id: string) => data.people.get(id)?.full_name ?? 'Former employee';
  const isMe = (id: string) => data.people.get(id)?.is_me ?? false;
  const done = async (msg: string) => { setAsking(null); setOt(null); setLeave(null); await Promise.all([reload(), reloadWaiting()]); toast(msg); };
  const cancel = (fn: 'cancel_ot' | 'cancel_leave', id: string) => act(async () => { await run(sb.rpc(fn, { p_id: id })); await done('Cancelled'); });
  // Payroll approves once the outlet has, unless the same person does both.
  const canApprove = (w: LeaveWaiting | undefined) => !w || w.waits_for === 'payroll' || w.can_review;
  const who = (r: { employee_id: string; outlet_id: string }) => <><span className="font-medium">{name(r.employee_id)}</span><div className="text-xs text-muted">{outletName(outlets, r.outlet_id)}</div></>;
  return (
    <>
      <ErrorNote error={error ?? actError} />
      <Section title="Marks to check" subtitle="Marked without a clear location at the outlet">
        {data.marks.length === 0 ? <p className="text-sm text-muted">Nothing to check.</p> : (
          <ul className="divide-y divide-line rounded-lg border border-line">
            {data.marks.map(m => <MarkRow key={m.id} mark={m} name={name(m.employee_id)} canFix={canFixAttendance(roles) && !isMe(m.employee_id)} onReviewed={() => done('Saved')} />)}
          </ul>
        )}
      </Section>
      <Section title="Overtime" subtitle={payroll ? 'What an employee asks for is approved at the outlet first' : 'You approve what your staff ask for first, then the owner or payroll'}
        actions={canRequestOt(roles) && <Button size="sm" onClick={() => setAsking('ot')}>Request overtime</Button>}>
        <DataTable rows={data.ots} rowKey={o => o.id} empty="No overtime requests"
          columns={[
            { label: 'Name', render: who },
            { label: 'Day', render: o => <>{fmtDate(o.work_date)}<div className="text-xs text-muted">{fmtMinutes(o.minutes)}</div></> },
            { label: 'Reason', render: o => o.reason },
            { label: 'Status', render: o => !payroll && data.otWaiting.get(o.id)?.can_review
              ? <Button size="sm" onClick={() => setOt(o)}>Answer</Button>
              : <LeaveStatus leave={o} waitsFor={data.otWaiting.get(o.id)?.waits_for} /> },
            { label: '', className: 'text-right whitespace-nowrap', render: o => <>
              {o.status === 'requested' && ((payroll && canApprove(data.otWaiting.get(o.id))) || o.requested_by === userId) && <Button size="sm" variant="ghost" busy={busy} onClick={() => cancel('cancel_ot', o.id)}>Cancel</Button>}
              {payroll && !isMe(o.employee_id) && (o.status === 'requested' || canChangeLeave(o)) && <Button size="sm" variant={o.status === 'requested' && canApprove(data.otWaiting.get(o.id)) ? 'primary' : 'ghost'} onClick={() => setOt(o)}>{o.status === 'requested' ? 'Decide' : 'Change'}</Button>}
            </> },
          ]} />
      </Section>
      <Section title="Leave" subtitle={payroll ? 'The outlet’s manager or supervisor approves it first' : 'You approve it first, then the owner or payroll'}
        actions={payroll && <Button size="sm" variant="secondary" onClick={() => setAsking('leave')}>Record leave</Button>}>
        <DataTable rows={data.leaves} rowKey={l => l.id} empty="No leave requests"
          columns={[
            { label: 'Name', render: who },
            { label: 'Days', render: dates },
            { label: 'Reason', render: l => l.reason },
            { label: 'Status', render: l => !payroll && data.waiting.get(l.id)?.can_review   // here, not in the last column, which is off screen on a phone
              ? <Button size="sm" onClick={() => setLeave(l)}>Answer</Button>
              : <LeaveStatus leave={l} waitsFor={data.waiting.get(l.id)?.waits_for} /> },
            { label: '', className: 'text-right whitespace-nowrap', render: l => payroll && !isMe(l.employee_id) && <>
              {(l.status === 'requested' || l.status === 'approved') && <Button size="sm" variant="ghost" busy={busy} onClick={() => cancel('cancel_leave', l.id)}>Cancel</Button>}
              {(l.status === 'requested' || canChangeLeave(l)) && <Button size="sm" variant={l.status === 'requested' && canApprove(data.waiting.get(l.id)) ? 'primary' : 'ghost'} onClick={() => setLeave(l)}>{l.status === 'requested' ? 'Decide' : 'Change'}</Button>}
            </> },
          ]} />
      </Section>
      {asking === 'ot' && <OtModal staff={data.staff.filter(s => !s.is_me)} onClose={() => setAsking(null)} onSaved={() => done('Overtime requested')} />}
      {asking === 'leave' && <RecordLeaveModal staff={data.staff.filter(s => !s.is_me)} onClose={() => setAsking(null)} onSaved={() => done('Leave recorded')} />}
      {ot && !payroll && <ReviewModal title={`Overtime for ${name(ot.employee_id)}`} detail={`${fmtDate(ot.work_date)}, ${fmtMinutes(ot.minutes)}: ${ot.reason}`} fn="review_ot" id={ot.id}
        next="the owner or payroll decides next" onClose={() => setOt(null)} onSaved={() => done('Saved')} />}
      {ot && payroll && <DecideOtModal request={ot} canApprove={canApprove(data.otWaiting.get(ot.id))} name={name(ot.employee_id)} onClose={() => setOt(null)} onSaved={() => done('Saved')} />}
      {leave && !payroll && <ReviewModal title={`Leave for ${name(leave.employee_id)}`} detail={`${dates(leave)}: ${leave.reason}`} fn="review_leave" id={leave.id}
        next="the owner or payroll decides next, paid or unpaid" onClose={() => setLeave(null)} onSaved={() => done('Saved')} />}
      {leave && payroll && <DecideLeaveModal request={leave} canApprove={canApprove(data.waiting.get(leave.id))} name={name(leave.employee_id)} onClose={() => setLeave(null)} onSaved={() => done('Saved')} />}
    </>
  );
}

type ModalProps = { onClose: () => void; onSaved: () => Promise<void> };
const people = (staff: StaffMember[]) => staff.map(s => ({ value: s.employee_id, label: `${s.full_name} (${s.employee_no})` }));
const toMinutes = (hours: string) => {
  const m = Math.round(Number(hours) * 60);
  if (hours === '' || !(m >= 1 && m <= 960)) throw new Error('Overtime is up to 16 hours');
  return m;
};

// Without staff to choose from, the request is for the signed-in employee.
export function OtModal({ staff, onClose, onSaved }: ModalProps & { staff?: StaffMember[] }) {
  const [f, setF] = useState({ person: '', date: todayInIndia(), hours: '', reason: '' });
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (staff && !f.person) throw new Error('Choose the person');
    if (!f.date) throw new Error('Give the day');
    const minutes = toMinutes(f.hours);
    if (!f.reason.trim()) throw new Error('Give the reason');
    const ask = { p_date: f.date, p_minutes: minutes, p_reason: f.reason };
    await run(staff ? sb.rpc('request_ot', { ...ask, p_employee_id: f.person }) : sb.rpc('request_my_ot', ask));
    await onSaved();
  });
  return (
    <Modal open title="Request overtime" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Send request</Button></>}>
      <ErrorNote error={error} />
      <FormGrid cols={2}>
        {staff && <Field label="Person" className="sm:col-span-2"><Select value={f.person} onChange={set('person')} placeholder="Choose" options={people(staff)} /></Field>}
        <Field label="Day"><input className="input" type="date" value={f.date} onChange={e => set('date')(e.target.value)} /></Field>
        <Field label="Hours"><input className="input" type="number" min={0} step="0.25" value={f.hours} onChange={e => set('hours')(e.target.value)} /></Field>
        <Field label="Reason" className="sm:col-span-2"><input className="input" value={f.reason} onChange={e => set('reason')(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}

const NOT_ANSWERED = 'The outlet’s manager or supervisor hasn’t answered yet. You can approve it after they do, or refuse it now.';

function DecideOtModal({ request: o, name, canApprove, onClose, onSaved }: ModalProps & { request: OtRequest; name: string; canApprove: boolean }) {
  const [hours, setHours] = useState(String(Number(((o.decided_minutes ?? o.minutes) / 60).toFixed(2))));
  const [note, setNote] = useState(o.decision_note ?? '');
  const { busy, error, act } = useAction();
  const { data: days } = useLoad(() => run<{ extra_minutes: number }[]>(sb.from('attendance_days').select('extra_minutes').eq('employee_id', o.employee_id).eq('work_date', o.work_date)), [o.id]);
  const decide = (approve: boolean) => act(async () => {
    await run(sb.rpc('decide_ot', { p_id: o.id, p_approve: approve, p_minutes: approve ? toMinutes(hours) : null, p_note: note }));
    await onSaved();
  });
  return (
    <Modal open title={`Overtime for ${name}`} onClose={onClose}
      footer={<><Button variant="danger" busy={busy} onClick={() => decide(false)}>Don’t approve</Button>{canApprove && <Button busy={busy} onClick={() => decide(true)}>Approve</Button>}</>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm">{fmtDate(o.work_date)}, {fmtMinutes(o.minutes)} asked for: {o.reason}
        {days?.[0] && <span className="block text-muted">Marked {fmtMinutes(days[0].extra_minutes)} past the shift that day.</span>}</p>
      {!canApprove && <p className="mb-3 text-sm text-amber-900">{NOT_ANSWERED}</p>}
      <FormGrid cols={2}>
        {canApprove && <Field label="Hours to approve" hint={`Asked for ${fmtNum(o.minutes / 60)}`}><input className="input" type="number" min={0} step="0.25" value={hours} onChange={e => setHours(e.target.value)} /></Field>}
        <Field label="Note (optional)"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}

const PAID = [{ value: 'yes', label: 'Paid' }, { value: 'no', label: 'Unpaid' }];

// The first step, at the outlet.
function ReviewModal({ title, detail, fn, id, next, onClose, onSaved }: ModalProps & { title: string; detail: string; fn: 'review_leave' | 'review_ot'; id: string; next: string }) {
  const [note, setNote] = useState('');
  const { busy, error, act } = useAction();
  const answer = (approve: boolean) => act(async () => {
    await run(sb.rpc(fn, { p_id: id, p_approve: approve, p_note: note }));
    await onSaved();
  });
  return (
    <Modal open title={title} onClose={onClose}
      footer={<><Button variant="danger" busy={busy} onClick={() => answer(false)}>Don’t approve</Button><Button busy={busy} onClick={() => answer(true)}>Approve</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm">{detail}</p>
      <Field label="Note (optional)" hint="The employee and payroll can read it"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
      <p className="mt-3 text-xs text-muted">If you approve, {next}. If you don’t, the request ends here.</p>
    </Modal>
  );
}

function DecideLeaveModal({ request: l, name, canApprove, onClose, onSaved }: ModalProps & { request: LeaveRequest; name: string; canApprove: boolean }) {
  const [paid, setPaid] = useState(l.is_paid === null ? '' : l.is_paid ? 'yes' : 'no');
  const [note, setNote] = useState(l.decision_note ?? '');
  const { busy, error, act } = useAction();
  const decide = (approve: boolean) => act(async () => {
    if (approve && !paid) throw new Error('Choose paid or unpaid');
    await run(sb.rpc('decide_leave', { p_id: l.id, p_approve: approve, p_paid: approve ? paid === 'yes' : null, p_note: note }));
    await onSaved();
  });
  return (
    <Modal open title={`Leave for ${name}`} onClose={onClose}
      footer={<><Button variant="danger" busy={busy} onClick={() => decide(false)}>Don’t approve</Button>{canApprove && <Button busy={busy} onClick={() => decide(true)}>Approve</Button>}</>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm">{dates(l)}: {l.reason}</p>
      {!canApprove && <p className="mb-3 text-sm text-amber-900">{NOT_ANSWERED}</p>}
      <FormGrid cols={2}>
        {canApprove && <Field label="Paid or unpaid"><Select value={paid} onChange={setPaid} placeholder="Choose" options={PAID} /></Field>}
        <Field label="Note (optional)"><input className="input" value={note} onChange={e => setNote(e.target.value)} /></Field>
      </FormGrid>
      <p className="mt-3 text-xs text-muted">Days in a payroll that is already approved don’t change. Correct those as arrears.</p>
    </Modal>
  );
}

function RecordLeaveModal({ staff, onClose, onSaved }: ModalProps & { staff: StaffMember[] }) {
  const [f, setF] = useState({ person: '', from: todayInIndia(), to: '', paid: '', reason: '' });
  const set = (k: keyof typeof f) => (v: string) => setF(p => ({ ...p, [k]: v }));
  const { busy, error, act } = useAction();
  const save = () => act(async () => {
    if (!f.person) throw new Error('Choose the person');
    if (!f.from) throw new Error('Give the first day');
    if (!f.paid) throw new Error('Choose paid or unpaid');
    if (!f.reason.trim()) throw new Error('Give the reason');
    await run(sb.rpc('record_leave', { p_employee_id: f.person, p_from: f.from, p_to: f.to || f.from, p_paid: f.paid === 'yes', p_reason: f.reason }));
    await onSaved();
  });
  return (
    <Modal open title="Record leave" onClose={onClose}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button busy={busy} onClick={save}>Save</Button></>}>
      <ErrorNote error={error} />
      <p className="mb-3 text-sm text-muted">For people who don’t use the app. It is approved straight away.</p>
      <FormGrid cols={2}>
        <Field label="Person" className="sm:col-span-2"><Select value={f.person} onChange={set('person')} placeholder="Choose" options={people(staff)} /></Field>
        <Field label="First day"><input className="input" type="date" value={f.from} onChange={e => set('from')(e.target.value)} /></Field>
        <Field label="Last day" hint="Leave empty for one day"><input className="input" type="date" min={f.from} value={f.to} onChange={e => set('to')(e.target.value)} /></Field>
        <Field label="Paid or unpaid"><Select value={f.paid} onChange={set('paid')} placeholder="Choose" options={PAID} /></Field>
        <Field label="Reason"><input className="input" value={f.reason} onChange={e => set('reason')(e.target.value)} /></Field>
      </FormGrid>
    </Modal>
  );
}
