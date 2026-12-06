import { createContext, useContext, type ReactNode } from 'react';
import type { Membership, Organisation, Outlet, Role } from './types';

// The signed-in person's current organisation, their role in it and its outlets.
export type OrgContextValue = {
  userEmail: string;
  org: Organisation;
  role: Role;
  memberships: Membership[];
  outlets: Outlet[];
  switchOrg: (id: string) => void;
  reloadOrg: () => Promise<void>;
};

const OrgContext = createContext<OrgContextValue | null>(null);

export function OrgProvider({ value, children }: { value: OrgContextValue; children: ReactNode }) {
  return <OrgContext.Provider value={value}>{children}</OrgContext.Provider>;
}

export function useOrg(): OrgContextValue {
  const v = useContext(OrgContext);
  if (!v) throw new Error('useOrg outside OrgProvider');
  return v;
}

export const outletName = (outlets: Outlet[], id: string | null | undefined) =>
  id ? (outlets.find(o => o.id === id)?.name ?? '—') : 'All outlets';
