-- Attendance: shifts, marks, days, corrections, overtime, leave, and what reaches payroll.
-- "Today" is Wed 10 Mar 2027 unless a test moves it. February 2027 is four whole weeks from Mon 1 Feb.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f2000000-0000-0000-0000-00000000000' || n)::uuid, 'at-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 7) n;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"f2000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.now_is(t text) returns void language sql as $$ select set_config('test.now', t || '+05:30', true) $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (current_setting('test.now')::timestamptz at time zone 'Asia/Kolkata')::date $$;
create or replace function private.mark_time() returns timestamptz language sql stable set search_path = '' as $$
  select current_setting('test.now')::timestamptz $$;
create function pg_temp.day(e text, d date) returns text language sql as $$
  select status || case when on_off_day then '+off' else '' end || case when no_out then '+no_out' else '' end
  from public.attendance_days where employee_id = pg_temp.v(e) and work_date = d $$;
create function pg_temp.mark(e text, k text, t text) returns void language sql as $$
  select public.supervisor_mark_attendance(pg_temp.v(e), k, (t || '+05:30')::timestamptz, 'Phone broken') $$;
create function pg_temp.worked(e text, d date, a text default '09:00', b text default '18:00') returns void language sql as $$
  select pg_temp.mark(e, 'in', d || ' ' || a); select pg_temp.mark(e, 'out', d || ' ' || b) $$;
select pg_temp.now_is('2027-03-10 12:00');

-- 1 owner, 2 manager (beach), 3 supervisor (main) who is also Arun, 4 other owner, 5 front desk, 6 employee Suresh, 7 supervisor (beach)
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.other_emp', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.other_main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.other_shift', public.save_shift(null, pg_temp.v('other'), null, 'Day', '09:00', '18:00', 60, 10, 240, true)::text, true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Clock kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.arun', (select id::text from public.employees where full_name = 'Arun Das'), true);
select set_config('test.manoj', (select id::text from public.employees where full_name = 'Manoj Paul'), true);     -- main, daily pay
select set_config('test.ravi', (select id::text from public.employees where full_name = 'Ravi Shankar'), true);    -- beach, daily pay
select set_config('test.deepa', (select id::text from public.employees where full_name = 'Deepa Nair'), true);
select set_config('test.feb', public.create_payroll_run(pg_temp.v('org'), null, '2027-02-01')::text, true);
reset role;
select is((select string_agg(o.name, ',') from public.employees e join public.outlets o on o.id = e.outlet_id
           where e.id in (pg_temp.v('suresh'), pg_temp.v('manoj'))), 'Main restaurant,Main restaurant', 'the sample people are where these tests expect');
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000002', 'manager'), (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000003', 'supervisor'),
  (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000005', 'front_desk'), (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000007', 'supervisor');
insert into public.member_outlets (organisation_id, user_id, outlet_id) values
  (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000002', pg_temp.v('beach')), (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000003', pg_temp.v('main')),
  (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000007', pg_temp.v('beach'));
update public.employees set user_id = 'f2000000-0000-0000-0000-000000000003', outlet_id = pg_temp.v('main') where id = pg_temp.v('arun');
update public.employee_assignments set outlet_id = pg_temp.v('main') where employee_id = pg_temp.v('arun');
update public.employees set user_id = 'f2000000-0000-0000-0000-000000000006' where id = pg_temp.v('suresh');
create temp table before_pay as select p.id, p.gross, p.net_pay from public.payslips p;
grant select on before_pay to authenticated;

-- ---------------------------------------------------------------------------
-- Shifts and planning
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(3);
set local role authenticated;
select set_config('test.day', public.save_shift(null, pg_temp.v('org'), pg_temp.v('main'), 'Day', '09:00', '18:00', 60, 10, 240, true)::text, true);
select throws_ok($$ select public.save_shift(null, pg_temp.v('org'), pg_temp.v('beach'), 'Day', '09:00', '18:00', 0, 0, null, true) $$, '42501', null, 'a supervisor adds shifts only for their outlets');
select throws_ok($$ select public.save_shift(null, pg_temp.v('org'), null, 'Any', '09:00', '18:00', 0, 0, null, true) $$, '42501', null, 'and none for every outlet');
select throws_ok($$ select public.save_shift(null, pg_temp.v('other'), pg_temp.v('other_main'), 'Day', '09:00', '18:00', 0, 0, null, true) $$, '42501', null, 'nor in another organisation');
select throws_ok($$ select public.save_shift(null, pg_temp.v('other'), pg_temp.v('main'), 'Day', '09:00', '18:00', 0, 0, null, true) $$, '42501', null, 'nor mix two organisations');
select throws_ok($$ insert into public.shifts (organisation_id, name, start_time, end_time) values (pg_temp.v('org'), 'x', '09:00', '10:00') $$, '42501', null, 'tables are written only by functions');
select lives_ok($$ select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('day'), '2027-02-01', null) $$, 'a supervisor gives someone at their outlet a shift');
select throws_ok($$ select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('other_shift'), '2027-02-01', null) $$, 'P0001', 'Choose a shift', 'not another organisation''s shift');
select throws_ok($$ select public.set_schedule(pg_temp.v('ravi'), pg_temp.v('day'), '2027-02-01', null) $$, '42501', null, 'nor someone at another outlet');
select throws_ok($$ select public.set_schedule(pg_temp.v('other_emp'), pg_temp.v('day'), '2027-02-01', null) $$, '42501', null, 'nor another organisation''s employee');
select throws_ok($$ select public.set_schedule(pg_temp.v('arun'), pg_temp.v('day'), '2027-02-01', null) $$, '42501', null, 'nor themselves');
select throws_ok($$ select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('day'), '2027-01-31', null) $$, 'PR002', null, 'nor from a month that is too old');
select pg_temp.sign_in(1);
select set_config('test.night', public.save_shift(null, pg_temp.v('org'), null, 'Night', '18:00', '02:00', 0, 10, 240, true)::text, true);
select public.set_schedule(pg_temp.v('arun'), pg_temp.v('night'), '2027-02-01', 1);             -- usual off on Monday
select public.set_schedule(pg_temp.v('manoj'), pg_temp.v('day'), '2027-02-01', 0);              -- usual off on Sunday
select pg_temp.sign_in(2);
select throws_ok($$ select public.set_schedule(pg_temp.v('ravi'), pg_temp.v('night'), '2027-02-01', null) $$, '42501', null, 'a manager can''t set shifts');
select pg_temp.sign_in(5);
select is((select count(*)::int from public.employee_schedules), 0, 'the front desk sees no schedules');
select is((select count(*)::int from public.attendance_staff(pg_temp.v('org'), '2027-02-01', '2027-02-28')), 0, 'and no staff list');
select pg_temp.sign_in(3);
select is((select bool_and(outlet_id = pg_temp.v('main')) and count(*) > 0 from public.attendance_staff(pg_temp.v('org'), '2027-02-01', '2027-02-28')), true, 'a supervisor''s list has only their outlet');

-- ---------------------------------------------------------------------------
-- Days
-- ---------------------------------------------------------------------------
select is(pg_temp.day('suresh', '2027-02-01'), 'weekly_off', 'with nothing planned, the first absence of the week is the weekly off');
select is(pg_temp.day('suresh', '2027-02-02'), 'absent', 'the next one is an absence');
select is((select count(*)::int from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date >= '2027-03-10'), 0, 'today isn''t an absence before it ends');
select pg_temp.worked('suresh', '2027-02-01', '09:05', '19:30');
select results_eq($$ select status, worked_minutes, late_minutes, extra_minutes from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-02-01' $$,
  $$ values ('present', 565, 0, 90) $$, 'worked time without the break, minutes past the shift, and no lateness inside the grace time');
select is(pg_temp.day('suresh', '2027-02-02'), 'weekly_off', 'and the off moves to the next absence');
select pg_temp.worked('suresh', '2027-02-02', '09:25', '12:00');
select results_eq($$ select status, worked_minutes, late_minutes from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-02-02' $$,
  $$ values ('half_day', 95, 25) $$, 'a short day is a half day, and late counts from the start');
select pg_temp.worked('suresh', '2027-02-03', '09:00', '12:00');
select pg_temp.worked('suresh', '2027-02-03', '15:00', '18:00');
select is((select worked_minutes from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-02-03'), 360, 'a split shift adds up, with no break taken off');
select pg_temp.mark('suresh', 'in', '2027-02-04 09:00');
select is(pg_temp.day('suresh', '2027-02-04'), 'present+no_out', 'in without out counts as present and is flagged');
select throws_ok($$ select pg_temp.mark('suresh', 'in', '2027-02-04 10:00') $$, 'P0001', 'Already marked in at 9:00 am', 'a second in is refused');
select lives_ok($$ select pg_temp.worked('suresh', '2027-02-05') $$, 'the next day starts again');
select throws_ok($$ select pg_temp.mark('suresh', 'out', '2027-02-05 18:30') $$, 'P0001', null, 'a second out is refused');
select throws_ok($$ select pg_temp.mark('suresh', 'in', '2027-03-10 12:01') $$, 'P0001', 'That time hasn''t come yet', 'nobody marks ahead');
select throws_ok($$ select public.supervisor_mark_attendance(pg_temp.v('suresh'), 'in', '2027-02-06 09:00+05:30', ' ') $$, 'P0001', null, 'a note is needed');
select throws_ok($$ select pg_temp.mark('arun', 'in', '2027-02-02 18:00') $$, '42501', null, 'a supervisor can''t mark for themselves');
select throws_ok($$ select pg_temp.mark('ravi', 'in', '2027-02-02 18:00') $$, '42501', null, 'or for another outlet');

-- planned offs and holidays
select lives_ok($$ select public.set_week_off(pg_temp.v('suresh'), '2027-02-10', '2027-02-12') $$, 'a supervisor plans the week''s off');
select is(pg_temp.day('suresh', '2027-02-12') || ',' || pg_temp.day('suresh', '2027-02-08'), 'weekly_off,absent', 'then only that day is off');
select public.set_week_off(pg_temp.v('suresh'), '2027-02-10', '2027-02-11');
select is(pg_temp.day('suresh', '2027-02-12') || ',' || pg_temp.day('suresh', '2027-02-11'), 'absent,weekly_off', 'planning again moves it');
select pg_temp.worked('suresh', '2027-02-11');
select is(pg_temp.day('suresh', '2027-02-11') || ',' || pg_temp.day('suresh', '2027-02-08'), 'present+off,absent', 'working on it is noted, and no other day becomes the off');
select throws_ok($$ select public.set_week_off(pg_temp.v('suresh'), '2027-02-10', '2027-02-15') $$, 'P0001', 'Choose a day in this week', 'the off is in its week');
select is(pg_temp.day('suresh', '2027-02-15'), 'weekly_off', 'before the holiday');
select throws_ok($$ select public.save_holiday(pg_temp.v('org'), pg_temp.v('main'), '2027-02-15', 'Temple festival') $$, '42501', null, 'a supervisor can''t turn a day gone by into a holiday');
select lives_ok($$ select public.save_holiday(pg_temp.v('org'), pg_temp.v('main'), '2027-03-20', 'Fair') $$, 'only days to come');
select pg_temp.sign_in(1);
select set_config('test.holiday', public.save_holiday(pg_temp.v('org'), pg_temp.v('main'), '2027-02-15', 'Temple festival')::text, true);
select is(pg_temp.day('suresh', '2027-02-15') || ',' || pg_temp.day('suresh', '2027-02-16'), 'holiday,weekly_off', 'a holiday isn''t the weekly off');
select pg_temp.sign_in(3);
select throws_ok($$ select public.save_holiday(pg_temp.v('org'), null, '2027-02-16', 'Everywhere') $$, '42501', null, 'a supervisor''s holidays are for their outlets');
select pg_temp.sign_in(7);
select throws_ok($$ select public.delete_holiday(pg_temp.v('holiday')) $$, '42501', null, 'and only theirs to delete');
select pg_temp.sign_in(1);
select is(pg_temp.day('manoj', '2027-02-07') || ',' || pg_temp.day('manoj', '2027-02-01'), 'weekly_off,absent', 'a usual off day is used when nothing is planned');
select public.set_week_off(pg_temp.v('manoj'), '2027-02-01', '2027-02-03');
select is(pg_temp.day('manoj', '2027-02-07') || ',' || pg_temp.day('manoj', '2027-02-03'), 'absent,weekly_off', 'a planned one replaces it for that week');
select public.set_week_off(pg_temp.v('manoj'), '2027-02-01', null);
select is(pg_temp.day('manoj', '2027-02-07'), 'weekly_off', 'and taking the plan away brings it back');

-- night shift on the last day of the month
select pg_temp.mark('arun', 'in', '2027-02-28 18:00');
select pg_temp.mark('arun', 'out', '2027-03-01 02:30');
select results_eq($$ select work_date, worked_minutes, extra_minutes from public.attendance_days where employee_id = pg_temp.v('arun') and first_in is not null $$,
  $$ values ('2027-02-28'::date, 510, 30) $$, 'a night shift belongs to the day it started');
select pg_temp.mark('arun', 'in', '2027-03-03 00:30');
select is((select late_minutes from public.attendance_days where employee_id = pg_temp.v('arun') and work_date = '2027-03-02'), 390, 'marking in after midnight is late for last night''s shift');

-- a shift in use keeps its times
select throws_ok($$ select public.save_shift(pg_temp.v('day'), pg_temp.v('org'), pg_temp.v('main'), 'Day', '10:00', '18:00', 60, 10, 240, true) $$, 'P0001', null, 'a worked shift''s times can''t change');
select lives_ok($$ select public.save_shift(pg_temp.v('day'), pg_temp.v('org'), pg_temp.v('main'), 'Morning', '09:00', '18:00', 60, 10, 240, true) $$, 'its name can');

-- ---------------------------------------------------------------------------
-- Marking for yourself
-- ---------------------------------------------------------------------------
select public.set_schedule(pg_temp.v('deepa'), pg_temp.v('day'), '2027-02-01', null);
reset role;
update public.outlets set latitude = 9.931200, longitude = 76.267300, radius_m = 150 where id = pg_temp.v('main');
select is(private.distance_m(9.9312, 76.2673, 9.9402, 76.2673)::int, 1001, 'distance in metres');
create function pg_temp.photo(n int) returns text language sql as $$
  select pg_temp.v('org') || '/' || pg_temp.v('suresh') || '/2027-03/00000000-0000-0000-0000-00000000000' || n || '.jpg' $$;
select pg_temp.sign_in(6);
set local role authenticated;
select throws_ok($$ select * from public.mark_attendance('in', 9.9312, 76.2673, 10, null) $$, 'P0001', 'Read and accept the notice about location and photo first', 'the notice comes first');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('attendance-photos', pg_temp.photo(1)) $$, '42501', null, 'also for photos');
select public.give_attendance_consent();
select throws_ok($$ select * from public.mark_attendance('in', 9.9312, 76.2673, 10, null) $$, 'P0001', 'A photo is needed to mark attendance', 'a photo is needed');
select throws_ok($$ select * from public.mark_attendance('in', 9.9312, 76.2673, 10, pg_temp.photo(1)) $$, 'P0001', 'Take a new photo and try again', 'a real one');
select lives_ok($$ insert into storage.objects (bucket_id, name) select 'attendance-photos', pg_temp.photo(n) from generate_series(1, 6) n $$, 'an employee uploads their own photos');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('attendance-photos', replace(pg_temp.photo(7), pg_temp.v('suresh')::text, pg_temp.v('deepa')::text)) $$, '42501', null, 'not somebody else''s');
select results_eq($$ select outlet_id, review_status, review_reason from public.mark_attendance('in', 9.9320, 76.2673, 20, pg_temp.photo(1)) $$,
  $$ values (pg_temp.v('main'), 'ok', null::text) $$, 'marking inside the outlet''s area counts at once');
select throws_ok($$ select * from public.mark_attendance('in', 9.9320, 76.2673, 20, pg_temp.photo(2)) $$, 'P0001', null, 'a second in is refused');
select throws_ok($$ select * from public.mark_attendance('out', 9.9320, 76.2673, 20, pg_temp.photo(1)) $$, 'P0001', 'Take a new photo and try again', 'a photo works once');
select pg_temp.now_is('2027-03-10 12:30');
select results_eq($$ select review_status, review_reason from public.mark_attendance('out', 9.9402, 76.2673, 20, pg_temp.photo(2)) $$,
  $$ values ('needs_review', 'outside_area') $$, 'outside the area it waits for a review');
select results_eq($$ select status, last_out is null, pending_reviews from public.attendance_days where work_date = '2027-03-10' $$, $$ values ('present', true, 1) $$, 'and doesn''t count yet');
select is((select count(distinct employee_id)::int from public.attendance_marks), 1, 'an employee sees only their own marks');
select is((select count(distinct employee_id)::int from public.attendance_days), 1, 'and days');
select is((select count(*)::int from public.attendance_day_changes) + (select count(*)::int from public.attendance_corrections), 0, 'and no change log');
select throws_ok($$ select public.review_mark((select id from public.attendance_marks where review_status = 'needs_review'), true, null) $$, '42501', null, 'an employee can''t review');
select throws_ok($$ select pg_temp.mark('suresh', 'in', '2027-03-09 09:00') $$, '42501', null, 'or mark for a chosen time');
select set_config('test.mark', (select id::text from public.attendance_marks where review_status = 'needs_review'), true);
select pg_temp.sign_in(7);
select throws_ok($$ select public.review_mark(pg_temp.v('mark'), true, null) $$, '42501', null, 'another outlet''s supervisor can''t either');
select is((select count(*)::int from storage.objects where bucket_id = 'attendance-photos'), 0, 'or see the photos');
select pg_temp.sign_in(2);
reset role;   -- even at the outlet of the mark
insert into public.member_outlets (organisation_id, user_id, outlet_id) values (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000002', pg_temp.v('main'));
set local role authenticated;
select throws_ok($$ select public.review_mark(pg_temp.v('mark'), true, null) $$, '42501', null, 'nor a manager');
reset role;
delete from public.member_outlets where user_id = 'f2000000-0000-0000-0000-000000000002' and outlet_id = pg_temp.v('main');
set local role authenticated;
select pg_temp.sign_in(3);
select is((select count(*)::int from storage.objects where bucket_id = 'attendance-photos'), 2, 'the supervisor sees the photos of marks');
select throws_ok($$ select public.review_mark(pg_temp.v('mark'), false, '') $$, 'P0001', 'Say why it is rejected', 'a rejection needs a reason');
select lives_ok($$ select public.review_mark(pg_temp.v('mark'), true, null) $$, 'and approves');
select is((select last_out is not null and pending_reviews = 0 from public.attendance_days where work_date = '2027-03-10' and employee_id = pg_temp.v('suresh')), true, 'then it counts');
select pg_temp.sign_in(6);
select pg_temp.now_is('2027-03-10 14:00');
select results_eq($$ select review_reason from public.mark_attendance('in', null, null, null, pg_temp.photo(3)) $$, $$ values ('no_location') $$, 'no location waits');
select is((select accuracy_m from public.attendance_marks where review_reason = 'no_location'), null, 'no location leaves the accuracy empty');
select pg_temp.now_is('2027-03-10 14:30');
select results_eq($$ select review_reason from public.mark_attendance('out', 9.9312, 76.2673, 500, pg_temp.photo(4)) $$, $$ values ('weak_gps') $$, 'and weak GPS');
select pg_temp.now_is('2027-03-10 12:00');
reset role;
update public.outlets set latitude = null, longitude = null where id = pg_temp.v('main');
select pg_temp.now_is('2027-03-10 15:00');
set local role authenticated;
select results_eq($$ select review_reason from public.mark_attendance('in', 9.9312, 76.2673, 10, pg_temp.photo(5)) $$, $$ values ('outlet_not_set') $$, 'and an outlet with no location');
select pg_temp.now_is('2027-03-10 12:00');

-- ---------------------------------------------------------------------------
-- Corrections
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(3);
select lives_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-08', 'present', '2027-02-08 09:00+05:30', '2027-02-08 18:00+05:30', 'Forgot to mark') $$, 'a supervisor corrects a day');
select results_eq($$ select status, worked_minutes, is_corrected from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-02-08' $$, $$ values ('present', 480, true) $$, 'with times');
select results_eq($$ select before ->> 'status', after ->> 'status', changed_by from public.attendance_day_changes $$,
  $$ values ('absent', 'present', 'f2000000-0000-0000-0000-000000000003'::uuid) $$, 'and it is logged');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-09', 'paid_leave', null, null, 'Sick') $$, '42501', null, 'a supervisor can''t give leave');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('arun'), '2027-02-09', 'present', null, null, 'I was here') $$, '42501', null, 'or correct their own day');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('ravi'), '2027-02-09', 'present', null, null, 'Here') $$, '42501', null, 'or another outlet''s');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-09', 'present', null, null, '') $$, 'P0001', 'Give the reason', 'or without a reason');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-01-29', 'present', null, null, 'Here') $$, 'PR002', null, 'or before last month');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-03-11', 'present', null, null, 'Here') $$, 'P0001', null, 'or ahead');
select pg_temp.now_is('2027-03-16 12:00');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-09', 'present', null, null, 'Here') $$, 'PR001', null, 'or last month after the 15th');
select lives_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-03-09', 'present', null, null, 'Here') $$, 'this month stays open');
select pg_temp.now_is('2027-03-10 12:00');
select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-08', null, null, null, 'Wrong person');
select is(pg_temp.day('suresh', '2027-02-08'), 'absent', 'a correction can be taken back');
select pg_temp.sign_in(2);
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('ravi'), '2027-02-09', 'present', null, null, 'Here') $$, '42501', null, 'a manager can''t correct');

-- ---------------------------------------------------------------------------
-- Overtime
-- ---------------------------------------------------------------------------
select set_config('test.ot', public.request_ot(pg_temp.v('ravi'), '2027-02-02', 90, 'Wedding party')::text, true);
select throws_ok($$ select public.request_ot(pg_temp.v('ravi'), '2027-02-02', 30, 'Again') $$, 'P0001', null, 'one request a day');
select throws_ok($$ select public.request_ot(pg_temp.v('suresh'), '2027-02-02', 30, 'Not mine') $$, '42501', null, 'a manager asks only for their outlets');
select throws_ok($$ select public.decide_ot(pg_temp.v('ot'), true, 90, null) $$, '42501', null, 'and can''t approve');
select pg_temp.sign_in(7);
select throws_ok($$ select public.decide_ot(pg_temp.v('ot'), true, 90, null) $$, '42501', null, 'nor can a supervisor');
select throws_ok($$ select public.request_ot(pg_temp.v('suresh'), '2027-02-03', 30, 'x') $$, '42501', null, 'who asks only for their own outlets');
select set_config('test.ot_sup', public.request_ot(pg_temp.v('ravi'), '2027-02-03', 30, 'Big order')::text, true);
select throws_ok($$ select public.cancel_ot(pg_temp.v('ot')) $$, '42501', null, 'can''t cancel the manager''s request');
select lives_ok($$ select public.cancel_ot(pg_temp.v('ot_sup')) $$, 'but can take back their own');
select pg_temp.sign_in(3);
select throws_ok($$ select public.request_ot(pg_temp.v('arun'), '2027-02-03', 30, 'For me') $$, '42501', null, 'and never asks for themselves');
select pg_temp.sign_in(4);
select throws_ok($$ select public.decide_ot(pg_temp.v('ot'), true, 90, null) $$, '42501', null, 'or another organisation''s owner');
select pg_temp.sign_in(1);
select public.set_schedule(pg_temp.v('ravi'), pg_temp.v('day'), '2027-02-01', 0);
select is((select ot_minutes from public.attendance_days where employee_id = pg_temp.v('ravi') and work_date = '2027-02-02'), 0, 'a request alone doesn''t count');
select lives_ok($$ select public.decide_ot(pg_temp.v('ot'), true, 60, 'One hour agreed') $$, 'the owner approves part of it');
select is((select ot_minutes from public.attendance_days where employee_id = pg_temp.v('ravi') and work_date = '2027-02-02'), 60, 'and only that counts');
select set_config('test.ot2', public.request_ot(pg_temp.v('suresh'), '2027-02-01', 60, 'Late table')::text, true);
select pg_temp.sign_in(2);
select throws_ok($$ select public.cancel_ot(pg_temp.v('ot2')) $$, '42501', null, 'a manager can''t cancel someone else''s request');
reset role;
update public.employees set user_id = 'f2000000-0000-0000-0000-000000000002' where id = pg_temp.v('ravi');
set local role authenticated;
select throws_ok($$ select public.request_ot(pg_temp.v('ravi'), '2027-02-04', 30, 'For me') $$, '42501', null, 'nobody asks for their own');
reset role;
update public.employees set user_id = null where id = pg_temp.v('ravi');
insert into public.organisation_members (organisation_id, user_id, role) values (pg_temp.v('org'), 'f2000000-0000-0000-0000-000000000006', 'payroll');
select pg_temp.sign_in(6);
set local role authenticated;
select throws_ok($$ select public.decide_ot(pg_temp.v('ot2'), true, 60, null) $$, '42501', 'You can''t decide your own request', 'or approves their own');
reset role;
delete from public.organisation_members where user_id = 'f2000000-0000-0000-0000-000000000006';

-- ---------------------------------------------------------------------------
-- Leave
-- ---------------------------------------------------------------------------
set local role authenticated;
select set_config('test.leave', public.request_leave('2027-02-22', '2027-02-24', 'Family function')::text, true);
select throws_ok($$ select public.request_leave('2027-02-24', '2027-02-25', 'More') $$, 'P0001', 'There is already leave on some of these days', 'leave can''t overlap');
select throws_ok($$ select public.request_leave('2027-02-26', '2027-02-25', 'Backwards') $$, 'P0001', null, 'or run backwards');
select throws_ok($$ select public.decide_leave(pg_temp.v('leave'), true, true, null) $$, '42501', null, 'an employee can''t approve it');
select pg_temp.sign_in(3);
select is((select count(*)::int from public.leave_requests), 1, 'the supervisor sees it');
select throws_ok($$ select public.decide_leave(pg_temp.v('leave'), true, true, null) $$, '42501', null, 'but can''t decide');
select public.review_leave(pg_temp.v('leave'), true, null);
select pg_temp.sign_in(7);
select is((select count(*)::int from public.leave_requests), 0, 'another outlet''s doesn''t see it');
select pg_temp.sign_in(1);
select throws_ok($$ select public.decide_leave(pg_temp.v('leave'), true, null, null) $$, 'P0001', 'Choose paid or unpaid', 'the owner says paid or unpaid');
select public.decide_leave(pg_temp.v('leave'), true, true, null);
select is(pg_temp.day('suresh', '2027-02-22') || ',' || pg_temp.day('suresh', '2027-02-25'), 'paid_leave,weekly_off', 'paid leave reaches the days and isn''t the weekly off');
select public.decide_leave(pg_temp.v('leave'), true, false, null);
select is(pg_temp.day('suresh', '2027-02-24'), 'unpaid_leave', 'it can be changed to unpaid');
select pg_temp.sign_in(3);
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-24', 'absent', null, null, 'No') $$, '42501', null, 'a supervisor can''t undo approved leave');
select lives_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-24', 'present', null, null, 'Came to work') $$, 'but can say they came');
select lives_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-24', null, null, null, 'Wrong day') $$, 'and take that back');
select is(pg_temp.day('suresh', '2027-02-24'), 'unpaid_leave', 'which brings the leave back');
select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-24', 'present', null, null, 'Came to work');
select throws_ok($$ select public.record_leave(pg_temp.v('deepa'), '2027-02-01', '2027-02-01', true, 'x') $$, '42501', null, 'or record leave');
select pg_temp.sign_in(6);
select throws_ok($$ select public.cancel_leave(pg_temp.v('leave')) $$, 'P0001', null, 'approved leave isn''t cancelled by the employee');
select set_config('test.leave2', public.request_leave('2027-03-20', '2027-03-21', 'Trip')::text, true);
select lives_ok($$ select public.cancel_leave(pg_temp.v('leave2')) $$, 'a waiting request is');
select pg_temp.sign_in(1);
select lives_ok($$ select public.record_leave(pg_temp.v('deepa'), '2027-02-01', '2027-02-26', true, 'Maternity') $$, 'the owner records leave for others');

-- ---------------------------------------------------------------------------
-- Into payroll
-- ---------------------------------------------------------------------------
create function pg_temp.lop(e text) returns numeric language sql as $$
  select w.days from public.payslip_worked_days w join public.payslips p on p.id = w.payslip_id
  where p.run_id = pg_temp.v('feb') and p.employee_id = pg_temp.v(e) and w.code = 'LOP' $$;
create function pg_temp.slip(e text) returns uuid language sql as $$ select id from public.payslips where run_id = pg_temp.v('feb') and employee_id = pg_temp.v(e) $$;
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'calculated', 'attendance alone doesn''t touch payroll');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is((select count(*)::int from before_pay b join public.payslips p using (id) where (b.gross, b.net_pay) is distinct from (p.gross, p.net_pay)), 0, 'and changes no pay until it is switched on');
select throws_ok($$ update public.organisation_settings set attendance_from = '2027-02-02' where organisation_id = pg_temp.v('org') $$, '23514', null, 'it starts on the first of a month');
update public.organisation_settings set attendance_from = '2027-02-01' where organisation_id = pg_temp.v('org');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'draft', 'switching it on asks for a new calculation');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.lop('suresh'), (select sum(case status when 'half_day' then 0.5 when 'absent' then 1 when 'unpaid_leave' then 1 else 0 end) from public.attendance_days
  where employee_id = pg_temp.v('suresh') and work_date between '2027-02-01' and '2027-02-28'), 'monthly pay loses absences, unpaid leave and half of half days');
select is(pg_temp.lop('manoj'), 28.0, 'daily pay loses every day not worked, offs too');
select pg_temp.worked('manoj', '2027-02-01');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'draft', 'a changed day sends the payroll back to draft');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.lop('manoj'), 27.0, 'and the new day is paid');
select is((select gross from public.payslips where id = pg_temp.slip('manoj')), 650.00, 'one day''s pay');
select is(pg_temp.lop('deepa'), 1.0, 'paid leave is paid: only one of the two days left is lost, the other is the weekly off');
update public.organisation_settings set daily_paid_holidays = true where organisation_id = pg_temp.v('org');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.lop('manoj'), 26.0, 'holidays are paid to daily staff when the setting is on');
select is((select w.source from public.payslip_worked_days w join public.payslips p on p.id = w.payslip_id where p.run_id = pg_temp.v('feb') and w.code = 'LOP'
  and p.employee_id not in (pg_temp.v('suresh'), pg_temp.v('manoj'), pg_temp.v('deepa'), pg_temp.v('ravi'), pg_temp.v('arun')) limit 1), 'start', 'people without a shift aren''t touched');
-- overtime
select is((select w.hours from public.payslip_worked_days w where w.payslip_id = pg_temp.slip('ravi') and w.code = 'OT_HOURS'), 0.00, 'overtime is paid separately by default');
select results_eq($$ select ot_minutes, extra_days, hourly_rate, amount from public.overtime_report(pg_temp.v('org'), '2027-02-01') where employee_id = pg_temp.v('ravi') $$,
  $$ values (60, 0, 137.50, 137.50) $$, 'and listed in the report with its amount');
select is((select extra_days from public.overtime_report(pg_temp.v('org'), '2027-02-01') where employee_id = pg_temp.v('suresh')), 1, 'with days worked on an off');
update public.organisation_settings set ot_in_payroll = true where organisation_id = pg_temp.v('org');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is((select w.hours from public.payslip_worked_days w where w.payslip_id = pg_temp.slip('ravi') and w.code = 'OT_HOURS'), 1.00, 'or goes on the payslip when the setting is on');
-- typed values
select public.save_payslip_entries(pg_temp.slip('manoj'), 26, 0, '{"INCENTIVE": 100}');
select is((select string_agg(distinct source, ',') from public.payslip_worked_days where payslip_id = pg_temp.slip('manoj')), 'attendance', 'saving an amount keeps the days from attendance');
select public.save_payslip_entries(pg_temp.slip('manoj'), 20, 0, '{}');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.lop('manoj'), 20.0, 'typed days win');
select is((select count(*)::int from public.payroll_attendance_notes(pg_temp.v('feb')) where kind = 'typed' and payslip_id = pg_temp.slip('manoj')), 1, 'and are pointed out');
select public.use_attendance(pg_temp.slip('manoj'));
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.lop('manoj'), 26.0, 'until attendance is used again');
-- labour cost
select pg_temp.sign_in(1);
select public.reassign_employee(pg_temp.v('manoj'), pg_temp.v('beach'), '2027-02-02', '2027-02-04', 'Short of staff');
select pg_temp.sign_in(7);
select lives_ok($$ select pg_temp.worked('manoj', '2027-02-02') $$, 'the other outlet''s supervisor marks a helper');
select lives_ok($$ select pg_temp.worked('manoj', '2027-02-04') $$, 'on their days there');
select throws_ok($$ select pg_temp.worked('manoj', '2027-02-05') $$, '42501', null, 'and not after');
select is((select count(*)::int from public.attendance_days where employee_id = pg_temp.v('manoj') and first_in is not null), 2, 'and sees only the days at their outlet');
select pg_temp.sign_in(1);
select public.calculate_payroll_run(pg_temp.v('feb'));
select results_eq($$ select sum(gross), sum(employer_cost) from public.labour_cost_by_outlet(pg_temp.v('org'), '2027-02-01') $$,
  $$ select sum(gross), sum(employer_cost) from public.payslips where run_id = pg_temp.v('feb') $$, 'labour cost still adds up to the payslips');
create temp table cost as select * from public.labour_cost_by_outlet(pg_temp.v('org'), '2027-02-01');
select is((select gross from cost where outlet_id = pg_temp.v('beach')) - (select sum(gross) from public.payslips where run_id = pg_temp.v('feb') and outlet_id = pg_temp.v('beach')),
  (select round(gross * 2 / 3, 2) from public.payslips where id = pg_temp.slip('manoj')), 'and two of three days worked move two thirds of the pay');
reset role;
update public.attendance_days set status = 'half_day' where employee_id = pg_temp.v('manoj') and outlet_id = pg_temp.v('main') and status = 'present' and work_date < '2027-03-01';
select is((select gross from public.labour_cost_by_outlet(pg_temp.v('org'), '2027-02-01') where outlet_id = pg_temp.v('beach')) - (select sum(gross) from public.payslips where run_id = pg_temp.v('feb') and outlet_id = pg_temp.v('beach')),
  (select round(gross * 0.8, 2) from public.payslips where id = pg_temp.slip('manoj')), 'a half day counts as half');
select private.compute_attendance(pg_temp.v('manoj'), '2027-02-01', '2027-02-28');
set local role authenticated;
select public.calculate_payroll_run(pg_temp.v('feb'));

-- approval
reset role;
update public.payroll_runs set calculated_at = '2027-03-10 12:00+05:30' where id = pg_temp.v('feb');
set local role authenticated;
select throws_ok($$ select public.approve_payroll_run(pg_temp.v('feb')) $$, 'P0001', 'Marks or requests still waiting for this month: 1. Approve or reject them first.', 'waiting overtime blocks approval');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'calculated', 'and nothing is approved');
select public.decide_ot(pg_temp.v('ot2'), false, null, 'Not agreed');
select pg_temp.sign_in(6);
select set_config('test.leave_feb', public.request_leave('2027-02-28', '2027-02-28', 'Fever')::text, true);
select pg_temp.sign_in(1);
select throws_like($$ select public.approve_payroll_run(pg_temp.v('feb')) $$, 'Marks or requests still waiting for this month: 1.%', 'so does waiting leave');
select public.decide_leave(pg_temp.v('leave_feb'), false, null, 'Not agreed');
select is((select n from public.payroll_attendance_notes(pg_temp.v('feb')) where kind = 'no_out' and payslip_id = pg_temp.slip('suresh')), 1, 'a missing out is pointed out');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'calculated', 'a rejected request changes no day');
select pg_temp.now_is('2027-02-28 12:00');
select throws_like($$ select public.approve_payroll_run(pg_temp.v('feb')) $$, 'February 2027 isn''t over yet%', 'not before the month is over');
select pg_temp.now_is('2027-03-10 12:00');
reset role;
update public.payroll_runs set calculated_at = '2027-02-28 20:00+05:30' where id = pg_temp.v('feb');
set local role authenticated;
select throws_like($$ select public.approve_payroll_run(pg_temp.v('feb')) $$, 'Calculate the payroll again%', 'nor on a calculation from before it ended');
reset role;
update public.payroll_runs set calculated_at = '2027-03-10 12:00+05:30' where id = pg_temp.v('feb');
set local role authenticated;
select lives_ok($$ select public.approve_payroll_run(pg_temp.v('feb')) $$, 'then it is approved');
select throws_ok($$ select public.correct_attendance_day(pg_temp.v('suresh'), '2027-02-09', 'present', null, null, 'Here') $$, 'P0001', 'The payroll for February 2027 is approved. Reopen it first.', 'and its days are frozen');
select throws_like($$ select pg_temp.worked('suresh', '2027-02-09') $$, '%is approved%', 'marks too');
select throws_like($$ select public.decide_leave(pg_temp.v('leave'), true, true, null) $$, '%is approved%', 'and leave');
select throws_like($$ select public.decide_ot(pg_temp.v('ot'), false, null, null) $$, '%is approved%', 'and overtime');
select throws_like($$ select public.set_week_off(pg_temp.v('suresh'), '2027-02-10', '2027-02-09') $$, '%is approved%', 'and offs');
select throws_like($$ select public.delete_holiday(pg_temp.v('holiday')) $$, '%already approved%', 'and holidays');
select throws_like($$ select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('night'), '2027-02-10', null) $$, '%is approved%', 'and shifts');
create temp table frozen as select * from public.attendance_days where work_date < '2027-03-01' and organisation_id = pg_temp.v('org');
reset role;
update public.off_days set off_date = '2027-02-10' where employee_id = pg_temp.v('suresh') and off_date = '2027-02-11';
select private.compute_attendance(pg_temp.v('suresh'), '2027-02-01', '2027-03-10');
select private.close_attendance_day();
select is((select count(*)::int from public.attendance_days a join frozen f using (employee_id, work_date) where a.status is distinct from f.status), 0, 'recomputing leaves an approved month alone');

-- ---------------------------------------------------------------------------
-- Joining and leaving in the month, and isolation
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(1);
set local role authenticated;
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining) values (pg_temp.v('org'), pg_temp.v('main'), 'New Person', 'KL', '2027-03-03');
select set_config('test.newbie', (select id::text from public.employees where full_name = 'New Person'), true);
select throws_like($$ select public.set_schedule(pg_temp.v('newbie'), pg_temp.v('day'), '2027-03-01', null) $$, '%joined on%', 'a shift starts at joining or later');
select public.set_schedule(pg_temp.v('newbie'), pg_temp.v('day'), '2027-03-03', null);
select is(pg_temp.day('newbie', '2027-03-03') || ',' || pg_temp.day('newbie', '2027-03-04') || ',' || (select min(work_date) from public.attendance_days where employee_id = pg_temp.v('newbie')),
  'weekly_off,absent,2027-03-03', 'days start on the joining date');
reset role;
select results_eq($$ select lop from private.attendance_month(pg_temp.v('newbie'), '2027-03-01', 'monthly') $$,
  $$ select 2 + count(*)::numeric from public.attendance_days where employee_id = pg_temp.v('newbie') and status = 'absent' $$, 'days before joining are unpaid once');
set local role authenticated;
update public.employees set date_of_leaving = '2027-03-05', is_active = false where id = pg_temp.v('newbie');
select is((select max(work_date) from public.attendance_days where employee_id = pg_temp.v('newbie')), '2027-03-05'::date, 'and stop on the leaving date');
reset role;
select results_eq($$ select lop from private.attendance_month(pg_temp.v('newbie'), '2027-03-01', 'monthly') $$, $$ values (2 + 26 + 2.0) $$, 'days after leaving are unpaid');
select is((select count(*)::int from private.attendance_month(pg_temp.v('newbie'), '2027-02-01', 'monthly')), 0, 'nobody without a shift in the month');
select pg_temp.sign_in(4);
set local role authenticated;
select is((select count(*)::int from public.attendance_days) + (select count(*)::int from public.attendance_marks) + (select count(*)::int from public.ot_requests)
  + (select count(*)::int from public.leave_requests) + (select count(*)::int from public.holidays) + (select count(*)::int from public.employee_schedules)
  + (select count(*)::int from public.off_days) + (select count(*)::int from public.attendance_corrections), 0, 'another organisation sees nothing');
select throws_ok($$ select * from public.overtime_report(pg_temp.v('org'), '2027-02-01') $$, '42501', null, 'nor the overtime report');
select throws_ok($$ select * from public.payroll_attendance_notes(pg_temp.v('feb')) $$, '42501', null, 'nor the payroll notes');
select pg_temp.sign_in(3);
select throws_ok($$ select * from public.overtime_report(pg_temp.v('org'), '2027-02-01') $$, '42501', null, 'a supervisor doesn''t see overtime amounts');
select is((select count(*)::int from public.payslips where employee_id <> pg_temp.v('arun')), 0, 'or other people''s pay');
reset role;
select is((select count(*)::int from information_schema.role_routine_grants where grantee = 'anon' and routine_schema in ('public', 'private')
  and routine_name ~ 'attendance|leave|_ot$|shift|holiday|week_off|mark'), 0, 'anon can run none of it');
-- ---------------------------------------------------------------------------
-- What the review of this phase found. March 2027 on, with a fresh payroll.
-- ---------------------------------------------------------------------------
create function pg_temp.days(r text, e text, c text) returns numeric language sql as $$
  select case when c = 'LOP' then w.days else w.hours end from public.payslip_worked_days w join public.payslips p on p.id = w.payslip_id
  where p.run_id = pg_temp.v(r) and p.employee_id = pg_temp.v(e) and w.code = c $$;
select set_config('test.vinod', (select id::text from public.employees where full_name = 'Vinod Thomas' and organisation_id = pg_temp.v('org')), true);     -- beach
select set_config('test.anitha', (select id::text from public.employees where full_name = 'Anitha Menon' and organisation_id = pg_temp.v('org')), true);    -- main, monthly
select pg_temp.now_is('2027-03-10 12:00');
select pg_temp.sign_in(1);
set local role authenticated;
select set_config('test.mar', public.create_payroll_run(pg_temp.v('org'), null, '2027-03-01')::text, true);
update public.organisation_settings set daily_paid_holidays = true, ot_in_payroll = true where organisation_id = pg_temp.v('org');

-- a short day on a day off costs nothing
select public.set_schedule(pg_temp.v('anitha'), pg_temp.v('day'), '2027-03-01', 1);
select public.calculate_payroll_run(pg_temp.v('mar'));
select set_config('test.lop', pg_temp.days('mar', 'anitha', 'LOP')::text, true);
select pg_temp.worked('anitha', '2027-03-08', '09:00', '12:00');
select is(pg_temp.day('anitha', '2027-03-08'), 'half_day+off', 'a few hours on the weekly off');
select public.calculate_payroll_run(pg_temp.v('mar'));
select is(pg_temp.days('mar', 'anitha', 'LOP'), current_setting('test.lop')::numeric, 'monthly pay isn''t cut for it');
select set_config('test.lop', pg_temp.days('mar', 'manoj', 'LOP')::text, true);
select pg_temp.worked('manoj', '2027-03-07', '09:00', '12:00');
select public.calculate_payroll_run(pg_temp.v('mar'));
select is(pg_temp.days('mar', 'manoj', 'LOP'), current_setting('test.lop')::numeric - 0.5, 'daily pay gains half a day for a short day on the off');
select public.save_holiday(pg_temp.v('org'), null, '2027-03-04', 'Founders day');
select public.calculate_payroll_run(pg_temp.v('mar'));
select set_config('test.lop', pg_temp.days('mar', 'manoj', 'LOP')::text, true);
select pg_temp.worked('manoj', '2027-03-04', '09:00', '12:00');
select public.calculate_payroll_run(pg_temp.v('mar'));
select is(pg_temp.days('mar', 'manoj', 'LOP'), current_setting('test.lop')::numeric, 'and doesn''t lose a paid holiday by coming in');

-- a first shift in the middle of the month
select is((select count(*)::int from public.payroll_attendance_notes(pg_temp.v('mar')) where kind = 'part_shift'), 0, 'nobody has a shift for part of the month');
select public.set_schedule(pg_temp.v('vinod'), pg_temp.v('night'), '2027-03-06', null);
select public.calculate_payroll_run(pg_temp.v('mar'));
select results_eq($$ select n from public.payroll_attendance_notes(pg_temp.v('mar')) p join public.payslips s on s.id = p.payslip_id
  where p.kind = 'part_shift' and s.employee_id = pg_temp.v('vinod') $$, $$ values (5) $$, 'the days before a first shift are pointed out');

-- overtime without a shift
select set_config('test.fathima', (select id::text from public.employees where full_name = 'Fathima Rahman' and organisation_id = pg_temp.v('org')), true);
select public.decide_ot(public.request_ot(pg_temp.v('fathima'), '2027-03-02', 120, 'Stock count'), true, null, null);
select is((select count(*)::int from public.attendance_days where employee_id = pg_temp.v('fathima')), 0, 'overtime doesn''t make someone without a shift absent');
select public.calculate_payroll_run(pg_temp.v('mar'));
select is(pg_temp.days('mar', 'fathima', 'OT_HOURS'), 2.00, 'and it reaches their payslip');
select set_config('test.wait', public.request_ot(pg_temp.v('fathima'), '2027-03-03', 60, 'More stock')::text, true);
select is((select count(*)::int from public.payroll_attendance_notes(pg_temp.v('mar')) where kind = 'overtime'), 1, 'waiting overtime holds up their payroll too');
select public.cancel_ot(pg_temp.v('wait'));
select is(pg_temp.days('mar', 'fathima', 'LOP'), 0::numeric, 'while unpaid days stay typed in');
select is((select ot_minutes from public.overtime_report(pg_temp.v('org'), '2027-03-01') where employee_id = pg_temp.v('fathima')), 120, 'and the report');
select public.save_payslip_entries((select id from public.payslips where run_id = pg_temp.v('mar') and employee_id = pg_temp.v('fathima')), 4, 2, '{}');
select throws_ok($$ select public.use_attendance((select id from public.payslips where run_id = pg_temp.v('mar') and employee_id = pg_temp.v('fathima'))) $$,
  'P0001', 'This person has no shift this month, so their unpaid days are typed in', 'typed days aren''t dropped for someone attendance knows nothing about');

-- a shift given by mistake
select is((select count(*) > 0 from public.attendance_days where employee_id = pg_temp.v('vinod')), true, 'vinod is tracked');
select lives_ok($$ select public.set_schedule(pg_temp.v('vinod'), null, '2027-03-08', 3) $$, 'tracking can be stopped from a date');
select is((select max(work_date) from public.attendance_days where employee_id = pg_temp.v('vinod')), '2027-03-07'::date, 'and later days are gone');
select is((select shift_id is null and usual_off_day is null from public.attendance_staff(pg_temp.v('org'), '2027-03-10', '2027-03-10') where employee_id = pg_temp.v('vinod')), true, 'they have no shift');
select public.set_schedule(pg_temp.v('vinod'), null, '2027-03-06', null);
select is((select count(*)::int from public.attendance_days where employee_id = pg_temp.v('vinod')), 0, 'or from the day it was given');
select public.calculate_payroll_run(pg_temp.v('mar'));
select is((select w.source from public.payslip_worked_days w join public.payslips p on p.id = w.payslip_id where p.run_id = pg_temp.v('mar') and p.employee_id = pg_temp.v('vinod') and w.code = 'LOP'),
  'start', 'then their unpaid days are typed in again');

-- leave that crosses into an approved payroll (February is approved above)
reset role;
insert into public.leave_requests (organisation_id, employee_id, outlet_id, from_date, to_date, reason, requested_by, outlet_step)
  values (pg_temp.v('org'), pg_temp.v('anitha'), pg_temp.v('main'), '2027-02-26', '2027-03-03', 'Fever', null, 'approved');
select set_config('test.cross', (select id::text from public.leave_requests where employee_id = pg_temp.v('anitha')), true);
set local role authenticated;
select lives_ok($$ select public.decide_leave(pg_temp.v('cross'), true, true, null) $$, 'leave that began in an approved month can be approved');
select is(pg_temp.day('anitha', '2027-03-02') || ',' || (select count(*) from public.attendance_days where employee_id = pg_temp.v('anitha') and work_date < '2027-03-01'), 'paid_leave,0', 'for the days still open');
select throws_ok($$ select public.decide_leave(pg_temp.v('cross'), false, null, 'No') $$, 'P0001', null, 'taking it back would change the approved month');
reset role;
update public.leave_requests set status = 'requested', is_paid = null where id = pg_temp.v('cross');
insert into public.ot_requests (organisation_id, employee_id, outlet_id, work_date, minutes, reason) values (pg_temp.v('org'), pg_temp.v('anitha'), pg_temp.v('main'), '2027-02-26', 60, 'Old');
set local role authenticated;
select lives_ok($$ select public.decide_leave(pg_temp.v('cross'), false, null, 'No') $$, 'a waiting request can always be refused');
select throws_ok($$ select public.decide_ot((select id from public.ot_requests where reason = 'Old'), true, null, null) $$, 'P0001', null, 'overtime for an approved month can''t be approved');
reset role;
insert into public.leave_requests (organisation_id, employee_id, outlet_id, from_date, to_date, reason, outlet_step) values (pg_temp.v('org'), pg_temp.v('vinod'), pg_temp.v('beach'), '2027-02-09', '2027-02-10', 'All in February', 'approved');
set local role authenticated;
select throws_ok($$ select public.decide_leave((select id from public.leave_requests where reason = 'All in February'), true, false, null) $$, 'P0001', null, 'nor leave only in one');
select lives_ok($$ select public.decide_leave((select id from public.leave_requests where reason = 'All in February'), false, null, 'Late') $$, 'though that can be refused');
select lives_ok($$ select public.decide_ot((select id from public.ot_requests where reason = 'Old'), false, null, 'Late') $$, 'but it can be refused');

-- a night shift while helping at the other outlet: the "out" after midnight belongs there too
select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('night'), '2027-03-09', null);
select public.reassign_employee(pg_temp.v('suresh'), pg_temp.v('beach'), '2027-03-11', '2027-03-11', 'Party');
reset role;
update public.outlets set latitude = 9.9312, longitude = 76.2673 where id = pg_temp.v('main');
update public.outlets set latitude = 9.9812, longitude = 76.2673 where id = pg_temp.v('beach');
delete from public.attendance_marks where employee_id = pg_temp.v('suresh') and work_date >= '2027-03-01';
insert into storage.objects (bucket_id, name) select 'attendance-photos', pg_temp.photo(n) from generate_series(7, 9) n;
set local role authenticated;
select pg_temp.sign_in(6);
select pg_temp.now_is('2027-03-11 18:00');
select public.mark_attendance('in', 9.9812, 76.2673, 10, pg_temp.photo(7));
select pg_temp.now_is('2027-03-12 02:05');
select results_eq($$ select outlet_id, review_status from public.mark_attendance('out', 9.9812, 76.2673, 10, pg_temp.photo(8)) $$, $$ values (pg_temp.v('beach'), 'ok') $$, 'an "out" after midnight is at the outlet of the shift');
reset role;
delete from public.attendance_marks where employee_id = pg_temp.v('suresh') and kind = 'out' and work_date = '2027-03-11';
set local role authenticated;
select pg_temp.sign_in(7);
select lives_ok($$ select pg_temp.mark('suresh', 'out', '2027-03-12 02:00') $$, 'and that outlet''s supervisor can mark it');
select is((select outlet_id from public.attendance_marks where employee_id = pg_temp.v('suresh') and kind = 'out' and work_date = '2027-03-11'), pg_temp.v('beach'), 'at their outlet');
select throws_ok($$ select pg_temp.mark('suresh', 'in', '2027-03-12 02:03') $$, '42501', null, 'not a new day somewhere else');
-- and a supervisor changes the shift only of people whose home is their outlet
select throws_ok($$ select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('night'), '2027-03-11', null) $$, '42501', null, 'a helper keeps their own shift');

-- a review long after the month, while its payroll is still open
select pg_temp.sign_in(1);
select pg_temp.now_is('2027-03-12 12:00');
select set_config('test.absent', pg_temp.day('anitha', '2027-03-05'), true);
select is(current_setting('test.absent'), 'absent', 'absent for now');
reset role;
insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, review_status, review_reason)
  values (pg_temp.v('org'), pg_temp.v('anitha'), pg_temp.v('main'), '2027-03-05', 'in', '2027-03-05 09:00+05:30', 'web', 'needs_review', 'no_location');
set local role authenticated;
select is((select count(*)::int from public.payroll_attendance_notes(pg_temp.v('mar')) p join public.payslips s on s.id = p.payslip_id where p.kind = 'marks' and s.employee_id = pg_temp.v('anitha')), 1, 'a waiting mark holds up the payroll');
select pg_temp.now_is('2027-05-02 12:00');
select public.review_mark((select id from public.attendance_marks where employee_id = pg_temp.v('anitha') and work_date = '2027-03-05'), true, null);
select is(pg_temp.day('anitha', '2027-03-05'), 'present+no_out', 'a late review still counts');
select pg_temp.now_is('2027-03-12 12:00');

-- the notice is read again when photos are switched on
reset role;
select is((select attendance_consent_at is not null from public.employees where id = pg_temp.v('suresh')), true, 'suresh has agreed');
select pg_temp.sign_in(1);
set local role authenticated;
update public.organisation_settings set photo_required = false where organisation_id = pg_temp.v('org');
select is((select attendance_consent_at is not null from public.employees where id = pg_temp.v('suresh')), true, 'and still has without photos');
update public.organisation_settings set photo_required = true where organisation_id = pg_temp.v('org');
select is((select attendance_consent_at from public.employees where id = pg_temp.v('suresh')), null, 'switching photos on asks again');

select * from finish();
rollback;
