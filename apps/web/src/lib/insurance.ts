import type { Tone } from '../components/ui';
import { fmtDate } from './format';

export type PolicyKind = 'group_health' | 'group_accident' | 'other';
export type Policy = {
  id: string; organisation_id: string; insurer: string; policy_no: string | null; kind: PolicyKind; sum_insured: number | null; premium: number;
  period_from: string; period_to: string; notes: string | null; document_path: string | null;
};
export type Cover = {
  id: string; policy_id: string; employee_id: string; covered_from: string; covered_to: string | null; sum_insured: number | null;
  member_no: string | null; nominee_name: string | null; nominee_relation: string | null; premium_share: number | null;
};

export const KINDS: { value: PolicyKind; label: string }[] = [
  { value: 'group_health', label: 'Group health' }, { value: 'group_accident', label: 'Group accident' }, { value: 'other', label: 'Other' },
];
export const kindLabel = (k: PolicyKind) => KINDS.find(x => x.value === k)!.label;

const daysBetween = (a: string, b: string) => Math.round((Date.parse(b) - Date.parse(a)) / 86_400_000);

export function policyState(p: Policy, today: string): { label: string; tone: Tone } {
  if (today < p.period_from) return { label: `Starts ${fmtDate(p.period_from)}`, tone: 'grey' };
  const left = daysBetween(today, p.period_to);
  if (left < 0) return { label: 'Ended', tone: 'grey' };
  if (left > 30) return { label: 'Current', tone: 'green' };
  return { label: left === 0 ? 'Ends today' : left === 1 ? 'Ends tomorrow' : `Ends in ${left} days`, tone: 'amber' };
}

export function coverState(c: Cover, p: Policy, today: string): 'past' | 'current' | 'future' {
  const to = c.covered_to ?? p.period_to;
  return to < today ? 'past' : c.covered_from > today ? 'future' : 'current';
}

// Active staff with no cover in this policy today or later.
export const notCovered = <T extends { id: string; is_active: boolean }>(staff: T[], covers: Cover[], p: Policy, today: string): T[] =>
  staff.filter(e => e.is_active && !covers.some(c => c.policy_id === p.id && c.employee_id === e.id && coverState(c, p, today) !== 'past'));

// What an outlet's staff cost, with the insurance premiums. is_final is null where the month has no payslips.
export type OutletCost = { outlet_id: string; payslips: number; gross: number; employer_cost: number; is_final: boolean | null };
export function withInsurance(rows: OutletCost[], costs: { outlet_id: string; people: number; cost: number }[]): (OutletCost & { insurance: number })[] {
  const none = costs.filter(c => !rows.some(r => r.outlet_id === c.outlet_id))
    .map(c => ({ outlet_id: c.outlet_id, payslips: 0, gross: 0, employer_cost: 0, is_final: null }));
  return [...rows, ...none].map(r => ({ ...r, insurance: Number(costs.find(c => c.outlet_id === r.outlet_id)?.cost ?? 0) }));
}
