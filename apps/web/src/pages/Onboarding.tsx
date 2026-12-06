import { useState, type FormEvent } from 'react';
import { sb, run } from '../lib/supabase';
import { useAction } from '../lib/hooks';
import { STATES } from '../lib/payroll';
import { Button, ErrorNote, Field, Select } from '../components/ui';

export default function Onboarding({ onCreated }: { onCreated: (id: string) => void }) {
  const [name, setName] = useState('');
  const [state, setState] = useState('KL');
  const { busy, error, act } = useAction();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    void act(async () => {
      const id = await run<string>(sb.rpc('create_organisation', { p_name: name, p_state_code: state }));
      onCreated(id);
    });
  };

  return (
    <div className="flex min-h-full items-center justify-center px-4 py-10">
      <form onSubmit={submit} className="w-full max-w-md rounded-lg border border-line bg-white p-6">
        <h1 className="mb-1 text-xl font-semibold">Set up your restaurant</h1>
        <p className="mb-5 text-sm text-muted">You’ll be the owner. You can add outlets and staff next, or load sample data to look around.</p>
        <ErrorNote error={error} />
        <div className="flex flex-col gap-3">
          <Field label="Restaurant or company name">
            <input className="input" required value={name} onChange={e => setName(e.target.value)} autoFocus />
          </Field>
          <Field label="State" hint="Decides Professional tax and minimum wages">
            <Select value={state} onChange={setState} options={STATES.map(s => ({ value: s.code, label: s.name }))} />
          </Field>
          <Button type="submit" busy={busy}>Continue</Button>
          <button type="button" className="text-sm text-muted underline" onClick={() => sb.auth.signOut()}>Sign out</button>
        </div>
      </form>
    </div>
  );
}
