// Decides what to show after sign-in from the answer of my_login_state().
// An error is not the same as "no row": an error must never let someone past a forced change.
export type LoginGate = 'check_failed' | { mustChange: boolean; pinOnly: boolean };

export function loginGate(result: { data: unknown; error: unknown }): LoginGate {
  if (result.error) return 'check_failed';
  const row = Array.isArray(result.data) ? (result.data[0] as { must_change_password?: boolean; employee_login?: boolean } | undefined) : undefined;
  return { mustChange: !!row?.must_change_password, pinOnly: !!row?.employee_login };
}
