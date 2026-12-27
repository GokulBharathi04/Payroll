import { useEffect, useRef, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtClock, nextMark, REVIEW_REASONS, type Mark, type ReviewReason } from '../lib/attendance';
import { todayInIndia } from '../lib/format';
import { currentPosition, openCamera, takePicture, uploadAttendancePhoto } from '../lib/marking';
import type { EmployeeLink } from '../lib/types';
import { Button, ErrorNote, Loading, Modal, Notice } from '../components/ui';

type Result = { outlet_id: string; marked_at: string; review_status: 'ok' | 'needs_review'; review_reason: ReviewReason | null };

// The in and out button. Shown to employees who have a shift.
export default function MarkAttendance({ employee }: { employee: EmployeeLink }) {
  const { org, outlets } = useOrg();
  const [marking, setMarking] = useState<'in' | 'out' | null>(null);
  const [result, setResult] = useState<(Result & { kind: 'in' | 'out' }) | null>(null);
  const { data, error, reload } = useLoad(async () => {
    const [me, shifts, settings, marks] = await Promise.all([
      run<{ attendance_consent_at: string | null }>(sb.from('employees').select('attendance_consent_at').eq('id', employee.id).single()),
      run<{ shift_id: string | null }[]>(sb.from('employee_schedules').select('shift_id').eq('employee_id', employee.id)
        .lte('effective_from', todayInIndia()).order('effective_from', { ascending: false }).limit(1)),
      run<{ photo_required: boolean }>(sb.from('organisation_settings').select('photo_required').eq('organisation_id', org.id).single()),
      run<Mark[]>(sb.from('attendance_marks').select('*').eq('employee_id', employee.id).order('marked_at', { ascending: false }).limit(5)),
    ]);
    return { agreed: me.attendance_consent_at !== null, hasShift: !!shifts[0]?.shift_id, photo: settings.photo_required, marks };
  }, [employee.id, org.id]);

  if (error) return <ErrorNote error={error} />;
  if (!data) return <Loading />;
  if (!data.hasShift) return null;
  const next = nextMark(data.marks);
  const last = data.marks[0];
  return (
    <section className="rounded-lg border border-line bg-white p-4">
      <h2 className="text-sm font-semibold">Attendance</h2>
      {!data.agreed ? <Consent photo={data.photo} onAgreed={reload} /> : (
        <>
          <p className="mt-1 mb-3 text-sm text-muted">
            {next === 'out' ? `You marked in at ${fmtClock(last.marked_at)}, ${outletName(outlets, last.outlet_id)}.` : 'You are not marked in.'}
          </p>
          {result && <Notice tone={result.review_status === 'ok' ? 'ok' : 'warn'}>
            Marked {result.kind} at {fmtClock(result.marked_at)}, {outletName(outlets, result.outlet_id)}.
            {result.review_reason && ` ${REVIEW_REASONS[result.review_reason]}, so your supervisor will check it.`}
          </Notice>}
          <Button className="h-14 w-full text-base sm:w-64" onClick={() => { setResult(null); setMarking(next); }}>{next === 'in' ? 'Mark in' : 'Mark out'}</Button>
        </>
      )}
      {marking && <MarkModal kind={marking} photo={data.photo} employee={employee} onClose={() => setMarking(null)}
        onDone={async r => { setMarking(null); setResult({ ...r, kind: marking }); await reload(); }} />}
    </section>
  );
}

function Consent({ photo, onAgreed }: { photo: boolean; onAgreed: () => Promise<void> }) {
  const { busy, error, act } = useAction();
  return (
    <div className="mt-2 text-sm">
      <ErrorNote error={error} />
      <p>When you mark in or out, the app saves the time, where your phone is{photo ? ' and a photo of you' : ''}. It is used only to check attendance.</p>
      <p className="mt-2">Your location is taken only at that moment, never during the day. Your manager, your supervisor and the payroll team can see the time and place{photo ? '. Your supervisor and the payroll team can see the photo' : ''}.</p>
      <Button className="mt-3" busy={busy} onClick={() => act(async () => { await run(sb.rpc('give_attendance_consent')); await onAgreed(); })}>I agree</Button>
    </div>
  );
}

function MarkModal({ kind, photo, employee, onClose, onDone }: {
  kind: 'in' | 'out'; photo: boolean; employee: EmployeeLink; onClose: () => void; onDone: (r: Result) => Promise<void>;
}) {
  const { org } = useOrg();
  const video = useRef<HTMLVideoElement>(null);
  const [ready, setReady] = useState(!photo);
  const [cameraError, setCameraError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const { busy, error, act } = useAction();

  useEffect(() => {
    if (!photo) return;
    let live = true;
    let stream: MediaStream | null = null;
    setCameraError(null);
    openCamera().then(s => {
      if (!live) { s.getTracks().forEach(t => t.stop()); return; }
      stream = s;
      if (video.current) { video.current.srcObject = s; void video.current.play().catch(() => undefined); }
    }).catch((e: Error) => { if (live) setCameraError(e.message); });
    return () => { live = false; stream?.getTracks().forEach(t => t.stop()); };
  }, [photo, attempt]);

  const mark = () => act(async () => {
    const picture = photo && video.current ? await takePicture(video.current) : null;
    const [path, at] = await Promise.all([picture && uploadAttendancePhoto(org.id, employee.id, picture), currentPosition()]);
    await onDone(await run<Result>(sb.rpc('mark_attendance', {
      p_kind: kind, p_latitude: at?.latitude ?? null, p_longitude: at?.longitude ?? null, p_accuracy_m: at?.accuracy ?? null, p_photo_path: path,
    }).single()));
  });
  return (
    <Modal open title={kind === 'in' ? 'Mark in' : 'Mark out'} onClose={onClose}
      footer={<><Button variant="secondary" disabled={busy} onClick={onClose}>Cancel</Button>
        {cameraError ? <Button onClick={() => setAttempt(n => n + 1)}>Try the camera again</Button>
          : <Button busy={busy} disabled={!ready} onClick={mark}>{photo ? `Take photo and mark ${kind}` : `Mark ${kind}`}</Button>}</>}>
      <ErrorNote error={error ?? cameraError} />
      {photo && !cameraError && (
        <video ref={video} autoPlay playsInline muted onLoadedData={() => setReady(true)}
          className="mx-auto aspect-square w-full max-w-xs -scale-x-100 rounded-lg bg-slate-200 object-cover" />
      )}
      <p className="mt-3 text-sm text-muted">{busy ? 'Finding where you are. This can take a few seconds.' : 'Allow location if your phone asks.'}</p>
    </Modal>
  );
}
