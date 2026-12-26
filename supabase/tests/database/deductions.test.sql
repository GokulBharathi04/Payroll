-- Deduction switches, parcel bills, the 50% limit, carrying forward, and who can see and change them.
begin;
select plan(54);

insert into auth.users (id, email, aud, role) values
  ('a1000000-0000-0000-0000-000000000001', 'ded-owner@example.com', 'authenticated', 'authenticated'),
  ('a1000000-0000-0000-0000-000000000002', 'ded-desk@example.com', 'authenticated', 'authenticated'),
  ('a1000000-0000-0000-0000-000000000003', 'ded-asha@example.com', 'authenticated', 'authenticated'),
  ('a1000000-0000-0000-0000-000000000004', 'ded-other@example.com', 'authenticated', 'authenticated'),
  ('a1000000-0000-0000-0000-000000000005', 'ded-super@example.com', 'authenticated', 'authenticated');

-- The payroll dates: these tests run as if today were 10 October 2026.
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2026-10-10'::date $$;

create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a1000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true);
$$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;

select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('other'));

select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Deduction kitchen', 'KL')::text, true);
select is((select deductions_enabled from public.organisation_settings where organisation_id = pg_temp.v('org')),
  '{CHIT,PARCEL,ADVANCE}'::text[], 'a new organisation starts with chits, parcel bills and advances on');
update public.organisation_settings set deductions_enabled = '{CHIT,PARCEL,ADVANCE,PT}' where organisation_id = pg_temp.v('org');

insert into public.outlets (organisation_id, name, state_code) values (pg_temp.v('org'), 'Main', 'KL');
insert into public.slab_tables (organisation_id, code, name) values (pg_temp.v('org'), 'PT', 'Professional tax');
insert into public.slab_rows (organisation_id, slab_table_id, from_amount, amount)
  select organisation_id, id, 0, 200 from public.slab_tables where organisation_id = pg_temp.v('org');

select set_config('test.structure', public.create_salary_structure(pg_temp.v('org'), 'Staff', null)::text, true);
select set_config('test.version', (select id::text from public.structure_versions where structure_id = pg_temp.v('structure')), true);
insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, base_codes,
  slab_code, input_code, sign, employee_switch, deduction_priority) values
  (pg_temp.v('org'), pg_temp.v('version'), 110, 'PT',      'Professional tax',       'DED', 'slab',  '{GROSS}', 'PT', null,      -1, 'PT', null),
  (pg_temp.v('org'), pg_temp.v('version'), 120, 'ADVANCE', 'Advance recovery',       'DED', 'input', null,      null, 'ADVANCE', -1, 'ADVANCE', 20),
  (pg_temp.v('org'), pg_temp.v('version'), 130, 'PARCEL',  'Parcel bill deductions', 'DED', 'input', null,      null, 'PARCEL',  -1, 'PARCEL', 30);

-- The checks when activating
update public.salary_rules set deduction_priority = 5 where version_id = pg_temp.v('version') and code = 'HRA';
select throws_like($$ select public.activate_structure_version(pg_temp.v('version'), '2026-09-01') $$, '%isn''t a deduction%', 'only deductions have a switch or an order');
update public.salary_rules set deduction_priority = null where version_id = pg_temp.v('version') and code = 'HRA';
update public.salary_rules set sequence = 210 where version_id = pg_temp.v('version') and code = 'PARCEL';
select throws_like($$ select public.activate_structure_version(pg_temp.v('version'), '2026-09-01') $$, '%comes at or after it%', 'net pay comes after the deductions');
update public.salary_rules set sequence = 130 where version_id = pg_temp.v('version') and code = 'PARCEL';
select lives_ok($$ select public.activate_structure_version(pg_temp.v('version'), '2026-09-01') $$, 'the structure activates');

-- Asha: basic 10,000 and HRA 14,000, so statutory wages are 12,000 and the limit 6,000. Binu earns 20,000 basic.
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining, bank_account)
  select organisation_id, id, 'Asha', 'KL', '2025-01-01', '111' from public.outlets where organisation_id = pg_temp.v('org');
insert into public.employees (organisation_id, outlet_id, full_name, state_code, date_of_joining)
  select organisation_id, id, 'Binu', 'KL', '2025-01-01' from public.outlets where organisation_id = pg_temp.v('org');
select set_config('test.asha', (select id::text from public.employees where full_name = 'Asha'), true);
select set_config('test.binu', (select id::text from public.employees where full_name = 'Binu'), true);
select public.save_contract(pg_temp.v('asha'), pg_temp.v('structure'), '2026-09-01', 'monthly', '{"BASIC":10000,"HRA":14000}');
select public.save_contract(pg_temp.v('binu'), pg_temp.v('structure'), '2026-09-01', 'monthly', '{"BASIC":20000}');

reset role;
update public.employees set user_id = 'a1000000-0000-0000-0000-000000000003' where id = pg_temp.v('asha');
insert into public.organisation_members (organisation_id, user_id, role) values
  (pg_temp.v('org'), 'a1000000-0000-0000-0000-000000000002', 'front_desk'),
  (pg_temp.v('org'), 'a1000000-0000-0000-0000-000000000005', 'supervisor');
set local role authenticated;

create function pg_temp.slip(who text, run text) returns public.payslips language sql as $$
  select p from public.payslips p where p.employee_id = pg_temp.v(who) and p.run_id = pg_temp.v(run) $$;
create function pg_temp.line(who text, run text, rule text) returns numeric language sql as $$
  select l.amount from public.payslip_lines l where l.payslip_id = (pg_temp.slip(who, run)).id and l.rule_code = rule $$;

-- ---------------------------------------------------------------------------
-- Parcel bills (as the front desk)
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(2);
select set_config('test.bill1', public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('binu'), '2026-09-03', '101', 380, null)::text, true);
select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('binu'), '2026-09-10', '102', 420, null);
select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('binu'), '2026-09-20', null, 340, 'Family dinner');
select throws_like($$ select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('binu'), '2026-09-20', null, 0, null) $$, '%above 0%', 'a bill needs an amount');
select throws_like($$ select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('binu'), (now() + interval '3 days')::date, null, 10, null) $$, '%future%', 'no bills in the future');
select throws_like($$ select public.save_parcel_bill(null, pg_temp.v('other'), pg_temp.v('binu'), '2026-09-20', null, 10, null) $$, '%access%', 'not in another organisation');
select is((select count(*)::int from public.people_directory(pg_temp.v('org'))), 2, 'the front desk sees names');
select throws_like($$ select * from public.people_directory(pg_temp.v('other')) $$, '%access%', 'but not another organisation''s');
select is((select count(*)::int from public.employees), 0, 'the front desk can''t read the employees table');
select throws_like($$ select public.set_employee_deduction(pg_temp.v('binu'), 'PARCEL', false, '2026-09-01', null) $$, '%access%', 'the front desk can''t change switches');
select throws_ok($$ insert into public.parcel_bills (organisation_id, employee_id, bill_date, amount) values (pg_temp.v('org'), pg_temp.v('binu'), '2026-09-01', 1) $$, '42501', null, 'bills go through the function');

select pg_temp.sign_in(5);
select is((select count(*)::int from public.parcel_bills), 0, 'a supervisor sees no bills');
select throws_like($$ select public.delete_parcel_bill(pg_temp.v('bill1')) $$, '%access%', 'and can''t delete one');

-- ---------------------------------------------------------------------------
-- September
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(1);
select set_config('test.sep', public.create_payroll_run(pg_temp.v('org'), null, '2026-09-01')::text, true);
select is(pg_temp.line('binu', 'sep', 'PARCEL'), 1140.00, 'three bills are deducted together');
select is((select count(*)::int from public.payslip_line_items where payslip_id = (pg_temp.slip('binu', 'sep')).id and source = 'parcel_bill'), 3, 'one item per bill');
select is((select label from public.payslip_line_items where ref_id = pg_temp.v('bill1')), 'Bill 101, 03 Sep 2026', 'items say which bill');
select is((pg_temp.slip('binu', 'sep')).net_pay, 18660.00, 'net pay = 20,000 − 200 − 1,140');
select is((pg_temp.slip('asha', 'sep')).statutory_wages, 12000.00, 'allowances over half of pay count as wages');
select is((pg_temp.slip('asha', 'sep')).deduction_limit, 6000.00, 'the limit is half of statutory wages');

-- A change to a bill needs a recalculation
select pg_temp.sign_in(2);
select public.save_parcel_bill(pg_temp.v('bill1'), pg_temp.v('org'), pg_temp.v('binu'), '2026-09-03', '101', 400, null);
select pg_temp.sign_in(1);
select is((select status from public.payroll_runs where id = pg_temp.v('sep')), 'draft', 'a changed bill sends the payroll back to draft');

-- Switches
select public.set_employee_deduction(pg_temp.v('asha'), 'PT', false, '2026-09-15', 'Pays it herself');
select public.calculate_payroll_run(pg_temp.v('sep'));
select is(pg_temp.line('binu', 'sep', 'PARCEL'), 1160.00, 'the new amount is used');
select is(pg_temp.line('asha', 'sep', 'PT'), null, 'professional tax is off for Asha for the whole month');
select is(pg_temp.line('binu', 'sep', 'PT'), 200.00, 'and still on for Binu');
select public.set_employee_deduction(pg_temp.v('binu'), 'PARCEL', false, '2026-09-01', null);
select public.calculate_payroll_run(pg_temp.v('sep'));
select is(pg_temp.line('binu', 'sep', 'PARCEL'), null, 'switched off: bills aren''t deducted');
select public.set_employee_deduction(pg_temp.v('binu'), 'PARCEL', true, '2026-09-01', null);
update public.organisation_settings set deductions_enabled = '{CHIT,PARCEL,ADVANCE}' where organisation_id = pg_temp.v('org');
select public.calculate_payroll_run(pg_temp.v('sep'));
select is(pg_temp.line('binu', 'sep', 'PT'), null, 'off for the organisation is off for everyone');
select is(pg_temp.line('binu', 'sep', 'PARCEL'), 1160.00, 'switched on again: the waiting bills are taken');
select is((select count(*)::int from public.employee_deduction_state(pg_temp.v('asha'), '2026-09-01')), 3, 'only the organisation''s deductions are listed');
update public.organisation_settings set deductions_enabled = '{CHIT,PARCEL,ADVANCE,PT}' where organisation_id = pg_temp.v('org');

-- The limit: advance 5,000 and bills 2,000 against 6,000
select public.set_employee_deduction(pg_temp.v('asha'), 'PT', true, '2026-10-01', null);
select public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('asha'), '2026-09-05', '201', 1500, null);
select set_config('test.bill2', public.save_parcel_bill(null, pg_temp.v('org'), pg_temp.v('asha'), '2026-09-25', '202', 500, null)::text, true);
select public.save_payslip_entries((pg_temp.slip('asha', 'sep')).id, 0, 0, '{"ADVANCE":5000}');
select public.calculate_payroll_run(pg_temp.v('sep'));
select results_eq($$ select pg_temp.line('asha', 'sep', 'ADVANCE'), pg_temp.line('asha', 'sep', 'PARCEL') $$,
  $$ values (5000.00::numeric, 1000.00::numeric) $$, 'advances come before parcel bills');
select results_eq($$ select amount_taken, amount_carried from public.payslip_line_items
  where payslip_id = (pg_temp.slip('asha', 'sep')).id and rule_code = 'PARCEL' order by item_no $$,
  $$ values (1000.00::numeric, 500.00::numeric), (0.00, 500.00) $$, 'older bills first; the rest is carried');
select is((pg_temp.slip('asha', 'sep')).net_pay, 18000.00, 'net pay = 24,000 − 6,000');
select is((pg_temp.slip('asha', 'sep')).total_deductions, 6000.00, 'deductions stop at the limit');
select results_eq($$ select kind, amount from public.payroll_run_warnings(pg_temp.v('sep')) $$, $$ values ('carried', 1000.00::numeric) $$, 'the run says what is carried');

-- October worked out before September is locked holds the same bills
select set_config('test.oct', public.create_payroll_run(pg_temp.v('org'), null, '2026-10-01')::text, true);
select throws_like($$ select public.approve_payroll_run(pg_temp.v('oct')) $$, '%September 2026%Lock it first%', 'the same bill can''t be approved in two months');
select public.approve_payroll_run(pg_temp.v('sep'));
select throws_like($$ select public.set_employee_deduction(pg_temp.v('asha'), 'PARCEL', false, '2026-09-01', null) $$, '%already approved%', 'an approved month keeps its switches');
select throws_like($$ select public.delete_parcel_bill(pg_temp.v('bill2')) $$, '%approved payroll%', 'a bill in an approved payroll can''t be deleted');
select is((select count(*)::int from public.parcel_bills where payslip_id is not null), 0, 'approving settles nothing');
select public.lock_payroll_run(pg_temp.v('sep'));
select is((select count(*)::int from public.parcel_bills where payslip_id is not null), 5, 'locking settles the bills');
select results_eq($$ select code, amount, to_month from public.deduction_carry_forwards $$, $$ values ('PARCEL', 1000.00::numeric, '2026-10-01'::date) $$, 'and carries the rest');
select throws_like($$ select public.delete_parcel_bill(pg_temp.v('bill2')) $$, '%already been deducted%', 'a settled bill can''t be deleted');
select is((select status from public.payroll_runs where id = pg_temp.v('oct')), 'draft', 'October has to be calculated again');

select public.calculate_payroll_run(pg_temp.v('oct'));
select is(pg_temp.line('asha', 'oct', 'PARCEL'), 1000.00, 'October takes the carried amount');
select is((select label from public.payslip_line_items where payslip_id = (pg_temp.slip('asha', 'oct')).id and rule_code = 'PARCEL'), 'Carried from September 2026', 'and says where it is from');
select is(pg_temp.line('binu', 'oct', 'PARCEL'), null, 'settled bills aren''t taken twice');

-- A month with nothing earned: only what is never cut is left
select public.save_payslip_entries((pg_temp.slip('asha', 'oct')).id, 31, 0, '{"ADVANCE":700}');
select public.calculate_payroll_run(pg_temp.v('oct'));
select is((pg_temp.slip('asha', 'oct')).total_deductions, 200.00, 'advances and bills are carried when nothing is earned');
select is((select amount from public.payroll_run_warnings(pg_temp.v('oct')) where kind = 'over_limit'), 200.00, 'professional tax isn''t cut, but the run warns');
select public.approve_payroll_run(pg_temp.v('oct'));
select public.lock_payroll_run(pg_temp.v('oct'));
select results_eq($$ select code, amount from public.deduction_carry_forwards where settled_payslip_id is null order by code $$,
  $$ values ('ADVANCE', 700.00::numeric), ('PARCEL', 1000.00) $$, 'carried amounts move on to November');
reset role;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select '2026-11-10'::date $$;
set local role authenticated;
select set_config('test.nov', public.create_payroll_run(pg_temp.v('org'), null, '2026-11-01')::text, true);
select results_eq($$ select pg_temp.line('asha', 'nov', 'ADVANCE'), pg_temp.line('asha', 'nov', 'PARCEL') $$,
  $$ values (700.00::numeric, 1000.00::numeric) $$, 'November takes each carried amount once');

-- ---------------------------------------------------------------------------
-- What an employee and other organisations see
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(3);
select is((select count(*)::int from public.parcel_bills), 0, 'the bills themselves are for the office');
select ok((select count(*) = 5 and bool_and(payslip_id in ((pg_temp.slip('asha', 'sep')).id, (pg_temp.slip('asha', 'oct')).id)) from public.payslip_line_items), 'Asha sees the items on her own payslips');
select throws_like($$ select * from public.employee_deduction_state(pg_temp.v('asha'), '2026-10-01') $$, '%access%', 'and so are the switches');
select pg_temp.sign_in(4);
select is((select count(*)::int from public.parcel_bills where organisation_id = pg_temp.v('org'))
        + (select count(*)::int from public.payslip_line_items where organisation_id = pg_temp.v('org'))
        + (select count(*)::int from public.deduction_carry_forwards where organisation_id = pg_temp.v('org'))
        + (select count(*)::int from public.employee_deductions where organisation_id = pg_temp.v('org')), 0, 'another organisation sees none of it');
select throws_like($$ select * from public.payroll_run_warnings(pg_temp.v('sep')) $$, '%access%', 'or its warnings');
select pg_temp.sign_in(2);
update public.organisation_settings set deductions_enabled = '{}' where organisation_id = pg_temp.v('org');
select is((select cardinality(deductions_enabled) from public.organisation_settings where organisation_id = pg_temp.v('org')), 4, 'only the owner changes the settings');

select * from finish();
rollback;
