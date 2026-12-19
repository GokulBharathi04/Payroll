import { describe, it, expect } from 'vitest';
import { newSecretError } from './passwords';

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
