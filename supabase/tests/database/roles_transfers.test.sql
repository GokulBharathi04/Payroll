-- Job roles, transfers between outlets, the outlet a payslip belongs to, and labour cost by outlet.
begin;
select no_plan();

insert into auth.users (id, email, aud, role) values
  ('f1000000-0000-0000-0000-000000000001', 'rt-owner@example.com', 'authenticated', 'authenticated'),
  ('f1000000-0000-0000-0000-000000000002', 'rt-manager@example.com', 'authenticated', 'authenticated'),
  ('f1000000-0000-0000-0000-000000000003', 'rt-staff@example.com', 'authenticated', 'authenticated'),
  ('f1000000-0000-0000-0000-000000000004', 'rt-other@example.com', 'authenticated', 'authenticated'),
  ('f1000000-0000-0000-0000-000000000005', 'rt-desk@example.com', 'authenticated', 'authenticated');
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"f1000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
-- d(0, 1) is the 1st of this month, d(-1, 16) the 16th of last month
create function pg_temp.d(m int, day int) returns date language sql as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata') + make_interval(months => m))::date + day - 1 $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.other_outlet', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.other_role', (select id::text from public.job_roles where title = 'Cook'), true);
select set_config('test.other_emp', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Roles kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.vinod', (select id::text from public.employees where full_name = 'Vinod Thomas'), true);
select set_config('test.arun', (select id::text from public.employees where full_name = 'Arun Das'), true);
select set_config('test.deepa', (select id::text from public.employees where full_name = 'Deepa Nair'), true);
select set_config('test.cook', (select id::text from public.job_roles where title = 'Cook'), true);
select set_config('test.last', (select id::text from public.payroll_runs where status = 'calculated'), true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'f1000000-0000-0000-0000-000000000002', 'manager'),
  (pg_temp.v('org'), 'f1000000-0000-0000-0000-000000000005', 'front_desk');
insert into public.member_outlets (organisation_id, user_id, outlet_id) values
  (pg_temp.v('org'), 'f1000000-0000-0000-0000-000000000002', pg_temp.v('beach'));
update public.employees set user_id = 'f1000000-0000-0000-0000-000000000003' where id = pg_temp.v('arun');
-- an outlet in another state
insert into public.outlets (organisation_id, name, state_code) values (pg_temp.v('org'), 'Chennai outlet', 'TN');
select set_config('test.chennai', (select id::text from public.outlets where name = 'Chennai outlet'), true);
set local role authenticated;

-- ---------------------------------------------------------------------------
-- Job roles
-- ---------------------------------------------------------------------------
select is((select count(*)::int from public.job_roles), 9, 'the sample designations become job roles');
select is((select count(*)::int from public.employees where job_role_id is null), 0, 'and everyone is linked to one');
select results_eq($$ select e.full_name from public.employees e join public.job_roles r on r.id = e.job_role_id where r.title = 'Cook' order by 1 $$,
  $$ values ('Deepa Nair'), ('Suresh Babu') $$, 'by their designation');

update public.job_roles set title = 'Line cook', department = 'Hot kitchen' where id = pg_temp.v('cook');
select results_eq($$ select distinct designation, department from public.employees where job_role_id = pg_temp.v('cook') $$,
  $$ values ('Line cook', 'Hot kitchen') $$, 'renaming a role reaches everyone who holds it');
update public.employees set designation = 'Something else' where id = pg_temp.v('suresh');
select is((select designation from public.employees where id = pg_temp.v('suresh')), 'Line cook', 'a designation follows the role');
update public.employees set job_role_id = (select id from public.job_roles where title = 'Steward') where id = pg_temp.v('suresh');
select is((select designation || '/' || department from public.employees where id = pg_temp.v('suresh')), 'Steward/Service', 'picking a role fills in both');
update public.employees set job_role_id = null where id = pg_temp.v('suresh');
select is((select designation from public.employees where id = pg_temp.v('suresh')), null, 'taking the role off clears them');
update public.employees set job_role_id = pg_temp.v('cook') where id = pg_temp.v('suresh');
select throws_ok($$ insert into public.job_roles (organisation_id, title) values (pg_temp.v('org'), ' line COOK ') $$, '23505', null, 'the same title twice is refused');
select throws_ok($$ insert into public.job_roles (organisation_id, title) values (pg_temp.v('org'), ' ') $$, '23514', null, 'and an empty one');
select throws_ok($$ insert into public.job_roles (organisation_id, title) values (pg_temp.v('other'), 'Spy') $$, '42501', null, 'or one in another organisation');
select throws_ok($$ update public.employees set job_role_id = pg_temp.v('other_role') where id = pg_temp.v('suresh') $$, '23503', null, 'another organisation''s role can''t be used');
select throws_ok($$ insert into public.job_roles (organisation_id, title, default_structure_id) select pg_temp.v('org'), 'X', gen_random_uuid() $$, '23503', null, 'the usual salary structure must exist');

-- Same designation, different departments
reset role;
insert into public.employees (organisation_id, outlet_id, full_name, designation, department, state_code, date_of_joining) values
  (pg_temp.v('org'), pg_temp.v('main'), 'Runner one', 'Runner', 'Service', 'KL', pg_temp.d(0, 1)),
  (pg_temp.v('org'), pg_temp.v('main'), 'Runner two', 'runner ', 'service', 'KL', pg_temp.d(0, 1)),
  (pg_temp.v('org'), pg_temp.v('main'), 'Runner three', 'Runner', 'Kitchen', 'KL', pg_temp.d(0, 1)),
  (pg_temp.v('org'), pg_temp.v('main'), 'Runner four', 'Runner', null, 'KL', pg_temp.d(0, 1));
select private.link_job_roles(pg_temp.v('org'));
select results_eq($$ select full_name, designation, department from public.employees where full_name like 'Runner%' order by employee_no $$,
  $$ values ('Runner one', 'Runner', 'Service'), ('Runner two', 'Runner', 'Service'), ('Runner three', 'Runner (Kitchen)', 'Kitchen'), ('Runner four', 'Runner', 'Service') $$,
  'nobody loses their department');
delete from public.employees where full_name like 'Runner%' and organisation_id = pg_temp.v('org');
set local role authenticated;

select pg_temp.sign_in(2);
select ok((select count(*) from public.job_roles) > 5, 'a manager reads the roles');
update public.job_roles set title = 'Hacked' where id = pg_temp.v('cook');
select throws_ok($$ insert into public.job_roles (organisation_id, title) values (pg_temp.v('org'), 'Boss') $$, '42501', null, 'but can''t add one');
select throws_like($$ select public.add_employee(pg_temp.v('beach'), 'X', pg_temp.v('other_role'), current_date, null) $$, '%role%', 'or use another organisation''s');
select pg_temp.sign_in(3);
select results_eq($$ select title from public.job_roles $$, $$ values ('Steward') $$, 'an employee reads only their own role');
select pg_temp.sign_in(1);
select is((select title from public.job_roles where id = pg_temp.v('cook')), 'Line cook', 'and the manager changed nothing');
select is((select count(*)::int from public.job_roles where organisation_id = pg_temp.v('other')), 0, 'another organisation''s roles are hidden');

-- ---------------------------------------------------------------------------
-- Home outlet history
-- ---------------------------------------------------------------------------
select is((select count(*)::int from public.employee_assignments where kind = 'home' and effective_to is null), 10, 'everyone starts with one home outlet');
select results_eq($$ select outlet_id, effective_from from public.employee_assignments where employee_id = pg_temp.v('suresh') $$,
  $$ select pg_temp.v('main'), date_of_joining from public.employees where id = pg_temp.v('suresh') $$, 'from the day they joined');
select throws_ok($$ update public.employees set outlet_id = pg_temp.v('beach') where id = pg_temp.v('suresh') $$, '42501', null, 'the outlet changes only through a transfer');
select throws_ok($$ insert into public.employee_assignments (organisation_id, employee_id, outlet_id, kind, effective_from) values (pg_temp.v('org'), pg_temp.v('suresh'), pg_temp.v('beach'), 'home', current_date) $$, '42501', null, 'and the history isn''t written directly');
select is((select count(*)::int from public.payslips where outlet_id is null), 0, 'every payslip has an outlet');

-- Suresh moves on the 16th of last month, whose payroll is worked out but not approved
select lives_ok($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(-1, 16), 'Beach needs a cook') $$, 'an employee is transferred');
select results_eq($$ select outlet_id, effective_from, effective_to from public.employee_assignments where employee_id = pg_temp.v('suresh') and effective_from > '2024-01-01' or employee_id = pg_temp.v('suresh') and effective_to is not null order by effective_from $$,
  $$ select pg_temp.v('main'), date '2023-08-01', pg_temp.d(-1, 15) union all select pg_temp.v('beach'), pg_temp.d(-1, 16), null $$, 'the old outlet ends the day before');
select is((select outlet_id from public.employees where id = pg_temp.v('suresh')), pg_temp.v('beach'), 'the employee shows the new outlet');
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('suresh') and run_id = pg_temp.v('last')), pg_temp.v('beach'), 'last month''s payslip belongs to the outlet at month end');
select is((select status from public.payroll_runs where id = pg_temp.v('last')), 'calculated', 'and doesn''t need calculating again');
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('suresh') and run_id <> pg_temp.v('last')), pg_temp.v('main'), 'the locked month stays as it was');

select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 1), null) $$, '%already%', 'not to where they already are');
select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('main'), pg_temp.d(-1, 3), null) $$, '%on or after%', 'not before the last move');
select throws_like($$ select public.transfer_employee(pg_temp.v('vinod'), pg_temp.v('main'), pg_temp.d(-2, 20), null) $$, '%already approved%', 'not in a month already paid');
select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), null, pg_temp.d(0, 1), null) $$, '%outlet%', 'an outlet is needed');
select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('main'), null, null) $$, '%date%', 'and a date');
select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('other_outlet'), pg_temp.d(0, 1), null) $$, 'Choose an outlet', 'another organisation''s outlet is refused');
select throws_ok($$ select public.transfer_employee(pg_temp.v('other_emp'), pg_temp.v('main'), pg_temp.d(0, 1), null) $$, '42501', null, 'and its employees');

-- A transfer dated on the start day corrects the outlet and the state of work
select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('chennai'), pg_temp.d(-1, 16), 'Wrong outlet');
select results_eq($$ select e.outlet_id, e.state_code, (select count(*)::int from public.employee_assignments a where a.employee_id = e.id) from public.employees e where e.id = pg_temp.v('suresh') $$,
  $$ values (pg_temp.v('chennai'), 'TN', 2) $$, 'the same day again corrects the outlet');

-- Cancelling
select lives_ok($$ select public.cancel_transfer((select id from public.employee_assignments where employee_id = pg_temp.v('suresh') and effective_to is null)) $$, 'the newest transfer can be cancelled');
select results_eq($$ select e.outlet_id, e.state_code, p.outlet_id from public.employees e join public.payslips p on p.employee_id = e.id and p.run_id = pg_temp.v('last') where e.id = pg_temp.v('suresh') $$,
  $$ values (pg_temp.v('main'), 'KL', pg_temp.v('main')) $$, 'which puts everything back');
select throws_like($$ select public.cancel_transfer((select id from public.employee_assignments where employee_id = pg_temp.v('suresh'))) $$, '%first outlet%', 'the first outlet can''t be cancelled');

-- A transfer in the future, with the daily job not yet run
select public.transfer_employee(pg_temp.v('deepa'), pg_temp.v('main'), pg_temp.d(1, 1), null);
select is((select outlet_id from public.employees where id = pg_temp.v('deepa')), pg_temp.v('beach'), 'a future transfer changes nothing today');
reset role;
select results_eq($$ select private.home_outlet_on(pg_temp.v('deepa'), pg_temp.d(0, 28)), private.home_outlet_on(pg_temp.v('deepa'), pg_temp.d(1, 28)) $$,
  $$ values (pg_temp.v('beach'), pg_temp.v('main')) $$, 'each month knows its own outlet');
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata') + interval '1 month')::date + 2 $$;
set local role authenticated;
select set_config('test.next', public.create_payroll_run(pg_temp.v('org'), pg_temp.v('main'), pg_temp.d(1, 1))::text, true);
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('deepa') and run_id = pg_temp.v('next')), pg_temp.v('main'), 'next month''s payroll for the new outlet includes them');
reset role;
select private.apply_due_transfers();
select is((select outlet_id from public.employees where id = pg_temp.v('deepa')), pg_temp.v('main'), 'the daily job moves them on the day');
select is((select count(*)::int from cron.job where command like '%apply_due_transfers%'), 1, 'and it is scheduled');

-- Moved while their payroll is open for one outlet
set local role authenticated;
select public.transfer_employee(pg_temp.v('arun'), pg_temp.v('beach'), pg_temp.d(1, 2), null);
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('arun') and run_id = pg_temp.v('next')), pg_temp.v('main'), 'a payslip in one outlet''s payroll stays there');
select set_config('test.nextbeach', public.create_payroll_run(pg_temp.v('org'), pg_temp.v('beach'), pg_temp.d(1, 1))::text, true);
select is((select count(*)::int from public.payslips where employee_id = pg_temp.v('arun') and period_month = pg_temp.d(1, 1)), 1, 'so nobody is paid twice');
select public.delete_payroll_run(pg_temp.v('next'));
select public.delete_payroll_run(pg_temp.v('nextbeach'));
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;
set local role authenticated;

-- Joining and leaving dates
update public.employees set date_of_joining = '2023-07-15' where id = pg_temp.v('suresh');
select is((select effective_from from public.employee_assignments where employee_id = pg_temp.v('suresh')), date '2023-07-15', 'the history starts on the joining date');
select throws_like($$ update public.employees set date_of_joining = pg_temp.d(3, 1) where id = pg_temp.v('deepa') $$, '%transfer%', 'a joining date after a transfer is refused');
select public.transfer_employee(pg_temp.v('vinod'), pg_temp.v('main'), pg_temp.d(-1, 20), null);
update public.employees set date_of_leaving = pg_temp.d(-1, 18) where id = pg_temp.v('vinod');
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('vinod') and run_id = pg_temp.v('last')), pg_temp.v('beach'), 'someone who left belongs to the outlet on their last day');
select throws_like($$ select public.transfer_employee(pg_temp.v('vinod'), pg_temp.v('beach'), pg_temp.d(0, 5), null) $$, '%left%', 'someone who left can''t be transferred later');
update public.employees set date_of_leaving = null where id = pg_temp.v('vinod');
select is((select outlet_id from public.payslips where employee_id = pg_temp.v('vinod') and run_id = pg_temp.v('last')), pg_temp.v('main'), 'and back at month end if they stay');

-- ---------------------------------------------------------------------------
-- Working somewhere else for some days
-- ---------------------------------------------------------------------------
select set_config('test.temp', public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 9), pg_temp.d(0, 12), 'Festival')::text, true);
select results_eq($$ select outlet_id from public.employees where id = pg_temp.v('suresh') $$, $$ values (pg_temp.v('main')) $$, 'a temporary move leaves the home outlet alone');
select throws_like($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 12), pg_temp.d(0, 14), null) $$, '%already%', 'the same days twice are refused');
select throws_like($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('main'), pg_temp.d(0, 20), pg_temp.d(0, 21), null) $$, '%home outlet%', 'not to the home outlet');
select throws_like($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 21), pg_temp.d(0, 20), null) $$, '%last day%', 'the dates must be in order');
select throws_like($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 21), null, null) $$, '%last day%', 'and both given');
select throws_like($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(-2, 3), pg_temp.d(-2, 4), null) $$, '%already approved%', 'not in a month already paid');

select pg_temp.sign_in(2);
select results_eq($$ select full_name, visiting_until from public.outlet_staff(pg_temp.v('org')) where visiting_until is not null $$,
  $$ values ('Suresh Babu', pg_temp.d(0, 12)) $$, 'the manager there sees who is helping out');
select throws_ok($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 20), null) $$, '42501', null, 'a manager can''t transfer');
select throws_ok($$ select public.end_assignment(pg_temp.v('temp'), pg_temp.d(0, 9)) $$, '42501', null, 'or end a move');
select is((select count(*)::int from public.employee_assignments), 0, 'or read the history');
select pg_temp.sign_in(5);
select throws_ok($$ select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 20), pg_temp.d(0, 20), null) $$, '42501', null, 'nor can the front desk');

select pg_temp.sign_in(1);
select public.end_assignment(pg_temp.v('temp'), pg_temp.d(0, 10));
select is((select effective_to from public.employee_assignments where id = pg_temp.v('temp')), pg_temp.d(0, 10), 'it can end early');
select throws_like($$ select public.end_assignment(pg_temp.v('temp'), pg_temp.d(0, 25)) $$, '%already ends%', 'but not later');
select public.end_assignment(pg_temp.v('temp'), pg_temp.d(0, 1));
select is((select count(*)::int from public.employee_assignments where id = pg_temp.v('temp')), 0, 'ending it before it starts removes it');
select throws_like($$ select public.end_assignment((select id from public.employee_assignments where employee_id = pg_temp.v('suresh')), current_date) $$, '%home outlet%', 'a home outlet isn''t ended this way');

-- Employees see where they work, not why
select public.reassign_employee(pg_temp.v('arun'), pg_temp.v('chennai'), pg_temp.d(0, 20), pg_temp.d(0, 21), 'Private note');
select pg_temp.sign_in(3);
select results_eq($$ select outlet_id, kind, effective_from, effective_to from public.my_outlet_moves() $$,
  $$ values (pg_temp.v('chennai'), 'temporary', pg_temp.d(0, 20), pg_temp.d(0, 21)), (pg_temp.v('beach'), 'home', pg_temp.d(1, 2), null::date) $$, 'an employee sees their coming moves');
select is((select count(*)::int from public.employee_assignments), 0, 'but not the history or its reasons');

-- Transferred to the outlet they were already helping out at
select pg_temp.sign_in(1);
select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 9), pg_temp.d(0, 12), null);
select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(0, 8), null);
select pg_temp.sign_in(2);
select results_eq($$ select visiting_until from public.outlet_staff(pg_temp.v('org')) where full_name = 'Suresh Babu' $$, $$ values (null::date) $$, 'someone transferred to where they were helping out is listed once');
select pg_temp.sign_in(1);
select public.cancel_transfer((select id from public.employee_assignments where employee_id = pg_temp.v('suresh') and kind = 'home' and effective_to is null));

-- ---------------------------------------------------------------------------
-- Labour cost by outlet
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(1);
select results_eq($$ select sum(gross), sum(employer_cost), sum(payslips)::int, bool_or(is_final) from public.labour_cost_by_outlet(pg_temp.v('org'), pg_temp.d(-1, 1)) $$,
  $$ select sum(gross), sum(employer_cost), count(*)::int, false from public.payslips where run_id = pg_temp.v('last') $$, 'labour cost adds up to the month');
select results_eq($$ select payslips from public.labour_cost_by_outlet(pg_temp.v('org'), pg_temp.d(-1, 1)) where outlet_id = pg_temp.v('main') $$, $$ values (7) $$, 'split by the payslip''s outlet');
select ok((select bool_and(is_final) from public.labour_cost_by_outlet(pg_temp.v('org'), pg_temp.d(-2, 15))), 'and final once approved');
select is((select count(*)::int from public.labour_cost_by_outlet(pg_temp.v('other'), pg_temp.d(-1, 1))), 0, 'another organisation''s cost is hidden');
select pg_temp.sign_in(2);
select is((select count(*)::int from public.labour_cost_by_outlet(pg_temp.v('org'), pg_temp.d(-1, 1))), 0, 'and so is a manager''s own organisation''s');
select pg_temp.sign_in(3);
select is((select count(*)::int from public.labour_cost_by_outlet(pg_temp.v('org'), pg_temp.d(-2, 1))), 0, 'or an employee''s');

-- Approved but not locked: nothing about that month moves
select pg_temp.sign_in(1);
select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), pg_temp.d(-1, 20), null);
select set_config('test.visit', public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('main'), pg_temp.d(-1, 25), pg_temp.d(0, 5), null)::text, true);
select public.approve_payroll_run(pg_temp.v('last'));
select throws_like($$ select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('main'), pg_temp.d(-1, 28), null) $$, '%already approved%', 'an approved month refuses a transfer');
select throws_like($$ select public.cancel_transfer((select id from public.employee_assignments where employee_id = pg_temp.v('suresh') and kind = 'home' and effective_to is null)) $$, '%already approved%', 'and cancelling one');
select throws_like($$ select public.end_assignment(pg_temp.v('visit'), pg_temp.d(-1, 26)) $$, '%already approved%', 'and ending a visit in it');
select lives_ok($$ select public.end_assignment(pg_temp.v('visit'), pg_temp.d(0, 2)) $$, 'but later days can still change');

-- Employees are told where they work until the move, but not that they help out at their own home outlet
select public.reassign_employee(pg_temp.v('arun'), pg_temp.v('beach'), pg_temp.d(0, 28), pg_temp.d(1, 3), null);
select pg_temp.sign_in(3);
select is((select count(*)::int from public.my_outlet_moves() where outlet_id = pg_temp.v('beach')), 2, 'days at an outlet before moving there show');
select pg_temp.sign_in(1);
select public.cancel_transfer((select id from public.employee_assignments where employee_id = pg_temp.v('arun') and kind = 'home' and effective_to is null));
select public.transfer_employee(pg_temp.v('arun'), pg_temp.v('beach'), pg_temp.d(0, 25), null);
select pg_temp.sign_in(3);
select is((select count(*)::int from public.my_outlet_moves() where outlet_id = pg_temp.v('beach')), 1, 'but not once it is already home');

-- Someone who leaves before their transfer never moves
select pg_temp.sign_in(1);
select public.transfer_employee(pg_temp.v('arun'), pg_temp.v('chennai'), pg_temp.d(0, 26), null);
update public.employees set date_of_leaving = pg_temp.d(0, 12), is_active = false where id = pg_temp.v('arun');
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 27 $$;
select private.apply_due_transfers();
select is((select outlet_id from public.employees where id = pg_temp.v('arun')), pg_temp.v('main'), 'someone who left stays at their last outlet');
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;
set local role authenticated;

-- Moved to an outlet whose payroll is already closed, before their old outlet's was made: in nobody's payroll
select set_config('test.beach_run', public.create_payroll_run(pg_temp.v('org'), pg_temp.v('beach'), pg_temp.d(0, 1))::text, true);
select is((select count(*)::int from public.payroll_run_missing(pg_temp.v('beach_run'))), 0, 'nobody is missing, and outlets without a payroll yet aren''t listed');
select public.approve_payroll_run(pg_temp.v('beach_run'));
select public.transfer_employee((select id from public.employees where full_name = 'Fathima Rahman'), pg_temp.v('beach'), pg_temp.d(0, 5), null);
select set_config('test.main_run', public.create_payroll_run(pg_temp.v('org'), pg_temp.v('main'), pg_temp.d(0, 1))::text, true);
select results_eq($$ select full_name, outlet_id from public.payroll_run_missing(pg_temp.v('main_run')) $$, $$ values ('Fathima Rahman', pg_temp.v('beach')) $$, 'someone left out of every payroll is listed');
select is((select count(*)::int from public.payroll_run_missing(pg_temp.v('beach_run'))), 1, 'on each payroll of the month');
select public.reopen_payroll_run(pg_temp.v('beach_run'));
select is(public.refresh_payroll_run(pg_temp.v('beach_run')), 1, 'adding new employees picks them up');
select is((select count(*)::int from public.payroll_run_missing(pg_temp.v('main_run'))), 0, 'and the list is empty again');
select pg_temp.sign_in(2);
select throws_ok($$ select public.payroll_run_missing(pg_temp.v('main_run')) $$, '42501', null, 'a manager can''t see it');

select pg_temp.sign_in(1);
update public.job_roles set is_active = false where title = 'Captain';
select pg_temp.sign_in(2);
select throws_like($$ select public.add_employee(pg_temp.v('beach'), 'X', (select id from public.job_roles where title = 'Captain'), current_date, null) $$, '%role from the list%', 'a role switched off can''t be given');

select * from finish();
rollback;
