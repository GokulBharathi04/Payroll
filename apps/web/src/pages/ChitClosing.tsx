import { useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction, useLoad } from '../lib/hooks';
import { useOrg } from '../lib/org';
import { fmtDate } from '../lib/format';
import { latestCloseRequest, type ChitCloseRequest, type ChitGroup } from '../lib/chits';
import { Link } from '../lib/router';
import { Button, ErrorNote, Menu, Modal, Notice, ReasonModal, useToast } from '../components/ui';

const WARNING = 'This would close the current chit group. Do you want to proceed?';

// Closing a running group. The front desk and payroll ask from the menu and the owner decides; the owner can also
// close it from the menu. Either way the owner sees two dialogs before it closes.
export function useChitClosing(group: ChitGroup | undefined, onChanged: () => Promise<void>) {
  const { roles, userId } = useOrg();
  const toast = useToast();
  const isOwner = roles.includes('owner');
  const [step, setStep] = useState<'warning' | 'final' | 'decline' | null>(null);
  const [seen, setSeen] = useState<string | null>(null);   // the request that was waiting when the dialog opened
  const { busy, error, setError, act } = useAction();
  const id = group?.status === 'running' ? group.id : null;
  const requests = useLoad(async () => (id
    ? run<ChitCloseRequest[]>(sb.from('chit_close_requests').select('*').eq('group_id', id).order('requested_at', { ascending: false }).limit(1))
    : []), [id]);
  const latest = latestCloseRequest(requests.data);
  const waiting = latest?.status === 'waiting' ? latest : null;

  const open = (s: 'warning' | 'decline') => { setError(null); setSeen(waiting?.id ?? null); setStep(s); };
  const close = () => { setError(null); setStep(null); };
  const finish = async (text: string) => { setStep(null); await Promise.all([requests.reload(), onChanged()]); toast(text); };
  // When it is refused, someone else may have decided meanwhile: show how things are now, with the error.
  const attempt = (fn: () => Promise<void>) => act(async () => {
    try { await fn(); } catch (e) { await Promise.all([requests.reload(), onChanged()]); throw e; }
  });
  const ask = () => attempt(async () => { await run(sb.rpc('request_chit_close', { p_group_id: id })); await finish('Sent to the owner'); });
  const closeGroup = () => attempt(async () => { await run(sb.rpc('close_chit_group', { p_group_id: id, p_request_id: seen })); await finish('Chit group closed'); });
  const cancel = () => attempt(async () => { await run(sb.rpc('cancel_chit_close', { p_request_id: waiting!.id })); await finish('Request cancelled'); });

  if (!group || !id) return { menu: null, notice: null, dialogs: null };

  const menu = (isOwner || (requests.data && !waiting)) && (
    <Menu label="More" items={[{ label: 'Close this chit group', onClick: () => open('warning') }]} />
  );
  const notice = <>
    <ErrorNote error={requests.error} />
    {waiting && (
      <Notice tone="warn">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <span>{waiting.requested_by === userId ? 'You' : waiting.requested_by_name} asked to close this chit group on {fmtDate(waiting.requested_at)}.{!isOwner && ' It closes when the owner approves.'}</span>
          <span className="flex gap-2">
            {isOwner && <Button size="sm" variant="secondary" onClick={() => open('decline')}>Decline</Button>}
            {isOwner && <Button size="sm" variant="secondary" onClick={() => open('warning')}>Approve</Button>}
            {!isOwner && waiting.requested_by === userId && <Button size="sm" variant="secondary" busy={busy} onClick={cancel}>Cancel request</Button>}
          </span>
        </div>
      </Notice>
    )}
    {!step && <ErrorNote error={error} />}
    {latest?.status === 'declined' && <Notice>The owner declined closing this chit group on {fmtDate(latest.decided_at)}: {latest.note}</Notice>}
  </>;
  const dialogs = <>
    <Modal open={step === 'warning'} title={`Close ${group.name}?`} onClose={close}
      footer={<><Button variant="secondary" onClick={close}>Go back</Button>
        {isOwner ? <Button onClick={() => setStep('final')}>Continue</Button> : <Button busy={busy} onClick={ask}>Send to the owner</Button>}</>}>
      <ErrorNote error={error} />
      <p className="font-medium">{WARNING}</p>
      <p className="mt-2 text-sm text-muted">{isOwner ? 'Nothing closes yet. There is one more step.' : 'It goes to the owner first, and closes only when they approve.'}</p>
    </Modal>
    <Modal open={step === 'final'} title="Last check before closing" onClose={close}
      footer={<><Button variant="secondary" onClick={close}>Keep it running</Button><Button variant="danger" busy={busy} onClick={closeGroup}>Close {group.name}</Button></>}>
      <ErrorNote error={error} />
      <Notice tone="warn">A closed chit group can’t be opened again.</Notice>
      <ul className="list-disc space-y-1 pl-5 text-sm">
        <li>No more EMIs, payments or chits can be recorded or changed in it.</li>
        <li>It closes only if every ticket has taken the chit and every EMI is paid.</li>
        <li>Its reports stay here to read.</li>
      </ul>
    </Modal>
    <ReasonModal open={step === 'decline'} title="Decline closing this chit group?" confirmLabel="Decline" onClose={close}
      onConfirm={async reason => { await run(sb.rpc('decline_chit_close', { p_request_id: seen, p_reason: reason })); await finish('Request declined'); }} />
  </>;
  return { menu, notice, dialogs };
}

// Groups waiting for the owner, for the Chits list and the overview.
export function useWaitingCloses(enabled = true) {
  const { org } = useOrg();
  return useLoad(async () => (enabled
    ? run<(ChitCloseRequest & { chit_groups: { name: string } })[]>(sb.from('chit_close_requests').select('*, chit_groups(name)')
      .eq('organisation_id', org.id).eq('status', 'waiting').order('requested_at'))
    : []), [org.id, enabled]);
}

export function OwnerCloseNotice() {
  const { roles } = useOrg();
  const { data, error } = useWaitingCloses(roles.includes('owner'));
  return (
    <>
      <ErrorNote error={error} />
      {(data ?? []).map(r => (
        <Notice key={r.id} tone="warn">
          {r.requested_by_name} asked to close the chit group {r.chit_groups.name}.{' '}
          <Link to={`/chits/${r.group_id}`} className="font-medium underline">Look at the request</Link>
        </Notice>
      ))}
    </>
  );
}
