import { createContext, useContext, type ReactNode } from 'react';
import type { EmployeeLink, Organisation, Outlet, Role } from './types';
import type { OrgAccess } from './access';
import type { WaitingForMe } from './attendance';

// The signed-in person's current organisation, their roles in it and its outlets.
export type OrgContextValue = {
  userId: string;
  userEmail: string;
  org: Organisation;
  roles: Role[];
  employee: EmployeeLink | null;
  access: OrgAccess[];
  outlets: Outlet[];
  switchOrg: (id: string) => void;
  reloadOrg: () => Promise<void>;
  waiting: WaitingForMe | null;          // requests this person can answer; null until known
  reloadWaiting: () => Promise<void>;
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
