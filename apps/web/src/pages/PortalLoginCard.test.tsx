import { describe, expect, it, vi } from 'vitest';
import { renderToStaticMarkup } from 'react-dom/server';

vi.mock('../lib/supabase', () => ({ sb: {}, errorText: (e: unknown) => String(e) }));

import PortalLoginCard from './PortalLoginCard';
import { OrgProvider, type OrgContextValue } from '../lib/org';
import type { Employee } from '../lib/types';

const org = { id: 'o1', name: 'Kitchen A', state_code: 'KL', login_code: 'kitchena' };
const value: OrgContextValue = {
  userId: 'u0', userEmail: 'owner@example.com', org, roles: ['owner'], employee: null,
  access: [{ org, roles: ['owner'], employee: null }], outlets: [], switchOrg: () => {}, reloadOrg: async () => {}, waiting: null, reloadWaiting: async () => {},
};
const employee = {
  id: 'e7', organisation_id: 'o1', employee_no: 'E0007', full_name: 'Rajesh Kumar', is_active: true, user_id: 'u7',
} as Employee;

describe('PortalLoginCard', () => {
  it('says what the login is for without promising payslips', () => {
    const html = renderToStaticMarkup(
      <OrgProvider value={value}><PortalLoginCard employee={employee} onChanged={() => {}} /></OrgProvider>);
    expect(html).toContain('Lets this person sign in to the staff portal');
    expect(html).not.toContain('payslips');
    expect(html).not.toContain('kitchena-e0007');   // the name comes from the database: a linked login has its own
  });
});
