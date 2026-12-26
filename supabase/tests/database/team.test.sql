-- Team roles: roles per organisation, outlet scope, the login code and who sees whom.
begin;
select plan(44);

-- Logins ending @payroll.local carry the marker manage-users sets (see the auth.users guard).
insert into auth.users (id, email, aud, role, raw_app_meta_data) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', 'owner-a@example.com', 'authenticated', 'authenticated', '{}'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', 'owner-b@example.com', 'authenticated', 'authenticated', '{}'),
  ('cccccccc-cccc-cccc-cccc-cccccccccc0c', 'c@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('dddddddd-dddd-dddd-dddd-dddddddddd0d', 'd@example.com', 'authenticated', 'authenticated', '{}'),
  -- E: Rajesh Kumar's (E0001) portal login. F: an office username login. G: supervisor of the beach outlet.
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', 'kitchena-e0001@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('ffffffff-ffff-ffff-ffff-ffffffffff0f', 'kitchena-desk@payroll.local', 'authenticated', 'authenticated', '{"created_by":"manage-users"}'),
  ('99999999-9999-9999-9999-999999999909', 'g@example.com', 'authenticated', 'authenticated', '{}');

-- Organisation A
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;
select set_config('test.org_a', public.create_organisation('Kitchen A', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_a')::uuid);
select set_config('test.main_a', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach_a', (select id::text from public.outlets where name = 'Beach road outlet'), true);

-- Organisation B
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b","role":"authenticated"}', true);
select set_config('test.org_b', public.create_organisation('Kitchen B', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_b')::uuid);
select set_config('test.main_b', (select id::text from public.outlets where name = 'Main restaurant'), true);

reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', 'supervisor'),
  (current_setting('test.org_a')::uuid, '99999999-9999-9999-9999-999999999909', 'supervisor');
insert into public.member_outlets (organisation_id, user_id, outlet_id)
values (current_setting('test.org_a')::uuid, '99999999-9999-9999-9999-999999999909', current_setting('test.beach_a')::uuid);

select throws_ok(
  $$ insert into public.organisation_members values (current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d', 'cook') $$,
  '23514', null, 'only known roles are stored');

-- As owner A
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;

select lives_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c',
       '{front_desk,supervisor}', array[current_setting('test.main_a')::uuid]) $$,
  'owner gives two roles');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{supervisor}', '{}') $$,
  'A supervisor needs at least one outlet');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c',
       '{supervisor}', array[current_setting('test.main_b')::uuid]) $$,
  'That outlet isn''t in this organisation');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{cook}', '{}') $$,
  'Unknown role: cook');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', '{payroll}', '{}') $$,
  'An organisation needs at least one owner');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d', '{payroll}', '{}') $$,
  'That person has no login in this organisation');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{}', '{}') $$,
  'Choose at least one role');
select is((select count(*)::int from public.organisation_members where organisation_id = current_setting('test.org_a')::uuid),
  4, 'owner sees every member row');
select is((select count(*)::int from public.member_outlets where organisation_id = current_setting('test.org_a')::uuid),
  2, 'owner sees every outlet scope row');
select is((select count(*)::int from public.team_logins(current_setting('test.org_a')::uuid)), 3, 'team list has owner, C and G');

-- Memberships and outlet scope change only through the functions
select throws_ok(
  $$ insert into public.organisation_members (organisation_id, user_id, role)
     values (current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d', 'payroll') $$,
  '42501', null, 'signed-in users can''t add member rows');
select throws_ok(
  $$ update public.organisation_members set role = 'owner' where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccc0c' $$,
  '42501', null, 'signed-in users can''t change member rows');
select throws_ok(
  $$ delete from public.organisation_members where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccc0c' $$,
  '42501', null, 'signed-in users can''t delete member rows');
select throws_ok(
  $$ insert into public.member_outlets (organisation_id, user_id, outlet_id)
     values (current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', current_setting('test.beach_a')::uuid) $$,
  '42501', null, 'signed-in users can''t add outlet scope rows');
select throws_ok(
  $$ update public.member_outlets set outlet_id = current_setting('test.beach_a')::uuid where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccc0c' $$,
  '42501', null, 'signed-in users can''t change outlet scope rows');
select throws_ok(
  $$ delete from public.member_outlets where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccc0c' $$,
  '42501', null, 'signed-in users can''t delete outlet scope rows');

select lives_ok(
  $$ update public.organisations set login_code = 'kitchenx' where id = current_setting('test.org_a')::uuid $$,
  'owner sets login code');
select lives_ok(
  $$ update public.organisations set login_code = 'kitchena' where id = current_setting('test.org_a')::uuid $$,
  'login code can change while no staff logins use it');

-- As owner B
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b","role":"authenticated"}', true);
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{payroll}', '{}') $$,
  '42501', null, 'other owner can''t manage');
select is((select count(*)::int from public.organisation_members), 1, 'owner B sees only own membership');
select is((select count(*)::int from public.member_outlets), 0, 'owner B sees no outlet scope rows of org A');
select throws_ok(
  $$ update public.organisations set login_code = 'kitchena' where id = current_setting('test.org_b')::uuid $$,
  '23505', null, 'login code is unique');
select throws_ok(
  $$ update public.organisations set login_code = 'Bad Code' where id = current_setting('test.org_b')::uuid $$,
  '23514', null, 'login code format');

-- As C (front desk and supervisor in org A)
select set_config('request.jwt.claims', '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccc0c","role":"authenticated"}', true);
select is((select count(*)::int from public.organisations), 1, 'C sees org A');
select is((select count(*)::int from public.outlets), 2, 'C sees org A outlets');
select is((select count(*)::int from public.employees), 0, 'C sees no employees');
select is((select count(*)::int from public.payslips), 0, 'C sees no payslips');
select is((select count(*)::int from public.organisation_members), 2, 'C sees only own rows');
select results_eq(
  $$ select user_id, outlet_id from public.member_outlets $$,
  $$ values ('cccccccc-cccc-cccc-cccc-cccccccccc0c'::uuid, current_setting('test.main_a')::uuid) $$,
  'C sees only own outlet scope');
select throws_ok(
  $$ select * from public.team_logins(current_setting('test.org_a')::uuid) $$,
  '42501', null, 'only owners list the team');

-- The login code is frozen while staff logins use it: an office username (F) ...
reset role;
insert into public.organisation_members (organisation_id, user_id, role)
values (current_setting('test.org_a')::uuid, 'ffffffff-ffff-ffff-ffff-ffffffffff0f', 'front_desk');
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$ update public.organisations set login_code = 'kitchenz' where id = current_setting('test.org_a')::uuid $$,
  'The login code can''t change while staff logins use it', 'code frozen while an office username uses it');

-- ... or an employee login (E, linked to Rajesh Kumar, E0001)
reset role;
delete from public.organisation_members where user_id = 'ffffffff-ffff-ffff-ffff-ffffffffff0f';
update public.employees set user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'
  where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0001';
set local role authenticated;
select throws_ok(
  $$ update public.organisations set login_code = 'kitchenz' where id = current_setting('test.org_a')::uuid $$,
  'The login code can''t change while staff logins use it', 'code frozen while an employee login uses it');
select throws_ok(
  $$ update public.organisations set login_code = null where id = current_setting('test.org_a')::uuid $$,
  'The login code can''t change while staff logins use it', 'code can''t be cleared either');

-- What the owner's team list shows
select results_eq(
  $$ select login, roles, outlet_ids, employee_no, employee_name, is_active
     from public.team_logins(current_setting('test.org_a')::uuid) $$,
  $$ values ('c', '{front_desk,supervisor}'::text[], array[current_setting('test.main_a')::uuid], null::text, null::text, null::boolean),
            ('g@example.com', '{supervisor}'::text[], array[current_setting('test.beach_a')::uuid], null, null, null),
            ('kitchena-e0001', '{}'::text[], '{}'::uuid[], 'E0001', 'Rajesh Kumar', true),
            ('owner-a@example.com', '{owner}'::text[], '{}'::uuid[], null, null, null) $$,
  'team list: login without @payroll.local, roles, outlets and the linked employee');

-- Staff logins can hold only supervisor and front desk, and can lose every role
select lives_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e',
       '{supervisor}', array[current_setting('test.main_a')::uuid]) $$,
  'a staff login can be a supervisor');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', '{owner}', '{}') $$,
  'Staff logins can only be managers, supervisors or front desk');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', '{payroll,front_desk}', '{}') $$,
  'Staff logins can only be managers, supervisors or front desk');
select lives_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', '{}', '{}') $$,
  'every role can be taken off a staff login');
select is((select count(*)::int from public.organisation_members where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'),
  0, 'staff login has no member rows left');
select is((select count(*)::int from public.member_outlets where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'),
  0, 'staff login has no outlet scope left');
select is((select user_id from public.employees
           where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0001'),
  'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e'::uuid, 'the employee link is kept');

-- Someone who has left still shows in the team list, marked as left, and is still a staff login
reset role;
update public.employees set is_active = false
  where organisation_id = current_setting('test.org_a')::uuid and employee_no = 'E0001';
set local role authenticated;
select results_eq(
  $$ select employee_no, is_active from public.team_logins(current_setting('test.org_a')::uuid)
     where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e' $$,
  $$ values ('E0001', false) $$,
  'a login of someone who has left still shows their employee record');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeee0e', '{owner}', '{}') $$,
  'Staff logins can only be managers, supervisors or front desk', 'someone who has left can''t become an owner either');

select * from finish();
rollback;
