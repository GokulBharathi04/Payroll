import { describe, expect, it, vi } from 'vitest';
import { renderToStaticMarkup } from 'react-dom/server';

vi.mock('../lib/supabase', () => ({ sb: {}, errorText: (e: unknown) => String(e) }));
vi.mock('@marsidev/react-turnstile', () => ({ Turnstile: () => null }));

import { SetPasswordPage } from './Auth';

describe('SetPasswordPage', () => {
  it('offers a way out of a forced PIN or password change', () => {
    const html = renderToStaticMarkup(<SetPasswordPage pinOnly onDone={() => {}} onSignOut={() => {}} />);
    expect(html).toContain('Choose your PIN');
    expect(html).toContain('Sign out');
  });

  it('shows no sign-out when none is given', () => {
    const html = renderToStaticMarkup(<SetPasswordPage pinOnly={false} onDone={() => {}} />);
    expect(html).not.toContain('Sign out');
  });
});
