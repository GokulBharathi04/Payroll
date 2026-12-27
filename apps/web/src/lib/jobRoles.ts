import type { JobRole } from './types';

export const roleLabel = (r: Pick<JobRole, 'title' | 'department'>) => r.department ? `${r.title}, ${r.department}` : r.title;
