-- Chits: the front desk's sheet, payments, changes, the payroll link and who can see them.
begin;
select plan(68);

insert into auth.users (id, email, aud, role) values
  ('c1000000-0000-0000-0000-000000000001', 'chit-owner@example.com', 'authenticated', 'authenticated'),
  ('c1000000-0000-0000-0000-000000000002', 'chit-desk@example.com', 'authenticated', 'authenticated'),
  ('c1000000-0000-0000-0000-000000000003', 'chit-asha@example.com', 'authenticated', 'authenticated'),
  ('c1000000-0000-0000-0000-000000000004', 'chit-other@example.com', 'authenticated', 'authenticated'),
  ('c1000000-0000-0000-0000-000000000005', 'chit-super@example.com', 'authenticated', 'authenticated');

-- The payroll dates: the tests run as if today were the 10th of this month.
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"c1000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true);
$$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.put(k text, v uuid) returns void language sql as $$ select set_config('test.' || k, v::text, true) $$;
-- The 1st of the month n months from this one
create function pg_temp.m(n int) returns date language sql as $$
  select (date_trunc('month', (now() at time zone 'Asia/Kolkata')) + make_interval(months => n))::date $$;
create function pg_temp.due(ticket text, month_no int) returns uuid language sql as $$
  select id from public.chit_dues d where d.ticket_id = pg_temp.v(ticket) and d.month_no = $2 $$;
-- Someone else's organisation with its own chit
select pg_temp.sign_in(4);
set local role authenticated;
select pg_temp.put('other', public.create_organisation('Other kitchen', 'KL'));
select pg_temp.put('other_group', public.save_chit_group(null, pg_temp.v('other'), 'Theirs', null, 1000, 100, 2, 1, 'amount', 0, 2, pg_temp.m(0), null));

select pg_temp.sign_in(1);
select pg_temp.put('org', public.create_organisation('Chit kitchen', 'KL'));
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'c1000000-0000-0000-0000-000000000002', 'front_desk'),
  (pg_temp.v('org'), 'c1000000-0000-0000-0000-000000000005', 'supervisor');
set local role authenticated;

-- ---------------------------------------------------------------------------
-- The sheet: ₹2,50,000, 34 tickets, 26 months, EMI ₹7,500, commission ₹5,000 a month. The full sheet isn't in the
-- repository, so the amounts between the first and last month are chosen to give its published results.
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(2);
select pg_temp.put('sheet', public.save_chit_group(null, pg_temp.v('org'), 'Group A', null, 250000, 7500, 26, 34, 'percent', 2, 2, pg_temp.m(0), null));
select throws_like($$ select public.set_chit_schedule(pg_temp.v('sheet'), '[155000, 160000]') $$, '%26 amounts%', 'the schedule covers every month');
select public.set_chit_schedule(pg_temp.v('sheet'), '[155000,155000,155000,155000,161000,161000,169000,169000,169000,169000,176000,199000,199000,199000,199000,199000,199000,199000,201000,205000,226000,238000,238000,243000,250000,250000]');
select is((select array_agg(month_no order by month_no) from public.chit_group_months(pg_temp.v('sheet')) where planned_chits = 2),
  '{2,4,6,8,10,13,16,23}'::int[], 'two chits go out in the sheet''s months');
select is((select sum(planned_chits)::int from public.chit_group_months(pg_temp.v('sheet'))), 34, '34 chits in all');
select is((select planned_cash from public.chit_group_months(pg_temp.v('sheet')) where month_no = 26), 17000.00, '₹17,000 left at the end');
select results_eq($$ select planned_collection, commission from public.chit_group_months(pg_temp.v('sheet')) where month_no = 1 $$,
  $$ values (255000.00::numeric, 5000.00::numeric) $$, 'collection 2,55,000 and commission 5,000 (2% of the chit value)');
select results_eq($$ select interest, total_interest, total, difference from public.chit_comparison(pg_temp.v('sheet')) where month_no = 1 $$,
  $$ values (3100.00::numeric, 77500.00::numeric, 232500.00::numeric, 37500.00::numeric) $$, 'the comparison columns match the sheet');

select throws_like($$ select public.start_chit_group(pg_temp.v('sheet')) $$, '%34 tickets, but 0 are filled%', 'every ticket needs a holder');
select throws_like($$ select public.add_chit_ticket(pg_temp.v('sheet'), 1, null, 'Outsider', '', 'desk') $$, '%phone%', 'an outsider needs a phone number');
select throws_like($$ select public.add_chit_ticket(pg_temp.v('sheet'), 1, null, 'Outsider', '98470', 'salary') $$, '%Only employees%', 'an outsider can''t pay from a salary');
select public.add_chit_ticket(pg_temp.v('sheet'), n, null, 'Member ' || n, '98470 000' || n, 'desk') from generate_series(1, 34) n;
select throws_like($$ select public.add_chit_ticket(pg_temp.v('sheet'), 7, null, 'Again', '98470', 'desk') $$, '%already taken%', 'one holder per ticket');
select public.start_chit_group(pg_temp.v('sheet'));
select results_eq($$ select count(*)::int, min(d.amount), max(d.amount) from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id where t.group_id = pg_temp.v('sheet') $$,
  $$ values (884, 7500.00::numeric, 7500.00::numeric) $$, '34 × 26 EMIs of ₹7,500');
select throws_like($$ select public.set_chit_schedule(pg_temp.v('sheet'), '[]') $$, '%already started%', 'a running group''s schedule is fixed');

-- ---------------------------------------------------------------------------
-- Payroll with chits. The runs are two months ago and last month; EMIs start last month.
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(1);
insert into public.outlets (organisation_id, name, state_code) values (pg_temp.v('org'), 'Main', 'KL');
select pg_temp.put('structure', public.create_salary_structure(pg_temp.v('org'), 'Staff', null));
insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, input_code, sign, employee_switch, deduction_priority)
select v.organisation_id, v.id, x.seq, x.code, x.name, 'DED', x.kind, x.input, -1, x.code, x.pri
from public.structure_versions v cross join (values (115, 'CHIT', 'Chit', 'chit', null, 10), (120, 'ADVANCE', 'Advance recovery', 'input', 'ADVANCE', 20)) as x(seq, code, name, kind, input, pri)
where v.structure_id = pg_temp.v('structure');
select throws_ok($$ insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, sign)
  select organisation_id, id, 116, 'CHIT2', 'Another', 'DED', 'chit', -1 from public.structure_versions where structure_id = pg_temp.v('structure') $$, '23505', null, 'one chit rule in a structure');
select public.activate_structure_version((select id from public.structure_versions where structure_id = pg_temp.v('structure')), pg_temp.m(-2));
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining, phone)
  select organisation_id, id, n, 'KL', '2025-01-01', '98470 11111' from public.outlets cross join unnest('{Asha,Binu}'::text[]) n where organisation_id = pg_temp.v('org');
select pg_temp.put('asha', (select id from public.employees where full_name = 'Asha'));
select pg_temp.put('binu', (select id from public.employees where full_name = 'Binu'));
-- Asha: 12,000, so the limit is 6,000 and only one of her two EMIs of 4,000 fits
select public.save_contract(pg_temp.v('asha'), pg_temp.v('structure'), pg_temp.m(-2), 'monthly', '{"BASIC":12000}');
select public.save_contract(pg_temp.v('binu'), pg_temp.v('structure'), pg_temp.m(-2), 'monthly', '{"BASIC":30000}');
reset role;
update public.employees set user_id = 'c1000000-0000-0000-0000-000000000003' where id = pg_temp.v('asha');
set local role authenticated;

select pg_temp.sign_in(2);
select pg_temp.put('group', public.save_chit_group(null, pg_temp.v('org'), 'Group B', 'KL/CF/12', 12000, 4000, 4, 4, 'amount', 1000, 2, pg_temp.m(0), null));
select public.set_chit_schedule(pg_temp.v('group'), '[9000,10000,11000,12000]');
select pg_temp.put('t1', public.add_chit_ticket(pg_temp.v('group'), 1, pg_temp.v('asha'), null, null, 'salary'));
select pg_temp.put('t2', public.add_chit_ticket(pg_temp.v('group'), 2, pg_temp.v('asha'), null, null, 'salary'));
select pg_temp.put('t3', public.add_chit_ticket(pg_temp.v('group'), 3, pg_temp.v('binu'), null, null, 'desk'));
select pg_temp.put('t4', public.add_chit_ticket(pg_temp.v('group'), 4, null, 'Outsider', '98470 22222', 'desk'));

select pg_temp.sign_in(1);
select pg_temp.put('run', public.create_payroll_run(pg_temp.v('org'), null, pg_temp.m(-1)));
select pg_temp.sign_in(2);
select public.start_chit_group(pg_temp.v('group'));
select is((select count(*)::int from public.payroll_runs), 0, 'the front desk sees no payroll');
select pg_temp.sign_in(1);
select is((select status from public.payroll_runs where id = pg_temp.v('run')), 'draft', 'starting a chit sends the payroll back to draft');
select public.save_payslip_entries((select id from public.payslips where employee_id = pg_temp.v('asha')), 0, 0, '{"ADVANCE":3000}');
select public.calculate_payroll_run(pg_temp.v('run'));

select results_eq($$ select i.label, i.amount_taken, i.amount_carried from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
  where p.employee_id = pg_temp.v('asha') and i.rule_code = 'CHIT' order by i.item_no $$,
  $$ values ('Group B · ticket 1 · month 1 of 4', 4000.00::numeric, 0.00::numeric), ('Group B · ticket 2 · month 1 of 4', 0.00, 4000.00) $$,
  'last month''s salary takes this month''s EMI, whole or not at all');
select is((select l.amount from public.payslip_lines l join public.payslips p on p.id = l.payslip_id where p.employee_id = pg_temp.v('asha') and l.rule_code = 'ADVANCE'),
  2000.00, 'the room an EMI couldn''t use goes to the advance');
select is((select count(*)::int from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id where p.employee_id = pg_temp.v('binu')), 0, 'desk EMIs aren''t taken from the salary');

-- Employees: chits are for the front desk, so nothing here, not even their own ticket
select pg_temp.sign_in(3);
select is((select count(*)::int from public.chit_tickets) + (select count(*)::int from public.chit_dues) + (select count(*)::int from public.chit_payments), 0, 'an employee sees no chits');
select throws_like($$ select * from public.chit_follow_up(pg_temp.v('group'), 1) $$, '%access%', 'or the follow-up sheet');
reset role;
select pg_temp.put('asha_due', pg_temp.due('t2', 1));
set local role authenticated;
select throws_like($$ select public.set_chit_method(pg_temp.v('asha_due'), 'desk') $$, '%access%', 'and can''t change how an EMI is paid');
select pg_temp.sign_in(2);
select lives_ok($$ select public.set_chit_method(pg_temp.due('t2', 1), 'desk') $$, 'the front desk can');

-- Approving posts nothing; locking posts the payment
select pg_temp.sign_in(1);
select public.calculate_payroll_run(pg_temp.v('run'));
select public.approve_payroll_run(pg_temp.v('run'));
select is((select count(*)::int from public.chit_payments), 0, 'approving posts nothing');
select pg_temp.sign_in(2);
select throws_like($$ select public.record_chit_payment(pg_temp.due('t1', 1), 4000, 'cash', pg_temp.m(0) + 4, null) $$, '%approved payroll%', 'an EMI in an approved payroll can''t be paid twice');
select throws_like($$ select public.set_chit_method(pg_temp.due('t1', 1), 'desk') $$, '%already approved%', 'or changed');
select throws_like($$ select public.set_chit_method(pg_temp.due('t2', 1), 'salary') $$, '%already approved%', 'or an EMI added to a month already approved');
select throws_like($$ select public.transfer_chit_ticket(pg_temp.v('t1'), null, 'New', '1', 2, null) $$, '%approved payroll%', 'or handed over');
select pg_temp.sign_in(1);
select public.lock_payroll_run(pg_temp.v('run'));
select results_eq($$ select ticket_id, amount, method, payslip_id is not null from public.chit_payments $$,
  $$ values (pg_temp.v('t1'), 4000.00::numeric, 'salary', true) $$, 'locking pays the EMI that was taken');
select set_config('test.asha_net', (select net_pay::text from public.payslips where employee_id = pg_temp.v('asha')), true);
select pg_temp.sign_in(3);
select results_eq($$ select salary, chit from public.my_salaries(pg_temp.v('asha')) $$,
  $$ select current_setting('test.asha_net')::numeric, 4000.00::numeric $$, 'the employee sees their salary and what was taken for chits');
select pg_temp.sign_in(1);
select is((select count(*)::int from public.deduction_carry_forwards where code is null or code = 'CHIT'), 0, 'an EMI left unpaid stays on the ticket, not as a carried amount');

-- ---------------------------------------------------------------------------
-- Desk payments
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(2);
select throws_like($$ select public.record_chit_payment(pg_temp.due('t2', 1), 4000.01, 'cash', pg_temp.m(0) + 4, null) $$, '%up to 4000.00%', 'no more than what is left');
select throws_like($$ select public.record_chit_payment(pg_temp.due('t2', 1), 100, 'salary', pg_temp.m(0) + 4, null) $$, '%cash, UPI or bank%', 'the desk can''t record a salary payment');
select is(public.record_chit_payment(pg_temp.due('t2', 1), 1500, 'upi', pg_temp.m(0) + 4, null), 'CR-00001', 'a receipt number');
select is(public.record_chit_payment(pg_temp.due('t2', 1), 2500, 'cash', pg_temp.m(0) + 4, null), 'CR-00002', 'part payments');
select throws_like($$ select public.record_chit_payment(pg_temp.due('t2', 1), 1, 'cash', pg_temp.m(0) + 4, null) $$, '%already paid%', 'a paid EMI takes no more');
select public.record_chit_payment(pg_temp.due('t4', 1), 4000, 'cash', pg_temp.m(0) + 4, null);
select results_eq($$ select actual_collection, actual_commission, actual_cash from public.chit_group_months(pg_temp.v('group')) where month_no = 1 $$,
  $$ values (12000.00::numeric, 1000.00::numeric, 11000.00::numeric) $$, 'cash in hand from real payments');
select throws_like($$ select public.void_chit_payment((select id from public.chit_payments where method = 'salary'), 'x') $$, '%locked payroll%', 'a salary payment can''t be cancelled');
select throws_like($$ select public.void_chit_payment((select id from public.chit_payments where receipt_no = 'CR-00002'), ' ') $$, '%reason%', 'cancelling needs a reason');
select public.void_chit_payment((select id from public.chit_payments where receipt_no = 'CR-00002'), 'Wrong ticket');
select results_eq($$ select paid, instalments_paid from public.chit_follow_up(pg_temp.v('group'), 1) where ticket_no = 2 $$, $$ values (1500.00::numeric, 0) $$, 'a cancelled payment no longer counts');
select results_eq($$ select name, phone, employee_no from public.chit_follow_up(pg_temp.v('group'), 1) where ticket_no in (1, 4) $$,
  $$ values ('Asha', '98470 11111', 'E0001'), ('Outsider', '98470 22222', null) $$, 'names and phones for the front desk');

-- Draws
select throws_ok($$ select public.record_chit_draw(pg_temp.v('group'), 1, pg_temp.v('t3'), pg_temp.m(0) + 4, 'cash', null) $$, 'PC001', null, 'not when cash in hand doesn''t cover it');
select public.record_chit_payment(pg_temp.due('t2', 1), 2500, 'cash', pg_temp.m(0) + 4, null);
select pg_temp.put('draw', public.record_chit_draw(pg_temp.v('group'), 1, pg_temp.v('t3'), pg_temp.m(0) + 4, 'bank', 'UTR1'));
select throws_like($$ select public.record_chit_draw(pg_temp.v('group'), 1, pg_temp.v('t3'), pg_temp.m(0) + 4, 'bank', null, true) $$, '%already taken the chit%', 'a ticket takes the chit once');
select is((select actual_cash from public.chit_group_months(pg_temp.v('group')) where month_no = 1), 2000.00, 'the chit comes out of cash in hand');
select lives_ok($$ select public.record_chit_draw(pg_temp.v('group'), 1, pg_temp.v('t4'), pg_temp.m(0) + 4, 'cash', null, true) $$, 'a short draw can be recorded on purpose');
select public.void_chit_draw((select id from public.chit_draws where ticket_id = pg_temp.v('t4')), 'Wrong ticket');
select results_eq($$ select received, total_payable, paid_to_date, payments_left, closing_balance from public.chit_ticket_balances(pg_temp.v('group')) where ticket_no = 3 $$,
  $$ values (9000.00::numeric, 16000.00::numeric, 0::numeric, 4, 16000.00::numeric) $$, 'balances per ticket');
select is((select received from public.chit_ticket_balances(pg_temp.v('group')) where ticket_no = 4), null, 'a cancelled draw no longer counts');

-- Changing hands and closing
select throws_like($$ select public.transfer_chit_ticket(pg_temp.v('t4'), null, 'New', '98470 3', 1, null) $$, '%from month 2 to 4%', 'the new holder starts later than the old one');
select public.transfer_chit_ticket(pg_temp.v('t4'), pg_temp.v('binu'), null, null, 3, 'Took over');
select results_eq($$ select m, (select name from public.chit_follow_up(pg_temp.v('group'), m) where ticket_no = 4) from generate_series(1, 4) m $$,
  $$ values (1, 'Outsider'), (2, 'Outsider'), (3, 'Binu'), (4, 'Binu') $$, 'both holders are kept');
select throws_like($$ select public.set_chit_method(pg_temp.due('t4', 2), 'salary') $$, '%Only employees%', 'the outsider''s month still can''t be salary');
select lives_ok($$ select public.set_chit_method(pg_temp.due('t4', 3), 'salary') $$, 'the employee''s can');
select public.close_chit_ticket(pg_temp.v('t4'), 'Dropped out');
select is((select count(*)::int from public.chit_dues where ticket_id = pg_temp.v('t4')), 1, 'a ticket that hasn''t taken the chit drops its future EMIs');
select throws_like($$ select public.record_chit_draw(pg_temp.v('group'), 1, pg_temp.v('t4'), pg_temp.m(0) + 4, 'cash', null, true) $$, '%active ticket%', 'a closed ticket can''t take the chit');
select public.close_chit_ticket(pg_temp.v('t3'), 'Left town');
select is((select count(*)::int from public.chit_dues where ticket_id = pg_temp.v('t3')), 4, 'one that has taken it owes them all');
select throws_like($$ select public.request_chit_close(pg_temp.v('group')) $$, '%haven''t taken%', 'a group closes when it is finished');

-- Leaving
select pg_temp.sign_in(1);
update public.employees set date_of_leaving = pg_temp.m(1) + 5 where id = pg_temp.v('asha');
select results_eq($$ select month_no, method from public.chit_dues where ticket_id = pg_temp.v('t1') order by month_no $$,
  $$ values (1, 'salary'), (2, 'salary'), (3, 'desk'), (4, 'desk') $$, 'a leaver pays at the desk after the month they leave');

-- A structure with no chit rule
select is((select count(*)::int from public.payroll_run_warnings(pg_temp.v('run'))), 1, 'a locked payroll only says what was carried');

-- Bringing in the sheet of a group that is already running
select pg_temp.sign_in(2);
select pg_temp.put('old', public.save_chit_group(null, pg_temp.v('org'), 'Group C', null, 3000, 1000, 6, 3, 'amount', 0, 2, pg_temp.m(-2), null));
select public.set_chit_schedule(pg_temp.v('old'), '[2000,2200,2400,2600,2800,3000]');
select throws_like($$ select public.import_chit_sheet(pg_temp.v('old'), '[{"ticket_no":1,"employee_no":"E0999"}]') $$, '%Ticket 1: employee E0999 not found%', 'unknown employees are refused');
select throws_like($$ select public.import_chit_sheet(pg_temp.v('old'), '[{"ticket_no":1,"name":"A"}]') $$, '%Ticket 1:%phone%', 'the ticket with the problem is named');
select is(public.import_chit_sheet(pg_temp.v('old'), '[{"ticket_no":1,"employee_no":"e0002","method":"salary","chit_month":2,"paid":3},
  {"ticket_no":2,"name":"B","phone":"2","paid":2},{"ticket_no":3,"name":"C","phone":"3","chit_month":1,"paid":3}]'), 3, 'the sheet comes in');
select results_eq($$ select ticket_no, instalments_paid, chit_month from public.chit_follow_up(pg_temp.v('old'), 3) $$,
  $$ values (1, 3, pg_temp.m(-1)), (2, 2, null), (3, 3, pg_temp.m(-2)) $$, 'with what was paid and who took the chit');
select is((select actual_cash from public.chit_group_months(pg_temp.v('old')) where month_no = 3), 3800.00, 'and the cash in hand: 8,000 less 4,200');
select is((select count(*)::int from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id where t.group_id = pg_temp.v('old') and d.method = 'salary' and d.due_month < pg_temp.m(0)), 0,
  'past EMIs aren''t left for the next salary');
select public.transfer_chit_ticket((select id from public.chit_tickets where group_id = pg_temp.v('old') and ticket_no = 1), null, 'D', '4', 4, null);
select is((select count(*)::int from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id where t.group_id = pg_temp.v('old') and d.method = 'salary' and d.month_no > 3), 0,
  'a ticket handed over is paid at the desk from then on');

-- Others
select pg_temp.sign_in(5);
select is((select count(*)::int from public.chit_groups), 0, 'a supervisor sees no chits');
select throws_like($$ select public.start_chit_group(pg_temp.v('group')) $$, '%access%', 'and can''t change them');
select pg_temp.sign_in(4);
select results_eq($$ select name from public.chit_groups $$, $$ values ('Theirs') $$, 'another organisation sees only its own');
select throws_like($$ select * from public.chit_group_months(pg_temp.v('group')) $$, '%access%', 'and can''t read the reports');
select throws_ok($$ insert into public.chit_payments (organisation_id) values (pg_temp.v('other')) $$, '42501', null, 'no direct writes');

select * from finish();
rollback;
