import { useState, type FormEvent } from 'react';
import { sb, errorText } from '../lib/supabase';
import { Button, ErrorNote, Field, Notice, Tabs } from '../components/ui';

export default function AuthPage() {
  const [mode, setMode] = useState<'signin' | 'signup'>('signin');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [info, setInfo] = useState<string | null>(null);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setError(null); setInfo(null);
    try {
      if (mode === 'signin') {
        const { error } = await sb.auth.signInWithPassword({ email: email.trim(), password });
        if (error) throw error;
      } else {
        const { data, error } = await sb.auth.signUp({
          email: email.trim(), password,
          options: { emailRedirectTo: window.location.origin + window.location.pathname },
        });
        if (error) throw error;
        if (!data.session) setInfo('We’ve sent you an email. Open the link in it to confirm your account, then sign in here.');
      }
    } catch (err) {
      const msg = errorText(err);
      setError(/Invalid login credentials/i.test(msg) ? 'That email and password don’t match.'
        : /Email not confirmed/i.test(msg) ? 'Confirm your email first: open the link we sent you.' : msg);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="flex min-h-full items-center justify-center px-4 py-10">
      <div className="w-full max-w-sm">
        <h1 className="mb-1 text-2xl font-semibold text-navy">Payroll</h1>
        <p className="mb-6 text-sm text-muted">Monthly payroll for restaurants: attendance, salary rules and payslips.</p>
        <div className="rounded-lg border border-line bg-white p-5">
          <Tabs tabs={[{ key: 'signin', label: 'Sign in' }, { key: 'signup', label: 'Create account' }]} value={mode}
            onChange={k => { setMode(k as 'signin' | 'signup'); setError(null); setInfo(null); }} />
          <form onSubmit={submit} className="flex flex-col gap-3">
            <ErrorNote error={error} />
            {info && <Notice tone="ok">{info}</Notice>}
            <Field label="Email">
              <input className="input" type="email" autoComplete="email" required value={email} onChange={e => setEmail(e.target.value)} />
            </Field>
            <Field label="Password" hint={mode === 'signup' ? 'At least 6 characters' : undefined}>
              <input className="input" type="password" autoComplete={mode === 'signin' ? 'current-password' : 'new-password'}
                required minLength={6} value={password} onChange={e => setPassword(e.target.value)} />
            </Field>
            <Button type="submit" busy={busy}>{mode === 'signin' ? 'Sign in' : 'Create account'}</Button>
          </form>
        </div>
      </div>
    </div>
  );
}
