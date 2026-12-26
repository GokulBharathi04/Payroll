-- Payroll changes only from the 1st to the 15th, for last month and this month, with an error for each case.
begin;
select plan(27);

insert into auth.users (id, email, aud, role) values
  ('d1000000-0000-0000-0000-000000000001', 'win-owner@example.com', 'authenticated', 'authenticated');
-- Sets the date the payroll rules see.
create function pg_temp.today(d date) returns void language plpgsql as $$
begin
  execute format('create or replace function private.today_in_india() returns date language sql stable set search_path = '''' as %L', format('select %L::date', d));
end $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.owner() returns void language sql as $$
  select set_config('request.jwt.claims', '{"sub":"d1000000-0000-0000-0000-000000000001","role":"authenticated"}', true); $$;

select pg_temp.today('2027-01-10');
select pg_temp.owner();
set local role authenticated;
select set_config('test.org', public.create_organisation('Window kitchen', 'KL')::text, true);
insert into public.outlets (organisation_id, name, state_code) values (pg_temp.v('org'), 'Main', 'KL');
select set_config('test.structure', public.create_salary_structure(pg_temp.v('org'), 'Staff', null)::text, true);
select public.activate_structure_version((select id from public.structure_versions where structure_id = pg_temp.v('structure')), '2026-10-01');
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining)
  select organisation_id, id, 'Asha', 'KL', '2025-01-01' from public.outlets where organisation_id = pg_temp.v('org');
select public.save_contract((select id from public.employees where organisation_id = pg_temp.v('org')), pg_temp.v('structure'), '2026-10-01', 'monthly', '{"BASIC":12000}');

-- 10 January: December and January
select throws_ok($$ select public.create_payroll_run(pg_temp.v('org'), null, '2026-11-01') $$, 'PR002',
  'November 2026 is too old to change. Only December 2026 and January 2027 can be worked on now.', 'an older month is refused');
select throws_ok($$ select public.create_payroll_run(pg_temp.v('org'), null, '2027-02-01') $$, 'PR003',
  'February 2027 hasn''t started yet. Only December 2026 and January 2027 can be worked on now.', 'a month that hasn''t started is refused');
select lives_ok($$ select set_config('test.dec', public.create_payroll_run(pg_temp.v('org'), null, '2026-12-01')::text, true) $$, 'last month can be created');
select lives_ok($$ select set_config('test.jan', public.create_payroll_run(pg_temp.v('org'), null, '2027-01-01')::text, true) $$, 'this month can be created');
select set_config('test.slip', (select id::text from public.payslips where run_id = pg_temp.v('dec')), true);
select results_eq($$ select is_open, first_month, last_month, closes_on, next_open from public.payroll_window() $$,
  $$ values (true, '2026-12-01'::date, '2027-01-01'::date, '2027-01-15'::date, '2027-02-01'::date) $$, 'the app can show the dates');

-- 15 January is the last day
reset role; select pg_temp.today('2027-01-15'); set local role authenticated;
select lives_ok($$ select public.save_payslip_entries(pg_temp.v('slip'), 1, 0, '{}') $$, 'attendance can be changed on the 15th');

-- 16 January: closed
reset role; select pg_temp.today('2027-01-16'); set local role authenticated;
select throws_ok($$ select public.save_payslip_entries(pg_temp.v('slip'), 2, 0, '{}') $$, 'PR001',
  'December 2026 could be changed until 15 Jan 2027. Put corrections in the January 2027 payroll as arrears; it opens on 01 Feb 2027.', 'last month is closed for good from the 16th');
select throws_ok($$ select public.create_payroll_run(pg_temp.v('org'), null, '2027-01-01') $$, 'PR001',
  'Payroll can be added or changed only from the 1st to the 15th. It opens again on 01 Feb 2027.', 'this month opens again');
select throws_ok($$ select public.create_payroll_run(pg_temp.v('org'), null, '2026-10-01') $$, 'PR002', null, 'an old month says so, whatever the day');
select throws_ok($$ select public.refresh_payroll_run(pg_temp.v('dec')) $$, 'PR001', null, 'no adding employees');
select throws_ok($$ select public.import_attendance(pg_temp.v('dec'), '[{"employee_no":"E0001","lop_days":1}]') $$, 'PR001', null, 'no attendance uploads');
select throws_ok($$ select public.import_advances(pg_temp.v('dec'), '[{"employee_no":"E0001","amount":1}]') $$, 'PR001', null, 'no advance uploads');
select throws_ok($$ select public.delete_payroll_run(pg_temp.v('jan')) $$, 'PR001', null, 'no deleting');
select throws_ok($$ update public.payslip_worked_days set days = 5 where payslip_id = pg_temp.v('slip') $$, '42501', null, 'attendance can''t be changed around the functions');
select throws_ok($$ insert into public.payslip_inputs (payslip_id, organisation_id, code, amount) values (pg_temp.v('slip'), pg_temp.v('org'), 'X', 1) $$, '42501', null, 'nor amounts');
select results_eq($$ select is_open from public.payroll_window() $$, $$ values (false) $$, 'the app shows it is closed');
-- finishing is still possible
select lives_ok($$ select public.calculate_payroll_run(pg_temp.v('dec')) $$, 'it can still be calculated');
select lives_ok($$ select public.approve_payroll_run(pg_temp.v('dec')) $$, 'approved');
select throws_ok($$ select public.reopen_payroll_run(pg_temp.v('dec')) $$, 'PR001', null, 'but not reopened');
select lives_ok($$ select public.lock_payroll_run(pg_temp.v('dec')) $$, 'and locked');

-- 5 March: January is too old, even though its run was never locked
reset role; select pg_temp.today('2027-03-05'); set local role authenticated;
select throws_ok($$ select public.refresh_payroll_run(pg_temp.v('jan')) $$, 'PR002', null, 'an old run can''t be edited');
select lives_ok($$ select public.calculate_payroll_run(pg_temp.v('jan')) $$, 'but it can be finished');
select throws_like($$ select public.delete_payroll_run(pg_temp.v('dec')) $$, '%locked%', 'a locked payroll says it is locked');
select public.approve_payroll_run(pg_temp.v('jan'));
select throws_ok($$ select public.delete_payroll_run(pg_temp.v('jan')) $$, 'PR002', null, 'an old approved payroll can''t be deleted');
reset role; select pg_temp.today('2027-02-05'); set local role authenticated;
select public.reopen_payroll_run(pg_temp.v('jan'));
reset role; select pg_temp.today('2027-03-05'); set local role authenticated;
select throws_ok($$ select public.delete_payroll_run(pg_temp.v('jan')) $$, 'PR002', null, 'nor one that was approved once');
reset role; update public.payroll_runs set approved_at = null where id = pg_temp.v('jan'); set local role authenticated;
select lives_ok($$ select public.delete_payroll_run(pg_temp.v('jan')) $$, 'an old payroll that was never approved can be deleted');

-- 1 February
reset role; select pg_temp.today('2027-02-01'); set local role authenticated;
select results_eq($$ select first_month, last_month from public.payroll_window() $$, $$ values ('2027-01-01'::date, '2027-02-01'::date) $$, 'the months move on the 1st');

select * from finish();
rollback;
