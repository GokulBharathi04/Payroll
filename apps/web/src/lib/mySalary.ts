import { sb, run } from './supabase';

// What an employee sees of their pay: take-home pay and the chit amount taken from it. Full payslips are for the office.
export type MonthSalary = { period_month: string; salary: number; chit: number };

// Newest first. The database leaves out payrolls that aren't approved yet.
export const loadMySalaries = (employeeId: string) =>
  run<MonthSalary[]>(sb.rpc('my_salaries', { p_employee_id: employeeId }));
