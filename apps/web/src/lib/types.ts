export type Role = 'owner' | 'payroll' | 'front_desk' | 'manager' | 'supervisor' | 'device';

export type Organisation = { id: string; name: string; state_code: string; login_code: string | null };
export type MemberRow = { organisation_id: string; role: Role; organisations: Organisation };
export type EmployeeLink = { id: string; organisation_id: string; employee_no: string; full_name: string; outlet_id: string; organisations: Organisation };

export type Outlet = { id: string; organisation_id: string; name: string; state_code: string; is_active: boolean; latitude: number | null; longitude: number | null; radius_m: number };

export type Employee = {
  id: string;
  organisation_id: string;
  outlet_id: string;
  employee_no: string;
  full_name: string;
  job_role_id: string | null;
  designation: string | null;   // copied from the job role
  department: string | null;
  state_code: string;
  date_of_joining: string;
  date_of_leaving: string | null;
  phone: string | null;
  pan: string | null;
  uan: string | null;
  esi_no: string | null;
  bank_account: string | null;
  ifsc: string | null;
  is_active: boolean;
  user_id: string | null;
  photo_path: string | null;
  id_card_type: IdCardType | null;
  id_card_path: string | null;
};

export type IdCardType = 'aadhaar' | 'voter_id' | 'driving_licence' | 'passport' | 'pan' | 'other';

export type Structure = { id: string; organisation_id: string; name: string; description: string | null; is_active: boolean };
export type VersionStatus = 'draft' | 'active' | 'retired';
export type StructureVersion = {
  id: string; structure_id: string; version_no: number; status: VersionStatus;
  effective_from: string | null; activated_at: string | null;
};

export type AmountType = 'contract' | 'fixed' | 'percent' | 'slab' | 'input' | 'per_unit' | 'sum' | 'chit';
export type WageTreatment = 'wages' | 'excluded_allowance' | 'not_counted';
export type ConditionType = 'always' | 'base_at_most' | 'base_above';

export type Rule = {
  id: string;
  organisation_id: string;
  version_id: string;
  sequence: number;
  code: string;
  name: string;
  category_code: string;
  on_payslip: boolean;
  condition_type: ConditionType;
  condition_base: string[] | null;
  condition_value: number | null;
  amount_type: AmountType;
  base_codes: string[] | null;
  percent_value: number | null;
  fixed_amount: number | null;
  slab_code: string | null;
  input_code: string | null;
  unit_divisor: number | null;
  prorate: boolean;
  rounding: 'rupee' | 'paise';
  sign: 1 | -1;
  employee_switch: string | null;
  wage_treatment: WageTreatment | null;
  deduction_priority: number | null;
};

export type Category = { code: string; name: string; sort: number };

export type Component = { rule_code: string; amount: number };
export type Contract = {
  id: string; employee_id: string; structure_id: string; effective_from: string; effective_to: string | null;
  pay_basis: 'monthly' | 'daily'; contract_components: Component[];
};

export type JobRole = {
  id: string; organisation_id: string; title: string; department: string | null; description: string | null;
  responsibilities: string | null; default_structure_id: string | null; is_active: boolean;
};

export type RunStatus = 'draft' | 'calculated' | 'approved' | 'locked';
export type PayrollRun = {
  id: string; organisation_id: string; outlet_id: string | null; period_month: string; run_no: string;
  status: RunStatus; calculated_at: string | null; approved_at: string | null; locked_at: string | null; created_at: string;
};

export type Payslip = {
  id: string; organisation_id: string; outlet_id: string; run_id: string; employee_id: string; contract_id: string; version_id: string;
  period_month: string; month_days: number; paid_days: number;
  gross: number | null; total_deductions: number | null; net_pay: number | null; employer_cost: number | null;
  statutory_wages: number | null; deduction_limit: number | null;
  calculated_at: string | null;
};

export type WorkedDay = { payslip_id: string; code: string; days: number; hours: number; source: 'start' | 'attendance' | 'manual' };
export type PayslipInput = { payslip_id: string; code: string; amount: number; note: string | null };
export type PayslipLine = {
  payslip_id: string; sequence: number; rule_code: string; name: string; category_code: string; on_payslip: boolean;
  base: number | null; rate: number | null; quantity: number | null; amount: number;
};

export type SlabTable = { id: string; organisation_id: string; code: string; name: string; state_code: string | null; effective_from: string };
export type SlabRow = { id: string; slab_table_id: string; from_amount: number; amount: number };
