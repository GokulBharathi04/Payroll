-- Reminders: who gets one, when, never twice, and what only the sender may read.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f5000000-0000-0000-0000-00000000000' || n)::uuid, 'rm-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 9) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f5000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.now_is(t text) returns void language sql as $$ select set_config('test.now', t || '+05:30', true) $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (current_setting('test.now')::timestamptz at time zone 'Asia/Kolkata')::date $$;
create or replace function private.mark_time() returns timestamptz language sql stable set search_path = '' as $$
  select current_setting('test.now')::timestamptz $$;
create temp table seen (id uuid);
-- What a tick at that time adds: 'person kind' for each new reminder.
create function pg_temp.tick(t text) returns text language plpgsql as $$
declare r text; begin
  perform pg_temp.now_is(t);
  perform private.queue_reminders();
  select string_agg(right(x.user_id::text, 1) || ' ' || x.kind, ', ' order by x.user_id, x.kind) into r
  from private.reminders x where x.id not in (select id from seen);
  insert into seen select x.id from private.reminders x where x.id not in (select id from seen);
  return r;
end $$;
create function pg_temp.mark(e text, k text, t text, d date, s text default 'ok') returns void language sql as $$
  insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, review_status)
  select x.organisation_id, x.id, x.outlet_id, d, k, (t || '+05:30')::timestamptz, 'web', s from public.employees x where x.id = pg_temp.v(e) $$;
select pg_temp.now_is('2027-03-01 08:00');

-- 1 owner, 3 supervisor (main), 4 other owner, 5 Suresh (main), 6 Manoj (main), 7 Ravi (beach), 8 supervisor (beach), 9 nobody
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Reminder kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.manoj', (select id::text from public.employees where full_name = 'Manoj Paul'), true);
select set_config('test.ravi', (select id::text from public.employees where full_name = 'Ravi Shankar'), true);
select set_config('test.day', public.save_shift(null, pg_temp.v('org'), null, 'Day', '09:00', '17:00', 0, 10, null, true)::text, true);
select set_config('test.night', public.save_shift(null, pg_temp.v('org'), null, 'Night', '18:00', '02:00', 0, 10, null, true)::text, true);
select set_config('test.midnight', public.save_shift(null, pg_temp.v('org'), null, 'Midnight', '00:05', '08:00', 0, 10, null, true)::text, true);
select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('day'), '2027-03-01', 0);   -- off on Sundays
select public.set_schedule(pg_temp.v('manoj'), pg_temp.v('day'), '2027-03-01', 0);
select public.set_schedule(pg_temp.v('ravi'), pg_temp.v('night'), '2027-03-01', 0);
reset role;
update public.employees set user_id = pg_temp.u(5) where id = pg_temp.v('suresh');
update public.employees set user_id = pg_temp.u(6) where id = pg_temp.v('manoj');
update public.employees set user_id = pg_temp.u(7) where id = pg_temp.v('ravi');
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), pg_temp.u(3), 'supervisor'), (pg_temp.v('org'), pg_temp.u(8), 'supervisor');
insert into public.member_outlets (organisation_id, user_id, outlet_id) values
  (pg_temp.v('org'), pg_temp.u(3), pg_temp.v('main')), (pg_temp.v('org'), pg_temp.u(8), pg_temp.v('beach'));

-- ---------------------------------------------------------------- turning them on
select is(pg_temp.tick('2027-03-10 08:50'), null, 'nobody gets a reminder before turning them on');
set local role authenticated;
select pg_temp.sign_in(5);
select lives_ok($$ select public.save_reminder_target('android', 'token-suresh-0123456789') $$, 'an Android phone');
select ok(public.has_reminder_target('token-suresh-0123456789'), 'this phone is on');
select throws_ok($$ select public.save_reminder_target('ios', 'token-x-0123456789') $$, 'P0001', null, 'only Android and browsers');
select throws_ok($$ select public.save_reminder_target('android', '') $$, 'P0001', null, 'an address is needed');
select throws_ok($$ select public.save_reminder_target('web', 'https://10.0.0.5/x', '{"p256dh":"a","auth":"b"}') $$, 'P0001', null, 'not a push service');
select throws_ok($$ select public.save_reminder_target('web', 'https://fcm.googleapis.com.evil.example/x', '{"p256dh":"a","auth":"b"}') $$, 'P0001', null, 'not one that looks like it');
select throws_ok($$ select public.save_reminder_target('web', 'https://fcm.googleapis.com@evil.example/x', '{"p256dh":"a","auth":"b"}') $$, 'P0001', null, 'nor one hidden in a name');
select throws_ok($$ select public.save_reminder_target('web', 'https://fcm.googleapis.com/fcm/send/abc') $$, 'P0001', null, 'a browser sends its keys');
select pg_temp.sign_in(6);
select ok(not public.has_reminder_target('token-suresh-0123456789'), 'somebody else''s phone');
select lives_ok($$ select public.save_reminder_target('web', 'https://fcm.googleapis.com/fcm/send/manoj', '{"p256dh":"BKey","auth":"secret"}') $$, 'Chrome');
select pg_temp.sign_in(3);
select lives_ok($$ select public.save_reminder_target('web', 'https://updates.push.services.mozilla.com/wpush/v2/sup', '{"p256dh":"BKey","auth":"secret"}') $$, 'Firefox');
select pg_temp.sign_in(8);
select lives_ok($$ select public.save_reminder_target('web', 'https://web.push.apple.com/sup8', '{"p256dh":"BKey","auth":"secret"}') $$, 'Safari');
select pg_temp.sign_in(7);
select lives_ok($$ select public.save_reminder_target('android', 'token-ravi-0123456789') $$, 'Ravi');
select throws_ok($$ select * from private.reminder_targets $$, '42501', null, 'addresses can''t be read');
select throws_ok($$ select * from private.reminders $$, '42501', null, 'nor what was sent');
select throws_ok($$ select private.queue_reminders() $$, '42501', null, 'nor made to run');
select throws_ok($$ select * from public.admin_take_reminders(gen_random_uuid()) $$, '42501', null, 'nor taken');
reset role;
set local role anon;
select throws_ok($$ select public.save_reminder_target('android', 'token-anon-0123456789') $$, '42501', null, 'not without signing in');
reset role;

-- ---------------------------------------------------------------- before the shift (Wednesday 10 March)
select is(pg_temp.tick('2027-03-10 08:49'), null, '11 minutes before: not yet');
select is(pg_temp.tick('2027-03-10 08:50'), '5 mark_in, 6 mark_in', '10 minutes before');
select is(pg_temp.tick('2027-03-10 08:55'), null, 'never twice');
select results_eq($$ select title, body, path, ref_date from private.reminders where user_id = pg_temp.u(5) $$,
  $$ values ('Your shift starts at 9:00 am', 'Mark in when you reach Main restaurant.', '/', date '2027-03-10') $$, 'what it says');

-- ---------------------------------------------------------------- late
select pg_temp.mark('suresh', 'in', '2027-03-10 08:58', '2027-03-10', 'needs_review');
select is(pg_temp.tick('2027-03-10 09:14'), null, '14 minutes after: not yet');
select is(pg_temp.tick('2027-03-10 09:15'), '3 staff_late, 6 mark_in_late', 'the late person and their supervisor; a mark waiting for a check counts');
select results_eq($$ select title, body, path from private.reminders where user_id = pg_temp.u(3) $$,
  $$ values ('1 person hasn''t marked in', 'Main restaurant, 9:00 am: Manoj Paul', '/attendance') $$, 'what the supervisor reads');
select is(pg_temp.tick('2027-03-10 09:20'), null, 'once');

-- ---------------------------------------------------------------- after the shift
select pg_temp.mark('manoj', 'in', '2027-03-10 09:25', '2027-03-10');
select pg_temp.mark('manoj', 'out', '2027-03-10 17:05', '2027-03-10');
select is(pg_temp.tick('2027-03-10 17:29'), null, '29 minutes after the end: not yet');
select is(pg_temp.tick('2027-03-10 17:30'), '5 mark_out', 'only the one who is still in');
select is(pg_temp.tick('2027-03-10 17:35'), null, 'once');

-- ---------------------------------------------------------------- a night shift
select is(pg_temp.tick('2027-03-10 17:50'), '7 mark_in', 'the night shift');
select pg_temp.mark('ravi', 'in', '2027-03-10 17:55', '2027-03-10');
select is(pg_temp.tick('2027-03-10 18:15'), null, 'he is in');
select is(pg_temp.tick('2027-03-11 02:30'), '7 mark_out', 'it ends the next day');
select is((select ref_date from private.reminders where kind = 'mark_out' and user_id = pg_temp.u(7)), date '2027-03-10', 'for the day it started');
select pg_temp.mark('ravi', 'out', '2027-03-11 02:31', '2027-03-10');

-- a shift just after midnight: people mark in the day before
insert into public.employee_schedules (organisation_id, employee_id, shift_id, effective_from) values (pg_temp.v('org'), pg_temp.v('ravi'), pg_temp.v('midnight'), '2027-03-12');
select is(pg_temp.tick('2027-03-11 23:55'), '7 mark_in', 'told the evening before');
select pg_temp.mark('ravi', 'in', '2027-03-11 23:57', '2027-03-11');
select is(pg_temp.tick('2027-03-12 00:20'), null, 'the mark before midnight counts');
select is(pg_temp.tick('2027-03-12 08:30'), '7 mark_out', 'and the "out" is missed in the morning');

-- ---------------------------------------------------------------- too late to be of use
select is(pg_temp.tick('2027-03-12 09:05'), null, 'the "starts at" reminder isn''t sent 15 minutes late');
select is(pg_temp.tick('2027-03-12 09:31'), null, 'nor the late one');

-- ---------------------------------------------------------------- days without work
select is(pg_temp.tick('2027-03-14 08:50'), null, 'the usual day off');
insert into public.holidays (organisation_id, outlet_id, holiday_date, name) values (pg_temp.v('org'), pg_temp.v('main'), '2027-03-15', 'Festival');
select is(pg_temp.tick('2027-03-15 08:50'), null, 'a holiday');
insert into public.leave_requests (organisation_id, employee_id, outlet_id, from_date, to_date, reason, status, is_paid)
  select organisation_id, id, outlet_id, '2027-03-16', '2027-03-16', 'Home', 'approved', false from public.employees where id = pg_temp.v('suresh');
insert into public.off_days (organisation_id, employee_id, off_date) values (pg_temp.v('org'), pg_temp.v('manoj'), '2027-03-16');
select is(pg_temp.tick('2027-03-16 08:50'), null, 'leave, and a planned day off');
select is(pg_temp.tick('2027-03-16 09:15'), null, 'and nobody is told they are late');
select is(pg_temp.tick('2027-03-21 08:50'), '6 mark_in', 'a planned day off moves only that week''s');
update public.employees set date_of_leaving = '2027-03-16' where id = pg_temp.v('manoj');
select is(pg_temp.tick('2027-03-17 08:50'), '5 mark_in', 'someone who left');
update public.employees set date_of_leaving = null where id = pg_temp.v('manoj');

-- ---------------------------------------------------------------- the timings are the owner's
set local role authenticated;
select pg_temp.sign_in(1);
select throws_ok($$ update public.organisation_settings set remind_before_start_min = 1 where organisation_id = pg_temp.v('org') $$, '23514', null, 'at least 5 minutes');
update public.organisation_settings set remind_before_start_min = 30, remind_after_start_min = null where organisation_id = pg_temp.v('org');
reset role;
select is(pg_temp.tick('2027-03-18 08:30'), '5 mark_in, 6 mark_in', '30 minutes before');
select is(pg_temp.tick('2027-03-18 09:15'), null, 'late reminders are switched off');
update public.organisation_settings set remind_before_start_min = 10, remind_after_start_min = 15 where organisation_id = pg_temp.v('org');

-- ---------------------------------------------------------------- several late, and a supervisor who is late too
update public.employees set user_id = null where id = pg_temp.v('suresh');
update public.employees set user_id = pg_temp.u(3) where id = pg_temp.v('suresh');
select is(pg_temp.tick('2027-03-19 09:15'), '3 mark_in_late, 3 staff_late, 6 mark_in_late', 'both kinds for the supervisor');
select is((select body from private.reminders where user_id = pg_temp.u(3) and kind = 'staff_late' and ref_date = '2027-03-19'), 'Main restaurant, 9:00 am: Manoj Paul', 'without themselves');
update public.employees set user_id = pg_temp.u(5) where id = pg_temp.v('suresh');

-- ---------------------------------------------------------------- overtime
insert into public.ot_requests (id, organisation_id, employee_id, outlet_id, work_date, minutes, reason, status, requested_by)
  select 'f5000000-0000-0000-0000-0000000000a1', organisation_id, id, outlet_id, '2027-03-18', 90, 'Party', 'requested', pg_temp.u(1) from public.employees where id = pg_temp.v('suresh');
select is(pg_temp.tick('2027-03-19 11:00'), null, 'waiting');
select pg_temp.now_is('2027-03-19 11:02');
update public.ot_requests set status = 'approved', decided_minutes = 60, decided_by = pg_temp.u(1), decided_at = private.mark_time() where id = 'f5000000-0000-0000-0000-0000000000a1';
select is(pg_temp.tick('2027-03-19 11:05'), '5 ot_decided', 'approved');
select results_eq($$ select title, body, path from private.reminders where kind = 'ot_decided' $$,
  $$ values ('Overtime approved', '60 minutes on 18 Mar 2027', '/my/attendance') $$, 'what it says');
update public.ot_requests set status = 'rejected', decided_minutes = null, decided_at = '2027-03-19 11:06+05:30' where id = 'f5000000-0000-0000-0000-0000000000a1';
select is(pg_temp.tick('2027-03-19 11:10'), '5 ot_decided', 'a changed decision is told');
select is(pg_temp.tick('2027-03-19 11:11'), null, 'once');
update public.ot_requests set status = 'approved', decided_minutes = 90, decided_at = '2027-03-19 11:12+05:30' where id = 'f5000000-0000-0000-0000-0000000000a1';
select is(pg_temp.tick('2027-03-19 11:15'), '5 ot_decided', 'approved again: the last message is the right one');

-- ---------------------------------------------------------------- sending
update private.reminders set status = 'sent';
insert into private.app_settings (key, value) values ('functions_url', 'http://127.0.0.1:9') on conflict (key) do update set value = excluded.value;
select pg_temp.now_is('2027-03-19 11:20');
delete from private.app_settings where key = 'vapid_keys';
select is(public.reminder_key(), null, 'no key for browsers yet');
select ok(private.send_reminders() is not null, 'so the function is called to make one');
select set_config('test.token', (select token::text from private.job_tokens where job = 'reminders'), true);
set local role service_role;
select throws_ok($$ select public.admin_browser_keys(gen_random_uuid()) $$, '42501', null, 'a wrong token gets no keys');
select is(public.admin_browser_keys(pg_temp.v('token')), null, 'none yet');
select is(public.admin_browser_keys(pg_temp.v('token'), '{"publicKey":"BPublic","privateKey":"P"}'), '{"publicKey":"BPublic","privateKey":"P"}', 'the first pair is kept');
select is(public.admin_browser_keys(pg_temp.v('token'), '{"publicKey":"BOther","privateKey":"O"}'), '{"publicKey":"BPublic","privateKey":"P"}', 'and never replaced');
set local role authenticated;
select is(public.reminder_key(), 'BPublic', 'a browser gets the public one');
select throws_ok($$ select public.admin_browser_keys(gen_random_uuid()) $$, '42501', null, 'people can''t ask for the pair');
select throws_ok($$ select * from private.app_settings $$, '42501', null, 'nor read it');
reset role;
delete from private.job_tokens;
select is(private.send_reminders(), null, 'nothing due: nobody is called');
select pg_temp.now_is('2027-03-22 08:50');
select ok(private.send_reminders() is not null, 'the function is called');
select set_config('test.token', (select token::text from private.job_tokens where job = 'reminders'), true);
set local role service_role;
select throws_ok($$ select * from public.admin_take_reminders(gen_random_uuid()) $$, '42501', null, 'a wrong token');
select results_eq($$ select x ->> 'platform', x ->> 'address', x -> 'web_keys' ->> 'auth', x ->> 'title' from jsonb_array_elements(public.admin_take_reminders(pg_temp.v('token'))) x order by x ->> 'address' $$,
  $$ values ('web', 'https://fcm.googleapis.com/fcm/send/manoj', 'secret', 'Your shift starts at 9:00 am'),
            ('android', 'token-suresh-0123456789', null, 'Your shift starts at 9:00 am') $$, 'one for each device');
select is(public.admin_take_reminders(pg_temp.v('token')), '[]', 'taken once');
reset role;
select set_config('test.r5', (select id::text from private.reminders where user_id = pg_temp.u(5) and status = 'sending'), true),
  set_config('test.r6', (select id::text from private.reminders where user_id = pg_temp.u(6) and status = 'sending'), true);
set local role service_role;
select public.admin_reminders_sent(pg_temp.v('token'), array[pg_temp.v('r5'), pg_temp.v('r6')], array[pg_temp.v('r5')], array['https://fcm.googleapis.com/fcm/send/manoj']);
reset role;
select results_eq($$ select right(user_id::text, 1), status from private.reminders where ref_date = '2027-03-22' order by 1 $$,
  $$ values ('5', 'sent'), ('6', 'failed') $$, 'what became of them');
select is((select count(*)::int from private.reminder_targets where user_id = pg_temp.u(6)), 0, 'a browser that is gone is forgotten');

-- one that couldn't be handed over in time isn't sent later
insert into private.reminders (organisation_id, user_id, kind, ref_date, title, body, path, created_at)
  values (pg_temp.v('org'), pg_temp.u(5), 'mark_in', '2027-03-23', 'x', 'x', '/', private.mark_time() - interval '16 minutes');
set local role service_role;
select is(public.admin_take_reminders(pg_temp.v('token')), '[]', 'too old');
reset role;
insert into private.reminders (organisation_id, user_id, kind, ref_date, title, body, path, created_at)
  values (pg_temp.v('org'), pg_temp.u(5), 'mark_in', '2027-01-01', 'x', 'x', '/', private.mark_time() - interval '31 days');
select private.queue_reminders();
select is((select count(*)::int from private.reminders where ref_date = '2027-01-01'), 0, 'kept for 30 days');

-- ---------------------------------------------------------------- passing the phone on, and turning them off
set local role authenticated;
select pg_temp.sign_in(6);
select public.save_reminder_target('android', 'token-suresh-0123456789');
select ok(public.has_reminder_target('token-suresh-0123456789'), 'the phone is Manoj''s now');
select pg_temp.sign_in(5);
select ok(not public.has_reminder_target('token-suresh-0123456789'), 'not Suresh''s');
select public.remove_reminder_target('token-suresh-0123456789');
select pg_temp.sign_in(6);
select ok(public.has_reminder_target('token-suresh-0123456789'), 'and Suresh can''t turn it off');
select public.remove_reminder_target('token-suresh-0123456789');
select ok(not public.has_reminder_target('token-suresh-0123456789'), 'turned off');
select public.save_reminder_target('android', 'token-many-012345678-' || n) from generate_series(1, 12) n;
reset role;
select is((select count(*)::int from private.reminder_targets where user_id = pg_temp.u(6)), 10, 'at most ten devices');

select * from finish();
rollback;
