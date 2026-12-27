-- Closing a chit group: the front desk and payroll ask, only the owner closes.
begin;
select plan(36);

insert into auth.users (id, email, aud, role) values
  ('c2000000-0000-0000-0000-000000000001', 'close-owner@example.com', 'authenticated', 'authenticated'),
  ('c2000000-0000-0000-0000-000000000002', 'close-desk@payroll.local', 'authenticated', 'authenticated'),
  ('c2000000-0000-0000-0000-000000000003', 'close-payroll@example.com', 'authenticated', 'authenticated'),
  ('c2000000-0000-0000-0000-000000000004', 'close-other@example.com', 'authenticated', 'authenticated'),
  ('c2000000-0000-0000-0000-000000000005', 'close-manager@example.com', 'authenticated', 'authenticated');
update auth.users set raw_app_meta_data = '{"created_by":"manage-users"}' where id = 'c2000000-0000-0000-0000-000000000002';

create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"c2000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true);
$$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.put(k text, v uuid) returns void language sql as $$ select set_config('test.' || k, v::text, true) $$;
create function pg_temp.status(k text) returns text language sql as $$ select status from public.chit_groups where id = pg_temp.v(k) $$;
create function pg_temp.request(k text) returns uuid language sql as $$
  select id from public.chit_close_requests where group_id = pg_temp.v(k) and status = 'waiting' $$;
-- A running group of one ticket over two months that has taken the chit, with p_paid EMIs paid
create function pg_temp.make(k text, p_paid int) returns void language plpgsql as $$
begin
  perform pg_temp.put(k, public.save_chit_group(null, pg_temp.v('org'), k, null, 1000, 1000, 2, 1, 'amount', 0, 2,
    (date_trunc('month', now() at time zone 'Asia/Kolkata') - interval '1 month')::date, null));
  perform public.set_chit_schedule(pg_temp.v(k), '[1000,1000]');
  perform public.import_chit_sheet(pg_temp.v(k), format('[{"ticket_no":1,"name":"A","phone":"1","chit_month":1,"paid":%s}]', p_paid)::jsonb);
end $$;

select pg_temp.sign_in(4);
set local role authenticated;
select pg_temp.put('other', public.create_organisation('Other', 'KL'));
select pg_temp.sign_in(1);
select pg_temp.put('org', public.create_organisation('Ours', 'KL'));
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'c2000000-0000-0000-0000-000000000002', 'front_desk'),
  (pg_temp.v('org'), 'c2000000-0000-0000-0000-000000000003', 'payroll'),
  (pg_temp.v('org'), 'c2000000-0000-0000-0000-000000000005', 'manager');
set local role authenticated;

select pg_temp.sign_in(2);
select pg_temp.make('done', 2);
select pg_temp.make('unpaid', 1);
select pg_temp.make('own', 2);

-- Asking
select throws_ok($$ select public.close_chit_group(pg_temp.v('done')) $$, '42501', 'Only the owner can close a chit group', 'the front desk can''t close a group');
select throws_like($$ select public.request_chit_close(pg_temp.v('unpaid')) $$, '%still unpaid%', 'or ask while an EMI is unpaid');
select lives_ok($$ select public.request_chit_close(pg_temp.v('done')) $$, 'it asks the owner');
select is(pg_temp.status('done'), 'running', 'asking closes nothing');
select results_eq($$ select status, requested_by_name from public.chit_close_requests where group_id = pg_temp.v('done') $$,
  $$ values ('waiting', 'close-desk') $$, 'the request says who asked');
select throws_like($$ select public.request_chit_close(pg_temp.v('done')) $$, '%already waiting%', 'one request at a time');
select throws_ok($$ insert into public.chit_close_requests (organisation_id, group_id, requested_by, requested_by_name) values (pg_temp.v('org'), pg_temp.v('own'), auth.uid(), 'x') $$, '42501', null, 'no direct writes');
select throws_ok($$ update public.chit_close_requests set status = 'approved' $$, '42501', null, 'nobody approves by hand');

-- Payroll can't decide, and can't take back someone else's request
select pg_temp.sign_in(3);
select throws_ok($$ select public.close_chit_group(pg_temp.v('done')) $$, '42501', 'Only the owner can close a chit group', 'payroll can''t close it either');
select throws_ok($$ select public.decline_chit_close(pg_temp.request('done'), 'No') $$, '42501', null, 'or decline it');
select throws_like($$ select public.cancel_chit_close(pg_temp.request('done')) $$, '%who asked%', 'or cancel it');

-- People without chit access
select pg_temp.sign_in(5);
select is((select count(*)::int from public.chit_close_requests), 0, 'a manager sees no requests');
select throws_ok($$ select public.request_chit_close(pg_temp.v('own')) $$, '42501', null, 'and can''t ask');
select pg_temp.sign_in(4);
select is((select count(*)::int from public.chit_close_requests), 0, 'another organisation sees none');
select throws_ok($$ select public.close_chit_group(pg_temp.v('done')) $$, '42501', null, 'and its owner can''t close ours');

-- Cancelling and asking again
select pg_temp.sign_in(2);
select lives_ok($$ select public.cancel_chit_close(pg_temp.request('done')) $$, 'whoever asked can cancel');
select is((select status from public.chit_close_requests where group_id = pg_temp.v('done')), 'cancelled', 'the request is kept as cancelled');
select lives_ok($$ select public.request_chit_close(pg_temp.v('done')) $$, 'and ask again');

-- Declining
select pg_temp.put('first', pg_temp.request('done'));
select pg_temp.sign_in(4);
select throws_ok($$ select public.decline_chit_close(pg_temp.v('first'), 'No') $$, '42501', null, 'another owner can''t decline it');
select pg_temp.sign_in(1);
select throws_like($$ select public.decline_chit_close(pg_temp.v('first'), ' ') $$, '%reason%', 'declining needs a reason');
select lives_ok($$ select public.decline_chit_close(pg_temp.v('first'), 'Check the last receipt') $$, 'the owner declines');
select results_eq($$ select status, note, decided_at is not null from public.chit_close_requests where id = pg_temp.v('first') $$,
  $$ values ('declined', 'Check the last receipt', true) $$, 'with the reason kept');
select is(pg_temp.status('done'), 'running', 'and the group still runs');
select throws_like($$ select public.decline_chit_close(pg_temp.v('first'), 'Again') $$, '%no longer waiting%', 'a decision is made once');

-- Approving
select pg_temp.sign_in(2);
select public.request_chit_close(pg_temp.v('done'));
select public.void_chit_payment((select p.id from public.chit_payments p join public.chit_tickets t on t.id = p.ticket_id where t.group_id = pg_temp.v('done') limit 1), 'Bounced');
select pg_temp.sign_in(1);
select throws_like($$ select public.close_chit_group(pg_temp.v('done')) $$, '%still unpaid%', 'approving checks again');
select isnt(pg_temp.request('done'), null, 'and leaves the request waiting');
select public.record_chit_payment((select d.id from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id where t.group_id = pg_temp.v('done')
  and not exists (select 1 from public.chit_payments p where p.due_id = d.id and p.voided_at is null)), 1000, 'cash', date_trunc('month', now() at time zone 'Asia/Kolkata')::date, null);
select throws_like($$ select public.close_chit_group(pg_temp.v('done'), pg_temp.v('first')) $$, '%no longer waiting%', 'not for a request already decided');
select throws_like($$ select public.close_chit_group(pg_temp.v('own'), pg_temp.request('done')) $$, '%no longer waiting%', 'or one for another group');
select lives_ok($$ select public.close_chit_group(pg_temp.v('done'), pg_temp.request('done')) $$, 'the owner closes it');
select is(pg_temp.status('done'), 'closed', 'and it is closed');
select results_eq($$ select status, decided_by from public.chit_close_requests where group_id = pg_temp.v('done') order by requested_at desc, status limit 1 $$,
  $$ values ('approved', 'c2000000-0000-0000-0000-000000000001'::uuid) $$, 'the request is approved');
select throws_like($$ select public.close_chit_group(pg_temp.v('done')) $$, '%isn''t running%', 'it closes once');

-- The owner without a request
select throws_like($$ select public.close_chit_group(pg_temp.v('unpaid')) $$, '%still unpaid%', 'the owner can''t close an unfinished group');
select lives_ok($$ select public.close_chit_group(pg_temp.v('own')) $$, 'the owner closes one without a request');
select results_eq($$ select status, requested_by = decided_by from public.chit_close_requests where group_id = pg_temp.v('own') $$,
  $$ values ('approved', true) $$, 'and who closed it is kept');

reset role;
set local role anon;
select throws_ok($$ select public.request_chit_close(pg_temp.v('own')) $$, '42501', null, 'nothing without a login');

select * from finish();
rollback;
