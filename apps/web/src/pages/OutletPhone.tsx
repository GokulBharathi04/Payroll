import { useEffect, useState, type ReactNode } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtClock, REVIEW_REASONS, type ReviewReason } from '../lib/attendance';
import { currentPosition, takePicture, uploadAttendancePhoto, useCamera } from '../lib/marking';
import { PIN_LENGTH, pressKey, stepAfterPin, type PhonePerson } from '../lib/outletPhone';
import { CameraView, ConsentNotice } from './MarkAttendance';
import { Button, cx, ErrorNote, Modal } from '../components/ui';

type Marked = { problem: string | null; marked_at: string; review_status: 'ok' | 'needs_review'; review_reason: ReviewReason | null };
type Step = 'number' | 'pin' | 'agree' | 'mark' | 'done';

// Back to the start when someone walks away. Reading the notice takes longer.
const IDLE_MS: Record<Step, number> = { number: 45_000, pin: 45_000, agree: 120_000, mark: 45_000, done: 6_000 };

// The whole screen of the phone kept at an outlet: number, PIN, photo, done, and back to the start for the next person.
export default function OutletPhone() {
  const { org, outlets, userId } = useOrg();
  const [round, setRound] = useState(0);
  const [leaving, setLeaving] = useState(false);
  const { data: outletId } = useLoad(async () => (await run<{ outlet_id: string }[]>(
    sb.from('member_outlets').select('outlet_id').eq('organisation_id', org.id).eq('user_id', userId)))[0]?.outlet_id ?? null, [org.id, userId]);
  return (
    <div className="flex min-h-full flex-col">
      <header className="flex items-center justify-between bg-navy px-4 py-3 text-white">
        <div>
          <div className="text-base font-semibold">{org.name}</div>
          <div className="text-xs text-white/70">{outletId ? outletName(outlets, outletId) : ' '}</div>
        </div>
        <Clock />
      </header>
      <main className="flex flex-1 flex-col items-center px-4 py-6">
        <MarkOnce key={round} onFinished={() => setRound(n => n + 1)} />
      </main>
      <button type="button" className="mx-auto mb-3 px-3 py-2 text-xs text-muted underline" onClick={() => setLeaving(true)}>Sign this phone out</button>
      {leaving && <Modal open title="Sign this phone out?" onClose={() => setLeaving(false)}
        footer={<><Button variant="secondary" onClick={() => setLeaving(false)}>Stay signed in</Button><Button variant="danger" onClick={() => { void sb.auth.signOut(); }}>Sign out</Button></>}>
        <p className="text-sm">Nobody can mark attendance on it until the owner signs it in again with its password.</p>
      </Modal>}
    </div>
  );
}

function Clock() {
  const [now, setNow] = useState(() => new Date().toISOString());
  useEffect(() => { const t = setInterval(() => setNow(new Date().toISOString()), 1000); return () => clearInterval(t); }, []);
  return <div className="text-xl font-semibold tabular-nums">{fmtClock(now)}</div>;
}

// One person's turn. It is thrown away afterwards, with the PIN.
function MarkOnce({ onFinished }: { onFinished: () => void }) {
  const { org } = useOrg();
  const [step, setStep] = useState<Step>('number');
  const [no, setNo] = useState('');
  const [letters, setLetters] = useState(false);
  const [pin, setPin] = useState('');
  const [person, setPerson] = useState<PhonePerson | null>(null);
  const [marked, setMarked] = useState<Marked | null>(null);
  const [touched, setTouched] = useState(0);
  const { busy, error, setError, act } = useAction();
  const camera = useCamera(step === 'mark' && !!person?.photo_required);

  // Back to the start after a while without a touch, but never in the middle of saving.
  const waiting = step !== 'number' || no !== '';
  useEffect(() => {
    if (!waiting || busy) return;
    const t = setTimeout(onFinished, IDLE_MS[step]);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [waiting, busy, step, touched]);

  // A wrong number or PIN: say so and ask for the PIN again.
  const refuse = (problem: string) => { setPin(''); setPerson(null); setStep('pin'); throw new Error(problem); };
  const checkPin = (typed: string) => act(async () => {
    let p: PhonePerson;
    try {
      await run(sb.rpc('device_check_pin', { p_employee_no: no, p_pin: typed }));
      p = await run<PhonePerson>(sb.rpc('device_person').single());
    } catch (e) { setPin(''); throw e; }
    if (p.problem) return refuse(p.problem);
    setPerson(p);
    setStep(stepAfterPin(p));
  });
  const typePin = (key: string) => {
    if (busy) return;
    setError(null);
    const next = pressKey(pin, key, PIN_LENGTH);
    setPin(next);
    if (next.length === PIN_LENGTH && next !== pin) void checkPin(next);
  };
  const agree = () => act(async () => {
    if (!person) return;
    const problem = await run<string | null>(sb.rpc('device_agree', { p_employee_id: person.employee_id }));
    if (problem) return refuse(problem);
    setStep('mark');
  });
  const mark = () => act(async () => {
    if (!person) return;
    const picture = person.photo_required && camera.video.current ? await takePicture(camera.video.current) : null;
    const [path, at] = await Promise.all([picture && uploadAttendancePhoto(org.id, person.employee_id, picture), currentPosition()]);
    const r = await run<Marked>(sb.rpc('device_mark_attendance', {
      p_employee_id: person.employee_id, p_kind: person.next_kind, p_latitude: at?.latitude ?? null, p_longitude: at?.longitude ?? null,
      p_accuracy_m: at?.accuracy ?? null, p_photo_path: path,
    }).single());
    if (r.problem) return refuse(r.problem);
    setMarked(r);
    setStep('done');
  });

  return (
    <div className="w-full max-w-xs" onPointerDown={() => setTouched(n => n + 1)} onKeyDown={() => setTouched(n => n + 1)}>
      {step === 'number' && <Panel title="Your employee number">
        {letters ? <input className="input h-14 text-center text-2xl uppercase" aria-label="Employee number" autoComplete="off" autoFocus value={no} onChange={e => setNo(e.target.value)}
            onKeyDown={e => { if (e.key === 'Enter' && no.trim()) setStep('pin'); }} />
          : <>
            <output className="flex h-14 items-center justify-center rounded-md border border-line bg-white text-2xl font-medium tabular-nums" aria-label="Employee number">{no}</output>
            <Keypad onKey={k => setNo(pressKey(no, k, 9))} />
          </>}
        <Button className="mt-3 h-14 w-full text-base" disabled={!no.trim()} onClick={() => setStep('pin')}>Next</Button>
        <button type="button" className="mt-3 w-full py-2 text-sm text-teal-ink underline" onClick={() => { setLetters(!letters); setNo(''); }}>
          {letters ? 'Use the number keys' : 'Type letters too'}
        </button>
      </Panel>}

      {step === 'pin' && <Panel title="Your attendance PIN" subtitle={`Employee number ${no.trim().toUpperCase()}`}>
        <ErrorNote error={error} />
        <div className="flex h-14 items-center justify-center gap-4" role="img" aria-label={`${pin.length} of ${PIN_LENGTH} digits typed`}>
          {Array.from({ length: PIN_LENGTH }, (_, i) => <span key={i} className={cx('h-4 w-4 rounded-full border-2', i < pin.length ? 'border-teal bg-teal' : 'border-slate-400')} />)}
        </div>
        <Keypad disabled={busy} onKey={typePin} />
        <Button variant="secondary" className="mt-3 h-12 w-full" disabled={busy} onClick={onFinished}>Start again</Button>
      </Panel>}

      {step === 'agree' && person && <Panel title={person.full_name} subtitle="Read this once before your first mark">
        <ErrorNote error={error} />
        <div className="rounded-lg border border-line bg-white p-4 text-sm"><ConsentNotice photo={person.photo_required} shared /></div>
        <Button className="mt-3 h-14 w-full text-base" busy={busy} onClick={agree}>I agree</Button>
        <Button variant="secondary" className="mt-2 h-12 w-full" disabled={busy} onClick={onFinished}>Not now</Button>
      </Panel>}

      {step === 'mark' && person && <Panel title={person.full_name}
        subtitle={person.last_in_at ? `You marked in at ${fmtClock(person.last_in_at)}` : 'You are not marked in'}>
        <ErrorNote error={error ?? camera.error} />
        {person.photo_required && !camera.error && <CameraView camera={camera} />}
        {camera.error ? <Button className="mt-3 h-14 w-full text-base" onClick={camera.retry}>Try the camera again</Button>
          : <Button className="mt-3 h-14 w-full text-base" busy={busy} disabled={person.photo_required && !camera.ready} onClick={mark}>
            {person.photo_required ? `Take photo and mark ${person.next_kind}` : `Mark ${person.next_kind}`}</Button>}
        <Button variant="secondary" className="mt-2 h-12 w-full" disabled={busy} onClick={onFinished}>This isn’t me</Button>
      </Panel>}

      {step === 'done' && person && marked && <div role="status">
        <Panel title={`Marked ${person.next_kind} at ${fmtClock(marked.marked_at)}`} subtitle={person.full_name}>
          {marked.review_reason && <p className="rounded-md bg-amber-50 p-3 text-center text-sm text-amber-900">{REVIEW_REASONS[marked.review_reason]}, so your supervisor will check it.</p>}
          <Button className="mt-4 h-14 w-full text-base" onClick={onFinished}>Done</Button>
        </Panel>
      </div>}
    </div>
  );
}

function Panel({ title, subtitle, children }: { title: string; subtitle?: string; children: ReactNode }) {
  return (
    <>
      <h1 className="text-center text-xl font-semibold">{title}</h1>
      <p className="mt-1 mb-4 text-center text-sm text-muted">{subtitle}</p>
      {children}
    </>
  );
}

function Keypad({ onKey, disabled }: { onKey: (key: string) => void; disabled?: boolean }) {
  return (
    <div className="mt-3 grid grid-cols-3 gap-2">
      {['1', '2', '3', '4', '5', '6', '7', '8', '9', '', '0', 'back'].map((k, i) => k === '' ? <span key={i} /> : (
        <button key={i} type="button" disabled={disabled} aria-label={k === 'back' ? 'Delete the last digit' : k} onClick={() => onKey(k)}
          className="h-14 rounded-md border border-line bg-white text-xl font-medium select-none hover:border-slate-400 active:bg-teal-wash disabled:opacity-60">{k === 'back' ? '⌫' : k}</button>
      ))}
    </div>
  );
}
