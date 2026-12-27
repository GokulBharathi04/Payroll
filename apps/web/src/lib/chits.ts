// Chit groups: types for the reports, and reading what the front desk pastes or uploads.

export type ChitGroup = {
  id: string; organisation_id: string; name: string; registration_no: string | null; chit_value: number; emi: number;
  months: number; tickets: number; commission_type: 'amount' | 'percent'; commission_value: number; comparison_rate: number;
  start_month: string; status: 'planned' | 'running' | 'closed'; notes: string | null;
};
export type ChitCloseRequest = {
  id: string; group_id: string; status: 'waiting' | 'approved' | 'declined' | 'cancelled'; requested_by: string; requested_by_name: string;
  requested_at: string; decided_at: string | null; note: string | null;
};
export type FollowUpRow = {
  ticket_id: string; ticket_no: number; ticket_status: 'active' | 'closed'; name: string; employee_no: string | null; phone: string | null;
  due_id: string | null; due_month: string | null; chit_month: string | null; instalments_paid: number;
  emi_due: number; paid: number; method: 'salary' | 'desk' | null; overdue: number;
};
export type BalanceRow = {
  ticket_id: string; ticket_no: number; ticket_status: 'active' | 'closed'; name: string; received: number | null; total_payable: number;
  paid_to_date: number; payments_left: number; opening_balance: number; paid_this_month: number; closing_balance: number;
};
export type GroupMonth = {
  month_no: number; month: string; chit_amount: number; planned_collection: number; commission: number; planned_chits: number;
  planned_payout: number; planned_cash: number; actual_collection: number; actual_commission: number; actual_chits: number;
  actual_payout: number; actual_cash: number;
};
export type ComparisonRow = { month_no: number; chit_amount: number; interest: number; total_interest: number; total: number; difference: number };
export type Person = { employee_id: string; employee_no: string; full_name: string; phone: string | null; outlet_id: string; is_active: boolean };

// The newest request to close a group, unless it was cancelled: that one needs no mention.
export function latestCloseRequest(rows: ChitCloseRequest[] | null): ChitCloseRequest | null {
  const newest = [...(rows ?? [])].sort((a, b) => b.requested_at.localeCompare(a.requested_at))[0];
  return newest && newest.status !== 'cancelled' ? newest : null;
}

// The first day of the group's nth month, and the other way round.
export function chitMonth(start: string, no: number): string {
  const [y, m] = start.split('-').map(Number);
  const i = y * 12 + (m - 1) + (no - 1);
  return `${Math.floor(i / 12)}-${String((i % 12) + 1).padStart(2, '0')}-01`;
}
export function monthNoOf(start: string, day: string): number {
  const [y1, m1] = start.split('-').map(Number);
  const [y2, m2] = day.split('-').map(Number);
  return (y2 - y1) * 12 + (m2 - m1) + 1;
}

// Amounts copied from a spreadsheet column or row. A comma is a thousands separator, never a gap between amounts.
export function parseSchedule(text: string): number[] {
  return text.split(/[\n\t;]+/).map(s => s.trim()).filter(Boolean).map((s, i) => {
    const n = Number(s.replace(/[₹,\s]/g, ''));
    if (!Number.isFinite(n) || n <= 0) throw new Error(`Line ${i + 1} isn’t an amount: ${s}`);
    return n;
  });
}

export type SheetRow = {
  ticket_no: number; name: string; phone: string; employee_no: string | null; method: 'salary' | 'desk';
  chit_month: number | null; paid: number;
};

const COLUMNS = {
  ticket_no: ['ticket_no', 'ticket', 'ticket_number', 'sl_no', 's_no', 'slno', 'sno', 'no'],
  name: ['name', 'member', 'member_name'],
  phone: ['contact_number', 'contact_no', 'contact', 'phone', 'phone_number', 'mobile', 'mobile_number'],
  employee_no: ['employee_no', 'employee_number', 'emp_no'],
  method: ['method', 'pays_by', 'salary_or_desk'],
  chit_month: ['chit_month', 'chit_taken', 'chit_taken_month'],
  paid: ['paid', 'instalments_paid', 'installments_paid', 'months_paid', 'emis_paid'],
};
const MONTH_NAMES = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

// "3", "Mar 2026", "Mar-26" or "03/2026" → the group's month number
function readChitMonth(v: string, start: string): number | null {
  if (/^\d{1,3}$/.test(v)) return Number(v);
  const named = /^([a-z]{3,9})[\s\-/.]*(\d{4}|\d{2})$/i.exec(v);
  const numeric = /^(\d{1,2})[/\-](\d{4})$/.exec(v);
  const m = named ? MONTH_NAMES.indexOf(named[1].slice(0, 3).toLowerCase()) + 1 : numeric ? Number(numeric[1]) : 0;
  const y = Number((named ?? numeric)?.[2] ?? 0);
  if (m < 1 || m > 12) return null;
  return monthNoOf(start, `${y < 100 ? 2000 + y : y}-${String(m).padStart(2, '0')}-01`);
}

// Reads the front desk's sheet. The first row has the column names.
export function readSheet(table: string[][], startMonth: string): SheetRow[] {
  const head = (table[0] ?? []).map(h => h.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, ''));
  const col = (k: keyof typeof COLUMNS) => head.findIndex(h => COLUMNS[k].includes(h));
  if (col('ticket_no') < 0) throw new Error('The file needs a ticket number column');
  return table.slice(1).map((cells, i) => {
    const row = i + 2;
    const cell = (k: keyof typeof COLUMNS) => (col(k) < 0 ? '' : (cells[col(k)] ?? '').trim());
    if (!/^\d+$/.test(cell('ticket_no'))) throw new Error(`Row ${row}: the ticket number must be a whole number`);
    if (!/^\d*$/.test(cell('paid'))) throw new Error(`Row ${row}: instalments paid must be a whole number`);
    const method = cell('method').toLowerCase() || 'desk';
    if (method !== 'salary' && method !== 'desk') throw new Error(`Row ${row}: method must be salary or desk`);
    const taken = cell('chit_month') ? readChitMonth(cell('chit_month'), startMonth) : null;
    if (cell('chit_month') && taken === null) throw new Error(`Row ${row}: chit month “${cell('chit_month')}” isn’t a month`);
    return {
      ticket_no: Number(cell('ticket_no')), name: cell('name'), phone: cell('phone'), employee_no: cell('employee_no').toUpperCase() || null,
      method, chit_month: taken, paid: Number(cell('paid') || 0),
    };
  });
}
