// Where an employee works: a home outlet over time, and days helping out somewhere else.
export type Assignment = {
  id: string; employee_id: string; outlet_id: string; kind: 'home' | 'temporary';
  effective_from: string; effective_to: string | null; reason: string | null;
};
export type OutletMove = Pick<Assignment, 'outlet_id' | 'kind' | 'effective_from' | 'effective_to'>;

export function assignmentState(a: Pick<Assignment, 'effective_from' | 'effective_to'>, today: string): 'past' | 'current' | 'future' {
  if (a.effective_from > today) return 'future';
  return a.effective_to && a.effective_to < today ? 'past' : 'current';
}

// The newest home outlet can be undone, unless it is where they started.
export const canCancelTransfer = (a: Assignment, all: Assignment[]) =>
  a.kind === 'home' && !a.effective_to && all.some(x => x.kind === 'home' && x.id !== a.id);
