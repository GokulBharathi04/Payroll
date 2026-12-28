import type { PayrollRun, Rule, WageTreatment } from './types';
import { fmtDate, humanize } from './format';
import { fmtMonth } from './payroll';

// ---------------------------------------------------------------------------
// Deduction switches
// ---------------------------------------------------------------------------
const LABELS: Record<string, string> = {
  CHIT: 'Chit', ADVANCE: 'Advance recovery', PARCEL: 'Parcel bills', PT: 'Professional tax', PF: 'PF', ESI: 'ESI',
};
// Offered to every organisation. Other codes come from the rules it uses. PF and ESI join with phase 6.
export const COMMON_DEDUCTIONS = ['CHIT', 'ADVANCE', 'PARCEL', 'PT'];

export const deductionLabel = (code: string) => LABELS[code] ?? humanize(code.toLowerCase());

export type OrgSettings = {
  organisation_id: string; deductions_enabled: string[]; chit_desk_due_day: number;
  attendance_from: string | null; photo_required: boolean; review_accuracy_m: number; daily_paid_holidays: boolean; ot_in_payroll: boolean;
  photo_retention_days: number;
  remind_before_start_min: number | null; remind_after_start_min: number | null; remind_after_end_min: number | null;   // null = off
};
export type DeductionState = { code: string; enabled: boolean; since: string | null; note: string | null };

// ---------------------------------------------------------------------------
// What a payslip's deduction is made of
// ---------------------------------------------------------------------------
export type LineItem = {
  payslip_id: string; rule_code: string; item_no: number; source: 'input' | 'parcel_bill' | 'carry_forward' | 'chit';
  label: string; amount_due: number; amount_taken: number; amount_carried: number;
};

// The items worth showing under a deduction. A single amount typed in and taken in full says nothing new.
export function itemsFor(ruleCode: string, items: LineItem[]): LineItem[] {
  const own = items.filter(i => i.rule_code === ruleCode).sort((a, b) => a.item_no - b.item_no);
  return own.length === 1 && own[0].source === 'input' && Number(own[0].amount_carried) === 0 ? [] : own;
}

// ---------------------------------------------------------------------------
// How an earning counts towards statutory wages
// ---------------------------------------------------------------------------
export const TREATMENTS: { value: WageTreatment; label: string }[] = [
  { value: 'wages', label: 'Counts as wages' },
  { value: 'excluded_allowance', label: 'Allowance (counts only above half of pay)' },
  { value: 'not_counted', label: 'Not counted' },
];

export function treatmentOf(r: Pick<Rule, 'category_code' | 'wage_treatment'>): WageTreatment | null {
  if (r.wage_treatment) return r.wage_treatment;
  if (r.category_code === 'BASIC' || r.category_code === 'DA') return 'wages';
  return r.category_code === 'ALW' ? 'excluded_allowance' : null;
}

// ---------------------------------------------------------------------------
// The dates payroll can be changed
// ---------------------------------------------------------------------------
export type PayrollWindow = { is_open: boolean; first_month: string; last_month: string; closes_on: string; next_open: string };

export const canChangeMonth = (w: PayrollWindow, month: string) => w.is_open && month >= w.first_month && month <= w.last_month;

// Besides the open months, a payroll left over from an older month can be deleted if it was never approved.
export const canDeleteRun = (w: PayrollWindow, r: Pick<PayrollRun, 'period_month' | 'status' | 'approved_at'>) =>
  (r.status === 'draft' || r.status === 'calculated')
  && (canChangeMonth(w, r.period_month) || (r.period_month < w.first_month && r.approved_at === null));

export function windowNotice(w: PayrollWindow, month?: string): string {
  if (month && month < w.first_month) return `${fmtMonth(month)} is too old to change. It can still be calculated, approved and locked.`;
  if (!w.is_open && month === w.first_month) {
    return `${fmtMonth(month)} could be changed until ${fmtDate(w.closes_on)}. Put corrections in the ${fmtMonth(w.last_month)} payroll as arrears; it opens on ${fmtDate(w.next_open)}.`;
  }
  if (!w.is_open) return `Payroll can be added or changed only from the 1st to the 15th. It opens again on ${fmtDate(w.next_open)}.`;
  return `${fmtMonth(w.first_month)} and ${fmtMonth(w.last_month)} can be changed until ${fmtDate(w.closes_on)}.`;
}
