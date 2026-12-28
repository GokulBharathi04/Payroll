import { expect, test } from 'vitest';
import { coverState, notCovered, policyState, type Cover, type Policy } from './insurance';

const policy = (o: Partial<Policy>): Policy => ({
  id: 'p', insurer: 'Star', policy_no: null, kind: 'group_health', sum_insured: null, premium: 1000, period_from: '2027-01-01', period_to: '2027-12-31', notes: null, document_path: null, ...o,
});
const cover = (o: Partial<Cover>): Cover => ({
  id: 'c', policy_id: 'p', employee_id: 'e1', covered_from: '2027-01-01', covered_to: null, sum_insured: null, member_no: null, nominee_name: null, nominee_relation: null, premium_share: null, ...o,
});

test('a policy about to end is pointed out for 30 days', () => {
  expect(policyState(policy({}), '2026-12-31')).toEqual({ label: 'Starts 01 Jan 2027', tone: 'grey' });
  expect(policyState(policy({}), '2027-06-01')).toEqual({ label: 'Current', tone: 'green' });
  expect(policyState(policy({}), '2027-12-01')).toEqual({ label: 'Ends in 30 days', tone: 'amber' });
  expect(policyState(policy({}), '2027-12-30')).toEqual({ label: 'Ends tomorrow', tone: 'amber' });
  expect(policyState(policy({}), '2027-12-31')).toEqual({ label: 'Ends today', tone: 'amber' });
  expect(policyState(policy({}), '2028-01-01')).toEqual({ label: 'Ended', tone: 'grey' });
});
test('a cover lasts until its own end or the policy’s', () => {
  expect(coverState(cover({}), policy({}), '2027-06-01')).toBe('current');
  expect(coverState(cover({ covered_to: '2027-05-31' }), policy({}), '2027-06-01')).toBe('past');
  expect(coverState(cover({ covered_from: '2027-07-01' }), policy({}), '2027-06-01')).toBe('future');
  expect(coverState(cover({}), policy({}), '2028-01-01')).toBe('past');
});
test('active staff without cover, now or later in the policy', () => {
  const staff = [{ id: 'e1', is_active: true }, { id: 'e2', is_active: true }, { id: 'e3', is_active: false }, { id: 'e4', is_active: true }];
  const covers = [cover({}), cover({ employee_id: 'e4', covered_to: '2027-03-01' })];
  expect(notCovered(staff, covers, policy({}), '2027-06-01').map(e => e.id)).toEqual(['e2', 'e4']);
});
