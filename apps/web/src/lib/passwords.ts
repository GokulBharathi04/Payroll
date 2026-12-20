// Checks a new PIN (staff, exactly 6 digits) or password (at least 8 characters). Returns the message to show, or null.
export function newSecretError(value: string, confirm: string, pinOnly: boolean): string | null {
  if (pinOnly) {
    if (!/^\d{6}$/.test(value)) return 'Use exactly 6 digits.';
  } else if (value.length < 8) {
    return 'Use at least 8 characters.';
  }
  if (value !== confirm) return 'The two don’t match.';
  return null;
}

// Checks the create-account form. @payroll.local is kept for logins the owner makes in the app.
export function signUpError(email: string, password: string): string | null {
  if (/@payroll\.local$/i.test(email.trim())) return 'Use your own email address to create an account.';
  if (password.length < 8) return 'Use at least 8 characters.';
  return null;
}
