import { useCallback, useEffect, useRef, useState } from 'react';
import { errorText, run, sb } from './supabase';
import type { PayrollWindow } from './deductions';

// Loads data for a screen and reloads when the dependencies change.
export function useLoad<T>(load: () => Promise<T>, deps: unknown[]) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const seq = useRef(0);

  const reload = useCallback(async () => {
    const mine = ++seq.current;
    setLoading(true);
    try {
      const d = await load();
      if (mine === seq.current) { setData(d); setError(null); }
    } catch (e) {
      if (mine === seq.current) setError(errorText(e));
    } finally {
      if (mine === seq.current) setLoading(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);

  useEffect(() => { void reload(); }, [reload]);
  return { data, error, loading, reload, setData };
}

// Runs an action with a busy flag and an error message.
export function useAction() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const act = useCallback(async (fn: () => Promise<void>) => {
    setBusy(true);
    setError(null);
    try { await fn(); return true; } catch (e) { setError(errorText(e)); return false; } finally { setBusy(false); }
  }, []);
  return { busy, error, setError, act };
}

// The months payroll can be changed for today, by the server's date. `win` is null until it is known.
export function usePayrollWindow() {
  const { data: win, error: winError } = useLoad(() => run<PayrollWindow>(sb.rpc('payroll_window').single()), []);
  return { win, winError };
}
