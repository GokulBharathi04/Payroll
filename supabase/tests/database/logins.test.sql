-- Logins: employee link, password-change flag and the service-role admin functions.
begin;
select plan(63);

-- Logins ending @payroll.local carry the marker manage-users sets (see the auth.users guard).
insert into auth.users (id, email, aud, role, raw_app_meta_data) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', 'owner-a@example.com', 'authenticated', 'authenticated', '{}'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', 'owner-b@example.com', 'authenticated', 'authenticated', '{}'),
  ('cccccccc-cccc-cccc-cccc-cccccccccc0c', 'p@example.com', 'authenticated', 'authenticated', '{}'),
  ('dddddddd-dddd-dddd-dddd-dddddddddd0d', 'kitchena-desk@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', 'kitchena-e0001@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('ffffffff-ffff-ffff-ffff-ffffffffff0f', 'f@example.com', 'authenticated', 'authenticated', '{}'),
  ('11111111-1111-1111-1111-111111111101', 'kitchena-e0002@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('22222222-2222-2222-2222-222222222202', 'h@example.com', 'authenticated', 'authenticated', '{}'),
  ('33333333-3333-3333-3333-333333333303', 'i@example.com', 'authenticated', 'authenticated', '{}'),
  ('44444444-4444-4444-4444-444444444404', 'j@example.com', 'authenticated', 'authenticated', '{}');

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
-- F: payroll in org B only. H: front desk and a linked employee (E0003) in org A. I: front desk in both organisations.
insert into public.organisation_members (organisation_id, user_id, role) values
  (current_setting('test.org_b')::uuid, 'ffffffff-ffff-ffff-ffff-ffffffffff0f', 'payroll'),
  (current_setting('test.org_a')::uuid, '22222222-2222-2222-2222-222222222202', 'front_desk'),
  (current_setting('test.org_a')::uuid, '33333333-3333-3333-3333-333333333303', 'front_desk'),
  (current_setting('test.org_b')::uuid, '33333333-3333-3333-3333-333333333303', 'front_desk');
-- J: front desk in org A and a linked employee (E0001) in org B.
insert into public.organisation_members (organisation_id, user_id, role)
values (current_setting('test.org_a')::uuid, '44444444-4444-4444-4444-444444444404', 'front_desk');
update public.employees set user_id = '44444444-4444-4444-4444-444444444404'
  where organisation_id = current_setting('test.org_b')::uuid and employee_no = 'E0001';
update public.employees set user_id = '22222222-2222-2222-2222-222222222202'
  where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0003';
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

reset role;
set local role anon;
select throws_ok(
  $$ select public.admin_assert_owner('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid) $$,
  '42501', null, 'admin functions are not for anon');

-- As the service role (the Edge Function)
reset role;
select set_config('request.jwt.claims', '', true);
set local role service_role;
select throws_ok($$ select public.admin_assert_owner(null, current_setting('test.org_a')::uuid) $$,
  '42501', null, 'a null actor has no access');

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

-- Cross-organisation refusals
select throws_ok($$ select public.admin_link_employee_login('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.rajesh')::uuid, '11111111-1111-1111-1111-111111111101') $$,
  '42501', null, 'other owner can''t link');
select throws_ok($$ select public.admin_prepare_reset('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e') $$,
  '42501', null, 'other owner can''t reset');
select throws_ok($$ select public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, 'ffffffff-ffff-ffff-ffff-ffffffffff0f') $$,
  'That person has no login in this organisation');
select throws_ok($$ select public.admin_remove_access('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d') $$, '42501', null, 'other owner can''t remove office login');
select throws_ok($$ select public.admin_remove_access('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e') $$, '42501', null, 'other owner can''t remove employee login');

-- A login can belong to one place only
select throws_ok($$ select public.admin_add_office_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, 'ffffffff-ffff-ffff-ffff-ffffffffff0f', '{front_desk}', '{}') $$,
  'That login is already in use');
select throws_ok($$ select public.admin_link_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', (select id from public.employees where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0004'), 'ffffffff-ffff-ffff-ffff-ffffffffff0f') $$,
  'That login is already in use');
select throws_ok($$ select public.admin_link_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.anitha')::uuid, '11111111-1111-1111-1111-111111111101') $$,
  'This person has left');
select throws_ok($$ select public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, '33333333-3333-3333-3333-333333333303') $$,
  'This login is also used by another organisation, so it can''t be reset from here.');

select throws_ok($$ select public.admin_link_employee_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', (select id from public.employees where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0004'), 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e') $$,
  'That login is already in use');
select throws_ok($$ select public.admin_add_office_login('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', '{front_desk}', '{}') $$,
  'That login is already in use');
select throws_ok($$ select public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, '44444444-4444-4444-4444-444444444404') $$,
  'This login is also used by another organisation, so it can''t be reset from here.');

-- Member and employee at once: reset is an employee reset, but only an owner may do it
select is(public.admin_prepare_reset('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid, '22222222-2222-2222-2222-222222222202'), 'employee', 'owner resets member who is also an employee');
select throws_ok($$ select public.admin_prepare_reset('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.org_a')::uuid, '22222222-2222-2222-2222-222222222202') $$, '42501', null, 'payroll can''t reset a member');

-- Payroll and removal
select lives_ok($$ select public.admin_link_employee_login('cccccccc-cccc-cccc-cccc-cccccccccc0c', (select id from public.employees where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0005'), '11111111-1111-1111-1111-111111111101') $$, 'payroll links E0005');
select throws_ok($$ select public.admin_remove_access('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d') $$, '42501', null, 'payroll can''t remove an office login');
select is(public.admin_remove_access('cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.org_a')::uuid, '11111111-1111-1111-1111-111111111101'), true, 'payroll removes an employee-only login');

-- As E (the linked employee)
reset role;
select set_config('request.jwt.claims', '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e","role":"authenticated"}', true);
set local role authenticated;
select results_eq($$ select must_change_password, employee_login from public.my_login_state() $$,
  $$ values (true, true) $$, 'E must change PIN');
select lives_ok($$ select public.mark_password_changed() $$, 'E changes PIN');
select is((select must_change_password from public.my_login_state()), false, 'flag cleared');
select is((select count(*)::int from public.employees), 1, 'E sees only own employee row');
select is((select count(*)::int from public.payslips), 0, 'E reads no payslips, not even their own');
select is((select count(*)::int from public.organisations), 1, 'E sees own organisation');

select is((select count(*)::int from public.employee_contracts), 0, 'E sees no contracts');
select is((select count(*)::int from public.contract_components), 0, 'E sees no contract components');

-- Once Rajesh has left, E can read nothing
reset role;
update public.employees set is_active = false where id = current_setting('test.rajesh')::uuid;
set local role authenticated;
select is((select count(*)::int from public.employees), 0, 'a person who has left sees no employee row');
select is((select count(*)::int from public.organisations), 0, 'a person who has left sees no organisation');
reset role;
update public.employees set is_active = true where id = current_setting('test.rajesh')::uuid;

-- E clearing their flag leaves D's alone
select is((select count(*)::int from private.pending_password_changes where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddd0d'), 1, 'D''s flag is untouched');

-- Back to the service role: remove E
reset role;
select set_config('request.jwt.claims', '', true);
set local role service_role;
select is(public.admin_remove_access('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', current_setting('test.org_a')::uuid,
  'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'), true, 'E has no access left');
select is((select user_id from public.employees where id = current_setting('test.rajesh')::uuid), null, 'Rajesh unlinked');

-- Staff logins can't start an organisation: an office username (D) or a linked employee (H)
reset role;
select set_config('request.jwt.claims', '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddd0d","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$ select public.create_organisation('Desk''s kitchen', 'KL') $$,
  'Staff logins can''t create an organisation', 'an office username can''t create an organisation');
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222202","role":"authenticated"}', true);
select throws_ok($$ select public.create_organisation('H''s kitchen', 'KL') $$,
  'Staff logins can''t create an organisation', 'a linked employee can''t create an organisation');

-- Changing roles and removing access lock the organisation row first, so two owners can't remove each other at once
reset role;
select set_config('request.jwt.claims', '', true);
select ok(pg_get_functiondef('private.replace_member_roles(uuid, uuid, text[], uuid[], uuid)'::regprocedure)
  ~* 'from public\.organisations[^;]*for update', 'role changes lock the organisation');
select ok(pg_get_functiondef('public.admin_remove_access(uuid, uuid, uuid)'::regprocedure)
  ~* 'from public\.organisations[^;]*for update', 'removing access locks the organisation');

-- auth.users: only manage-users makes @payroll.local logins, and no account can change its email to one.
-- Both checks are deferred to commit (GoTrue adds app_metadata just after the insert, in the same transaction).
-- A test never commits, so from here on they run at the end of each statement. Every account inserted above
-- is either another domain or carries the marker, so this passes.
-- On Supabase raw_app_meta_data has no default: a bare insert leaves it null.
reset role;
set constraints all immediate;

select throws_ok(
  $$ insert into auth.users (id, email, aud, role)
     values ('66666666-6666-6666-6666-666666666606', 'kitchenb-e0001@payroll.local', 'authenticated', 'authenticated') $$,
  '42501', null, 'a plain sign-up can''t take a @payroll.local login');
select throws_ok(
  $$ insert into auth.users (id, email, aud, role)
     values ('77777777-7777-7777-7777-777777777707', 'Kitchenb-Desk@Payroll.Local', 'authenticated', 'authenticated') $$,
  '42501', null, 'upper case doesn''t get round it');
select lives_ok(
  $$ insert into auth.users (id, email, aud, role, raw_app_meta_data)
     values ('88888888-8888-8888-8888-888888888808', 'kitchenb-desk@payroll.local', 'authenticated', 'authenticated',
             '{"provider":"email","created_by":"manage-users"}') $$,
  'manage-users logins are allowed');
select lives_ok(
  $$ insert into auth.users (id, email, aud, role)
     values ('99999999-9999-9999-9999-999999999909', 'someone@example.com', 'authenticated', 'authenticated') $$,
  'other emails sign up as before');

-- What GoTrue does: insert, then merge app_metadata, then commit. Each case runs deferred and is checked at its end.
select lives_ok($$
  set constraints all deferred;
  insert into auth.users (id, email, aud, role)
  values ('55555555-5555-5555-5555-555555555505', 'kitchena-e0009@payroll.local', 'authenticated', 'authenticated');
  update auth.users set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb) || '{"created_by":"manage-users"}'
  where id = '55555555-5555-5555-5555-555555555505';
  set constraints all immediate
$$, 'manage-users adds its marker after the insert: passes at commit');
select throws_ok($$
  set constraints all deferred;
  insert into auth.users (id, email, aud, role, raw_app_meta_data)
  values ('12121212-1212-1212-1212-121212121212', 'kitchena-e0010@payroll.local', 'authenticated', 'authenticated',
          '{"provider":"email","providers":["email"]}');
  set constraints all immediate
$$, '42501', null, 'a login without the marker fails at commit');

-- Email changes: never to @payroll.local; other changes to a @payroll.local account are fine
select throws_ok(
  $$ update auth.users set email = 'kitchena-boss@payroll.local' where id = 'ffffffff-ffff-ffff-ffff-ffffffffff0f' $$,
  '42501', null, 'an account can''t change its email to a @payroll.local one');
select throws_ok(
  $$ update auth.users set email = 'Kitchena-Boss@PAYROLL.LOCAL' where id = 'ffffffff-ffff-ffff-ffff-ffffffffff0f' $$,
  '42501', null, 'not in upper case either');
select lives_ok(
  $$ update auth.users set email = 'f-new@example.com' where id = 'ffffffff-ffff-ffff-ffff-ffffffffff0f' $$,
  'an account can change its email to another domain');
select lives_ok(
  $$ update auth.users set email = email, encrypted_password = 'changed', updated_at = now()
     where id = 'dddddddd-dddd-dddd-dddd-dddddddddd0d' $$,
  'a @payroll.local account''s other columns can change (password, sign-in times)');

select * from finish();
rollback;
