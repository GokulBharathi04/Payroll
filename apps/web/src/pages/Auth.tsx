import { useState, type FormEvent } from 'react';
import { Turnstile } from '@marsidev/react-turnstile';
import { sb, errorText } from '../lib/supabase';
import { newSecretError, signUpError } from '../lib/passwords';
import { Button, ErrorNote, Field, Notice, Tabs } from '../components/ui';

type Mode = 'signin' | 'signup' | 'reset';

// Where Supabase sends people back to from email links (this page).
const backHere = () => window.location.origin + window.location.pathname;

// A plain username (no @) signs in as <username>@payroll.local, e.g. the built-in "admin" account.
const loginEmail = (v: string) => (v.includes('@') ? v.trim() : `${v.trim().toLowerCase()}@payroll.local`);

const TURNSTILE_SITE_KEY = ((import.meta as unknown as { env?: Record<string, string | undefined> }).env ?? {}).VITE_TURNSTILE_SITE_KEY || '';

export default function AuthPage() {
  const [mode, setMode] = useState<Mode>('signin');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [info, setInfo] = useState<string | null>(null);
  const [captchaToken, setCaptchaToken] = useState<string | null>(null);
  const [captchaKey, setCaptchaKey] = useState(0);

  const switchTo = (m: Mode) => { setMode(m); setError(null); setInfo(null); };
  // A token works once: after each attempt the widget is shown again for a fresh one.
  const captchaOptions = TURNSTILE_SITE_KEY && captchaToken ? { captchaToken } : {};

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (mode === 'signup') {
      const problem = signUpError(email, password);
      if (problem) { setError(problem); setInfo(null); return; }
    }
    setBusy(true); setError(null); setInfo(null);
    try {
      if (mode === 'signin') {
        const { error } = await sb.auth.signInWithPassword({ email: loginEmail(email), password, options: captchaOptions });
        if (error) throw error;
      } else if (mode === 'signup') {
        const { data, error } = await sb.auth.signUp({
          email: email.trim(), password, options: { emailRedirectTo: backHere(), ...captchaOptions },
        });
        if (error) throw error;
        // Supabase answers "ok" for an email that already has an account, but with no identities and no email sent.
        if (data.user && (data.user.identities?.length ?? 0) === 0) {
          setError('There’s already an account with this email. Sign in, or reset your password if you’ve forgotten it.');
        } else if (!data.session) {
          setInfo('We’ve sent you an email. Open the link in it to confirm your account, then sign in here.');
        }
      } else {
        const { error } = await sb.auth.resetPasswordForEmail(email.trim(), { redirectTo: backHere(), ...captchaOptions });
        if (error) throw error;
        setInfo('If there’s an account for this email, we’ve sent a link to set a new password. Open it on this computer.');
      }
    } catch (err) {
      const msg = errorText(err);
      setError(/Invalid login credentials/i.test(msg) ? 'That username or email and password or PIN don’t match.'
        : /Email not confirmed/i.test(msg) ? 'Confirm your email first: open the link we sent you.'
        : /rate limit|security purposes/i.test(msg) ? 'Too many emails sent in a short time. Wait a few minutes and try again.'
        : msg);
    } finally {
      setBusy(false);
      if (TURNSTILE_SITE_KEY) { setCaptchaToken(null); setCaptchaKey(k => k + 1); }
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
            <Field label={mode === 'signin' ? 'Email or username' : 'Email'}
              hint={mode === 'signin' ? 'Staff: your restaurant code and employee number, like aasife-e0007' : undefined}>
              <input className="input" type={mode === 'signin' ? 'text' : 'email'} autoComplete={mode === 'signin' ? 'username' : 'email'} required value={email} onChange={e => setEmail(e.target.value)} />
            </Field>
            {mode !== 'reset' && (
              <Field label={mode === 'signin' ? 'Password or PIN' : 'Password'} hint={mode === 'signup' ? 'At least 8 characters' : undefined}>
                <input className="input" type="password" autoComplete={mode === 'signin' ? 'current-password' : 'new-password'}
                  required minLength={mode === 'signup' ? 8 : 6} value={password} onChange={e => setPassword(e.target.value)} />
              </Field>
            )}
            {TURNSTILE_SITE_KEY && (
              <Turnstile key={captchaKey} siteKey={TURNSTILE_SITE_KEY} onSuccess={setCaptchaToken}
                onExpire={() => setCaptchaToken(null)} onError={() => setCaptchaToken(null)} />
            )}
            <Button type="submit" busy={busy || (!!TURNSTILE_SITE_KEY && !captchaToken)}>{label}</Button>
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

// Shown after opening a password reset link, and after a first sign-in with a temporary PIN or password.
// onSignOut gives a way out of the forced change (someone else's device, or no time now).
export function SetPasswordPage({ pinOnly, onDone, onSignOut }: { pinOnly: boolean; onDone: () => void; onSignOut?: () => void }) {
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const problem = newSecretError(password, confirm, pinOnly);
    if (problem) { setError(problem); return; }
    setBusy(true); setError(null);
    try {
      const { error } = await sb.auth.updateUser({ password });
      if (error) throw error;
      const { error: markError } = await sb.rpc('mark_password_changed');
      if (markError) throw markError;
      onDone();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  const inputProps = pinOnly
    ? { type: 'password', inputMode: 'numeric' as const, maxLength: 6, pattern: '[0-9]*' }
    : { type: 'password' };

  return (
    <div className="flex min-h-full items-center justify-center px-4 py-10">
      <form onSubmit={submit} className="w-full max-w-sm rounded-lg border border-line bg-white p-5">
        <h1 className="mb-4 text-base font-semibold">{pinOnly ? 'Choose your PIN' : 'Choose a new password'}</h1>
        <div className="flex flex-col gap-3">
          <ErrorNote error={error} />
          <Field label={pinOnly ? 'New PIN' : 'New password'} hint={pinOnly ? '6 digits' : 'At least 8 characters'}>
            <input className="input" {...inputProps} autoComplete="new-password" required value={password}
              onChange={e => setPassword(e.target.value)} autoFocus />
          </Field>
          <Field label="Type it again">
            <input className="input" {...inputProps} autoComplete="new-password" required value={confirm}
              onChange={e => setConfirm(e.target.value)} />
          </Field>
          <Button type="submit" busy={busy}>{pinOnly ? 'Save PIN' : 'Save password'}</Button>
          {onSignOut && (
            <button type="button" className="text-sm text-teal-ink hover:underline" onClick={onSignOut}>Sign out</button>
          )}
        </div>
      </form>
    </div>
  );
}
