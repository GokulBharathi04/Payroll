import { describe, it, expect } from 'vitest';
import { newSecretError, signUpError } from './passwords';

describe('newSecretError', () => {
  it('asks for exactly 6 digits for a PIN', () => {
    expect(newSecretError('12345', '12345', true)).toBe('Use exactly 6 digits.');
    expect(newSecretError('12a456', '12a456', true)).toBe('Use exactly 6 digits.');
  });
  it('checks the two entries match', () => {
    expect(newSecretError('123456', '123457', true)).toBe('The two don’t match.');
  });
  it('accepts a valid PIN', () => {
    expect(newSecretError('123456', '123456', true)).toBeNull();
  });
  it('asks for at least 8 characters for a password', () => {
    expect(newSecretError('short', 'short', false)).toBe('Use at least 8 characters.');
    expect(newSecretError('long enough', 'long enough', false)).toBeNull();
  });
});

describe('signUpError', () => {
  it('asks for at least 8 characters', () => {
    expect(signUpError('owner@example.com', '123456')).toBe('Use at least 8 characters.');
    expect(signUpError('owner@example.com', 'long enough')).toBeNull();
  });
  it('keeps staff usernames for logins the owner makes', () => {
    expect(signUpError('kitchena-e0007@payroll.local', 'long enough')).toBe('Use your own email address to create an account.');
    expect(signUpError(' Desk@Payroll.Local ', 'long enough')).toBe('Use your own email address to create an account.');
  });
});
