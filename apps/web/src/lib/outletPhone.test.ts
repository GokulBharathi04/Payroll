import { expect, test } from 'vitest';
import { pressKey, stepAfterPin } from './outletPhone';
import { isOutletPhone } from './team';

test('the keypad', () => {
  expect(pressKey('', '7', 4)).toBe('7');
  expect(pressKey('123', '0', 4)).toBe('1230');
  expect(pressKey('1234', '5', 4)).toBe('1234');
  expect(pressKey('12', 'back', 4)).toBe('1');
  expect(pressKey('', 'back', 4)).toBe('');
});

test('the notice comes before the first mark', () => {
  expect(stepAfterPin({ agreed: false })).toBe('agree');
  expect(stepAfterPin({ agreed: true })).toBe('mark');
});

test('an outlet phone in the team list', () => {
  expect(isOutletPhone({ roles: ['device'] })).toBe(true);
  expect(isOutletPhone({ roles: ['supervisor'] })).toBe(false);
});
