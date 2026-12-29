-- Overtime an employee asks for: the outlet's manager or supervisor first, then payroll or the owner. "Today" is Wed 10 Mar 2027.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f7000000-0000-0000-0000-00000000000' || n)::uuid, 'eo-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 9) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f7000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2027-03-10'::date $$;
create function pg_temp.ask(k text, d date) returns void language sql as $$
  select set_config('test.' || k, public.request_my_ot(d, 90, 'Need ' || k)::text, true) $$;
create function pg_temp.state(k text) returns text language sql security definer as $$
  select status || '/' || outlet_step from public.ot_requests where id = pg_temp.v(k) $$;
create function pg_temp.waits(k text) returns text language sql as $$
  select waits_for || '/' || can_review from public.ot_waiting(pg_temp.v('org')) where id = pg_temp.v(k) $$;

-- 1 owner, 2 manager (main), 3 supervisor (main) who is also Arun, 4 other owner, 5 payroll, 6 employee Suresh (main),
-- 7 supervisor (beach), 8 employee Ravi (beach), 9 front desk
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Overtime kitchen', 'KL')::text, true);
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

-- the usual way: outlet, then payroll
select pg_temp.sign_in(6);
select pg_temp.ask('a', '2027-03-09');
select is(pg_temp.state('a'), 'requested/waiting', 'a new request waits for the outlet');
select is((select employee_id = pg_temp.v('suresh') and outlet_id = pg_temp.v('main') and minutes = 90 and requested_by = pg_temp.u(6) from public.ot_requests where id = pg_temp.v('a')), true, 'for themselves, where they work that day');
select is(pg_temp.waits('a'), 'outlet/false', 'the employee sees whom it waits for');
select throws_ok($$ select public.review_ot(pg_temp.v('a'), true, null) $$, '42501', null, 'but can''t answer it');
select throws_ok($$ select public.decide_ot(pg_temp.v('a'), true, 90, null) $$, '42501', null, 'or approve it');
select throws_ok($$ select public.request_ot(pg_temp.v('ravi'), '2027-03-09', 60, 'For Ravi') $$, '42501', null, 'or ask for someone else');
select throws_like($$ select public.request_my_ot('2027-03-09', 30, 'Again') $$, 'There is already an overtime request%', 'one request a day');
select throws_ok($$ select public.request_my_ot('2027-03-08', 0, 'x') $$, 'P0001', 'Overtime is between 1 minute and 16 hours', 'the time has to make sense');
select throws_ok($$ select public.request_my_ot('2027-03-08', 60, ' ') $$, 'P0001', 'Give the reason', 'and a reason');
select throws_ok($$ select public.request_my_ot(null, 60, 'x') $$, 'P0001', 'Give the date', 'and a day');
select throws_ok($$ select public.request_my_ot('2027-04-30', 60, 'x') $$, 'P0001', 'Choose a date in the next month', 'not far ahead');
select throws_ok($$ select public.request_my_ot('2027-01-30', 60, 'x') $$, 'PR002', null, 'or long ago');
select pg_temp.sign_in(5);
select is(pg_temp.waits('a'), 'outlet/false', 'payroll sees whom it waits for');
select throws_ok($$ select public.decide_ot(pg_temp.v('a'), true, 90, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'and can''t approve first');
select throws_ok($$ select public.review_ot(pg_temp.v('a'), true, null) $$, '42501', null, 'or take the first step');
select throws_ok($$ select public.request_my_ot('2027-03-09', 60, 'x') $$, '42501', 'Only employees can request their own overtime', 'someone who isn''t an employee can''t ask');
select pg_temp.sign_in(1);
select throws_ok($$ select public.decide_ot(pg_temp.v('a'), true, 90, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'nor can the owner');
select pg_temp.sign_in(7);
select throws_ok($$ select public.review_ot(pg_temp.v('a'), true, null) $$, '42501', null, 'another outlet''s supervisor can''t');
select is((select count(*)::int from public.ot_waiting(pg_temp.v('org'))), 0, 'and doesn''t see it');
select pg_temp.sign_in(9);
select throws_ok($$ select public.review_ot(pg_temp.v('a'), true, null) $$, '42501', null, 'the front desk can''t');
select pg_temp.sign_in(4);
select throws_ok($$ select public.review_ot(pg_temp.v('a'), true, null) $$, '42501', null, 'nor another organisation');
select is((select count(*)::int from public.ot_waiting(pg_temp.v('org'))), 0, 'which sees nothing');
select pg_temp.sign_in(3);
select is(pg_temp.waits('a'), 'outlet/true', 'the outlet''s supervisor can answer');
select throws_ok($$ select public.review_ot(pg_temp.v('a'), null, null) $$, 'P0001', 'Approve it or refuse it', 'with yes or no');
select throws_ok($$ select public.cancel_ot(pg_temp.v('a')) $$, '42501', null, 'but not cancel it');
select lives_ok($$ select public.review_ot(pg_temp.v('a'), true, ' Big party ') $$, 'approves');
select is(pg_temp.state('a'), 'requested/approved', 'it still waits');
select is((select outlet_step_by = pg_temp.u(3) and outlet_step_at is not null and outlet_step_note = 'Big party' and decided_at is null from public.ot_requests where id = pg_temp.v('a')), true, 'who and why are kept');
select throws_ok($$ select public.decide_ot(pg_temp.v('a'), true, 90, null) $$, '42501', null, 'the final approval isn''t theirs');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_ot(pg_temp.v('a'), false, null) $$, 'P0001', 'The outlet has already approved this', 'the second to answer is told');
select is(pg_temp.waits('a'), 'payroll/false', 'now it waits for payroll');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_ot(pg_temp.v('a'), true, 60, null) $$, 'payroll approves an hour');
select is(pg_temp.state('a'), 'approved/approved', 'and it is done');
select is((select decided_minutes from public.ot_requests where id = pg_temp.v('a')), 60, 'with the time payroll gave');
select lives_ok($$ select public.decide_ot(pg_temp.v('a'), false, null, 'Changed') $$, 'payroll can take it back');
select lives_ok($$ select public.decide_ot(pg_temp.v('a'), true, 90, null) $$, 'and give it again');
select pg_temp.sign_in(6);
select throws_ok($$ select public.cancel_ot(pg_temp.v('a')) $$, 'P0001', 'This request is already approved', 'the employee can''t cancel it after that');

-- refused at the outlet
select pg_temp.ask('b', '2027-03-16');
select pg_temp.sign_in(2);
select lives_ok($$ select public.review_ot(pg_temp.v('b'), false, 'Not needed') $$, 'a manager refuses');
select is(pg_temp.state('b'), 'rejected/refused', 'which ends it');
select is((select decided_by = pg_temp.u(2) and decided_at is not null from public.ot_requests where id = pg_temp.v('b')), true, 'and counts as the decision, so the employee is told');
select pg_temp.sign_in(1);
select throws_ok($$ select public.decide_ot(pg_temp.v('b'), true, 90, null) $$, 'P0001', 'The outlet didn''t approve this. They can ask again.', 'the owner can''t approve it after that');
select throws_ok($$ select public.request_ot(pg_temp.v('suresh'), '2027-03-16', 90, 'Anyway') $$, 'P0001', 'The outlet hasn''t agreed to overtime on this day. They can ask again.', 'or ask for them instead');
select lives_ok($$ select public.cancel_ot(public.request_ot(pg_temp.v('suresh'), '2027-03-15', 90, 'Stock count')) $$, 'other days are fine');
select pg_temp.sign_in(2);
select lives_ok($$ select public.cancel_ot(public.request_ot(pg_temp.v('suresh'), '2027-03-16', 30, 'Needed after all')) $$, 'the outlet''s manager can change their mind');
select pg_temp.sign_in(6);
select lives_ok($$ select pg_temp.ask('b2', '2027-03-16') $$, 'the employee can ask again');
select lives_ok($$ select public.cancel_ot(pg_temp.v('b2')) $$, 'and take it back');
select pg_temp.sign_in(2);
select throws_ok($$ select public.review_ot(pg_temp.v('b2'), true, null) $$, 'P0001', 'This request is already cancelled', 'then there is nothing to answer');

-- refused by payroll before the outlet has answered
select pg_temp.sign_in(6);
select pg_temp.ask('c', '2027-03-17');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_ot(pg_temp.v('c'), false, null, 'No') $$, 'payroll can refuse early');
select throws_ok($$ select public.decide_ot(pg_temp.v('c'), true, 90, null) $$, 'P0001', 'The outlet''s manager or supervisor has to approve this first', 'but not turn that into a yes');

-- or cancels it to ask again without the outlet
select pg_temp.sign_in(6);
select pg_temp.ask('c2', '2027-03-22');
select pg_temp.sign_in(5);
select throws_ok($$ select public.cancel_ot(pg_temp.v('c2')) $$, 'P0001', 'The outlet hasn''t answered this yet. Choose Don''t approve instead.', 'payroll can''t cancel it past the outlet');
select pg_temp.sign_in(2);
select public.review_ot(pg_temp.v('c2'), true, null);
select pg_temp.sign_in(5);
select lives_ok($$ select public.cancel_ot(pg_temp.v('c2')) $$, 'but can once the outlet has answered');

-- asked for by a manager: no first step, and the employee can't cancel it
select pg_temp.sign_in(2);
select set_config('test.r', public.request_ot(pg_temp.v('suresh'), '2027-03-18', 60, 'Festival')::text, true);
select is(pg_temp.waits('r'), 'payroll/false', 'a manager''s request goes straight to payroll');
select is(pg_temp.state('r'), 'requested/not_needed', 'without the outlet''s step');
select throws_ok($$ select public.review_ot(pg_temp.v('r'), true, null) $$, 'P0001', 'This request doesn''t need the outlet''s answer', 'there is nothing for the outlet to answer');
select pg_temp.sign_in(6);
select throws_ok($$ select public.cancel_ot(pg_temp.v('r')) $$, '42501', null, 'the employee can''t cancel it');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_ot(pg_temp.v('r'), true, null, null) $$, 'payroll approves it as before');

-- a supervisor's own: straight to payroll
select pg_temp.sign_in(3);
select pg_temp.ask('d', '2027-03-18');
select is(pg_temp.waits('d'), 'payroll/false', 'a supervisor''s own request goes to payroll');
select throws_ok($$ select public.review_ot(pg_temp.v('d'), true, null) $$, '42501', null, 'they can''t approve it');
select pg_temp.sign_in(5);
select lives_ok($$ select public.decide_ot(pg_temp.v('d'), true, null, null) $$, 'payroll decides');
select is(pg_temp.state('d'), 'approved/not_needed', 'without the first step');

-- helping out at another outlet, or moved: the outlet they work at that day answers
select pg_temp.sign_in(6);
select pg_temp.ask('m1', '2027-03-26');
select pg_temp.ask('m2', '2027-03-12');
select pg_temp.sign_in(1);
select public.transfer_employee(pg_temp.v('suresh'), pg_temp.v('beach'), '2027-03-20', 'Short of staff');
select pg_temp.sign_in(2);
select is(pg_temp.waits('m2'), 'outlet/true', 'the old outlet answers for a day before the move');
select throws_ok($$ select public.review_ot(pg_temp.v('m1'), true, null) $$, '42501', null, 'but not after it');
select pg_temp.sign_in(7);
select lives_ok($$ select public.review_ot(pg_temp.v('m1'), true, null) $$, 'the new outlet does');

-- nobody at the outlet can answer: payroll alone
select pg_temp.sign_in(8);
select pg_temp.ask('e', '2027-03-19');
select is(pg_temp.waits('e'), 'outlet/false', 'waits for the beach supervisor');
reset role;
delete from public.member_outlets where user_id = pg_temp.u(7);
set local role authenticated;
select pg_temp.sign_in(5);
select is(pg_temp.waits('e'), 'payroll/false', 'until nobody has the outlet');
select lives_ok($$ select public.decide_ot(pg_temp.v('e'), true, null, null) $$, 'then payroll decides');
select is(pg_temp.state('e'), 'approved/not_needed', 'on its own');

-- someone who is both the outlet's manager and payroll answers once
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values (pg_temp.v('org'), pg_temp.u(2), 'payroll');
set local role authenticated;
select pg_temp.sign_in(6);
select pg_temp.ask('f', '2027-03-11');
select pg_temp.sign_in(2);
select lives_ok($$ select public.decide_ot(pg_temp.v('f'), true, null, null) $$, 'a manager who also runs payroll decides in one go');

select throws_ok($$ update public.ot_requests set outlet_step = 'approved' $$, '42501', null, 'nobody writes the step by hand');
set local role anon;
select throws_ok($$ select public.request_my_ot('2027-03-09', 60, 'x') $$, '42501', null, 'not without signing in');
select throws_ok($$ select public.review_ot(gen_random_uuid(), true, null) $$, '42501', null, 'nor answering');
select throws_ok($$ select * from public.ot_waiting(gen_random_uuid()) $$, '42501', null, 'nor reading');
reset role;
select * from finish();
rollback;
