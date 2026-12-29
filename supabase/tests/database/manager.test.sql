-- Managers: add employees to their outlets and see who works there. No pay, no payroll, no chits.
begin;
select plan(21);

insert into auth.users (id, email, aud, role) values
  ('e1000000-0000-0000-0000-000000000001', 'mgr-owner@example.com', 'authenticated', 'authenticated'),
  ('e1000000-0000-0000-0000-000000000002', 'mgr-manager@example.com', 'authenticated', 'authenticated'),
  ('e1000000-0000-0000-0000-000000000003', 'mgr-super@example.com', 'authenticated', 'authenticated'),
  ('e1000000-0000-0000-0000-000000000004', 'mgr-other@example.com', 'authenticated', 'authenticated');
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"e1000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.other_outlet', (select id::text from public.outlets where organisation_id = pg_temp.v('other') limit 1), true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Manager kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.run', (select id::text from public.payroll_runs where status = 'calculated'), true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', 'front_desk'),
  (pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000003', 'front_desk');
set local role authenticated;

select throws_ok($$ select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', '{manager}', '{}') $$, 'P0001', 'A manager needs at least one outlet', 'a manager needs an outlet');
select lives_ok($$ select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', '{manager}', array[pg_temp.v('beach')]) $$, 'the owner makes a manager');
select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000003', '{supervisor}', array[pg_temp.v('beach')]);

select pg_temp.sign_in(2);
select results_eq($$ select full_name from public.outlet_staff(pg_temp.v('org')) order by 1 $$,
  $$ values ('Deepa Nair'), ('Lakshmi Pillai'), ('Ravi Shankar'), ('Vinod Thomas') $$, 'a manager sees the staff of their outlets only');
select ok((select public.add_employee(pg_temp.v('beach'), 'New Cook', (select id from public.job_roles where title = 'Cook'), pg_temp_date.d, '98470 1') like 'E%' from (select current_date as d) pg_temp_date), 'and adds employees there');
select is((select count(*)::int from public.outlet_staff(pg_temp.v('org'))), 5, 'who then show in the list');
select throws_ok($$ select public.add_employee(pg_temp.v('main'), 'X', null, current_date, null) $$, '42501', 'You can add employees only to your own outlets', 'not to other outlets');
select throws_ok($$ select public.add_employee(pg_temp.v('other_outlet'), 'X', null, current_date, null) $$, '42501', null, 'or other organisations');
select throws_like($$ select public.add_employee(pg_temp.v('beach'), ' ', null, current_date, null) $$, '%name%', 'a name is needed');
select throws_like($$ select public.add_employee(pg_temp.v('beach'), 'X', null, null, null) $$, '%joining%', 'and a joining date');
select is((select count(*)::int from public.employees) + (select count(*)::int from public.employee_contracts) + (select count(*)::int from public.payslips)
        + (select count(*)::int from public.payroll_runs) + (select count(*)::int from public.chit_groups) + (select count(*)::int from public.parcel_bills), 0, 'no pay, payroll, chits or bills');
select is((select count(*)::int from public.outlet_staff(pg_temp.v('org')) o, public.my_salaries(o.employee_id)), 0, 'or salary and chit amounts');
select throws_ok($$ select public.create_payroll_run(pg_temp.v('org'), null, private_month.m) from (select date_trunc('month', current_date)::date as m) private_month $$, '42501', null, 'a manager can''t create a payroll');
select throws_ok($$ select public.approve_payroll_run(pg_temp.v('run')) $$, '42501', null, 'or approve one');
select throws_ok($$ select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', '{owner}', '{}') $$, '42501', null, 'or change roles');

select pg_temp.sign_in(3);
select throws_ok($$ select public.add_employee(pg_temp.v('beach'), 'X', null, current_date, null) $$, '42501', null, 'a supervisor can''t add employees');
select is((select count(*)::int from public.outlet_staff(pg_temp.v('org'))), 0, 'or see the list');

select pg_temp.sign_in(1);
select results_eq($$ select outlet_id, state_code, date_of_joining from public.employees where full_name = 'New Cook' $$, $$ values (pg_temp.v('beach'), 'KL', current_date) $$, 'the owner sees the new employee');
reset role;
update public.employees set user_id = 'e1000000-0000-0000-0000-000000000002' where full_name = 'New Cook' and organisation_id = pg_temp.v('org');
set local role authenticated;
select lives_ok($$ select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', '{manager,supervisor}', array[pg_temp.v('beach')]) $$, 'an employee login can be a manager');
select throws_ok($$ select public.set_member_roles(pg_temp.v('org'), 'e1000000-0000-0000-0000-000000000002', '{payroll}', '{}') $$, 'P0001', 'Staff logins can only be managers, supervisors or front desk', 'but not payroll');
update public.outlets set is_active = false where id = pg_temp.v('beach');
select pg_temp.sign_in(2);
select throws_like($$ select public.add_employee(pg_temp.v('beach'), 'X', null, current_date, null) $$, '%closed%', 'not to a closed outlet');
select pg_temp.sign_in(4);
select is((select count(*)::int from public.outlet_staff(pg_temp.v('org'))), 0, 'another organisation sees none of them');

select * from finish();
rollback;
