-- The owner links a manager's login to their employee record, so that they see their own salary and attendance.
begin;
select no_plan();

insert into auth.users (id, email, aud, role, raw_app_meta_data) values
  ('f8000000-0000-0000-0000-000000000001', 'll-1@example.com', 'authenticated', 'authenticated', '{}'),   -- owner
  ('f8000000-0000-0000-0000-000000000002', 'linkk-manager@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('f8000000-0000-0000-0000-000000000003', 'll-3@example.com', 'authenticated', 'authenticated', '{}'),   -- payroll
  ('f8000000-0000-0000-0000-000000000004', 'll-4@example.com', 'authenticated', 'authenticated', '{}'),   -- other owner
  ('f8000000-0000-0000-0000-000000000005', 'linkk-e0002@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('f8000000-0000-0000-0000-000000000006', 'linkk-phone@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('f8000000-0000-0000-0000-000000000007', 'll-7@example.com', 'authenticated', 'authenticated', '{}');   -- supervisor here and in the other organisation
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f8000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.link(n int, k text) returns void language sql as $$ select public.link_login(pg_temp.v('org'), pg_temp.u(n), pg_temp.v(k)) $$;

select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.theirs', (select id::text from public.employees where employee_no = 'E0001'), true);
select set_config('test.their_outlet', (select id::text from public.outlets limit 1), true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Link kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
update public.organisations set login_code = 'linkk' where id = pg_temp.v('org');
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.one', (select id::text from public.employees where employee_no = 'E0001'), true);
select set_config('test.two', (select id::text from public.employees where employee_no = 'E0002'), true);
select set_config('test.three', (select id::text from public.employees where employee_no = 'E0003'), true);
select set_config('test.gone', (select id::text from public.employees where employee_no = 'E0004'), true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), pg_temp.u(2), 'manager'), (pg_temp.v('org'), pg_temp.u(3), 'payroll'), (pg_temp.v('org'), pg_temp.u(5), 'supervisor'),
  (pg_temp.v('org'), pg_temp.u(6), 'device'), (pg_temp.v('org'), pg_temp.u(7), 'supervisor'), (pg_temp.v('other'), pg_temp.u(7), 'supervisor');
insert into public.member_outlets (organisation_id, user_id, outlet_id)
select pg_temp.v('org'), pg_temp.u(n), pg_temp.v('main') from unnest(array[2, 5, 6, 7]) n;
update public.employees set user_id = pg_temp.u(5) where id = pg_temp.v('two');
update public.employees set is_active = false, date_of_leaving = current_date where id = pg_temp.v('gone');
create function pg_temp.employee_of(n int) returns text language sql security definer as $$ select employee_no from public.employees where user_id = pg_temp.u(n) $$;
set local role authenticated;

select pg_temp.sign_in(2);
select is((select count(*)::int from public.employees), 0, 'a manager without a record sees no employee record');
select throws_ok($$ select pg_temp.link(2, 'one') $$, '42501', 'Only the owner can manage logins', 'and can''t link themselves');
select pg_temp.sign_in(3);
select throws_ok($$ select pg_temp.link(2, 'one') $$, '42501', null, 'payroll can''t either');
select pg_temp.sign_in(4);
select throws_ok($$ select pg_temp.link(2, 'one') $$, '42501', null, 'nor another owner');
select pg_temp.sign_in(1);
select throws_ok($$ select public.link_login(null, pg_temp.u(2), pg_temp.v('one')) $$, '42501', null, 'nor without an organisation');
select throws_ok($$ select pg_temp.link(2, 'theirs') $$, 'P0001', 'That person isn''t in this organisation', 'someone else''s employee can''t be chosen');
select throws_ok($$ select pg_temp.link(2, 'gone') $$, 'P0001', 'This person has left', 'nor someone who left');
select throws_ok($$ select pg_temp.link(2, 'two') $$, 'P0001', 'This person already has a login', 'nor someone with a login');
select throws_ok($$ select pg_temp.link(5, 'one') $$, 'P0001', 'This login is already linked to an employee', 'an employee''s login stays theirs');
select throws_ok($$ select pg_temp.link(4, 'one') $$, 'P0001', 'That person has no login in this organisation', 'a stranger''s login can''t be linked');
select throws_ok($$ select pg_temp.link(3, 'one') $$, 'P0001', 'Only manager, supervisor and front desk logins can be linked', 'payroll logins aren''t linked');
select throws_ok($$ select pg_temp.link(1, 'one') $$, 'P0001', 'Only manager, supervisor and front desk logins can be linked', 'nor the owner''s');
select throws_ok($$ select pg_temp.link(6, 'one') $$, 'P0001', 'Only manager, supervisor and front desk logins can be linked', 'nor an outlet phone');
select throws_ok($$ select pg_temp.link(7, 'one') $$, 'P0001', 'This login is also used by another organisation', 'nor a login used elsewhere');
select lives_ok($$ select pg_temp.link(2, 'one') $$, 'the owner links the manager');
select is(pg_temp.employee_of(2), 'E0001', 'to their record');
select is((select employee_no from public.team_logins(pg_temp.v('org')) where user_id = pg_temp.u(2)), 'E0001', 'the team list shows it');
select is((select roles from public.team_logins(pg_temp.v('org')) where user_id = pg_temp.u(2)), '{manager}', 'they are still a manager');
select is(public.employee_login_name(pg_temp.v('one')), 'linkk-manager', 'their username is shown');
select is(public.employee_login_name(pg_temp.v('two')), 'linkk-e0002', 'so is an employee''s own');
select is(public.employee_login_name(pg_temp.v('three')), null, 'nothing without a login');
select is(public.employee_login_name(pg_temp.v('theirs')), null, 'or in another organisation');

-- the manager's own record, and nobody else's
select pg_temp.sign_in(2);
select is((select array_agg(id) from public.employees), array[pg_temp.v('one')], 'the manager reads only their own record');
select is((select employee_login from public.my_login_state()), true, 'and is an employee now');
select is((select count(*)::int from public.my_salaries(pg_temp.v('one')) where salary > 0), 1, 'with their salary from the locked payroll');
select is((select count(*)::int from public.my_salaries(pg_temp.v('two'))), 0, 'nobody else''s salary');
select is((select count(*)::int from public.payslips) + (select count(*)::int from public.employee_contracts), 0, 'no payslips or contracts');
select is(public.employee_login_name(pg_temp.v('two')), null, 'nor other people''s usernames');
select throws_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(2)) $$, '42501', null, 'they can''t undo it');

-- undoing it
select pg_temp.sign_in(3);
select throws_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(2)) $$, '42501', null, 'payroll can''t undo it');
select pg_temp.sign_in(1);
select throws_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(3)) $$, 'P0001', 'This login isn''t linked to an employee', 'nothing to undo');
select throws_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(5)) $$, 'P0001', 'This login was made for this employee. Remove its access instead.', 'an employee''s own login stays linked');
select public.set_member_roles(pg_temp.v('org'), pg_temp.u(2), '{}', '{}');
select throws_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(2)) $$, 'P0001', 'Give this login a role first, or remove its access', 'a login needs a role or a person');
select public.set_member_roles(pg_temp.v('org'), pg_temp.u(2), '{manager}', array[pg_temp.v('main')]);
select lives_ok($$ select public.unlink_login(pg_temp.v('org'), pg_temp.u(2)) $$, 'the owner undoes a wrong link');
select is(pg_temp.employee_of(2), null, 'the record has no login');
select is((select roles from public.team_logins(pg_temp.v('org')) where user_id = pg_temp.u(2)), '{manager}', 'and the manager stays one');
select pg_temp.sign_in(2);
select is((select count(*)::int from public.employees), 0, 'who sees no record again');

set local role anon;
select throws_ok($$ select public.link_login(gen_random_uuid(), gen_random_uuid(), gen_random_uuid()) $$, '42501', null, 'not without signing in');
select throws_ok($$ select public.unlink_login(gen_random_uuid(), gen_random_uuid()) $$, '42501', null, 'nor undoing');
select throws_ok($$ select public.employee_login_name(gen_random_uuid()) $$, '42501', null, 'nor reading usernames');
reset role;
select * from finish();
rollback;
