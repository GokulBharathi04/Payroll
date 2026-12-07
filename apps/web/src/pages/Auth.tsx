import { useState, type FormEvent } from 'react';
import { sb, errorText } from '../lib/supabase';
import { Button, ErrorNote, Field, Notice, Tabs } from '../components/ui';

type Mode = 'signin' | 'signup' | 'reset';

// Where Supabase sends people back to from email links (this page).
const backHere = () => window.location.origin + window.location.pathname;

// A plain username (no @) signs in as <username>@payroll.local, e.g. the built-in "admin" account.
const loginEmail = (v: string) => (v.includes('@') ? v.trim() : `${v.trim().toLowerCase()}@payroll.local`);

export default function AuthPage() {
  const [mode, setMode] = useState<Mode>('signin');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [info, setInfo] = useState<string | null>(null);

  const switchTo = (m: Mode) => { setMode(m); setError(null); setInfo(null); };

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setError(null); setInfo(null);
    try {
      if (mode === 'signin') {
        const { error } = await sb.auth.signInWithPassword({ email: loginEmail(email), password });
        if (error) throw error;
      } else if (mode === 'signup') {
        const { data, error } = await sb.auth.signUp({
          email: email.trim(), password, options: { emailRedirectTo: backHere() },
        });
        if (error) throw error;
        // Supabase answers "ok" for an email that already has an account, but with no identities and no email sent.
        if (data.user && (data.user.identities?.length ?? 0) === 0) {
          setError('There’s already an account with this email. Sign in, or reset your password if you’ve forgotten it.');
        } else if (!data.session) {
          setInfo('We’ve sent you an email. Open the link in it to confirm your account, then sign in here.');
        }
      } else {
        const { error } = await sb.auth.resetPasswordForEmail(email.trim(), { redirectTo: backHere() });
        if (error) throw error;
        setInfo('If there’s an account for this email, we’ve sent a link to set a new password. Open it on this computer.');
      }
    } catch (err) {
      const msg = errorText(err);
      setError(/Invalid login credentials/i.test(msg) ? 'That email or username and password don’t match. Check the password, or reset it.'
        : /Email not confirmed/i.test(msg) ? 'Confirm your email first: open the link we sent you.'
        : /rate limit|security purposes/i.test(msg) ? 'Too many emails sent in a short time. Wait a few minutes and try again.'
        : msg);
    } finally {
      setBusy(false);
    }
  };

  const label = { signin: 'Sign in', signup: 'Create account', reset: 'Send reset link' }[mode];

  return (
    <div className="flex min-h-full items-center justify-center px-4 py-10">
      <div className="w-full max-w-sm">
        <h1 className="mb-1 text-2xl font-semibold text-navy">Payroll</h1>
        <p className="mb-6 text-sm text-muted">Monthly payroll for restaurants: attendance, salary rules and payslips.</p>
        <div className="rounded-lg border border-line bg-white p-5">
          {mode === 'reset' ? (
            <h2 className="mb-4 text-base font-semibold">Reset your password</h2>
          ) : (
            <Tabs tabs={[{ key: 'signin', label: 'Sign in' }, { key: 'signup', label: 'Create account' }]} value={mode}
              onChange={k => switchTo(k as Mode)} />
          )}
          <form onSubmit={submit} className="flex flex-col gap-3">
            <ErrorNote error={error} />
            {info && <Notice tone="ok">{info}</Notice>}
            <Field label={mode === 'signin' ? 'Email or username' : 'Email'}>
              <input className="input" type={mode === 'signin' ? 'text' : 'email'} autoComplete={mode === 'signin' ? 'username' : 'email'} required value={email} onChange={e => setEmail(e.target.value)} />
            </Field>
            {mode !== 'reset' && (
              <Field label="Password" hint={mode === 'signup' ? 'At least 6 characters' : undefined}>
                <input className="input" type="password" autoComplete={mode === 'signin' ? 'current-password' : 'new-password'}
                  required minLength={6} value={password} onChange={e => setPassword(e.target.value)} />
              </Field>
            )}
            <Button type="submit" busy={busy}>{label}</Button>
            {mode === 'signin' && (
              <button type="button" className="text-sm text-teal-ink hover:underline" onClick={() => switchTo('reset')}>Forgot password?</button>
            )}
            {mode === 'reset' && (
              <button type="button" className="text-sm text-teal-ink hover:underline" onClick={() => switchTo('signin')}>Back to sign in</button>
            )}
          </form>
        </div>
      </div>
    </div>
  );
}

// Shown after opening a password reset link: the person is signed in and sets a new password.
export function SetPasswordPage({ onDone }: { onDone: () => void }) {
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (password !== confirm) { setError('The two passwords don’t match.'); return; }
    setBusy(true); setError(null);
    try {
      const { error } = await sb.auth.updateUser({ password });
      if (error) throw error;
      onDone();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="flex min-h-full items-center justify-center px-4 py-10">
      <form onSubmit={submit} className="w-full max-w-sm rounded-lg border border-line bg-white p-5">
        <h1 className="mb-4 text-base font-semibold">Set a new password</h1>
        <div className="flex flex-col gap-3">
          <ErrorNote error={error} />
          <Field label="New password" hint="At least 6 characters">
            <input className="input" type="password" autoComplete="new-password" required minLength={6} value={password} onChange={e => setPassword(e.target.value)} autoFocus />
          </Field>
          <Field label="Type it again">
            <input className="input" type="password" autoComplete="new-password" required minLength={6} value={confirm} onChange={e => setConfirm(e.target.value)} />
          </Field>
          <Button type="submit" busy={busy}>Save password</Button>
        </div>
      </form>
    </div>
  );
}
