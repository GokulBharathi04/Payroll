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
