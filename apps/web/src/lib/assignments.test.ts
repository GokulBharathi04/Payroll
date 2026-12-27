import { describe, expect, it } from 'vitest';
import { todayInIndia } from './format';
import { assignmentState, canCancelTransfer, type Assignment } from './assignments';

const a = (id: string, kind: Assignment['kind'], from: string, to: string | null): Assignment =>
  ({ id, employee_id: 'e', outlet_id: 'o', kind, effective_from: from, effective_to: to, reason: null });

describe('assignmentState', () => {
  it('counts the first and last day as current', () => {
    expect(assignmentState(a('1', 'temporary', '2026-12-10', '2026-12-12'), '2026-12-10')).toBe('current');
    expect(assignmentState(a('1', 'temporary', '2026-12-10', '2026-12-12'), '2026-12-12')).toBe('current');
  });
  it('knows past and future', () => {
    expect(assignmentState(a('1', 'temporary', '2026-12-10', '2026-12-12'), '2026-12-13')).toBe('past');
    expect(assignmentState(a('1', 'home', '2027-01-01', null), '2026-12-31')).toBe('future');
    expect(assignmentState(a('1', 'home', '2026-01-01', null), '2026-12-31')).toBe('current');
  });
});

describe('canCancelTransfer', () => {
  const first = a('1', 'home', '2024-01-01', '2026-12-15');
  const second = a('2', 'home', '2026-12-16', null);
  it('only the newest home outlet, and never the first', () => {
    expect(canCancelTransfer(second, [first, second])).toBe(true);
    expect(canCancelTransfer(first, [first, second])).toBe(false);
    expect(canCancelTransfer(a('1', 'home', '2024-01-01', null), [a('1', 'home', '2024-01-01', null)])).toBe(false);
    expect(canCancelTransfer(a('3', 'temporary', '2026-12-20', '2026-12-21'), [first, second])).toBe(false);
  });
});

describe('todayInIndia', () => {
  it('is the date in India, not the device’s', () => {
    expect(todayInIndia(new Date('2026-12-31T18:29:00Z'))).toBe('2026-12-31');
    expect(todayInIndia(new Date('2026-12-31T18:30:00Z'))).toBe('2027-01-01');
  });
});
