-- Payroll model: calculation, locking, rule versioning and isolation between organisations.
begin;
select plan(16);

insert into auth.users (id, email, aud, role) values
  ('11111111-1111-1111-1111-111111111111', 'owner1@example.com', 'authenticated', 'authenticated'),
  ('22222222-2222-2222-2222-222222222222', 'owner2@example.com', 'authenticated', 'authenticated');

-- The payroll dates: the tests run as if today were the 10th of this month.
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);
set local role authenticated;

select set_config('test.org', public.create_organisation('Test kitchen', 'KL')::text, true);
select lives_ok($$ select public.load_sample_data(current_setting('test.org')::uuid) $$, 'sample data loads');

-- Two runs: one locked, one calculated
select is((select count(*)::int from public.payroll_runs), 2, 'two payroll runs');
select is((select status from public.payroll_runs order by period_month limit 1), 'locked', 'older run is locked');

-- Head chef: 28,000 + 10 OT hours at double rate (22,000 / 208 × 2 × 10 = 2,115) + 1,500 incentive
select is(
  (select p.gross from public.payslips p join public.employees e on e.id = p.employee_id
   join public.payroll_runs r on r.id = p.run_id where e.full_name = 'Rajesh Kumar' and r.status = 'locked'),
  31615.00::numeric, 'gross pay = contract + overtime + incentive');
select is(
  (select p.net_pay from public.payslips p join public.employees e on e.id = p.employee_id
   join public.payroll_runs r on r.id = p.run_id where e.full_name = 'Rajesh Kumar' and r.status = 'locked'),
  30815.00::numeric, 'net pay = gross − professional tax (200) − parcel bills (600)');

select is(
  (select count(*)::int from public.salary_rules r join public.structure_versions v on v.id = r.version_id
   where v.status = 'active' and r.code = 'PARCEL' and r.name = 'Parcel bill deductions' and r.input_code = 'PARCEL'),
  2, 'both sample structures deduct parcel bills');
select is((select count(*)::int from public.payslip_inputs where code = 'MEALS'), 0, 'no staff meal inputs left');

-- Mid-month joiner: days before joining are unpaid
select is(
  (select p.paid_days from public.payslips p join public.employees e on e.id = p.employee_id where e.full_name = 'Lakshmi Pillai'),
  (extract(day from (date_trunc('month', current_date) - interval '1 day'))::numeric - 9), 'joiner is paid from the joining date');

-- Daily wage: 26 days × 650
select is(
  (select p.gross from public.payslips p join public.employees e on e.id = p.employee_id
   join public.payroll_runs r on r.id = p.run_id where e.full_name = 'Manoj Paul' and r.status = 'locked'),
  ((extract(day from (date_trunc('month', current_date) - interval '1 month' - interval '1 day'))::numeric - 5) * 650)::numeric(14,2),
  'daily wage × days worked');

-- No PF or ESI lines anywhere
select is((select count(*)::int from public.payslip_lines where rule_code in ('PF_EE', 'ESI_EE', 'PF_ER', 'ESI_ER')), 0, 'no PF or ESI in this system');

-- Locking
select throws_like(
  $$ select public.save_payslip_entries((select p.id from public.payslips p join public.payroll_runs r on r.id = p.run_id where r.status = 'locked' limit 1), 3, 0, '{}') $$,
  '%locked%', 'locked attendance can''t change');
select throws_like(
  $$ select public.delete_payroll_run((select id from public.payroll_runs where status = 'locked')) $$,
  '%locked%', 'locked payroll can''t be deleted');

-- Editing a calculated run sends it back to draft
select public.save_payslip_entries((select p.id from public.payslips p join public.payroll_runs r on r.id = p.run_id
  join public.employees e on e.id = p.employee_id where r.status = 'calculated' and e.full_name = 'Anitha Menon'), 0, 4, '{}');
select is((select status from public.payroll_runs where status <> 'locked'), 'draft', 'a change needs a recalculation');

-- Active rules are read-only
select throws_like(
  $$ update public.salary_rules set name = 'x' where version_id in (select id from public.structure_versions where status = 'active') $$,
  '%draft%', 'active rules can''t change');

-- Another organisation sees nothing and can't run anything
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
select is((select count(*)::int from public.employees), 0, 'other organisation sees no employees');
reset role;
select set_config('test.run', (select id::text from public.payroll_runs where status = 'draft'), true);
set local role authenticated;
select throws_like($$ select public.calculate_payroll_run(current_setting('test.run')::uuid) $$,
  '%access%', 'other organisation can''t calculate the payroll');

select * from finish();
rollback;
