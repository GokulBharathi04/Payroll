-- Logins: employee link, password-change flag and the service-role admin functions.
begin;
select plan(25);

insert into auth.users (id, email, aud, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', 'owner-a@example.com', 'authenticated', 'authenticated'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', 'owner-b@example.com', 'authenticated', 'authenticated'),
  ('cccccccc-cccc-cccc-cccc-cccccccccc0c', 'p@example.com', 'authenticated', 'authenticated'),
  ('dddddddd-dddd-dddd-dddd-dddddddddd0d', 'kitchena-desk@payroll.local', 'authenticated', 'authenticated'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', 'kitchena-e0001@payroll.local', 'authenticated', 'authenticated');

-- Organisation A (owner A) and organisation B (owner B), each with sample data
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;
select set_config('test.org_a', public.create_organisation('Kitchen A', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_a')::uuid);
update public.organisations set login_code = 'kitchena' where id = current_setting('test.org_a')::uuid;

select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b","role":"authenticated"}', true);
select set_config('test.org_b', public.create_organisation('Kitchen B', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_b')::uuid);

reset role;
insert into public.organisation_members (organisation_id, user_id, role)
values (current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', 'payroll');
select set_config('test.rajesh', (select id::text from public.employees
  where organisation_id = current_setting('test.org_a')::uuid and full_name = 'Rajesh Kumar'), true);
select set_config('test.anitha', (select id::text from public.employees
  where organisation_id = current_setting('test.org_a')::uuid and full_name = 'Anitha Menon'), true);

-- A signed-in user can't call admin functions
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$ select public.admin_assert_owner('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid) $$,
  '42501', null, 'admin functions are not for signed-in users');

-- As the service role (the Edge Function)
reset role;
select set_config('request.jwt.claims', '', true);
set local role service_role;

select is(public.admin_office_username('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, ' Desk '),
  'kitchena-desk', 'office username');
select throws_ok(
  $$ select public.admin_office_username('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, 'e0001') $$,
  'That looks like an employee username. Pick another name.');
select throws_ok(
  $$ select public.admin_office_username('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.org_b')::uuid, 'desk') $$,
  'Set the organisation''s login code first');
select throws_ok(
  $$ select public.admin_add_office_login('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.org_a')::uuid,
       'dddddddd-dddd-dddd-dddd-dddddddddd0d', '{front_desk}', '{}') $$,
  '42501', null, 'other owner');
select throws_ok(
  $$ select public.admin_add_office_login('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.org_a')::uuid,
       'dddddddd-dddd-dddd-dddd-dddddddddd0d', '{front_desk}', '{}') $$,
  '42501', null, 'payroll can''t add office logins');
select lives_ok(
  $$ select public.admin_add_office_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
       'dddddddd-dddd-dddd-dddd-dddddddddd0d', '{front_desk}', '{}') $$,
  'owner adds front desk');
reset role;
select is((select count(*)::int from private.pending_password_changes where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddd0d'),
  1, 'D must change password');
set local role service_role;
select is((select username from public.admin_employee_login('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.rajesh')::uuid)),
  'kitchena-e0001', 'payroll gets employee username');
select throws_ok(
  $$ select * from public.admin_employee_login('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.rajesh')::uuid) $$,
  '42501', null, 'other org can''t');
select lives_ok(
  $$ select public.admin_link_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.rajesh')::uuid,
       'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e') $$,
  'link Rajesh');
select throws_ok(
  $$ select public.admin_link_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.rajesh')::uuid,
       'dddddddd-dddd-dddd-dddd-dddddddddd0d') $$,
  'This person already has a login');

reset role;
update public.employees set is_active = false where id = current_setting('test.anitha')::uuid;
set local role service_role;
select throws_ok(
  $$ select * from public.admin_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.anitha')::uuid) $$,
  'This person has left');

select is(public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
  'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'), 'employee', 'reset employee login');
select throws_ok(
  $$ select public.admin_prepare_reset('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.org_a')::uuid,
       'dddddddd-dddd-dddd-dddd-dddddddddd0d') $$,
  '42501', null, 'payroll can''t reset office logins');
select is(public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
  'dddddddd-dddd-dddd-dddd-dddddddddd0d'), 'office', 'owner resets office login');
select throws_ok(
  $$ select public.admin_remove_access('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
       'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a') $$,
  'You can''t remove your own access');

-- As E (the linked employee)
reset role;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e","role":"authenticated"}', true);
set local role authenticated;
select results_eq($$ select must_change_password, employee_login from public.my_login_state() $$,
  $$ values (true, true) $$, 'E must change PIN');
select lives_ok($$ select public.mark_password_changed() $$, 'E changes PIN');
select is((select must_change_password from public.my_login_state()), false, 'flag cleared');
select is((select count(*)::int from public.employees), 1, 'E sees only own employee row');
select is((select count(*)::int from public.payslips), 0, 'E sees no payslips yet');
select is((select count(*)::int from public.organisations), 1, 'E sees own organisation');

-- Back to the service role: remove E
reset role;
select set_config('request.jwt.claims', '', true);
set local role service_role;
select is(public.admin_remove_access('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
  'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'), true, 'E has no access left');
select is((select user_id from public.employees where id = current_setting('test.rajesh')::uuid), null, 'Rajesh unlinked');

select * from finish();
rollback;
