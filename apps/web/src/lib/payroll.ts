import type { AmountType, Rule } from './types';
import { fmtMoney, fmtNum } from './format';

// Indian states and union territories with their two-letter codes.
export const STATES: { code: string; name: string }[] = [
  ['AN', 'Andaman and Nicobar Islands'], ['AP', 'Andhra Pradesh'], ['AR', 'Arunachal Pradesh'], ['AS', 'Assam'],
  ['BR', 'Bihar'], ['CH', 'Chandigarh'], ['CG', 'Chhattisgarh'], ['DH', 'Dadra and Nagar Haveli and Daman and Diu'],
  ['DL', 'Delhi'], ['GA', 'Goa'], ['GJ', 'Gujarat'], ['HR', 'Haryana'], ['HP', 'Himachal Pradesh'],
  ['JK', 'Jammu and Kashmir'], ['JH', 'Jharkhand'], ['KA', 'Karnataka'], ['KL', 'Kerala'], ['LA', 'Ladakh'],
  ['LD', 'Lakshadweep'], ['MP', 'Madhya Pradesh'], ['MH', 'Maharashtra'], ['MN', 'Manipur'], ['ML', 'Meghalaya'],
  ['MZ', 'Mizoram'], ['NL', 'Nagaland'], ['OD', 'Odisha'], ['PY', 'Puducherry'], ['PB', 'Punjab'], ['RJ', 'Rajasthan'],
  ['SK', 'Sikkim'], ['TN', 'Tamil Nadu'], ['TS', 'Telangana'], ['TR', 'Tripura'], ['UP', 'Uttar Pradesh'],
  ['UK', 'Uttarakhand'], ['WB', 'West Bengal'],
].map(([code, name]) => ({ code, name }));

export const stateName = (code: string | null | undefined) => STATES.find(s => s.code === code)?.name ?? code ?? '—';

export const PF_ESI_NOTE = 'PF and ESI are worked out in a separate system and are not included here.';

export const AMOUNT_TYPES: { value: AmountType; label: string; help: string }[] = [
  { value: 'contract', label: 'From the contract', help: 'The amount set on each employee’s contract (for example Basic ₹12,000).' },
  { value: 'fixed', label: 'Fixed amount', help: 'The same amount for everyone on this structure.' },
  { value: 'percent', label: 'Percentage', help: 'A percentage of other rules or categories.' },
  { value: 'slab', label: 'Slab table', help: 'Looked up in a slab table, such as Professional tax.' },
  { value: 'input', label: 'Entered each month', help: 'An amount typed in for the month: incentive, tips, advance recovery.' },
  { value: 'chit', label: 'Chit EMIs', help: 'Next month’s chit EMIs set to come off the salary, and any left unpaid.' },
  { value: 'per_unit', label: 'Hours or days × rate', help: 'Overtime: hours entered × a rate worked out from contract amounts.' },
  { value: 'sum', label: 'Total', help: 'Adds up rules or categories, such as gross or net pay.' },
];

const codes = (c: string[] | null) => (c ?? []).join(' + ');

// One line in plain words: how a rule's amount is worked out.
export function describeRule(r: Rule): string {
  switch (r.amount_type) {
    case 'contract': return `From the contract${r.prorate ? ', for days paid' : ''}`;
    case 'fixed': return `${fmtMoney(r.fixed_amount)}${r.prorate ? ', for days paid' : ''}`;
    case 'percent': return `${fmtNum(r.percent_value, 4)}% of ${codes(r.base_codes)}`;
    case 'slab': return `Slab table ${r.slab_code} on ${codes(r.base_codes)}`;
    case 'input': return `Entered for the month (${r.input_code})`;
    case 'chit': return 'Chit EMIs due next month, and any left unpaid';
    case 'per_unit': return `${r.input_code} × (${codes(r.base_codes)}) ÷ ${fmtNum(r.unit_divisor)} × ${fmtNum(r.percent_value)}%`;
    case 'sum': return `Total of ${codes(r.base_codes)}`;
  }
}

export function describeCondition(r: Rule): string | null {
  if (r.condition_type === 'always') return null;
  const op = r.condition_type === 'base_at_most' ? 'is at most' : 'is above';
  return `Only when ${codes(r.condition_base)} ${op} ${fmtMoney(r.condition_value)}`;
}

// 2026-11-01 → November 2026
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
export function fmtMonth(v: string | null | undefined): string {
  if (!v) return '—';
  const [y, m] = v.split('-').map(Number);
  return `${MONTHS[m - 1]} ${y}`;
}

// Rupees in words, Indian style: 1,25,050 → "One lakh twenty-five thousand fifty rupees only"
const ONES = ['', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten', 'eleven', 'twelve',
  'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen'];
const TENS = ['', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'];
function twoDigits(n: number): string {
  if (n < 20) return ONES[n];
  return TENS[Math.floor(n / 10)] + (n % 10 ? '-' + ONES[n % 10] : '');
}
function threeDigits(n: number): string {
  const h = Math.floor(n / 100);
  const rest = n % 100;
  return [h ? ONES[h] + ' hundred' : '', rest ? twoDigits(rest) : ''].filter(Boolean).join(' ');
}
export function rupeesInWords(amount: number): string {
  let n = Math.round(Math.abs(amount));
  if (n === 0) return 'Zero rupees only';
  const parts: string[] = [];
  const crore = Math.floor(n / 10000000); n %= 10000000;
  const lakh = Math.floor(n / 100000); n %= 100000;
  const thousand = Math.floor(n / 1000); n %= 1000;
  if (crore) parts.push(threeDigits(crore) + ' crore');
  if (lakh) parts.push(twoDigits(lakh) + ' lakh');
  if (thousand) parts.push(twoDigits(thousand) + ' thousand');
  if (n) parts.push(threeDigits(n));
  const s = parts.join(' ') + ' rupees only';
  return (amount < 0 ? 'Minus ' : '') + s.charAt(0).toUpperCase() + s.slice(1);
}

// Saves rows as a CSV file in the browser.
export function downloadCsv(filename: string, rows: (string | number | null | undefined)[][]) {
  const esc = (v: string | number | null | undefined) => {
    const s = v === null || v === undefined ? '' : String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const blob = new Blob(['﻿' + rows.map(r => r.map(esc).join(',')).join('\r\n')], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  URL.revokeObjectURL(url);
}

// "BASIC, DA" or "BASIC + DA" → ['BASIC', 'DA']
export const parseCodes = (s: string) => s.split(/[\s,+]+/).map(x => x.trim().toUpperCase()).filter(Boolean);
