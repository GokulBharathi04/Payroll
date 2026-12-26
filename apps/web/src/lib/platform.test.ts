import { expect, test } from 'vitest';
import { isNativeApp } from './platform';

test('the website is not the native app', () => expect(isNativeApp()).toBe(false));
