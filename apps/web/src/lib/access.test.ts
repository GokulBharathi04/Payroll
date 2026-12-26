import { expect, test } from 'vitest';
import { canRunDesk, canRunPayroll, groupAccess } from './access';
import type { EmployeeLink, MemberRow, Organisation, Role } from './types';

const org1: Organisation = { id: 'o1', name: 'Beta Foods', state_code: 'TN', login_code: 'beta' };
const org2: Organisation = { id: 'o2', name: 'Alpha Cafe', state_code: 'KA', login_code: null };
const orgs: Record<string, Organisation> = { o1: org1, o2: org2 };

const m = (id: string, role: Role): MemberRow => ({ organisation_id: id, role, organisations: orgs[id] });
const link = (id: string): EmployeeLink => ({
  id: 'e-' + id, organisation_id: id, employee_no: 'E1', full_name: 'Asha', outlet_id: 'out1', organisations: orgs[id],
});

test('two role rows for one org merge', () => {
  expect(groupAccess([m('o1', 'supervisor'), m('o1', 'front_desk')], [])).toEqual([{ org: org1, roles: ['front_desk', 'supervisor'], employee: null }]);
});

test('employee-only org appears with no roles', () => {
  expect(groupAccess([], [link('o2')])).toEqual([{ org: org2, roles: [], employee: link('o2') }]);
});

test('member and employee in the same org combine', () => {
  expect(groupAccess([m('o1', 'supervisor')], [link('o1')])).toEqual([{ org: org1, roles: ['supervisor'], employee: link('o1') }]);
});

test('sorted by organisation name', () => {
  expect(groupAccess([m('o1', 'owner'), m('o2', 'owner')], []).map(a => a.org.id)).toEqual(['o2', 'o1']);
});

test('canRunPayroll', () => {
  expect(canRunPayroll(['owner'])).toBe(true);
  expect(canRunPayroll(['payroll'])).toBe(true);
  expect(canRunPayroll(['supervisor', 'front_desk'])).toBe(false);
  expect(canRunPayroll([])).toBe(false);
});

test('a manager can’t run payroll or the desk', () => {
  expect(canRunPayroll(['manager'])).toBe(false);
  expect(canRunDesk(['manager'])).toBe(false);
});

test('canRunDesk', () => {
  expect(canRunDesk(['owner'])).toBe(true);
  expect(canRunDesk(['payroll'])).toBe(true);
  expect(canRunDesk(['front_desk'])).toBe(true);
  expect(canRunDesk(['supervisor'])).toBe(false);
});
