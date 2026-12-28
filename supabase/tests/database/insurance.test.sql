-- Group insurance: policies, who is covered, the cost by outlet, the renewal reminder, and who can see it.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f7000000-0000-0000-0000-00000000000' || n)::uuid, 'in-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 6) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f7000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.now_is(t text) returns void language sql as $$ select set_config('test.now', t || '+05:30', true) $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (current_setting('test.now')::timestamptz at time zone 'Asia/Kolkata')::date $$;
create or replace function private.mark_time() returns timestamptz language sql stable set search_path = '' as $$
  select current_setting('test.now')::timestamptz $$;
create function pg_temp.policy(p_id uuid, p_from date, p_to date, p_premium numeric, p_kind text default 'group_health') returns uuid language sql as $$
  select public.save_insurance_policy(p_id, pg_temp.v('org'), 'Star Health', 'GH-1', p_kind, 200000, p_premium, p_from, p_to, null, null) $$;
create function pg_temp.reminders() returns int language plpgsql as $$ begin
  perform private.queue_reminders(); return (select count(*) from private.reminders where kind = 'insurance_renewal'); end $$;
select pg_temp.now_is('2027-03-10 12:00');

-- 1 owner, 2 payroll, 3 manager, 4 other owner, 5 front desk, 6 employee Suresh
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select public.load_sample_data(pg_temp.v('other'));
select set_config('test.other_emp', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Cover kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.main', (select id::text from public.outlets where name = 'Main restaurant'), true);
select set_config('test.beach', (select id::text from public.outlets where name = 'Beach road outlet'), true);
select set_config('test.suresh', (select id::text from public.employees where full_name = 'Suresh Babu'), true);
select set_config('test.manoj', (select id::text from public.employees where full_name = 'Manoj Paul'), true);
select set_config('test.ravi', (select id::text from public.employees where full_name = 'Ravi Shankar'), true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values (pg_temp.v('org'), pg_temp.u(2), 'payroll'),
  (pg_temp.v('org'), pg_temp.u(3), 'manager'), (pg_temp.v('org'), pg_temp.u(5), 'front_desk');
update public.employees set user_id = pg_temp.u(6) where id = pg_temp.v('suresh');

-- policies
select pg_temp.sign_in(2);
set local role authenticated;
select set_config('test.p', pg_temp.policy(null, '2027-01-01', '2027-12-31', 36500)::text, true);
select throws_ok($$ select pg_temp.policy(null, '2027-12-31', '2027-01-01', 1) $$, 'P0001', 'The policy ends before it starts', 'dates in order');
select throws_ok($$ select pg_temp.policy(null, '2027-01-01', '2027-12-31', -1) $$, 'P0001', 'The premium can''t be negative', 'no negative premium');
select throws_ok($$ select public.save_insurance_policy(null, pg_temp.v('org'), ' ', null, 'group_health', null, 1, '2027-01-01', '2027-12-31', null, null) $$, 'P0001', 'Give the insurer''s name', 'an insurer');
select throws_ok($$ select public.save_insurance_policy(null, pg_temp.v('org'), 'Star', null, 'group_health', null, 1, '2027-01-01', '2027-12-31', null, pg_temp.v('other') || '/insurance/x.pdf') $$,
  'P0001', 'Upload the file again', 'only a file of this organisation');
select throws_ok($$ insert into public.insurance_policies (organisation_id, insurer, kind, premium, period_from, period_to) values (pg_temp.v('org'), 'x', 'other', 1, '2027-01-01', '2027-01-02') $$, '42501', null, 'written only by functions');

-- who is covered: Suresh (main) all year, Manoj (main) and Ravi (beach) from March
select is(public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('suresh')], '2027-01-01'), 1, 'one person added');
select is(public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('suresh'), pg_temp.v('manoj'), pg_temp.v('ravi')], '2027-03-01'), 2, 'those already covered are left alone');
select throws_ok($$ select public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('other_emp')], '2027-01-01') $$, 'P0001', 'Choose people from this organisation', 'nobody from another organisation');
select throws_ok($$ select public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('ravi')], '2028-01-01') $$, 'P0001', 'The cover must be within the policy, 01 Jan 2027 to 31 Dec 2027', 'within the policy');
select throws_ok($$ select pg_temp.policy(pg_temp.v('p'), '2027-02-01', '2027-12-31', 36500) $$, 'P0001', 'Someone is covered outside these dates. Change their cover first.', 'the policy keeps its covers');
select set_config('test.c_ravi', (select id::text from public.insurance_covers where employee_id = pg_temp.v('ravi')), true);
select lives_ok($$ select public.save_insurance_cover(pg_temp.v('c_ravi'), '2027-03-01', '2027-03-10', 100000, 'M-9', 'Latha', 'Wife', 100) $$, 'a cover is edited and ended');
select is((select nominee_name || ' ' || premium_share from public.insurance_covers where id = pg_temp.v('c_ravi')), 'Latha 100.00', 'and saved');
select is(public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('ravi')], '2027-03-05'), 0, 'not covered twice on a day');
select is(public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('ravi')], '2027-04-01'), 1, 'but again later');
select throws_ok($$ select public.save_insurance_cover(pg_temp.v('c_ravi'), '2027-03-01', '2027-04-10', null, null, null, null, null) $$, 'P0001', 'This person is already covered on some of these days', 'an edit can''t overlap either');
select lives_ok($$ select public.delete_insurance_cover((select id from public.insurance_covers where employee_id = pg_temp.v('ravi') and covered_from = '2027-04-01')) $$, 'a cover can be deleted');

-- cost in March: 36,500 a year is 100 a day, 3,100 for March. Ravi's own share is 100 for his 10 days.
-- The other 36,400 is by the day: 3,091.51, split equally by days between Suresh and Manoj (31 each).
select results_eq($$ select outlet_id, people, cost from public.insurance_cost_by_outlet(pg_temp.v('org'), '2027-03-01') order by cost $$,
  $$ values (pg_temp.v('beach'), 1, 100.00), (pg_temp.v('main'), 2, 3091.51) $$, 'the premium by outlet');
select results_eq($$ select outlet_id, people, cost from public.insurance_cost_by_outlet(pg_temp.v('org'), '2027-01-01') $$,
  $$ values (pg_temp.v('main'), 1, 3091.51) $$, 'in January Suresh carries it');
select is((select count(*)::int from public.insurance_cost_by_outlet(pg_temp.v('org'), '2028-01-01')), 0, 'nothing after the policy');
select set_config('test.empty', pg_temp.policy(null, '2027-01-01', '2027-12-31', 1000, 'other')::text, true);
select is((select sum(cost) from public.insurance_cost_by_outlet(pg_temp.v('org'), '2027-01-01')), 3091.51, 'a policy covering nobody costs no outlet anything');
select lives_ok($$ select public.delete_insurance_policy(pg_temp.v('empty')) $$, 'and can be deleted');

-- who sees it
select is((select count(*)::int from public.insurance_policies), 1, 'payroll sees it');
select pg_temp.sign_in(3);
select is((select count(*)::int from public.insurance_policies) + (select count(*)::int from public.insurance_covers), 0, 'a manager doesn''t');
select throws_ok($$ select pg_temp.policy(null, '2027-01-01', '2027-12-31', 1) $$, '42501', null, 'or add one');
select throws_ok($$ select * from public.insurance_cost_by_outlet(pg_temp.v('org'), '2027-03-01') $$, '42501', null, 'or read the cost');
select pg_temp.sign_in(5);
select is((select count(*)::int from public.insurance_policies), 0, 'nor the front desk');
select pg_temp.sign_in(6);
select is((select count(*)::int from public.insurance_covers), 0, 'nor an employee, not even their own');
select pg_temp.sign_in(4);
select is((select count(*)::int from public.insurance_policies), 0, 'nor another organisation');
select throws_ok($$ select public.add_insurance_covers(pg_temp.v('p'), array[pg_temp.v('other_emp')], '2027-01-01') $$, '42501', null, 'which can''t cover people');
select throws_ok($$ select public.save_insurance_cover(pg_temp.v('c_ravi'), '2027-03-01', null, null, null, null, null, null) $$, '42501', null, 'change a cover');
select throws_ok($$ select public.delete_insurance_cover(pg_temp.v('c_ravi')) $$, '42501', null, 'delete one');
select throws_ok($$ select public.delete_insurance_policy(pg_temp.v('p')) $$, '42501', null, 'or a policy');
select throws_ok($$ select pg_temp.policy(pg_temp.v('p'), '2027-01-01', '2027-12-31', 1) $$, '42501', null, 'or edit it');

-- the owner hears 30 days before the end, once
select pg_temp.sign_in(1);
select public.save_reminder_target('android', 'token-owner-0123456789');
select pg_temp.sign_in(2);
select public.save_reminder_target('android', 'token-payroll-0123456789');
reset role;
select pg_temp.now_is('2027-11-30 12:00');
select is(pg_temp.reminders(), 0, 'not 31 days before');
select pg_temp.now_is('2027-12-01 09:55');
select is(pg_temp.reminders(), 0, 'not before 10');
select pg_temp.now_is('2027-12-01 10:00');
select is(pg_temp.reminders(), 1, '30 days before, at 10');
select results_eq($$ select user_id, title, body, path from private.reminders where kind = 'insurance_renewal' $$,
  $$ values (pg_temp.u(1), 'Insurance ends on 31 Dec 2027', 'Star Health, GH-1. Renew it to keep your staff covered.', '/insurance') $$, 'to the owner only');
select pg_temp.now_is('2027-12-02 10:00');
select is(pg_temp.reminders(), 1, 'and only once');
delete from private.reminders;
select pg_temp.now_is('2027-12-31 10:00');
select is(pg_temp.reminders(), 0, 'not on the last day');
select pg_temp.sign_in(1);
set local role authenticated;
select pg_temp.policy(null, '2028-01-01', '2028-12-31', 40000);
reset role;
select pg_temp.now_is('2027-12-20 10:00');
select is(pg_temp.reminders(), 0, 'nor once it is renewed');

set local role anon;
select throws_ok($$ select public.delete_insurance_cover(gen_random_uuid()) $$, '42501', null, 'not without signing in');
reset role;
select * from finish();
rollback;
