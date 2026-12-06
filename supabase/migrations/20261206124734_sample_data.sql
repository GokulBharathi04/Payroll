-- Sample data: two outlets, two salary structures, ten staff, a locked payroll
-- for two months ago and a calculated one for last month. Loaded from the
-- Overview screen into an organisation that has no employees yet.

create function private.sample_month(
  p_run_id uuid, p_name text, p_lop numeric, p_ot_hours numeric, p_inputs jsonb
) returns void language plpgsql security definer set search_path = '' as $$
declare
  v_payslip uuid;
  v_org     uuid;
  k         text;
  val       jsonb;
begin
  select p.id, p.organisation_id into v_payslip, v_org
  from public.payslips p join public.employees e on e.id = p.employee_id
  where p.run_id = p_run_id and e.full_name = p_name;
  if v_payslip is null then return; end if;

  update public.payslip_worked_days set days = days + p_lop where payslip_id = v_payslip and code = 'LOP';
  update public.payslip_worked_days set hours = p_ot_hours where payslip_id = v_payslip and code = 'OT_HOURS';
  for k, val in select * from jsonb_each(coalesce(p_inputs, '{}'::jsonb)) loop
    insert into public.payslip_inputs (payslip_id, organisation_id, code, amount)
    values (v_payslip, v_org, k, (val #>> '{}')::numeric);
  end loop;
end $$;

create function public.load_sample_data(p_organisation_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_org      public.organisations;
  v_main     uuid;
  v_beach    uuid;
  v_pt       uuid;
  v_monthly  uuid;
  v_daily    uuid;
  v_ver      uuid;
  v_month1   date := (date_trunc('month', current_date) - interval '2 months')::date;  -- locked
  v_month2   date := (date_trunc('month', current_date) - interval '1 month')::date;   -- calculated
  v_run      uuid;
  v_emp      uuid;
  e          record;
begin
  perform private.assert_payroll_access(p_organisation_id);
  select * into v_org from public.organisations where id = p_organisation_id;
  if exists (select 1 from public.employees where organisation_id = p_organisation_id) then
    raise exception 'Sample data can only be loaded into an organisation with no employees';
  end if;

  -- Outlets
  insert into public.outlets (organisation_id, name, state_code) values (p_organisation_id, 'Main restaurant', v_org.state_code)
  on conflict (organisation_id, name) do nothing;
  insert into public.outlets (organisation_id, name, state_code) values (p_organisation_id, 'Beach road outlet', v_org.state_code)
  on conflict (organisation_id, name) do nothing;
  select id into v_main  from public.outlets where organisation_id = p_organisation_id and name = 'Main restaurant';
  select id into v_beach from public.outlets where organisation_id = p_organisation_id and name = 'Beach road outlet';

  -- Professional Tax: sample slabs only; replace them with your state's
  if not exists (select 1 from public.slab_tables where organisation_id = p_organisation_id and code = 'PT') then
    insert into public.slab_tables (organisation_id, code, name, state_code)
    values (p_organisation_id, 'PT', 'Professional tax (sample slabs: replace with your state''s)', v_org.state_code)
    returning id into v_pt;
    insert into public.slab_rows (organisation_id, slab_table_id, from_amount, amount) values
      (p_organisation_id, v_pt, 0, 0),
      (p_organisation_id, v_pt, 15000, 150),
      (p_organisation_id, v_pt, 20000, 200);
  end if;

  -- Monthly staff
  v_monthly := public.create_salary_structure(p_organisation_id, 'Monthly staff', 'Kitchen and service staff paid by the month');
  select id into v_ver from public.structure_versions where structure_id = v_monthly and status = 'draft';
  delete from public.salary_rules where version_id = v_ver;
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type,
    base_codes, percent_value, slab_code, input_code, unit_divisor, prorate, sign) values
    (p_organisation_id, v_ver,  10, 'BASIC',     'Basic',                        'BASIC', 'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  20, 'DA',        'Dearness allowance',           'DA',    'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  30, 'HRA',       'House rent allowance',         'ALW',   'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  40, 'OT',        'Overtime',                     'ALW',   'per_unit', '{BASIC,DA}', 200, null, 'OT_HOURS', 208, false, 1),
    (p_organisation_id, v_ver,  50, 'INCENTIVE', 'Incentive',                    'ALW',   'input', null, null, null, 'INCENTIVE', null, false, 1),
    (p_organisation_id, v_ver,  60, 'TIPS',      'Tips and service charge share','ALW',   'input', null, null, null, 'TIP_SHARE', null, false, 1),
    (p_organisation_id, v_ver,  70, 'ARREARS',   'Arrears',                      'ALW',   'input', null, null, null, 'ARREARS', null, false, 1),
    (p_organisation_id, v_ver, 100, 'GROSS',     'Gross pay',                    'GROSS', 'sum', '{BASIC,DA,ALW}', null, null, null, null, false, 1),
    (p_organisation_id, v_ver, 110, 'PT',        'Professional tax',             'DED',   'slab', '{GROSS}', null, 'PT', null, null, false, -1),
    (p_organisation_id, v_ver, 120, 'ADVANCE',   'Advance recovery',             'DED',   'input', null, null, null, 'ADVANCE', null, false, -1),
    (p_organisation_id, v_ver, 130, 'MEALS',     'Staff meals',                  'DED',   'input', null, null, null, 'MEALS', null, false, -1),
    (p_organisation_id, v_ver, 200, 'NET',       'Net pay',                      'NET',   'sum', '{GROSS,DED}', null, null, null, null, false, 1);
  perform public.activate_structure_version(v_ver, v_month1);

  -- Daily-wage staff
  v_daily := public.create_salary_structure(p_organisation_id, 'Daily-wage staff', 'Casual staff paid for the days they work');
  select id into v_ver from public.structure_versions where structure_id = v_daily and status = 'draft';
  delete from public.salary_rules where version_id = v_ver;
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type,
    base_codes, percent_value, input_code, unit_divisor, sign) values
    (p_organisation_id, v_ver,  10, 'BASIC',   'Daily wage',                    'BASIC', 'contract', null, null, null, null, 1),
    (p_organisation_id, v_ver,  40, 'OT',      'Overtime',                      'ALW',   'per_unit', '{BASIC}', 200, 'OT_HOURS', 8, 1),
    (p_organisation_id, v_ver,  60, 'TIPS',    'Tips and service charge share', 'ALW',   'input', null, null, 'TIP_SHARE', null, 1),
    (p_organisation_id, v_ver, 100, 'GROSS',   'Gross pay',                     'GROSS', 'sum', '{BASIC,ALW}', null, null, null, 1),
    (p_organisation_id, v_ver, 120, 'ADVANCE', 'Advance recovery',              'DED',   'input', null, null, 'ADVANCE', null, -1),
    (p_organisation_id, v_ver, 200, 'NET',     'Net pay',                       'NET',   'sum', '{GROSS,DED}', null, null, null, 1);
  perform public.activate_structure_version(v_ver, v_month1);

  -- Staff (fictional names)
  for e in select * from (values
    ('Rajesh Kumar',   'Head chef',          'Kitchen',      'main',  date '2022-06-01', 'monthly', '{"BASIC":18000,"DA":4000,"HRA":6000}'::jsonb),
    ('Anitha Menon',   'Restaurant manager', 'Service',      'main',  date '2021-03-15', 'monthly', '{"BASIC":20000,"DA":4000,"HRA":8000}'::jsonb),
    ('Suresh Babu',    'Cook',               'Kitchen',      'main',  date '2023-08-01', 'monthly', '{"BASIC":11000,"DA":2500,"HRA":3500}'::jsonb),
    ('Fathima Rahman', 'Cashier',            'Service',      'main',  date '2024-01-10', 'monthly', '{"BASIC":9500,"DA":2000,"HRA":2500}'::jsonb),
    ('Arun Das',       'Steward',            'Service',      'main',  date '2024-11-01', 'monthly', '{"BASIC":8500,"DA":1500,"HRA":2000}'::jsonb),
    ('Manoj Paul',     'Dishwasher',         'Kitchen',      'main',  date '2025-05-01', 'daily',   '{"BASIC":650}'::jsonb),
    ('Deepa Nair',     'Cook',               'Kitchen',      'beach', date '2023-02-01', 'monthly', '{"BASIC":10500,"DA":2500,"HRA":3000}'::jsonb),
    ('Vinod Thomas',   'Captain',            'Service',      'beach', date '2022-09-01', 'monthly', '{"BASIC":12000,"DA":2500,"HRA":3500}'::jsonb),
    ('Lakshmi Pillai', 'Kitchen helper',     'Kitchen',      'beach', null,              'monthly', '{"BASIC":8000,"DA":1500,"HRA":1500}'::jsonb),
    ('Ravi Shankar',   'Cleaner',            'Housekeeping', 'beach', date '2025-08-01', 'daily',   '{"BASIC":550}'::jsonb)
  ) as t(full_name, designation, department, outlet, joined, basis, comps) loop
    insert into public.employees (organisation_id, outlet_id, full_name, designation, department, state_code,
      date_of_joining, phone, bank_account, ifsc)
    values (p_organisation_id, case e.outlet when 'main' then v_main else v_beach end, e.full_name, e.designation,
      e.department, v_org.state_code,
      coalesce(e.joined, v_month2 + 9),                     -- Lakshmi joins on the 10th of last month
      '98470' || lpad((floor(random() * 100000))::int::text, 5, '0'),
      '0001' || lpad((floor(random() * 100000000))::int::text, 8, '0'), 'SAMP0000001')
    returning id into v_emp;
    perform public.save_contract(v_emp, case e.basis when 'daily' then v_daily else v_monthly end,
      greatest(coalesce(e.joined, v_month2 + 9), v_month1), e.basis, e.comps);
  end loop;

  -- Two months ago: calculated, approved and locked
  v_run := public.create_payroll_run(p_organisation_id, null, v_month1);
  perform private.sample_month(v_run, 'Rajesh Kumar',   0, 10, '{"INCENTIVE":1500,"MEALS":600}');
  perform private.sample_month(v_run, 'Suresh Babu',    1,  6, '{"MEALS":600}');
  perform private.sample_month(v_run, 'Fathima Rahman', 0,  0, '{"TIP_SHARE":1200,"MEALS":600}');
  perform private.sample_month(v_run, 'Arun Das',       2,  4, '{"TIP_SHARE":1800,"ADVANCE":1000,"MEALS":600}');
  perform private.sample_month(v_run, 'Manoj Paul',     5,  0, '{}');
  perform private.sample_month(v_run, 'Vinod Thomas',   0,  8, '{"TIP_SHARE":2200}');
  perform private.sample_month(v_run, 'Ravi Shankar',   6,  0, '{"TIP_SHARE":500}');
  perform public.calculate_payroll_run(v_run);
  perform public.approve_payroll_run(v_run);
  perform public.lock_payroll_run(v_run);

  -- Last month: calculated, ready to review
  v_run := public.create_payroll_run(p_organisation_id, null, v_month2);
  perform private.sample_month(v_run, 'Rajesh Kumar',   0, 12, '{"INCENTIVE":2000,"MEALS":600}');
  perform private.sample_month(v_run, 'Anitha Menon',   1,  0, '{"INCENTIVE":3000}');
  perform private.sample_month(v_run, 'Suresh Babu',    0,  8, '{"MEALS":600}');
  perform private.sample_month(v_run, 'Fathima Rahman', 0,  0, '{"TIP_SHARE":1400,"MEALS":600}');
  perform private.sample_month(v_run, 'Arun Das',       0,  6, '{"TIP_SHARE":2100,"ADVANCE":1000,"MEALS":600}');
  perform private.sample_month(v_run, 'Manoj Paul',     4,  3, '{}');
  perform private.sample_month(v_run, 'Deepa Nair',     2,  0, '{"MEALS":600}');
  perform private.sample_month(v_run, 'Vinod Thomas',   0, 10, '{"TIP_SHARE":2600,"ARREARS":500}');
  perform private.sample_month(v_run, 'Ravi Shankar',   5,  0, '{"TIP_SHARE":600,"ADVANCE":500}');
  perform public.calculate_payroll_run(v_run);
end $$;

revoke execute on function private.sample_month(uuid, text, numeric, numeric, jsonb) from public, anon, authenticated;
revoke execute on function public.load_sample_data(uuid) from public, anon;
grant execute on function public.load_sample_data(uuid) to authenticated;
