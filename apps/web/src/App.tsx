import { useCallback, useEffect, useState, type ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import { sb, run } from './lib/supabase';
import { useRoute, Link } from './lib/router';
import { OrgProvider, type OrgContextValue } from './lib/org';
import type { EmployeeLink, MemberRow, Outlet } from './lib/types';
import { ROLE_LABELS, canRunDesk, canRunPayroll, groupAccess, type OrgAccess } from './lib/access';
import { ATTENDANCE_MENU, DESK_MENU, employeeMenu } from './lib/employee';
import { WaitingCount } from './components/Waiting';
import { Button, Loading, ToastProvider, cx } from './components/ui';
import { loginGate, type LoginGate } from './lib/loginGate';
import { forgetReminders, listenForReminders, refreshReminders, signOut } from './lib/reminders';
import { stateName } from './lib/payroll';
import AuthPage, { SetPasswordPage } from './pages/Auth';
import Onboarding from './pages/Onboarding';
import Overview from './pages/Overview';
import Employees from './pages/Employees';
import EmployeePage from './pages/Employee';
import Structures from './pages/Structures';
import StructurePage from './pages/Structure';
import Runs from './pages/Runs';
import RunPage from './pages/Run';
import PayslipPage from './pages/Payslip';
import Settings from './pages/Settings';
import Uploads from './pages/Uploads';
import Home from './pages/Home';
import MyPayslips from './pages/MyPayslips';
import MyPayslip from './pages/MyPayslip';
import MyProfile from './pages/MyProfile';
import ParcelBills from './pages/ParcelBills';
import Chits from './pages/Chits';
import ChitGroupPage from './pages/ChitGroup';
import Staff from './pages/Staff';
import Attendance from './pages/Attendance';
import MyAttendance from './pages/MyAttendance';
import Bonuses from './pages/Bonuses';
import BonusRoundPage from './pages/BonusRound';
import Insurance, { PolicyPage } from './pages/Insurance';
import OutletPhone from './pages/OutletPhone';
import { canSeeAttendance, loadWaitingForMe, waitingTotal } from './lib/attendance';
import { useLoad } from './lib/hooks';

listenForReminders();

const ORG_KEY = 'payroll.org';
const readOrgKey = () => { try { return localStorage.getItem(ORG_KEY); } catch { return null; } };
const writeOrgKey = (id: string) => { try { localStorage.setItem(ORG_KEY, id); } catch { /* private window */ } };

export default function App() {
  const [session, setSession] = useState<Session | null | undefined>(undefined);
  const [recovering, setRecovering] = useState(false);

  useEffect(() => {
    sb.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = sb.auth.onAuthStateChange((event, s) => {
      if (event === 'PASSWORD_RECOVERY') setRecovering(true);
      if (event === 'SIGNED_OUT') void forgetReminders().catch(() => { /* the next reminder finds the address gone */ });
      setSession(s);
    });
    return () => data.subscription.unsubscribe();
  }, []);

  return (
    <ToastProvider>
      {session === undefined ? <Loading />
        : session && recovering ? <SetPasswordPage pinOnly={false} onDone={() => { setRecovering(false); window.location.hash = '/'; }} />
        : session ? <ForcedChangeGate session={session} />
        : <AuthPage />}
    </ToastProvider>
  );
}

// Before any payroll screen: a temporary PIN or password has to be replaced first.
function ForcedChangeGate({ session }: { session: Session }) {
  const [gate, setGate] = useState<LoginGate | null>(null);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let live = true;
    setGate(null);
    void sb.rpc('my_login_state').then(res => { if (live) setGate(loginGate(res)); });
    return () => { live = false; };
  }, [session.user.id, attempt]);

  if (gate === null) return <Loading />;
  if (gate === 'check_failed') {
    return (
      <div className="flex min-h-full items-center justify-center px-4 py-10">
        <div className="w-full max-w-sm rounded-lg border border-line bg-white p-5">
          <p className="mb-4 text-sm">We couldn’t check your login. Check your connection and try again.</p>
          <div className="flex gap-3">
            <Button type="button" onClick={() => setAttempt(n => n + 1)}>Try again</Button>
            <Button type="button" variant="secondary" onClick={() => { void signOut(); }}>Sign out</Button>
          </div>
        </div>
      </div>
    );
  }
  if (gate.mustChange) {
    return <SetPasswordPage pinOnly={gate.pinOnly} onDone={() => setGate({ ...gate, mustChange: false })}
      onSignOut={() => { void signOut(); }} />;
  }
  return <SignedIn session={session} />;
}

function SignedIn({ session }: { session: Session }) {
  const [access, setAccess] = useState<OrgAccess[] | null>(null);
  const [outlets, setOutlets] = useState<Outlet[]>([]);
  const [orgId, setOrgId] = useState<string | null>(readOrgKey());

  const load = useCallback(async () => {
    const orgFields = 'organisations(id, name, state_code, login_code)';
    const [members, links] = await Promise.all([
      run<MemberRow[]>(sb.from('organisation_members')
        .select(`organisation_id, role, ${orgFields}`)
        .eq('user_id', session.user.id)),
      run<EmployeeLink[]>(sb.from('employees')
        .select(`id, organisation_id, employee_no, full_name, outlet_id, ${orgFields}`)
        .eq('user_id', session.user.id)),
    ]);
    const list = groupAccess(members, links);
    setAccess(list);
    const current = list.find(a => a.org.id === orgId) ?? list[0];
    if (current) {
      setOrgId(current.org.id);
      const os = await run<Outlet[]>(sb.from('outlets').select('*').eq('organisation_id', current.org.id).order('name'));
      setOutlets(os);
    }
  }, [session.user.id, orgId]);

  useEffect(() => { void load(); }, [load]);
  useEffect(() => { void refreshReminders(); }, [session.user.id]);

  if (access === null) return <Loading />;
  const current = access.find(a => a.org.id === orgId) ?? access[0];
  if (!current) return <Onboarding onCreated={id => { writeOrgKey(id); setOrgId(id); void load(); }} />;

  const value: Omit<OrgContextValue, 'waiting' | 'reloadWaiting'> = {
    userId: session.user.id,
    userEmail: session.user.email ?? '',
    org: current.org,
    roles: current.roles,
    employee: current.employee,
    access,
    outlets,
    switchOrg: id => { writeOrgKey(id); setOrgId(id); },
    reloadOrg: load,
  };
  return <WithWaiting key={current.org.id} value={value} />;
}

// Counts what waits for this person again on every screen they open. If that fails, the screens work without the count.
function WithWaiting({ value: v }: { value: Omit<OrgContextValue, 'waiting' | 'reloadWaiting'> }) {
  const route = useRoute();
  const { data: waiting, reload: reloadWaiting } = useLoad(() => loadWaitingForMe(v.org.id, v.roles, v.employee?.id ?? null), [v.org.id, v.roles, v.employee?.id, route.path]);
  const value = { ...v, waiting, reloadWaiting };
  return <OrgProvider value={value}>{v.roles.includes('device') ? <OutletPhone /> : <Shell value={value} />}</OrgProvider>;
}

const NAV = [
  { to: '/', label: 'Overview', match: (p: string) => p === '/' },
  { to: '/payroll', label: 'Payroll runs', match: (p: string) => p.startsWith('/payroll') || p.startsWith('/payslips') },
  ATTENDANCE_MENU,
  { to: '/uploads', label: 'Uploads', match: (p: string) => p.startsWith('/uploads') },
  { to: '/employees', label: 'Employees', match: (p: string) => p.startsWith('/employees') },
  ...DESK_MENU,
  { to: '/bonuses', label: 'Bonuses', match: (p: string) => p.startsWith('/bonuses') },
  { to: '/insurance', label: 'Insurance', match: (p: string) => p.startsWith('/insurance') },
  { to: '/structures', label: 'Salary structures', match: (p: string) => p.startsWith('/structures') },
  { to: '/settings', label: 'Settings', match: (p: string) => p.startsWith('/settings') },
];

function Shell({ value }: { value: OrgContextValue }) {
  const route = useRoute();
  const [menuOpen, setMenuOpen] = useState(false);
  useEffect(() => setMenuOpen(false), [route.path]);
  const [a, b, c] = route.segments;
  const office = canRunPayroll(value.roles);
  const nav = office ? NAV : employeeMenu(value.roles, value.employee);

  let page: ReactNode;
  if (canRunDesk(value.roles) && a === 'chits') page = b ? <ChitGroupPage id={b} /> : <Chits />;
  else if (canRunDesk(value.roles) && a === 'parcel-bills') page = <ParcelBills />;
  else if (canSeeAttendance(value.roles) && a === 'attendance') page = <Attendance tab={b} />;
  else if (!office) {
    const me = value.employee;
    if (me && a === 'my' && b === 'payslips') page = c ? <MyPayslip id={c} employee={me} /> : <MyPayslips employee={me} />;
    else if (me && a === 'my' && b === 'attendance') page = <MyAttendance employee={me} />;
    else if (me && a === 'my' && b === 'profile') page = <MyProfile employee={me} />;
    else if (a === 'staff' && value.roles.includes('manager')) page = <Staff />;
    else page = <Home />;
  }
  else if (!a) page = <Overview />;
  else if (a === 'employees') page = b ? <EmployeePage id={b} /> : <Employees />;
  else if (a === 'structures') page = b ? <StructurePage id={b} /> : <Structures />;
  else if (a === 'payroll') page = b ? <RunPage id={b} /> : <Runs />;
  else if (a === 'payslips' && b) page = <PayslipPage id={b} />;
  else if (a === 'bonuses') page = b ? <BonusRoundPage key={b} id={b} /> : <Bonuses />;
  else if (a === 'insurance') page = b ? <PolicyPage key={b} id={b} /> : <Insurance />;
  else if (a === 'settings') page = <Settings />;
  else if (a === 'uploads') page = <Uploads />;
  else page = <p className="text-muted">This page doesn’t exist. <Link to="/" className="text-teal-ink underline">Go to the overview</Link>.</p>;

  return (
    <div className="flex min-h-full flex-col md:flex-row">
      <aside className="bg-navy text-white md:sticky md:top-0 md:h-screen md:w-60 md:shrink-0 print:hidden">
        <div className="flex items-center justify-between px-4 py-3 md:block md:py-5">
          <div>
            <div className="text-base font-semibold">Payroll</div>
            <div className="text-xs text-white/60">{value.org.name}</div>
          </div>
          <button type="button" className="rounded px-2 py-1 text-sm ring-1 ring-white/30 md:hidden" onClick={() => setMenuOpen(o => !o)}>
            Menu{!menuOpen && <WaitingCount n={value.waiting ? waitingTotal(value.waiting) : 0} />}
          </button>
        </div>
        <nav className={cx('flex-col gap-0.5 px-2 pb-3 md:flex', menuOpen ? 'flex' : 'hidden')}>
          {nav.map(n => (
            <Link key={n.to} to={n.to}
              className={cx('rounded-md px-3 py-2 text-sm', n.match(route.path) ? 'bg-white/15 font-medium' : 'text-white/80 hover:bg-white/10')}>
              {n.label}{n.to === ATTENDANCE_MENU.to && <WaitingCount n={value.waiting ? waitingTotal(value.waiting) : 0} />}
            </Link>
          ))}
          <div className="mt-4 border-t border-white/15 px-3 pt-3 text-xs text-white/60">
            {value.access.length > 1 && (
              <select className="mb-2 w-full rounded bg-navy-soft px-2 py-1 text-white" value={value.org.id} onChange={e => value.switchOrg(e.target.value)}>
                {value.access.map(x => <option key={x.org.id} value={x.org.id}>{x.org.name}</option>)}
              </select>
            )}
            <div className="truncate">{value.userEmail}</div>
            <div>{stateName(value.org.state_code)} · {value.roles.length ? value.roles.map(r => ROLE_LABELS[r]).join(', ') : 'Employee'}</div>
            <button type="button" className="mt-2 text-white/80 underline hover:text-white" onClick={() => signOut()}>Sign out</button>
          </div>
        </nav>
      </aside>
      <main className="min-w-0 flex-1 px-4 py-5 md:px-8 md:py-7 print:p-0">
        <div className="mx-auto max-w-6xl">{page}</div>
      </main>
    </div>
  );
}
