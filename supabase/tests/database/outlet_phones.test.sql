-- Outlet phones: attendance PINs, marking on a shared phone, their logins, and deleting old photos.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f3000000-0000-0000-0000-00000000000' || n)::uuid, 'op-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 9) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f3000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.t(k text) returns text language sql as $$ select current_setting('test.' || k) $$;
create function pg_temp.now_is(t text) returns void language sql as $$ select set_config('test.now', t || '+05:30', true) $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (current_setting('test.now')::timestamptz at time zone 'Asia/Kolkata')::date $$;
create or replace function private.mark_time() returns timestamptz language sql stable set search_path = '' as $$
  select current_setting('test.now')::timestamptz $$;
-- a photo of a person: photo('suresh', 1)
create function pg_temp.photo(e text, n int) returns text language sql as $$
  select format('%s/%s/2027-03/%s.jpg', pg_temp.t('org'), pg_temp.t(e), 'a0000000-0000-0000-0000-00000000000' || n) $$;
create function pg_temp.upload(e text, n int) returns void language sql as $$
  insert into storage.objects (bucket_id, name) values ('attendance-photos', pg_temp.photo(e, n)) $$;
-- Each call from the app is a transaction of its own; here they are all one, so give each its own number.
create sequence pg_temp.tx;
create or replace function private.transaction_id() returns xid8 language sql volatile set search_path = '' as $$
  select coalesce(nullif(current_setting('test.tx', true), ''), pg_catalog.nextval('pg_temp.tx')::text)::xid8 $$;
grant usage on sequence pg_temp.tx to public;
-- What the phone does: checks the PIN, then asks about, agrees or marks for the person it found.
create function pg_temp.person(no text, pin text)
returns table (problem text, employee_id uuid, full_name text, next_kind text, last_in_at timestamptz, agreed boolean, photo_required boolean)
language plpgsql as $$ begin perform public.device_check_pin(no, pin); return query select * from public.device_person(); end $$;
create function pg_temp.agree(no text, pin text) returns text language plpgsql as $$
declare p record; begin
  select * into p from pg_temp.person(no, pin);
  return coalesce(p.problem, public.device_agree(p.employee_id));
end $$;
create function pg_temp.mark(no text, pin text, kind text, lat numeric, lon numeric, acc numeric, path text)
returns table (problem text, marked_at timestamptz, review_status text, review_reason text) language plpgsql as $$
declare p record; begin
  select * into p from pg_temp.person(no, pin);
  if p.problem is not null then problem := p.problem; return next; return; end if;
  return query select * from public.device_mark_attendance(p.employee_id, kind, lat, lon, acc, path);
end $$;
select pg_temp.now_is('2027-03-10 09:00');

-- 1 owner, 2 manager (main), 3 supervisor (main), 4 other owner, 5 employee Suresh (main), 6 outlet phone (main), 7 other phone, 8 spare, 9 spare
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.other_main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.other_suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Phone kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.manoj', (select id::text from public.employees where full_name = 'Manoj Paul'), true);   -- main, no login
select set_config('test.ravi', (select id::text from public.employees where full_name = 'Ravi Shankar'), true);   -- beach
select set_config('test.suresh_no', (select employee_no from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.manoj_no', (select employee_no from public.employees where full_name = 'Manoj Paul'), true);
select set_config('test.ravi_no', (select employee_no from public.employees where full_name = 'Ravi Shankar'), true);
update public.outlets set latitude = 9.931200, longitude = 76.267300, radius_m = 100 where id = pg_temp.v('main');
reset role;
update public.organisations set login_code = 'phonek' where id = pg_temp.v('org');
update public.employees set user_id = pg_temp.u(5) where id = pg_temp.v('suresh');
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), pg_temp.u(2), 'manager'), (pg_temp.v('org'), pg_temp.u(3), 'supervisor'), (pg_temp.v('other'), pg_temp.u(7), 'device');
insert into public.member_outlets (organisation_id, user_id, outlet_id) values
  (pg_temp.v('org'), pg_temp.u(2), pg_temp.v('main')), (pg_temp.v('org'), pg_temp.u(3), pg_temp.v('main')), (pg_temp.v('other'), pg_temp.u(7), pg_temp.v('other_main'));

-- ---------------------------------------------------------------- the phone's login
set local role service_role;
select throws_ok($$ select public.admin_device_username(pg_temp.u(3), pg_temp.v('org'), pg_temp.v('main')) $$, '42501', null, 'only the owner adds an outlet phone');
select throws_ok($$ select public.admin_device_username(pg_temp.u(1), pg_temp.v('org'), pg_temp.v('other_main')) $$, 'P0001', 'Choose one of your outlets', 'not at somebody else''s outlet');
select is(public.admin_device_username(pg_temp.u(1), pg_temp.v('org'), pg_temp.v('main')), 'phonek-device-1', 'the first phone''s username');
reset role;
update auth.users set email = 'phonek-device-1@payroll.local' where id = pg_temp.u(6);
update auth.users set email = 'phonek-device-10@payroll.local' where id = pg_temp.u(9);
set local role service_role;
select is(public.admin_device_username(pg_temp.u(1), pg_temp.v('org'), pg_temp.v('main')), 'phonek-device-11', 'the next one counts on');
select throws_ok($$ select public.admin_add_device_login(pg_temp.u(2), pg_temp.v('org'), pg_temp.u(6), pg_temp.v('main')) $$, '42501', null, 'a manager can''t link one');
select throws_ok($$ select public.admin_add_device_login(pg_temp.u(1), pg_temp.v('org'), pg_temp.u(5), pg_temp.v('main')) $$, 'P0001', 'That login is already in use', 'nor turn a person''s login into one');
select lives_ok($$ select public.admin_add_device_login(pg_temp.u(1), pg_temp.v('org'), pg_temp.u(6), pg_temp.v('main')) $$, 'the owner adds a phone');
select is(public.admin_prepare_reset(pg_temp.u(1), pg_temp.v('org'), pg_temp.u(6)), 'device', 'its password can be reset');
select throws_ok($$ select public.admin_prepare_reset(pg_temp.u(3), pg_temp.v('org'), pg_temp.u(6)) $$, '42501', null, 'not by a supervisor');
reset role;
select is((select count(*)::int from private.pending_password_changes where user_id = pg_temp.u(6)), 0, 'and the phone is never asked for a new one');
select pg_temp.sign_in(1);
set local role authenticated;
select throws_ok($$ select public.set_member_roles(pg_temp.v('org'), pg_temp.u(6), '{owner}', '{}') $$, 'P0001', 'An outlet phone can''t have another role. Remove it and add a login.', 'a phone never gets another role');
select throws_ok($$ select public.set_member_roles(pg_temp.v('org'), pg_temp.u(2), '{device}', array[pg_temp.v('main')]) $$, 'P0001', 'Unknown role: device', 'and a person never becomes a phone');

-- ---------------------------------------------------------------- giving PINs
select ok(public.set_attendance_pin(pg_temp.v('suresh')) ~ '^[0-9]{4}$', 'the owner gives a PIN of 4 digits');
select pg_temp.sign_in(3);
select set_config('test.manoj_pin', public.set_attendance_pin(pg_temp.v('manoj')), true);
select ok(pg_temp.t('manoj_pin') ~ '^[0-9]{4}$', 'so does the supervisor of the outlet');
select throws_ok($$ select public.set_attendance_pin(pg_temp.v('ravi')) $$, '42501', null, 'not for another outlet');
select pg_temp.sign_in(2);
select throws_ok($$ select public.set_attendance_pin(pg_temp.v('manoj')) $$, '42501', null, 'a manager doesn''t');
select pg_temp.sign_in(4);
select throws_ok($$ select public.set_attendance_pin(pg_temp.v('manoj')) $$, '42501', null, 'nor another organisation');
select pg_temp.sign_in(5);
select throws_ok($$ select public.set_attendance_pin(pg_temp.v('suresh')) $$, '42501', null, 'an employee can''t get one this way');
select throws_ok($$ select public.set_my_attendance_pin('12a4') $$, 'P0001', 'The PIN is 4 digits', 'digits only');
select throws_ok($$ select public.set_my_attendance_pin('12345') $$, 'P0001', 'The PIN is 4 digits', 'four of them');
select throws_ok($$ select public.set_my_attendance_pin(null) $$, 'P0001', 'The PIN is 4 digits', 'not nothing');
select throws_ok($$ select public.set_my_attendance_pin('7777') $$, 'P0001', 'That PIN is too easy to guess', 'not all the same');
select throws_ok($$ select public.set_my_attendance_pin('1234') $$, 'P0001', 'That PIN is too easy to guess', 'not 1234');
select lives_ok($$ select public.set_my_attendance_pin('2580') $$, 'an employee chooses their own');
select results_eq($$ select employee_id from public.attendance_pin_status(pg_temp.v('org')) $$, $$ select pg_temp.v('suresh') $$, 'and sees only that they have one');
select throws_ok($$ select * from private.attendance_pins $$, '42501', null, 'nobody reads the PINs');
select pg_temp.sign_in(4);
select throws_ok($$ select public.set_my_attendance_pin('2580') $$, '42501', null, 'only employees have one');
select is((select count(*)::int from public.attendance_pin_status(pg_temp.v('org'))), 0, 'another organisation sees nothing');
select pg_temp.sign_in(3);
select is((select count(*)::int from public.attendance_pin_status(pg_temp.v('org'))), 2, 'the supervisor sees who has one');
reset role;
select is((select count(*)::int from private.attendance_pins where pin_hash like '%2580%' or pin_hash = pg_temp.t('manoj_pin')), 0, 'PINs are stored hashed');

-- ---------------------------------------------------------------- the PIN on the phone
select pg_temp.sign_in(6);
set local role authenticated;
select is((select count(*)::int from public.employees), 0, 'the phone reads no employees');
select is((select count(*)::int from public.attendance_marks) + (select count(*)::int from public.attendance_days) + (select count(*)::int from public.payslips), 0, 'nor marks, days or payslips');
select is((select count(*)::int from public.organisation_members), 1, 'and only its own role');
select is((select count(*)::int from public.outlet_staff(pg_temp.v('org'))), 0, 'no staff list');
select is((select count(*)::int from public.attendance_staff(pg_temp.v('org'), '2027-03-01', '2027-03-31')), 0, 'no attendance list');
select is((select count(*)::int from public.attendance_pin_status(pg_temp.v('org'))), 0, 'no list of PINs');
select is((select problem from pg_temp.person('E9999', '2580')), 'The employee number or PIN is wrong', 'an unknown number');
select is((select problem from pg_temp.person(pg_temp.t('suresh_no'), '0001')), 'The employee number or PIN is wrong', 'and a wrong PIN say the same');
select is((select employee_id from pg_temp.person(pg_temp.t('suresh_no'), '0001')), null, 'and nothing about the person');
select is((select problem from pg_temp.person(pg_temp.t('ravi_no'), '2580')), 'No attendance PIN yet. Ask your supervisor for one.', 'no PIN given yet');
select results_eq($$ select problem, employee_id, full_name, next_kind, last_in_at, agreed, photo_required from pg_temp.person(' ' || lower(pg_temp.t('suresh_no')) || ' ', '2580') $$,
  $$ select null::text, pg_temp.v('suresh'), 'Suresh Babu', 'in', null::timestamptz, false, true $$, 'the right PIN shows who it is and what is next');
select is((select full_name from pg_temp.person(ltrim(pg_temp.t('suresh_no'), 'E0'), '2580')), 'Suresh Babu', 'the digits alone find them');
select is((select problem from pg_temp.person('0', '2580')), 'The employee number or PIN is wrong', 'zero finds nobody');
select is((select problem from pg_temp.person(null, null)), 'The employee number or PIN is wrong', 'nor does nothing');
reset role;
update public.employees set employee_no = 'M' || ltrim(pg_temp.t('suresh_no'), 'E0') where id = pg_temp.v('ravi');
set local role authenticated;
select is((select problem from pg_temp.person(ltrim(pg_temp.t('suresh_no'), 'E0'), '2580')), 'The employee number or PIN is wrong', 'unless two people share them');
select is((select full_name from pg_temp.person(pg_temp.t('suresh_no'), '2580')), 'Suresh Babu', 'then the whole number is needed');
reset role;
update public.employees set employee_no = pg_temp.t('ravi_no') where id = pg_temp.v('ravi');
set local role authenticated;
select pg_temp.person(pg_temp.t('suresh_no'), '0001') from generate_series(1, 4);
select is((select problem from pg_temp.person(pg_temp.t('suresh_no'), '2580')), null, 'the right PIN clears the wrong tries before the fifth');
select pg_temp.person(pg_temp.t('suresh_no'), '0001') from generate_series(1, 5);
select is((select problem from pg_temp.person(pg_temp.t('suresh_no'), '2580')), 'Too many wrong tries. Try again at 9:15 am, or ask your supervisor for a new PIN.', 'five wrong tries lock the PIN, also for the right one');
select is((select problem from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, null)), 'Too many wrong tries. Try again at 9:15 am, or ask your supervisor for a new PIN.', 'marking is locked too');
select pg_temp.now_is('2027-03-10 09:16');
select is((select problem from pg_temp.person(pg_temp.t('suresh_no'), '2580')), null, 'after 15 minutes it works again');
select pg_temp.person(pg_temp.t('manoj_no'), 'xxxx') from generate_series(1, 5);
select isnt((select problem from pg_temp.person(pg_temp.t('manoj_no'), pg_temp.t('manoj_pin'))), null, 'manoj is locked');
select pg_temp.sign_in(3);
select isnt((select locked_until from public.attendance_pin_status(pg_temp.v('org')) where employee_id = pg_temp.v('manoj')), null, 'the supervisor sees it');
select set_config('test.manoj_pin', public.set_attendance_pin(pg_temp.v('manoj')), true);
select pg_temp.sign_in(6);
select is((select problem from pg_temp.person(pg_temp.t('manoj_no'), pg_temp.t('manoj_pin'))), null, 'and a new PIN unlocks it');
-- The answer comes only in a later transaction. In the same one, a caller could look, then undo the count of wrong tries.
select set_config('test.tx', '77', true);
select is(public.device_check_pin(pg_temp.t('suresh_no'), '0001')::text, '', 'checking a PIN says nothing about it');
select throws_ok($$ select * from public.device_person() $$, 'P0001', 'Check the PIN first', 'a wrong PIN and');
select public.device_check_pin(pg_temp.t('suresh_no'), '2580');
select throws_ok($$ select * from public.device_person() $$, 'P0001', 'Check the PIN first', 'the right one look the same in the same transaction');
select throws_ok($$ select public.device_agree(pg_temp.v('suresh')) $$, 'P0001', 'Check the PIN first', 'also when agreeing');
select throws_ok($$ select * from public.device_mark_attendance(pg_temp.v('suresh'), 'in', 9.9312, 76.2673, 10, null) $$, 'P0001', 'Check the PIN first', 'and marking');
select set_config('test.tx', '', true);
select is((select full_name from public.device_person()), 'Suresh Babu', 'and the next transaction has the answer');
select isnt(public.device_agree(pg_temp.v('manoj')), null, 'only for the person whose PIN it was');
select isnt((select problem from public.device_mark_attendance(pg_temp.v('manoj'), 'in', 9.9312, 76.2673, 10, null)), null, 'nobody else can be marked');
select pg_temp.now_is('2027-03-10 09:22');
select is((select problem from public.device_person()), 'Type your number and PIN again', 'and for 5 minutes');
select pg_temp.now_is('2027-03-10 09:16');
select throws_ok($$ select * from private.device_checks $$, '42501', null, 'the phone can''t read the checks');
select pg_temp.sign_in(7);
select is((select problem from pg_temp.person(pg_temp.t('suresh_no'), '2580')), 'No attendance PIN yet. Ask your supervisor for one.', 'a phone knows only its own organisation');
select pg_temp.sign_in(3);
select throws_ok($$ select * from pg_temp.person(pg_temp.t('suresh_no'), '2580') $$, '42501', null, 'only an outlet phone asks');
select throws_ok($$ select pg_temp.agree(pg_temp.t('suresh_no'), '2580') $$, '42501', null, 'or agrees');
select throws_ok($$ select * from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, null) $$, '42501', null, 'or marks');

-- ---------------------------------------------------------------- marking on the phone
select pg_temp.sign_in(6);
select throws_ok($$ select * from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, null) $$, 'P0001', 'Read and accept the notice about location and photo first', 'the notice comes first');
select throws_ok($$ select pg_temp.upload('suresh', 1) $$, '42501', null, 'before any photo');
select is(pg_temp.agree(pg_temp.t('suresh_no'), '0001'), 'The employee number or PIN is wrong', 'agreeing needs the PIN');
select is(pg_temp.agree(pg_temp.t('suresh_no'), '2580'), null, 'agreed');
select is((select agreed from pg_temp.person(pg_temp.t('suresh_no'), '2580')), true, 'and remembered');
select throws_ok($$ select * from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, null) $$, 'P0001', 'A photo is needed to mark attendance', 'a photo is needed');
select lives_ok($$ select pg_temp.upload('suresh', n) from generate_series(1, 4) n $$, 'the phone uploads it');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('attendance-photos', replace(pg_temp.photo('suresh', 5), pg_temp.t('org'), pg_temp.t('other'))) $$, '42501', null, 'not to another organisation');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('attendance-photos', replace(replace(pg_temp.photo('suresh', 5), pg_temp.t('org'), pg_temp.t('other')), pg_temp.t('suresh'), pg_temp.t('other_suresh'))) $$, '42501', null, 'or its people');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('employee-files', pg_temp.photo('suresh', 5)) $$, '42501', null, 'or as an ID card');
select is((select count(*)::int from storage.objects), 0, 'and can''t look at photos');
select is((select problem from pg_temp.mark(pg_temp.t('suresh_no'), '0001', 'in', 9.9312, 76.2673, 10, pg_temp.photo('suresh', 1))), 'The employee number or PIN is wrong', 'a wrong PIN marks nothing');
select results_eq($$ select problem, marked_at, review_status, review_reason from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, pg_temp.photo('suresh', 1)) $$,
  $$ select null::text, '2027-03-10 09:16+05:30'::timestamptz, 'ok', null::text $$, 'marked in');
select is((select problem from public.device_person()), 'Type your number and PIN again', 'the next mark needs the PIN again');
select results_eq($$ select next_kind, last_in_at from pg_temp.person(pg_temp.t('suresh_no'), '2580') $$, $$ select 'out', '2027-03-10 09:16+05:30'::timestamptz $$, 'out is next');
select throws_ok($$ select * from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'in', 9.9312, 76.2673, 10, pg_temp.photo('suresh', 2)) $$, 'P0001', 'Already marked in at 9:16 am', 'not in twice');
select pg_temp.now_is('2027-03-10 18:00');
select throws_ok($$ select * from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'out', 9.9312, 76.2673, 10, pg_temp.photo('suresh', 1)) $$, 'P0001', 'Take a new photo and try again', 'a photo is used once');
select is((select review_reason from pg_temp.mark(pg_temp.t('suresh_no'), '2580', 'out', 9.99, 76.2673, 10, pg_temp.photo('suresh', 2))), 'outside_area', 'a phone taken home waits for a review');
reset role;
insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, review_status)
  values (pg_temp.v('org'), pg_temp.v('suresh'), pg_temp.v('main'), '2027-03-11', 'in', '2027-03-11 09:00+05:30', 'web', 'ok');
set local role authenticated;
select pg_temp.now_is('2027-03-11 22:00');
select is((select next_kind from pg_temp.person(pg_temp.t('suresh_no'), '2580')), 'out', 'out after 13 hours');
select pg_temp.now_is('2027-03-12 09:00');
select is((select next_kind from pg_temp.person(pg_temp.t('suresh_no'), '2580')), 'in', 'an old "in" was forgotten');
reset role;
select results_eq($$ select source, outlet_id, recorded_by, distance_m from public.attendance_marks where employee_id = pg_temp.v('suresh') and kind = 'in' and work_date = '2027-03-10' $$,
  $$ select 'device', pg_temp.v('main'), pg_temp.u(6), 0.0 $$, 'the mark says which phone');
select is((select first_in from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-03-10'), '2027-03-10 09:16+05:30'::timestamptz, 'and the day has it');

-- somebody from another outlet
select pg_temp.sign_in(1);
set local role authenticated;
update public.organisation_settings set photo_required = false where organisation_id = pg_temp.v('org');
select set_config('test.ravi_pin', public.set_attendance_pin(pg_temp.v('ravi')), true);
select pg_temp.sign_in(6);
select is((select photo_required from pg_temp.person(pg_temp.t('ravi_no'), pg_temp.t('ravi_pin'))), false, 'no photo asked when they are off');
select pg_temp.agree(pg_temp.t('ravi_no'), pg_temp.t('ravi_pin'));
select results_eq($$ select review_status, review_reason from pg_temp.mark(pg_temp.t('ravi_no'), pg_temp.t('ravi_pin'), 'in', 9.9312, 76.2673, 10, null) $$,
  $$ values ('needs_review', 'other_outlet') $$, 'someone from another outlet waits for a review');
select pg_temp.sign_in(3);
select is((select count(*)::int from public.attendance_marks where employee_id = pg_temp.v('ravi') and outlet_id = pg_temp.v('main')), 1, 'the supervisor of the phone''s outlet sees it');
select lives_ok($$ select public.review_mark((select id from public.attendance_marks where employee_id = pg_temp.v('ravi')), true, null) $$, 'and decides');

-- helping out there, and people who left
select pg_temp.sign_in(1);
select public.reassign_employee(pg_temp.v('ravi'), pg_temp.v('main'), '2027-03-15', '2027-03-16', 'Busy week');
select pg_temp.now_is('2027-03-15 09:00');
select pg_temp.sign_in(6);
select is((select review_status from pg_temp.mark(pg_temp.t('ravi_no'), pg_temp.t('ravi_pin'), 'in', 9.9312, 76.2673, 10, null)), 'ok', 'someone helping out doesn''t wait');
reset role;
update public.employees set is_active = false, date_of_leaving = '2027-03-14' where id = pg_temp.v('manoj');
set local role authenticated;
select is((select problem from pg_temp.person(pg_temp.t('manoj_no'), pg_temp.t('manoj_pin'))), 'The employee number or PIN is wrong', 'someone who left is gone');
select pg_temp.sign_in(1);
select throws_ok($$ select public.set_attendance_pin(pg_temp.v('manoj')) $$, 'P0001', 'Manoj Paul has left', 'and gets no PIN');

-- the employee's own marking still works, with the shared code
select pg_temp.sign_in(5);
select public.give_attendance_consent();
select is((select review_status from public.mark_attendance('in', 9.9312, 76.2673, 10, null)), 'ok', 'an employee still marks on their own phone');

-- ---------------------------------------------------------------- old photos
select pg_temp.sign_in(1);
select lives_ok($$ update public.organisation_settings set photo_retention_days = 60 where organisation_id = pg_temp.v('org') $$, 'the owner chooses how long photos stay');
select throws_ok($$ update public.organisation_settings set photo_retention_days = 59 where organisation_id = pg_temp.v('org') $$, '23514', null, 'never less than 60 days');
reset role;
select is((select private.request_photo_cleanup()), null, 'nothing runs before the address is set');
select is((select count(*)::int from private.job_tokens), 0, 'and no token is left around');
insert into storage.objects (bucket_id, name) values ('attendance-photos', format('%s/%s/2027-01/a0000000-0000-0000-0000-000000000007.jpg', pg_temp.t('other'), pg_temp.t('other_suresh')));
update storage.objects set created_at = now() - interval '61 days' where name in (pg_temp.photo('suresh', 1), pg_temp.photo('suresh', 3)) or name like pg_temp.t('other') || '/%';
update storage.objects set created_at = now() - interval '59 days' where name = pg_temp.photo('suresh', 2);
insert into storage.objects (bucket_id, name, created_at) values ('employee-files', pg_temp.t('org') || '/x/photo-1.jpg', now() - interval '900 days');
insert into private.job_tokens (token, job) values ('b0000000-0000-0000-0000-000000000001', 'photos'), ('b0000000-0000-0000-0000-000000000003', 'other');
insert into private.job_tokens (token, job, created_at) values ('b0000000-0000-0000-0000-000000000002', 'photos', now() - interval '11 minutes');
set local role service_role;
select throws_ok($$ select * from public.admin_old_photos('b0000000-0000-0000-0000-000000000009', 10) $$, '42501', null, 'a made-up token is refused');
select throws_ok($$ select * from public.admin_old_photos(null, 10) $$, '42501', null, 'no token too');
select throws_ok($$ select * from public.admin_old_photos('b0000000-0000-0000-0000-000000000002', 10) $$, '42501', null, 'and an old one');
select throws_ok($$ select * from public.admin_old_photos('b0000000-0000-0000-0000-000000000003', 10) $$, '42501', null, 'and one for another job');
select set_eq($$ select * from public.admin_old_photos('b0000000-0000-0000-0000-000000000001', 10) $$, $$ values (pg_temp.photo('suresh', 1)), (pg_temp.photo('suresh', 3)) $$, 'photos past their days, by organisation, used or not');
select is((select count(*)::int from public.admin_old_photos('b0000000-0000-0000-0000-000000000001', 1)), 1, 'in batches');
select is((select count(*)::int from public.admin_old_photos('b0000000-0000-0000-0000-000000000001', 10, 1)), 1, 'past the ones that couldn''t be deleted');
select lives_ok($$ select public.admin_photos_deleted('b0000000-0000-0000-0000-000000000001', array[pg_temp.photo('suresh', 1)]) $$, 'deleted');
select throws_ok($$ select public.admin_photos_deleted('b0000000-0000-0000-0000-000000000002', array[pg_temp.photo('suresh', 2)]) $$, '42501', null, 'also only with a token');
reset role;
select results_eq($$ select kind, photo_path is null from public.attendance_marks where employee_id = pg_temp.v('suresh') and work_date = '2027-03-10' order by marked_at $$, $$ values ('in', true), ('out', false) $$, 'the mark stays, without its photo');
-- a photo deleted while its mark was missed: the next night clears it
update public.attendance_marks set marked_at = now() - interval '61 days', photo_path = pg_temp.photo('suresh', 8) where employee_id = pg_temp.v('suresh') and work_date = '2027-03-11';
insert into private.app_settings (key, value) values ('functions_url', 'http://localhost:1/functions/v1');
select isnt((select private.request_photo_cleanup()), null, 'with an address the job asks for a clean-up');
select is((select count(*)::int from public.attendance_marks where photo_path = pg_temp.photo('suresh', 8)), 0, 'marks forget photos that are gone');
select is((select count(*)::int from public.attendance_marks where photo_path = pg_temp.photo('suresh', 2)), 1, 'and keep the others');
select is((select count(*)::int from private.job_tokens where created_at < now() - interval '10 minutes'), 0, 'and old tokens go');
select is((select count(*)::int from cron.job where jobname = 'payroll-delete-old-photos' and active), 1, 'every night');
set local role authenticated;
select throws_ok($$ select * from public.admin_old_photos('b0000000-0000-0000-0000-000000000001', 10) $$, '42501', null, 'people can''t call it');
select throws_ok($$ select * from private.app_settings $$, '42501', null, 'or read the settings');
set local role anon;
select throws_ok($$ select public.device_check_pin('E1', '1111') $$, '42501', null, 'without a login nothing works');

select * from finish();
rollback;
