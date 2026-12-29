import { useOrg } from '../lib/org';
import { waitingText } from '../lib/attendance';
import { Link } from '../lib/router';
import { Notice } from './ui';

// A small number beside a menu item or tab that leads to requests waiting for this person.
export function WaitingCount({ n }: { n: number }) {
  if (!n) return null;
  return <span className="ml-2 inline-block min-w-5 rounded-full bg-amber-400 px-1.5 text-center text-xs font-semibold text-ink tabular-nums">{n}<span className="sr-only"> waiting for you</span></span>;
}

// Where people land: what waits for their answer, with the way there.
export default function WaitingNote() {
  const { waiting } = useOrg();
  const text = waiting && waitingText(waiting);
  if (!text) return null;
  return <Notice tone="warn">Waiting for you: {text}. <Link to="/attendance/requests" className="font-medium underline">See requests</Link></Notice>;
}
