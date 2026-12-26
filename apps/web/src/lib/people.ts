import type { Person } from './chits';

// People who work here, and the one already chosen even if they have left.
export const personOptions = (people: Person[], keep?: string) =>
  people.filter(p => p.is_active || p.employee_id === keep).map(p => ({ value: p.employee_id, label: `${p.full_name} (${p.employee_no})` }));
