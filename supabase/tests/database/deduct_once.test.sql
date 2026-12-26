-- Money is taken once and never lost: months finished out of order, amounts typed in while a deduction is off,
-- reopened payrolls, and receipts after a chit ticket changes hands.
begin;
select plan(12);

insert into auth.users (id, email, aud, role) values ('e2000000-0000-0000-0000-000000000001', 'once-owner@example.com', 'authenticated', 'authenticated');
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2026-10-10'::date $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.status(k text) returns text language sql as $$ select status from public.payroll_runs where id = pg_temp.v(k) $$;
create function pg_temp.line(run text, rule text) returns numeric language sql as $$
  select sum(l.amount) from public.payslip_lines l join public.payslips p on p.id = l.payslip_id where p.run_id = pg_temp.v(run) and l.rule_code = rule $$;
select set_config('request.jwt.claims', '{"sub":"e2000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select set_config('test.org', public.create_organisation('Once kitchen', 'KL')::text, true);
insert into public.outlets (organisation_id, name, state_code) values (pg_temp.v('org'), 'Main', 'KL');
select set_config('test.structure', public.create_salary_structure(pg_temp.v('org'), 'Staff', null)::text, true);
select set_config('test.version', (select id::text from public.structure_versions where structure_id = pg_temp.v('structure')), true);
insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, input_code, sign, employee_switch, deduction_priority) values
  (pg_temp.v('org'), pg_temp.v('version'), 115, 'CHIT', 'Chit', 'DED', 'chit', null, -1, 'CHIT', 10),
  (pg_temp.v('org'), pg_temp.v('version'), 120, 'ADVANCE', 'Advance recovery', 'DED', 'input', 'ADVANCE', -1, 'ADVANCE', 20),
  (pg_temp.v('org'), pg_temp.v('version'), 130, 'PARCEL', 'Parcel bills', 'DED', 'input', 'PARCEL', -1, 'PARCEL', 30);
select public.activate_structure_version(pg_temp.v('version'), '2026-09-01');
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining)
  select organisation_id, id, 'Asha', 'KL', '2025-01-01' from public.outlets where organisation_id = pg_temp.v('org');
select set_config('test.asha', (select id::text from public.employees where organisation_id = pg_temp.v('org')), true);
select public.save_contract(pg_temp.v('asha'), pg_temp.v('structure'), '2026-09-01', 'monthly', '{"BASIC":30000}');

-- October is finished before September, and a bill and an EMI come in after September was worked out
select set_config('test.sep', public.create_payroll_run(pg_temp.v('org'), null, '2026-09-01')::text, true);
select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('asha'), '2026-09-20', '1', 1000, null);
select set_config('test.group', public.save_chit_group(null, pg_temp.v('org'), 'G', null, 9000, 3000, 4, 1, 'amount', 0, 2, '2026-10-01', null)::text, true);
select public.set_chit_schedule(pg_temp.v('group'), '[7500,8000,8500,9000]');
select set_config('test.ticket', public.add_chit_ticket(pg_temp.v('group'), 1, pg_temp.v('asha'), null, null, 'salary')::text, true);
select public.start_chit_group(pg_temp.v('group'));
select set_config('test.oct', public.create_payroll_run(pg_temp.v('org'), null, '2026-10-01')::text, true);
select public.approve_payroll_run(pg_temp.v('oct'));
select public.calculate_payroll_run(pg_temp.v('sep'));
select throws_like($$ select public.approve_payroll_run(pg_temp.v('sep')) $$, '%October 2026%Lock it first%', 'September can''t take what October is taking');
select public.lock_payroll_run(pg_temp.v('oct'));
select is(pg_temp.status('sep'), 'draft', 'locking October sends September back too, not only later months');
reset role;
update public.payroll_runs set status = 'calculated' where id = pg_temp.v('sep');
set local role authenticated;
select throws_like($$ select public.approve_payroll_run(pg_temp.v('sep')) $$, '%already been taken%Calculate%', 'approving checks that every item is still unpaid');
reset role;
update public.payroll_runs set status = 'approved' where id = pg_temp.v('sep');
set local role authenticated;
select throws_like($$ select public.lock_payroll_run(pg_temp.v('sep')) $$, '%already been taken%', 'and so does locking');
reset role;
update public.payroll_runs set status = 'draft' where id = pg_temp.v('sep');
set local role authenticated;
select public.calculate_payroll_run(pg_temp.v('sep'));
select results_eq($$ select pg_temp.line('sep', 'PARCEL'), pg_temp.line('sep', 'CHIT') $$, $$ values (null::numeric, null::numeric) $$, 'worked out again, September takes neither');

select public.approve_payroll_run(pg_temp.v('sep'));
select public.lock_payroll_run(pg_temp.v('sep'));
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2026-11-10'::date $$;
set local role authenticated;
select set_config('test.nov', public.create_payroll_run(pg_temp.v('org'), null, '2026-11-01')::text, true);
select public.set_chit_method(id, 'desk') from public.chit_dues where ticket_id = pg_temp.v('ticket') and month_no > 2;

-- An advance typed in while advances are off for the employee
select public.save_payslip_entries((select id from public.payslips where run_id = pg_temp.v('nov')), 0, 0, '{"ADVANCE":5000}');
select public.set_employee_deduction(pg_temp.v('asha'), 'ADVANCE', false, '2026-11-01', null);
select public.calculate_payroll_run(pg_temp.v('nov'));
select results_eq($$ select kind, amount from public.payroll_run_warnings(pg_temp.v('nov')) $$, $$ values ('switched_off', 5000.00::numeric) $$, 'the run says the advance isn''t being taken');
select public.approve_payroll_run(pg_temp.v('nov'));

-- Reopening: anything may have changed while it was approved
select public.reopen_payroll_run(pg_temp.v('nov'));
select is(pg_temp.status('nov'), 'draft', 'a reopened payroll is worked out again before it is approved');
select public.calculate_payroll_run(pg_temp.v('nov'));
select public.approve_payroll_run(pg_temp.v('nov'));
select public.lock_payroll_run(pg_temp.v('nov'));
select results_eq($$ select code, amount from public.deduction_carry_forwards where employee_id = pg_temp.v('asha') $$, $$ values ('ADVANCE', 5000.00::numeric) $$, 'the advance waits instead of being lost');
select public.set_employee_deduction(pg_temp.v('asha'), 'ADVANCE', true, '2026-12-01', null);
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2026-12-10'::date $$;
set local role authenticated;
select set_config('test.dec', public.create_payroll_run(pg_temp.v('org'), null, '2026-12-01')::text, true);
select is(pg_temp.line('dec', 'ADVANCE'), 5000.00, 'and is taken once advances are on again');

-- Handing a ticket over from month 4 while it is month 3: each EMI is received from whoever holds the ticket then
select public.transfer_chit_ticket(pg_temp.v('ticket'), null, 'Babu', '98', 4, null);
create function pg_temp.paid_by(n int) returns text language sql as $$
  select coalesce(h.name, 'Asha') from public.chit_payments p join public.chit_dues d on d.id = p.due_id
  join public.chit_ticket_holders h on h.id = p.holder_id where d.ticket_id = pg_temp.v('ticket') and d.month_no = n and p.receipt_no is not null
  order by p.created_at desc limit 1 $$;
create function pg_temp.due(n int) returns uuid language sql as $$ select id from public.chit_dues where ticket_id = pg_temp.v('ticket') and month_no = n $$;
select public.record_chit_payment(pg_temp.due(3), 1000, 'cash', '2026-12-09', null);
select is(pg_temp.paid_by(3), 'Asha', 'a ticket handed over from next month is still paid by its holder now');
select public.record_chit_payment(pg_temp.due(4), 1000, 'cash', '2026-12-09', null);
select is(pg_temp.paid_by(4), 'Babu', 'the new holder pays their own month early');
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2027-01-10'::date $$;
set local role authenticated;
select public.record_chit_payment(pg_temp.due(3), 1500, 'cash', '2027-01-09', null);
reset role;
update public.chit_payments set created_at = now() - interval '1 hour' where amount = 1000;
set local role authenticated;
select is(pg_temp.paid_by(3), 'Babu', 'and pays what the old holder left');

select * from finish();
rollback;
