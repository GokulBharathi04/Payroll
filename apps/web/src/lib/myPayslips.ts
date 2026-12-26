import { sb, run } from './supabase';
import type { Payslip } from './types';

export type MyPayslipRow = Pick<Payslip, 'id' | 'period_month' | 'net_pay' | 'paid_days' | 'month_days'>;

// The employee's own payslips, newest first. Row-level security leaves out payrolls that aren't approved yet.
export const loadMyPayslips = (employeeId: string) =>
  run<MyPayslipRow[]>(sb.from('payslips').select('id, period_month, net_pay, paid_days, month_days')
    .eq('employee_id', employeeId).order('period_month', { ascending: false }));
