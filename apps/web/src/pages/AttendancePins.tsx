import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { addDays, fmtDate, todayInIndia } from '../lib/format';
import { indiaDate, loadStaff, type StaffMember } from '../lib/attendance';
import { OutletPicker } from './Attendance';
import { Badge, Button, DataTable, ErrorNote, Field, FormGrid, Loading, Modal, Section, useToast } from '../components/ui';

type PinStatus = { employee_id: string; set_at: string; locked_until: string | null };
const loadStatus = (orgId: string) => run<PinStatus[]>(sb.rpc('attendance_pin_status', { p_organisation_id: orgId }));

// Who can mark on the outlet phone. A PIN is shown once, when it is given.
export default function AttendancePins() {
  const { org, outlets } = useOrg();
  const [outlet, setOutlet] = useState('');
  const [giving, setGiving] = useState<StaffMember | null>(null);
  const [given, setGiven] = useState<{ person: StaffMember; pin: string } | null>(null);
  const { busy, error: actError, setError, act } = useAction();
  const { data, error, reload } = useLoad(async () => {
    const today = todayInIndia();
    const [staff, pins] = await Promise.all([loadStaff(org.id, today, addDays(today, 31)), loadStatus(org.id)]);
    return { staff, pins: new Map(pins.map(p => [p.employee_id, p])) };
  }, [org.id]);
  const give = (person: StaffMember) => act(async () => {
    const pin = await run<string>(sb.rpc('set_attendance_pin', { p_employee_id: person.employee_id }));
    setGiving(null);
    setGiven({ person, pin });
    await reload();
  });
  return (
    <Section title="Attendance PINs" subtitle="For marking on the phone kept at the outlet. It isn’t the PIN for signing in."
      actions={data && <OutletPicker staff={data.staff} value={outlet} onChange={setOutlet} />}>
      <ErrorNote error={error ?? (giving ? null : actError)} />
      {!data ? !error && <Loading /> : (
        <DataTable rows={data.staff.filter(s => !outlet || s.outlet_id === outlet)} rowKey={s => s.employee_id} empty="No staff at your outlets"
          columns={[
            { label: 'Name', render: s => <span className="font-medium">{s.full_name}</span> },
            { label: 'Employee no', render: s => s.employee_no },
            { label: 'Outlet', render: s => outletName(outlets, s.outlet_id) },
            { label: 'PIN', render: s => {
              const p = data.pins.get(s.employee_id);
              if (!p) return <Badge>None</Badge>;
              return p.locked_until ? <Badge tone="amber">Locked for a few minutes</Badge> : <><Badge tone="green">Set</Badge><span className="ml-2 text-xs text-muted">{fmtDate(indiaDate(p.set_at))}</span></>;
            } },
            { label: '', className: 'text-right', render: s => !s.is_me && (data.pins.has(s.employee_id)
              ? <Button size="sm" variant="ghost" onClick={() => { setError(null); setGiving(s); }}>New PIN</Button>
              : <Button size="sm" variant="ghost" disabled={busy} onClick={() => void give(s)}>Give a PIN</Button>) },
          ]} />
      )}
      {giving && <Modal open title={`New PIN for ${giving.full_name}?`} onClose={() => setGiving(null)}
        footer={<><Button variant="secondary" onClick={() => setGiving(null)}>Cancel</Button><Button busy={busy} onClick={() => give(giving)}>Give a new PIN</Button></>}>
        <ErrorNote error={actError} />
        <p className="text-sm">Their current attendance PIN stops working.</p>
      </Modal>}
      {given && <Modal open title={`PIN for ${given.person.full_name}`} onClose={() => setGiven(null)} footer={<Button onClick={() => setGiven(null)}>Done</Button>}>
        <dl className="mb-3 grid grid-cols-[auto_1fr] items-baseline gap-x-4 gap-y-2 text-sm">
          <dt className="text-muted">Employee no</dt><dd className="font-medium">{given.person.employee_no}</dd>
          <dt className="text-muted">PIN</dt><dd className="font-mono text-2xl font-medium tracking-widest">{given.pin}</dd>
        </dl>
        <p className="text-sm text-muted">Shown once. Tell only them. If they have a login, they can choose their own PIN under Profile.</p>
      </Modal>}
    </Section>
  );
}

// On an employee's own profile.
export function MyAttendancePin({ employeeId }: { employeeId: string }) {
  const { org } = useOrg();
  const toast = useToast();
  const [open, setOpen] = useState(false);
  const [pin, setPin] = useState('');
  const [again, setAgain] = useState('');
  const { busy, error, setError, act } = useAction();
  const { data, reload } = useLoad(async () => (await loadStatus(org.id)).some(p => p.employee_id === employeeId), [org.id, employeeId]);
  const close = () => { setOpen(false); setPin(''); setAgain(''); setError(null); };
  const save = () => act(async () => {
    if (!/^[0-9]{4}$/.test(pin)) throw new Error('The PIN is 4 digits');
    if (pin !== again) throw new Error('The two PINs aren’t the same');
    await run(sb.rpc('set_my_attendance_pin', { p_pin: pin }));
    close();
    await reload();
    toast('Attendance PIN saved');
  });
  const input = { className: 'input', type: 'password', inputMode: 'numeric' as const, maxLength: 4, autoComplete: 'off' };
  return (
    <Section title="Attendance PIN" className="mt-4" actions={<Button size="sm" variant="secondary" onClick={() => setOpen(true)}>{data ? 'Change PIN' : 'Choose a PIN'}</Button>}>
      <p className="text-sm">For marking in and out on the phone kept at the outlet. {data === false && 'You don’t have one yet.'}</p>
      {open && <Modal open title="Choose your attendance PIN" onClose={close}
        footer={<><Button variant="secondary" onClick={close}>Cancel</Button><Button busy={busy} onClick={save}>Save PIN</Button></>}>
        <ErrorNote error={error} />
        <FormGrid cols={2}>
          <Field label="New PIN" hint="4 digits, not the one you sign in with"><input {...input} value={pin} onChange={e => setPin(e.target.value)} autoFocus /></Field>
          <Field label="Type it again"><input {...input} value={again} onChange={e => setAgain(e.target.value)} /></Field>
        </FormGrid>
      </Modal>}
    </Section>
  );
}
