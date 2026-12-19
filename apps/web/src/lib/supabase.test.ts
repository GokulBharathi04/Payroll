import { describe, expect, it, vi } from 'vitest';

vi.mock('@supabase/supabase-js', () => ({ createClient: () => ({}) }));

import { errorText } from './supabase';

describe('errorText', () => {
  it('shows the database’s own refusals as they are (Settings: the frozen login code)', () => {
    expect(errorText({ code: 'P0001', message: 'The login code can\'t change while staff logins use it' }))
      .toBe('The login code can\'t change while staff logins use it');
  });
});
