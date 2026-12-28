-- Employees see their salary and chit amounts from approved and locked payrolls, and their own photo. Payslips stay in the office.
begin;
select plan(21);

insert into auth.users (id, email, aud, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a', 'self-owner-a@example.com', 'authenticated', 'authenticated'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb1b', 'self-owner-b@example.com', 'authenticated', 'authenticated'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeee1e', 'self-e@example.com', 'authenticated', 'authenticated'),
  ('ffffffff-ffff-ffff-ffff-ffffffffff1f', 'self-f@example.com', 'authenticated', 'authenticated'),
  ('99999999-9999-9999-9999-999999999919', 'self-g@example.com', 'authenticated', 'authenticated');

-- The payroll dates: the tests run as if today were the 10th of this month.
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

-- Two organisations with sample data: a locked payroll two months ago and a calculated one last month
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a","role":"authenticated"}', true);
set local role authenticated;
select set_config('test.org_a', public.create_organisation('Kitchen A', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_a')::uuid);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb1b","role":"authenticated"}', true);
select set_config('test.org_b', public.create_organisation('Kitchen B', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_b')::uuid);

reset role;
select set_config('test.rajesh_a', (select id::text from public.employees
  where organisation_id = current_setting('test.org_a')::uuid and full_name = 'Rajesh Kumar'), true);
select set_config('test.suresh_a', (select id::text from public.employees
  where organisation_id = current_setting('test.org_a')::uuid and full_name = 'Suresh Babu'), true);
select set_config('test.rajesh_b', (select id::text from public.employees
  where organisation_id = current_setting('test.org_b')::uuid and full_name = 'Rajesh Kumar'), true);
select set_config('test.run_locked', (select id::text from public.payroll_runs
  where organisation_id = current_setting('test.org_a')::uuid and status = 'locked'), true);
select set_config('test.run_last', (select id::text from public.payroll_runs
  where organisation_id = current_setting('test.org_a')::uuid and status = 'calculated'), true);

-- E is Rajesh in A, F is Suresh in A, G is Rajesh in B
update public.employees set user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee1e' where id = current_setting('test.rajesh_a')::uuid;
update public.employees set user_id = 'ffffffff-ffff-ffff-ffff-ffffffffff1f' where id = current_setting('test.suresh_a')::uuid;
update public.employees set user_id = '99999999-9999-9999-9999-999999999919' where id = current_setting('test.rajesh_b')::uuid;

insert into storage.objects (bucket_id, name, owner_id) values
  ('employee-files', current_setting('test.org_a') || '/' || current_setting('test.rajesh_a') || '/photo-1.jpg', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a'),
  ('employee-files', current_setting('test.org_a') || '/' || current_setting('test.rajesh_a') || '/id-card-1.pdf', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a'),
  ('employee-files', current_setting('test.org_a') || '/' || current_setting('test.suresh_a') || '/photo-1.jpg', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a');

select set_config('test.rajesh_slip', (select id::text from public.payslips
  where run_id = current_setting('test.run_locked')::uuid and employee_id = current_setting('test.rajesh_a')::uuid), true);
select set_config('test.rajesh_net', (select net_pay::text from public.payslips
  where id = current_setting('test.rajesh_slip')::uuid), true);
create function pg_temp.months(k text) returns int language sql as $$ select count(*)::int from public.my_salaries(current_setting('test.' || k)::uuid) $$;
select set_config('test.org_a_slips', (select count(*)::text from public.payslips
  where organisation_id = current_setting('test.org_a')::uuid), true);

-- As E
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeee1e","role":"authenticated"}', true);
set local role authenticated;
select results_eq($$ select period_month, salary, chit from public.my_salaries(current_setting('test.rajesh_a')::uuid) $$,
  $$ select (date_trunc('month', now() at time zone 'Asia/Kolkata') - interval '2 months')::date, current_setting('test.rajesh_net')::numeric, 0::numeric $$,
  'E sees the salary of the locked month, and not the calculated one');
select is(pg_temp.months('suresh_a'), 0, 'E sees no one else''s salary');
select is((select count(*)::int from public.payslips), 0, 'E can''t read a payslip, not even their own');
select is((select count(*)::int from public.payslip_lines), 0, 'or its lines');
select is((select count(*)::int from public.payslip_worked_days), 0, 'or its days');
select is((select count(*)::int from public.payslip_line_items), 0, 'or what was taken from what');
select is((select count(*)::int from public.payroll_runs), 0, 'no access to payroll runs');
select is((select count(*)::int from public.payslip_inputs), 0, 'no access to payslip inputs');
select is((select count(*)::int from public.employee_contracts), 0, 'no access to contracts');
select is((select count(*)::int from storage.objects where bucket_id = 'employee-files'), 1, 'E sees one file');
select ok((select name from storage.objects where bucket_id = 'employee-files') like '%/photo-1.jpg', 'that file is E''s own photo');
select throws_ok($$ update public.payslips set net_pay = 1 $$, '42501', null, 'employees can''t change a payslip');
select throws_ok($$ select private.my_payslip_ids() $$, '42501', null, 'or list its id');

-- Approving shows the month, reopening hides it again
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a","role":"authenticated"}', true);
select public.approve_payroll_run(current_setting('test.run_last')::uuid);
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeee1e","role":"authenticated"}', true);
select is(pg_temp.months('rajesh_a'), 2, 'an approved payroll appears');
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a","role":"authenticated"}', true);
select public.reopen_payroll_run(current_setting('test.run_last')::uuid);
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeee1e","role":"authenticated"}', true);
select is(pg_temp.months('rajesh_a'), 1, 'a reopened payroll disappears again');

-- As G: the same employee number in another organisation
select set_config('request.jwt.claims', '{"sub":"99999999-9999-9999-9999-999999999919","role":"authenticated"}', true);
select is(pg_temp.months('rajesh_a'), 0,
  'same employee number in another organisation sees nothing of A');
select is(pg_temp.months('rajesh_b'), 1, 'and sees their own salary');

-- As F, after leaving
reset role;
update public.employees set is_active = false where id = current_setting('test.suresh_a')::uuid;
select set_config('request.jwt.claims', '{"sub":"ffffffff-ffff-ffff-ffff-ffffffffff1f","role":"authenticated"}', true);
set local role authenticated;
select is(pg_temp.months('suresh_a'), 0, 'someone who has left loses access');

-- Office access is unchanged
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa1a","role":"authenticated"}', true);
select is((select count(*)::int from public.payslips), current_setting('test.org_a_slips')::int, 'payroll staff still see every payslip');
select is(pg_temp.months('rajesh_a'), 0, 'and have the payslips for it, not this');
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb1b","role":"authenticated"}', true);
select is((select count(*)::int from public.payslips where organisation_id = current_setting('test.org_a')::uuid), 0, 'other organisations still see none');

select * from finish();
rollback;
