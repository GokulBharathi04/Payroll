import { expect, test } from 'vitest';
import { formulaCodes, parseFormula } from './formula';

const n = (v: string) => ({ t: 'num', v });
const c = (v: string) => ({ t: 'code', v });
const op = (v: string, ...a: unknown[]) => ({ t: 'op', v, a });
const fn = (v: string, ...a: unknown[]) => ({ t: 'fn', v, a });

test('times before plus, left to right', () => {
  expect(parseFormula('A + 2 * B')).toEqual(op('+', c('A'), op('*', n('2'), c('B'))));
  expect(parseFormula('A - B - 1')).toEqual(op('-', op('-', c('A'), c('B')), n('1')));
  expect(parseFormula('(A + 2) * B')).toEqual(op('*', op('+', c('A'), n('2')), c('B')));
});
test('percent, minus and typed signs', () => {
  expect(parseFormula('A × 8.33%')).toEqual(op('*', c('A'), op('%', n('8.33'))));
  expect(parseFormula('−A ÷ 2')).toEqual(op('/', op('neg', c('A')), n('2')));
  expect(parseFormula('-5%')).toEqual(op('neg', op('%', n('5'))));
});
test('functions, in any case', () => {
  expect(parseFormula('Round(min(wages_earned, 7000), 0)')).toEqual(fn('round', fn('min', c('WAGES_EARNED'), n('7000')), n('0')));
  expect(parseFormula('if(A >= 30 and B <> 1 or C = 2, 1, 0)')).toEqual(
    fn('if', op('or', op('and', op('>=', c('A'), n('30')), op('<>', c('B'), n('1'))), op('=', c('C'), n('2'))), n('1'), n('0')));
  expect(parseFormula('if(A ≤ 3, 1, 0)')).toEqual(fn('if', op('<=', c('A'), n('3')), n('1'), n('0')));
});
test('says what is wrong', () => {
  expect(() => parseFormula('  ')).toThrow('Write the formula');
  expect(() => parseFormula('A +')).toThrow('The formula stops too early');
  expect(() => parseFormula('(A + 1')).toThrow('A bracket isn’t closed');
  expect(() => parseFormula('A B')).toThrow('“B” isn’t expected here');
  expect(() => parseFormula('A $ 1')).toThrow('“$” can’t be used in a formula');
  expect(() => parseFormula('sum(A)')).toThrow('There is no function “sum”. Use min, max, round or if');
  expect(() => parseFormula('if(A, 1)')).toThrow('if needs three parts: if(condition, then, otherwise)');
  expect(() => parseFormula('round(A, 1, 2)')).toThrow('round takes an amount and, if needed, decimal places');
  expect(() => parseFormula('min()')).toThrow('min needs at least one amount');
  expect(() => parseFormula('1 < A < 3')).toThrow('“<” isn’t expected here');
  expect(() => parseFormula('(((((((((((((((((((((((((((((((((((1')).toThrow('The formula is too long');
});
test('the inputs a formula uses', () => {
  expect(formulaCodes(parseFormula('A + min(B, A) * 2'))).toEqual(['A', 'B']);
});
test('7,000 is not two amounts', () => {
  const commas = 'Write 7000, not 7,000. Between two amounts, put a space after the comma';
  expect(() => parseFormula('min(A, 7,000)')).toThrow(commas);
  expect(() => parseFormula('A + 1,25,000')).toThrow(commas);
  expect(() => parseFormula('min(A, 7, 000)')).toThrow('“000” can’t be used in a formula');
  expect(parseFormula('min(A,7000, 10)')).toEqual(fn('min', c('A'), n('7000'), n('10')));
  expect(parseFormula('0.5')).toEqual(n('0.5'));
});
