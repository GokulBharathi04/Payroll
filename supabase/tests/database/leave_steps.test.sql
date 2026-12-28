-- Leave in two steps: the outlet's manager or supervisor first, then payroll or the owner. "Today" is Wed 10 Mar 2027.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f6000000-0000-0000-0000-00000000000' || n)::uuid, 'ls-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 9) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f6000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2027-03-10'::date $$;
create function pg_temp.ask(k text, d date) returns void language sql as $$
  select set_config('test.' || k, public.request_leave(d, d, 'Need ' || k)::text, true) $$;
create function pg_temp.state(k text) returns text language sql security definer as $$
  select status || '/' || outlet_step from public.leave_requests where id = pg_temp.v(k) $$;
create function pg_temp.waits(k text) returns text language sql as $$
  select waits_for || '/' || can_review from public.leave_waiting(pg_temp.v('org')) where id = pg_temp.v(k) $$;

-- 1 owner, 2 manager (main), 3 supervisor (main) who is also Arun, 4 other owner, 5 payroll, 6 employee Suresh (main),
-- 7 supervisor (beach), 8 employee Ravi (beach), 9 front desk
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Leave kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.arun', (select id::text from public.employees where full_name = 'Arun Das'), true);
select set_config('test.ravi', (select id::text from public.employees where full_name = 'Ravi Shankar'), true);
select set_config('test.manoj', (select id::text from public.employees where full_name = 'Manoj Paul'), true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), pg_temp.u(2), 'manager'), (pg_temp.v('org'), pg_temp.u(3), 'supervisor'), (pg_temp.v('org'), pg_temp.u(5), 'payroll'),
  (pg_temp.v('org'), pg_temp.u(7), 'supervisor'), (pg_temp.v('org'), pg_temp.u(9), 'front_desk');
insert into public.member_outlets (organisation_id, user_id, outlet_id) values
  (pg_temp.v('org'), pg_temp.u(2), pg_temp.v('main')), (pg_temp.v('org'), pg_temp.u(3), pg_temp.v('main')), (pg_temp.v('org'), pg_temp.u(7), pg_temp.v('beach'));
update public.employees set user_id = pg_temp.u(3), outlet_id = pg_temp.v('main') where id = pg_temp.v('arun');
update public.employee_assignments set outlet_id = pg_temp.v('main') where employee_id = pg_temp.v('arun');
update public.employees set user_id = pg_temp.u(6) where id = pg_temp.v('suresh');
update public.employees set user_id = pg_temp.u(8) where id = pg_temp.v('ravi');
set local role authenticated;

-- a shift, so that approved leave today would show on the day
select set_config('test.day', public.save_shift(null, pg_temp.v('org'), null, 'Day', '09:00', '18:00', 60, 10, 240, true)::text, true);
select public.set_schedule(pg_temp.v('suresh'), pg_temp.v('day'), '2027-03-01', 0);

-- the usual way: outlet, then payroll
select pg_temp.sign_in(6);
select pg_temp.ask('a', '2027-03-09');
select is(pg_temp.state('a'), 'requested/waiting', 'a new request waits for the outlet');
select is(pg_temp.waits('a'), 'outlet/false', 'the employee sees that');
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'but can''t answer it');
select pg_temp.sign_in(5);
select is(pg_temp.waits('a'), 'outlet/false', 'payroll sees whom it waits for');
select throws_ok($$ select public.decide_leave(pg_temp.v('a'), true, true, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'and can''t approve first');
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'or take the first step');
select pg_temp.sign_in(1);
select throws_ok($$ select public.decide_leave(pg_temp.v('a'), true, true, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'nor can the owner');
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'who isn''t the outlet''s manager');
select pg_temp.sign_in(7);
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'another outlet''s supervisor can''t');
select is((select count(*)::int from public.leave_waiting(pg_temp.v('org'))), 0, 'and doesn''t see it');
select pg_temp.sign_in(9);
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'the front desk can''t');
select pg_temp.sign_in(4);
select throws_ok($$ select public.review_leave(pg_temp.v('a'), true, null) $$, '42501', null, 'nor another organisation');
select is((select count(*)::int from public.leave_waiting(pg_temp.v('org'))), 0, 'which sees nothing');
select pg_temp.sign_in(3);
select is(pg_temp.waits('a'), 'outlet/true', 'the outlet''s supervisor can answer');
select throws_ok($$ select public.review_leave(pg_temp.v('a'), null, null) $$, 'P0001', 'Approve it or refuse it', 'with yes or no');
select throws_ok($$ select public.decide_leave(pg_temp.v('a'), true, true, null) $$, '42501', null, 'but not give the final approval');
select lives_ok($$ select public.review_leave(pg_temp.v('a'), true, ' Quiet week ') $$, 'approves');
select is(pg_temp.state('a'), 'requested/approved', 'it still waits');
select is((select outlet_step_by = pg_temp.u(3) and outlet_step_at is not null and outlet_step_note = 'Quiet week' from public.leave_requests where id = pg_temp.v('a')), true, 'who and why are kept');
select is((select count(*)::int from public.attendance_days where employee_id = pg_temp.v('suresh') and status like '%leave'), 0, 'no day changes yet');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_leave(pg_temp.v('a'), false, null) $$, 'P0001', 'The outlet has already approved this', 'the second to answer is told');
select is(pg_temp.waits('a'), 'payroll/false', 'now it waits for payroll');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_leave(pg_temp.v('a'), true, true, null) $$, 'payroll approves');
select is(pg_temp.state('a'), 'approved/approved', 'and it is done');
select is((select status from public.attendance_days where employee_id = pg_temp.v('suresh') and work_date = '2027-03-09'), 'paid_leave', 'the day is paid leave now');
select lives_ok($$ select public.decide_leave(pg_temp.v('a'), true, false, null) $$, 'paid can become unpaid without the outlet');
select lives_ok($$ select public.decide_leave(pg_temp.v('a'), false, null, 'Busy') $$, 'or be taken back');
select lives_ok($$ select public.decide_leave(pg_temp.v('a'), true, true, null) $$, 'and given again');
select pg_temp.sign_in(3);
select throws_ok($$ select public.review_leave(pg_temp.v('a'), false, null) $$, 'P0001', 'This request is already approved', 'the outlet can''t undo it');

-- refused at the outlet
select pg_temp.sign_in(6);
select pg_temp.ask('b', '2027-03-16');
select pg_temp.sign_in(2);
select lives_ok($$ select public.review_leave(pg_temp.v('b'), false, 'Wedding that day') $$, 'a manager refuses');
select is(pg_temp.state('b'), 'rejected/refused', 'which ends it');
select pg_temp.sign_in(1);
select throws_ok($$ select public.decide_leave(pg_temp.v('b'), true, true, null) $$, 'P0001', 'The outlet didn''t approve this. They can ask again.', 'the owner can''t approve it after that');
select throws_ok($$ select public.record_leave(pg_temp.v('suresh'), '2027-03-15', '2027-03-16', true, 'Anyway') $$, 'P0001', 'The outlet hasn''t agreed to leave on these days. They can ask again.', 'or record it instead');
select lives_ok($$ select public.cancel_leave(public.record_leave(pg_temp.v('suresh'), '2027-03-15', '2027-03-15', true, 'Another day')) $$, 'other days can be recorded');
select pg_temp.sign_in(6);
select lives_ok($$ select pg_temp.ask('b2', '2027-03-16') $$, 'the employee can ask again');
select lives_ok($$ select public.cancel_leave(pg_temp.v('b2')) $$, 'and take it back');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_leave(pg_temp.v('b2'), true, null) $$, 'P0001', 'This request is already cancelled', 'then there is nothing to answer');

-- payroll refuses before the outlet has answered
select pg_temp.sign_in(6);
select pg_temp.ask('c', '2027-03-17');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_leave(pg_temp.v('c'), false, null, 'No') $$, 'payroll can refuse early');
select throws_ok($$ select public.decide_leave(pg_temp.v('c'), true, true, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'but not turn that into a yes');
select throws_ok($$ select public.record_leave(pg_temp.v('suresh'), '2027-03-17', '2027-03-17', true, 'Anyway') $$, 'P0001', 'The outlet hasn''t agreed to leave on these days. They can ask again.', 'or record it instead');

-- from a manager or supervisor: straight to payroll
select pg_temp.sign_in(3);
select pg_temp.ask('d', '2027-03-18');
select is(pg_temp.waits('d'), 'payroll/false', 'a supervisor''s own request goes to payroll');
select throws_ok($$ select public.review_leave(pg_temp.v('d'), true, null) $$, '42501', null, 'they can''t approve it');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_leave(pg_temp.v('d'), true, null) $$, '42501', null, 'and no other manager has to');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_leave(pg_temp.v('d'), true, true, null) $$, 'payroll decides');
select is(pg_temp.state('d'), 'approved/not_needed', 'without the first step');

-- moved to another outlet before the leave: the new outlet answers
select pg_temp.sign_in(6);
select pg_temp.ask('m1', '2027-03-26');
select pg_temp.ask('m2', '2027-03-12');
select pg_temp.ask('m3', '2027-03-27');
select pg_temp.sign_in(2);
select public.review_leave(pg_temp.v('m3'), true, null);
select pg_temp.sign_in(1);
select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), '2027-03-20', 'Short of staff');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_leave(pg_temp.v('m1'), true, null) $$, '42501', null, 'the old outlet no longer answers');
select is(pg_temp.waits('m2'), 'outlet/true', 'but does for leave before the move');
select pg_temp.sign_in(7);
select is(pg_temp.waits('m1'), 'outlet/true', 'the new outlet does');
select lives_ok($$ select public.review_leave(pg_temp.v('m1'), true, null) $$, 'and approves');
select pg_temp.sign_in(5);
select is(pg_temp.waits('m3'), 'payroll/false', 'an answer already given stands');

-- the last supervisor of an outlet goes while a request waits
select pg_temp.sign_in(8);
select pg_temp.ask('e', '2027-03-19');
select is(pg_temp.waits('e'), 'outlet/false', 'waits for the beach supervisor');
reset role;
update public.employees set user_id = pg_temp.u(7), is_active = false, date_of_leaving = '2027-03-09' where id = pg_temp.v('manoj');
set local role authenticated;
select is(pg_temp.waits('e'), 'payroll/false', 'someone who has left isn''t waited for');
select pg_temp.sign_in(7);
select throws_ok($$ select public.review_leave(pg_temp.v('e'), true, null) $$, '42501', null, 'and can''t answer');
reset role;
update public.employees set user_id = null, is_active = true, date_of_leaving = null where id = pg_temp.v('manoj');
delete from public.member_outlets where user_id = pg_temp.u(7);
set local role authenticated;
select pg_temp.sign_in(5);
select is(pg_temp.waits('e'), 'payroll/false', 'nor someone who lost the outlet');
select lives_ok($$ select public.decide_leave(pg_temp.v('e'), false, null, 'No') $$, 'payroll decides');
select is(pg_temp.state('e'), 'rejected/not_needed', 'on its own');
select lives_ok($$ select public.decide_leave(pg_temp.v('e'), true, false, null) $$, 'and can change its mind');

-- someone who is both the outlet's manager and payroll answers once
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values (pg_temp.v('org'), pg_temp.u(2), 'payroll');
set local role authenticated;
select pg_temp.sign_in(6);
select pg_temp.ask('f', '2027-03-11');
select pg_temp.sign_in(2);
select lives_ok($$ select public.decide_leave(pg_temp.v('f'), true, true, null) $$, 'a manager who also runs payroll decides in one go');

-- recorded by payroll: nobody asked, so one step, though Manoj's outlet has a manager
select pg_temp.sign_in(5);
select set_config('test.g', public.record_leave(pg_temp.v('manoj'), '2027-03-24', '2027-03-24', true, 'Told us by phone')::text, true);
select lives_ok($$ select public.decide_leave(pg_temp.v('g'), false, null, 'Came to work') $$, 'recorded leave can be taken back');
select lives_ok($$ select public.decide_leave(pg_temp.v('g'), true, true, null) $$, 'and given again');
select lives_ok($$ select public.decide_leave(pg_temp.v('g'), true, false, null) $$, 'or made unpaid');

select throws_ok($$ update public.leave_requests set outlet_step = 'approved' $$, '42501', null, 'nobody writes the step by hand');
set local role anon;
select throws_ok($$ select public.review_leave(gen_random_uuid(), true, null) $$, '42501', null, 'not without signing in');
select throws_ok($$ select * from public.leave_waiting(gen_random_uuid()) $$, '42501', null, 'nor reading');
reset role;
select * from finish();
rollback;
