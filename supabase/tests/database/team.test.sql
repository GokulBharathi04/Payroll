-- Team roles: roles per organisation, outlet scope, the login code and who sees whom.
begin;
select plan(20);

insert into auth.users (id, email, aud, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', 'owner-a@example.com', 'authenticated', 'authenticated'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b', 'owner-b@example.com', 'authenticated', 'authenticated'),
  ('cccccccc-cccc-cccc-cccc-cccccccccc0c', 'c@payroll.local', 'authenticated', 'authenticated'),
  ('dddddddd-dddd-dddd-dddd-dddddddddd0d', 'd@example.com', 'authenticated', 'authenticated');

-- Organisation A
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a","role":"authenticated"}', true);
set local role authenticated;
select set_config('test.org_a', public.create_organisation('Kitchen A', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_a')::uuid);
select set_config('test.main_a', (select id::text from public.outlets where name = 'Main restaurant'), true);

-- Organisation B
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b","role":"authenticated"}', true);
select set_config('test.org_b', public.create_organisation('Kitchen B', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org_b')::uuid);
select set_config('test.main_b', (select id::text from public.outlets where name = 'Main restaurant'), true);

reset role;
insert into public.organisation_members (organisation_id, user_id, role)
values (current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', 'supervisor');

select throws_ok(
  $$ insert into public.organisation_members values (current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d', 'manager') $$,
  '23514', null, 'manager is no longer a role');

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
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{manager}', '{}') $$,
  'Unknown role: manager');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa0a', '{payroll}', '{}') $$,
  'An organisation needs at least one owner');
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'dddddddd-dddd-dddd-dddd-dddddddddd0d', '{payroll}', '{}') $$,
  'That person has no login in this organisation');
select is((select count(*)::int from public.organisation_members where organisation_id = current_setting('test.org_a')::uuid),
  3, 'owner sees every member row');
select is((select count(*)::int from public.team_logins(current_setting('test.org_a')::uuid)), 2, 'team list has owner and C');
select lives_ok(
  $$ update public.organisations set login_code = 'kitchena' where id = current_setting('test.org_a')::uuid $$,
  'owner sets login code');

-- As owner B
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbb0b","role":"authenticated"}', true);
select throws_ok(
  $$ select public.set_member_roles(current_setting('test.org_a')::uuid, 'cccccccc-cccc-cccc-cccc-cccccccccc0c', '{payroll}', '{}') $$,
  '42501', null, 'other owner can''t manage');
select is((select count(*)::int from public.organisation_members), 1, 'owner B sees only own membership');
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
select throws_ok(
  $$ select * from public.team_logins(current_setting('test.org_a')::uuid) $$,
  '42501', null, 'only owners list the team');

select * from finish();
rollback;
