// Reads a bonus formula into a tree. The database checks the tree again and works it out (private.eval_formula):
// nothing typed here is ever run as code.
export type FormulaNode = { t: 'num' | 'code'; v: string } | { t: 'op' | 'fn'; v: string; a: FormulaNode[] };

const FUNCTIONS = ['min', 'max', 'round', 'if'];
const SIGNS: Record<string, string> = { '×': '*', '÷': '/', '−': '-', '–': '-', '≤': '<=', '≥': '>=', '≠': '<>', '!=': '<>', '==': '=' };
const TOKEN = /\s*(?:(\d+(?:\.\d+)?)|([A-Za-z][A-Za-z0-9_]*)|(<=|>=|<>|!=|==|[-+*/%()<>=,×÷−–≤≥≠])|(\S))/gy;
// Loosest first. Comparisons don't chain.
const LEVELS = [['or'], ['and'], ['<', '<=', '>', '>=', '=', '<>'], ['+', '-'], ['*', '/']];

type Token = { kind: 'num' | 'word' | 'sign'; v: string; text: string };

function tokens(text: string): Token[] {
  if (/(^|[^\w.])\d{1,3}(,\d{2,3})+(?![\w.])/.test(text)) throw new Error('Write 7000, not 7,000. Between two amounts, put a space after the comma');
  const out: Token[] = [];
  for (const [, num, word, sign, other] of text.trim().matchAll(TOKEN)) {
    if (other || /^0\d/.test(num ?? '')) throw new Error(`“${other ?? num}” can’t be used in a formula`);
    if (num) out.push({ kind: 'num', v: num, text: num });
    else if (word) out.push(/^(and|or)$/i.test(word) ? { kind: 'sign', v: word.toLowerCase(), text: word } : { kind: 'word', v: word, text: word });
    else out.push({ kind: 'sign', v: SIGNS[sign] ?? sign, text: sign });
  }
  return out;
}

export function parseFormula(text: string): FormulaNode {
  const list = tokens(text);
  if (list.length === 0) throw new Error('Write the formula');
  let at = 0;
  let depth = 0;
  const is = (v: string) => list[at]?.kind === 'sign' && list[at].v === v;
  const unexpected = () => new Error(at < list.length ? `“${list[at].text}” isn’t expected here` : 'The formula stops too early');
  const close = () => {
    if (!is(')')) throw at < list.length ? unexpected() : new Error('A bracket isn’t closed');
    at++;
  };

  const level = (l: number): FormulaNode => {
    if (l === LEVELS.length) return unary();
    let left = level(l + 1);
    while (list[at]?.kind === 'sign' && LEVELS[l].includes(list[at].v)) {
      const v = list[at++].v;
      left = { t: 'op', v, a: [left, level(l + 1)] };
      if (l === 2) break;
    }
    return left;
  };
  const unary = (): FormulaNode => {
    if (++depth > 25) throw new Error('The formula is too long');
    let node: FormulaNode;
    if (is('-')) { at++; node = { t: 'op', v: 'neg', a: [unary()] }; }
    else {
      node = value();
      while (is('%')) { at++; node = { t: 'op', v: '%', a: [node] }; }
    }
    depth--;
    return node;
  };
  const value = (): FormulaNode => {
    const token = list[at];
    if (!token) throw unexpected();
    if (token.kind === 'num') { at++; return { t: 'num', v: token.v }; }
    if (is('(')) { at++; const inside = level(0); close(); return inside; }
    if (token.kind !== 'word') throw unexpected();
    at++;
    if (!is('(')) return { t: 'code', v: token.v.toUpperCase() };
    const v = token.v.toLowerCase();
    if (!FUNCTIONS.includes(v)) throw new Error(`There is no function “${token.v}”. Use min, max, round or if`);
    at++;
    const a: FormulaNode[] = [];
    if (!is(')')) {
      a.push(level(0));
      while (is(',')) { at++; a.push(level(0)); }
    }
    close();
    if (v === 'if' && a.length !== 3) throw new Error('if needs three parts: if(condition, then, otherwise)');
    if (v === 'round' && (a.length < 1 || a.length > 2)) throw new Error('round takes an amount and, if needed, decimal places');
    if (a.length === 0) throw new Error(`${v} needs at least one amount`);
    return { t: 'fn', v, a };
  };

  const tree = level(0);
  if (at < list.length) throw unexpected();
  return tree;
}

export function formulaCodes(node: FormulaNode): string[] {
  if (node.t === 'code') return [node.v];
  return 'a' in node ? Array.from(new Set(node.a.flatMap(formulaCodes))) : [];
}
