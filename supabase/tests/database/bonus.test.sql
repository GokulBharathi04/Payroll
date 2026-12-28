-- Bonus rounds: the formula, amounts, approval, payment through payroll or outside it, and who can see them.
begin;
select no_plan();

insert into auth.users (id, email, aud, role)
select ('f8000000-0000-0000-0000-00000000000' || n)::uuid, 'bo-' || n || '@example.com', 'authenticated', 'authenticated' from generate_series(1, 6) n;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('f8000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.sign_in(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.v(k text) returns uuid language sql as $$ select current_setting('test.' || k)::uuid $$;
create function pg_temp.today_is(d text) returns void language sql as $$ select set_config('test.today', d, true) $$;
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$ select current_setting('test.today')::date $$;
select pg_temp.today_is('2027-03-10');

-- building trees the way the browser sends them
create function pg_temp.n(v text) returns jsonb language sql as $$ select jsonb_build_object('t', 'num', 'v', v) $$;
create function pg_temp.c(v text) returns jsonb language sql as $$ select jsonb_build_object('t', 'code', 'v', v) $$;
create function pg_temp.o(v text, variadic a jsonb[]) returns jsonb language sql as $$ select jsonb_build_object('t', 'op', 'v', v, 'a', to_jsonb(a)) $$;
create function pg_temp.f(v text, variadic a jsonb[]) returns jsonb language sql as $$ select jsonb_build_object('t', 'fn', 'v', v, 'a', to_jsonb(a)) $$;
create function pg_temp.calc(t jsonb, i jsonb default '{}') returns numeric language sql as $$ select private.eval_formula(t, i) $$;
create function pg_temp.txt(t jsonb) returns text language sql as $$ select private.formula_text(t, '{A,B,RATE}') $$;

-- ---------------------------------------------------------------------------
-- The formula
-- ---------------------------------------------------------------------------
select is(pg_temp.calc(pg_temp.o('+', pg_temp.n('2'), pg_temp.o('*', pg_temp.n('3'), pg_temp.c('A'))), '{"A":4}'), 14::numeric, 'plus and times');
select is(pg_temp.calc(pg_temp.o('*', pg_temp.n('200'), pg_temp.o('%', pg_temp.c('RATE'))), '{"RATE":8.33}'), 16.66::numeric, 'a percentage');
select is(pg_temp.calc(pg_temp.f('min', pg_temp.n('5'), pg_temp.n('2'), pg_temp.n('9'))), 2::numeric, 'min');
select is(pg_temp.calc(pg_temp.f('max', pg_temp.n('5'), pg_temp.n('2'))), 5::numeric, 'max');
select is(pg_temp.calc(pg_temp.f('round', pg_temp.n('2.345'), pg_temp.n('1'))), 2.3::numeric, 'round to places');
select is(pg_temp.calc(pg_temp.f('round', pg_temp.n('2.5'))), 3::numeric, 'round');
select is(pg_temp.calc(pg_temp.o('neg', pg_temp.n('2.5'))), -2.5::numeric, 'minus');
select is(pg_temp.calc(pg_temp.f('if', pg_temp.o('and', pg_temp.o('>=', pg_temp.c('A'), pg_temp.n('4')), pg_temp.o('<>', pg_temp.c('B'), pg_temp.n('1'))), pg_temp.n('10'), pg_temp.n('20')), '{"A":4,"B":1}'), 20::numeric, 'if, and, comparisons');
select is(pg_temp.calc(pg_temp.o('or', pg_temp.n('0'), pg_temp.n('3'))), 1::numeric, 'or');
select is(pg_temp.calc(pg_temp.f('if', pg_temp.o('=', pg_temp.c('A'), pg_temp.n('0')), pg_temp.n('0'), pg_temp.o('/', pg_temp.n('10'), pg_temp.c('A'))), '{"A":0}'), 0::numeric, 'if guards a division');
select throws_ok($$ select pg_temp.calc(pg_temp.o('/', pg_temp.n('10'), pg_temp.c('A')), '{"A":0}') $$, '22012', null, 'dividing by zero is an error');
select is(pg_temp.calc(pg_temp.f('min', pg_temp.n('5'), pg_temp.c('A'))), null, 'nothing comes out while an input is empty');
select is(pg_temp.txt(pg_temp.f('round', pg_temp.o('*', pg_temp.o('+', pg_temp.c('A'), pg_temp.n('1')), pg_temp.o('%', pg_temp.c('RATE'))))), 'round((A + 1) * RATE%)', 'written out with the brackets it needs');
select is(pg_temp.txt(pg_temp.o('-', pg_temp.c('A'), pg_temp.o('-', pg_temp.c('B'), pg_temp.n('1')))), 'A - (B - 1)', 'also on the right');
select is(pg_temp.txt(pg_temp.o('-', pg_temp.o('-', pg_temp.c('A'), pg_temp.c('B')), pg_temp.n('1'))), 'A - B - 1', 'and no others');
select throws_ok($$ select pg_temp.txt(pg_temp.c('C')) $$, 'P0001', 'The formula uses C, which isn''t an input', 'unknown input');
select throws_ok($$ select pg_temp.txt('{"t":"sql","v":"1"}') $$, 'P0001', 'The formula can''t be read', 'unknown node');
select throws_ok($$ select pg_temp.txt(pg_temp.n('000')) $$, 'P0001', 'The formula can''t be read', 'the rest of 7,000');
select is(pg_temp.calc(pg_temp.f('if', pg_temp.o('and', pg_temp.o('>', pg_temp.c('A'), pg_temp.n('0')), pg_temp.o('/', pg_temp.n('10'), pg_temp.c('A'))), pg_temp.n('1'), pg_temp.n('2')), '{"A":0}'), 2::numeric, 'and stops at a false left side');
select is(pg_temp.calc(pg_temp.o('or', pg_temp.o('=', pg_temp.c('A'), pg_temp.n('0')), pg_temp.o('/', pg_temp.n('10'), pg_temp.c('A'))), '{"A":0}'), 1::numeric, 'or at a true one');
select throws_ok($$ select pg_temp.txt(pg_temp.f('pg_sleep', pg_temp.n('1'))) $$, 'P0001', 'The formula can''t be read', 'unknown function');
select throws_ok($$ select pg_temp.txt(pg_temp.o('+', pg_temp.n('1'))) $$, 'P0001', 'The formula can''t be read', 'a missing part');
select throws_ok($$ select pg_temp.txt(pg_temp.f('if', pg_temp.n('1'), pg_temp.n('1'))) $$, 'P0001', 'The formula can''t be read', 'if needs three');
select throws_ok($$ select pg_temp.txt(pg_temp.n('1e9')) $$, 'P0001', 'The formula can''t be read', 'odd numbers');
select throws_ok($$ select pg_temp.txt('{"t":"op","v":"+","a":"x"}') $$, 'P0001', 'The formula can''t be read', 'not a list');
select throws_ok($$ select pg_temp.txt('null') $$, 'P0001', 'The formula can''t be read', 'nothing at all');
create function pg_temp.deep(k int) returns jsonb language plpgsql as $$ declare t jsonb := pg_temp.n('1'); begin for i in 1..k loop t := pg_temp.o('neg', t); end loop; return t; end $$;
select throws_ok($$ select pg_temp.txt(pg_temp.deep(40)) $$, 'P0001', 'The formula is too long', 'too deep');

-- ---------------------------------------------------------------------------
-- A round. January 2027 is locked and February calculated; the sample's own payrolls go, as their months depend on the real date.
-- 1 owner, 2 payroll, 3 manager, 4 other owner, 5 front desk, 6 employee Suresh
-- ---------------------------------------------------------------------------
select pg_temp.sign_in(4);
set local role authenticated;
select set_config('test.other', public.create_organisation('Other kitchen', 'TN')::text, true);
select pg_temp.sign_in(1);
select set_config('test.org', public.create_organisation('Bonus kitchen', 'KL')::text, true);
select public.load_sample_data(pg_temp.v('org'));
select set_config('test.' || split_part(lower(full_name), ' ', 1), id::text, true) from public.employees;
reset role;
set local session_replication_role = replica;
delete from public.payslip_line_items; delete from public.payslip_lines; delete from public.payslip_inputs; delete from public.payslip_worked_days;
delete from public.payslips; delete from public.payroll_runs; delete from public.deduction_carry_forwards;
update public.employees set date_of_joining = '2025-06-15';
update public.employee_contracts set effective_from = '2025-06-15';
update public.employee_assignments set effective_from = '2025-06-15' where kind = 'home';
set local session_replication_role = origin;
set local role authenticated;
select pg_temp.today_is('2027-02-10');
select set_config('test.jan', public.create_payroll_run(pg_temp.v('org'), null, '2027-01-01')::text, true);
select public.approve_payroll_run(pg_temp.v('jan'));
select public.lock_payroll_run(pg_temp.v('jan'));
select pg_temp.today_is('2027-03-10');
select set_config('test.feb', public.create_payroll_run(pg_temp.v('org'), null, '2027-02-01')::text, true);
reset role;
insert into public.organisation_members (organisation_id, user_id, role) values (pg_temp.v('org'), pg_temp.u(2), 'payroll'),
  (pg_temp.v('org'), pg_temp.u(3), 'manager'), (pg_temp.v('org'), pg_temp.u(5), 'front_desk');
update public.employees set user_id = pg_temp.u(6) where id = pg_temp.v('suresh');
create function pg_temp.round(p_id uuid, p_inputs jsonb, p_formula jsonb, p_pay date default '2027-02-01', p_from date default '2027-01-01', p_to date default '2027-02-28') returns uuid language sql as $$
  select public.save_bonus_round(p_id, pg_temp.v('org'), 'Onam', p_from, p_to, p_pay, p_inputs, p_formula) $$;
create function pg_temp.amt(k text) returns numeric language sql as $$
  select coalesce(override_amount, amount) from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v(k) $$;
create function pg_temp.slip(k text, r text default 'feb') returns uuid language sql as $$ select id from public.payslips where run_id = pg_temp.v(r) and employee_id = pg_temp.v(k) $$;
create function pg_temp.line(k text) returns numeric language sql as $$ select amount from public.payslip_lines where payslip_id = pg_temp.slip(k) and rule_code = 'BONUS' $$;
select set_config('test.inputs', '[{"code":"GROSS_PAY","label":"Gross pay","kind":"auto","source":"GROSS_EARNED"},{"code":"RATING","label":"Rating","kind":"typed","default":1}]', true);
create function pg_temp.i() returns jsonb language sql as $$ select current_setting('test.inputs')::jsonb $$;
create function pg_temp.simple() returns jsonb language sql as $$ select pg_temp.o('*', pg_temp.n('1000'), pg_temp.c('RATING')) $$;

select pg_temp.sign_in(2);
set local role authenticated;
select throws_ok($$ select pg_temp.round(null, pg_temp.i(), pg_temp.simple(), '2027-02-01', '2027-01-05') $$, 'P0001', 'The period is in whole months', 'whole months');
select throws_ok($$ select pg_temp.round(null, '[{"code":"IF","label":"x","kind":"typed"}]', pg_temp.n('1')) $$, 'P0001', 'IF can''t be used as a code', 'words of the formula are kept');
select throws_ok($$ select pg_temp.round(null, '[{"code":"A","label":"x","kind":"typed"},{"code":"A","label":"y","kind":"typed"}]', pg_temp.n('1')) $$, 'P0001', 'Two inputs have the code A', 'codes are unique');
select throws_ok($$ select pg_temp.round(null, '[{"code":"A","label":"x","kind":"auto","source":"SECRET"}]', pg_temp.n('1')) $$, 'P0001', 'Choose where A comes from', 'only known sources');
select throws_ok($$ select pg_temp.round(null, pg_temp.i(), pg_temp.c('NOPE')) $$, 'P0001', 'The formula uses NOPE, which isn''t an input', 'the formula is checked');
select set_config('test.r', pg_temp.round(null, pg_temp.i(), pg_temp.o('+', pg_temp.o('*', pg_temp.c('GROSS_PAY'), pg_temp.n('0')), pg_temp.simple()))::text, true);
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, 'P0001', 'Work out the amounts first', 'nothing to approve yet');
select public.calculate_bonus_round(pg_temp.v('r'));
select is((select count(*)::int from public.bonus_entries where round_id = pg_temp.v('r')), 10, 'everyone who worked in the period');
select is((select (inputs ->> 'GROSS_PAY')::numeric from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('suresh')),
  (select gross from public.payslips where id = pg_temp.slip('suresh', 'jan')), 'only approved and locked payrolls count');
select is(pg_temp.amt('suresh'), 1000::numeric, 'the amount with the usual rating');
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('suresh'), '{"RATING":1.5,"GROSS_PAY":999999,"X":1}', true, null, null);
select is(pg_temp.amt('suresh'), 1500::numeric, 'his own rating');
select is((select inputs ? 'X' or (inputs ->> 'GROSS_PAY')::numeric = 999999 from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('suresh')), false, 'only typed inputs can be typed');
select throws_ok($$ select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('manoj'), '{}', true, 700, ' ') $$, 'P0001', 'Say why the amount is different', 'an override needs a note');
select throws_ok($$ select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('manoj'), '{}', true, -1, 'x') $$, 'P0001', 'A bonus can''t be negative', 'and isn''t negative');
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('manoj'), '{}', true, 700, 'Joined late');
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('deepa'), '{}', false, null, null);
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('arun'), '{"RATING":-2}', true, null, null);
select is(pg_temp.amt('arun'), 0::numeric, 'never below zero');
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('arun'), '{"RATING":null}', true, null, null);
select is(pg_temp.amt('arun'), null, 'an empty input gives no amount');
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, 'P0001', 'Fill in the missing inputs for Arun Das', 'and holds up the round');
select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('arun'), '{"RATING":0}', true, null, null);
select public.calculate_bonus_round(pg_temp.v('r'));
select is(pg_temp.amt('suresh') || ',' || pg_temp.amt('manoj') || ',' || pg_temp.amt('arun'), '1500.00,700.00,0.00', 'working it out again keeps what was typed');
select throws_like($$ select pg_temp.round(pg_temp.v('r'), pg_temp.i(), pg_temp.o('/', pg_temp.n('1'), pg_temp.c('RATING'))); select public.calculate_bonus_round(pg_temp.v('r')) $$,
  'The formula divides by zero for Arun Das%', 'says for whom it divides by zero');
select is(pg_temp.amt('suresh'), 1500::numeric, 'and changes nothing');
select pg_temp.round(pg_temp.v('r'), jsonb_set(pg_temp.i(), '{1,default}', '2'), pg_temp.simple());
select public.calculate_bonus_round(pg_temp.v('r'));
select is(pg_temp.amt('ravi') || ',' || pg_temp.amt('suresh') || ',' || pg_temp.amt('arun'), '2000.00,1500.00,0.00', 'a new usual value reaches everyone without their own');
select pg_temp.round(pg_temp.v('r'), pg_temp.i(), pg_temp.simple());
select public.calculate_bonus_round(pg_temp.v('r'));
select is(pg_temp.amt('ravi'), 1000::numeric, 'and back');

-- approval follows the payroll dates
select pg_temp.today_is('2027-03-16');
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, 'PR001', null, 'not after the 15th');
select pg_temp.today_is('2027-01-10');
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, 'PR003', null, 'nor for a month that hasn''t started');
select pg_temp.today_is('2027-03-10');
select is(pg_temp.line('suresh'), null, 'nothing on the payslip yet');
select lives_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, 'payroll approves the round');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'draft', 'the payroll has to be calculated again');
select throws_ok($$ select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('suresh'), '{}', true, 1, 'x') $$, 'P0001', 'This round is approved. Reopen it to change it.', 'approved amounts are fixed');
select throws_ok($$ select pg_temp.round(pg_temp.v('r'), pg_temp.i(), pg_temp.simple()) $$, 'P0001', 'This round is approved. Reopen it to change it.', 'so is the formula');
select throws_ok($$ select public.calculate_bonus_round(pg_temp.v('r')) $$, 'P0001', 'This round is approved. Reopen it to change it.', 'and the sums');
select throws_ok($$ select public.delete_bonus_round(pg_temp.v('r')) $$, 'P0001', 'This round is approved. Reopen it to change it.', 'and the round');
create temp table before_pay as select employee_id, gross, net_pay, statutory_wages from public.payslips where run_id = pg_temp.v('feb');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.line('suresh') || ',' || pg_temp.line('manoj'), '1500.00,700.00', 'the bonus is on the payslips');
select is(pg_temp.line('deepa'), null, 'not for someone left out');
select is((select p.gross - b.gross || ',' || (p.net_pay - b.net_pay) || ',' || (p.statutory_wages - b.statutory_wages) from public.payslips p join before_pay b using (employee_id) where p.id = pg_temp.slip('suresh')),
  '1500.00,1500.00,0.00', 'in gross and net, not in wages');
select public.save_payslip_entries(pg_temp.slip('suresh'), 0, 0, '{"BONUS":250}');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.line('suresh'), 1750::numeric, 'a typed amount adds to it');

-- paid outside payroll: never twice
select lives_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('manoj'), '2027-03-09') $$, 'Manoj gets his in cash');
select is((select status from public.payroll_runs where id = pg_temp.v('feb')), 'draft', 'so the payroll is calculated again');
select throws_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('deepa'), '2027-03-09') $$, 'P0001', 'There is no bonus to pay', 'nothing to pay someone left out');
select throws_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('ravi'), '2027-03-11') $$, 'P0001', 'The date can''t be in the future', 'not in the future');
select throws_ok($$ select public.reopen_bonus_round(pg_temp.v('r')) $$, 'P0001', 'Some of these bonuses are already paid', 'a paid round stays');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.line('manoj'), null, 'and his isn''t on the payslip');
select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('manoj'), null);
select lives_ok($$ select public.reopen_bonus_round(pg_temp.v('r')) $$, 'undone, the round can be reopened');
select public.calculate_payroll_run(pg_temp.v('feb'));
select is(pg_temp.line('suresh'), 250::numeric, 'and its amounts leave the payroll');
select public.approve_bonus_round(pg_temp.v('r'));
select public.calculate_payroll_run(pg_temp.v('feb'));

-- a structure without the rule: warned, not lost
reset role;
alter table public.salary_rules disable trigger user;
update public.salary_rules set input_code = 'OTHER' where code = 'BONUS' and version_id = (select version_id from public.payslips where id = pg_temp.slip('manoj'));
set local role authenticated;
select public.calculate_payroll_run(pg_temp.v('feb'));
select is((select amount from public.payroll_run_warnings(pg_temp.v('feb')) where kind = 'no_bonus_rule' and payslip_id = pg_temp.slip('manoj')), 700::numeric, 'the payroll page says a bonus has nowhere to go');
select is((select count(*)::int from public.payroll_run_warnings(pg_temp.v('feb')) where kind = 'no_bonus_rule' and payslip_id = pg_temp.slip('suresh')), 0, 'not for the others');

-- approved and locked payrolls
select public.approve_payroll_run(pg_temp.v('feb'));
select throws_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('suresh'), '2027-03-09') $$, 'P0001', 'This bonus is in the approved payroll for February 2027', 'not paid twice');
select lives_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('manoj'), '2027-03-09') $$, 'the one without a rule is paid by hand');
select throws_ok($$ select public.reopen_bonus_round(pg_temp.v('r')) $$, 'P0001', 'Some of these bonuses are already paid', 'the round can''t be reopened');
select set_config('test.r2', pg_temp.round(null, pg_temp.i(), pg_temp.simple())::text, true);
select public.calculate_bonus_round(pg_temp.v('r2'));
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r2')) $$, 'P0001', 'The payroll for February 2027 is already approved. Reopen it, or pay this bonus in a later month.', 'a round can''t slip into an approved payroll');
select public.lock_payroll_run(pg_temp.v('feb'));
select is((select count(*)::int from public.bonus_entries e join public.payslips p on p.id = e.payslip_id where e.round_id = pg_temp.v('r') and p.run_id = pg_temp.v('feb')), 6, 'paid: ten less one left out, one at zero, one by hand and one more without a rule');
select lives_ok($$ select public.delete_bonus_round(pg_temp.v('r2')) $$, 'a draft can be deleted');

-- everyone in it, months of service, and people who left
reset role;
update public.employees set date_of_leaving = '2027-02-20', is_active = false where id = pg_temp.v('ravi');
set local role authenticated;
select set_config('test.r', pg_temp.round(null, '[{"code":"M","label":"Months","kind":"auto","source":"MONTHS_OF_SERVICE"},{"code":"P","label":"Months in the period","kind":"auto","source":"MONTHS_IN_PERIOD"},{"code":"D","label":"Paid days","kind":"auto","source":"PAID_DAYS"},{"code":"W","label":"Wages","kind":"auto","source":"WAGES_EARNED"},{"code":"B","label":"Basic","kind":"auto","source":"BASIC_DA_EARNED"},{"code":"H","label":"Days present","kind":"auto","source":"DAYS_PRESENT"}]',
  pg_temp.o('*', pg_temp.c('P'), pg_temp.n('100')), '2027-03-01')::text, true);
select public.calculate_bonus_round(pg_temp.v('r'));
select is((select inputs ->> 'P' || ',' || (inputs ->> 'H') from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('ravi')), '2,0', 'months in the period; no attendance');
select is((select (inputs ->> 'M')::int from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('ravi')),
  (select extract(year from age(date '2027-02-21', date_of_joining))::int * 12 + extract(month from age(date '2027-02-21', date_of_joining))::int from public.employees where id = pg_temp.v('ravi')), 'service up to the leaving date');
select is((select (inputs ->> 'D')::numeric from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('suresh')), (select sum(paid_days) from public.payslips where employee_id = pg_temp.v('suresh')), 'paid days of both payrolls');
select is((select (inputs ->> 'W')::numeric from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('suresh')), (select sum(statutory_wages) from public.payslips where employee_id = pg_temp.v('suresh')), 'wages');
select is((select (inputs ->> 'B')::numeric from public.bonus_entries where round_id = pg_temp.v('r') and employee_id = pg_temp.v('suresh')),
  (select sum(l.amount) from public.payslip_lines l join public.payslips p on p.id = l.payslip_id where p.employee_id = pg_temp.v('suresh') and l.category_code in ('BASIC', 'DA')), 'basic and DA');
select public.approve_bonus_round(pg_temp.v('r'));
select lives_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('ravi'), '2027-03-10') $$, 'someone who left is paid from the round');
select set_config('test.mar', public.create_payroll_run(pg_temp.v('org'), null, '2027-03-01')::text, true);
select is((select count(*)::int from public.bonus_entries where round_id = pg_temp.v('r') and payslip_id is not null), 8, 'the others with a rule in the new payroll');
select public.delete_payroll_run(pg_temp.v('mar'));
select is((select count(*)::int from public.bonus_entries where round_id = pg_temp.v('r') and payslip_id is not null), 0, 'a deleted payroll lets go of them');

-- pay counted month by month up to a limit, inputs that change their kind, and amounts that are out of date
select throws_ok($$ select pg_temp.round(null, '[{"code":"W","label":"Wages","kind":"auto","source":"WAGES_EARNED","limit":-1}]', pg_temp.c('W')) $$, 'P0001', 'The monthly limit of W must be a number above 0', 'a limit is a positive number');
select set_config('test.r3', pg_temp.round(null, '[{"code":"W","label":"Wages","kind":"auto","source":"WAGES_EARNED","limit":7000},{"code":"D","label":"Days","kind":"auto","source":"DAYS_PRESENT"}]',
  pg_temp.o('+', pg_temp.c('W'), pg_temp.c('D')), '2027-03-01', '2026-04-01', '2027-03-31')::text, true);
select public.calculate_bonus_round(pg_temp.v('r3'));
select is((select amount from public.bonus_entries where round_id = pg_temp.v('r3') and employee_id = pg_temp.v('suresh')), 14000::numeric, 'each month up to the limit, not the whole period');
select is(public.bonus_round_outdated(pg_temp.v('r3')), false, 'nothing changed since');
reset role;
update public.bonus_entries set inputs = inputs || '{"W": 1}' where round_id = pg_temp.v('r3') and employee_id = pg_temp.v('suresh');
set local role authenticated;
select is(public.bonus_round_outdated(pg_temp.v('r3')), true, 'pay changed after the amounts were worked out');
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r3')) $$, 'P0001', 'Pay, attendance or staff changed since the amounts were worked out. Work them out again.', 'old figures can''t be approved');
select public.calculate_bonus_round(pg_temp.v('r3'));
select is(public.bonus_round_outdated(pg_temp.v('r3')), false, 'working it out again helps');
reset role;
update public.employees set is_active = false where id = pg_temp.v('deepa');
set local role authenticated;
select is(public.bonus_round_outdated(pg_temp.v('r3')), true, 'someone stopped working here');
select public.calculate_bonus_round(pg_temp.v('r3'));
select is((select count(*)::int from public.bonus_entries where round_id = pg_temp.v('r3') and employee_id = pg_temp.v('deepa')), 0, 'and is taken out');
select pg_temp.round(pg_temp.v('r3'), '[{"code":"W","label":"Wages","kind":"auto","source":"WAGES_EARNED"},{"code":"D","label":"Days","kind":"typed","default":26}]', pg_temp.c('D'), '2027-03-01', '2026-04-01', '2027-03-31');
select public.calculate_bonus_round(pg_temp.v('r3'));
select is((select amount from public.bonus_entries where round_id = pg_temp.v('r3') and employee_id = pg_temp.v('suresh')), 26::numeric, 'an input now typed in starts from its usual value');

-- who sees it
select pg_temp.sign_in(3);
select is((select count(*)::int from public.bonus_rounds) + (select count(*)::int from public.bonus_entries), 0, 'a manager sees nothing');
select throws_ok($$ select pg_temp.round(null, pg_temp.i(), pg_temp.simple()) $$, '42501', null, 'and adds nothing');
select throws_ok($$ select public.approve_bonus_round(pg_temp.v('r')) $$, '42501', null, 'or approves');
select pg_temp.sign_in(5);
select is((select count(*)::int from public.bonus_entries), 0, 'nor the front desk');
select pg_temp.sign_in(6);
select is((select count(*)::int from public.bonus_entries), 0, 'nor an employee');
select is((select l.amount from public.payslip_lines l join public.payslips p on p.id = l.payslip_id where p.period_month = '2027-02-01' and l.rule_code = 'BONUS'), 1750::numeric, 'who sees the bonus on their payslip');
select pg_temp.sign_in(4);
select is((select count(*)::int from public.bonus_rounds), 0, 'nor another organisation');
select throws_ok($$ select pg_temp.round(pg_temp.v('r'), pg_temp.i(), pg_temp.simple()) $$, '42501', null, 'which can''t save');
select throws_ok($$ select public.calculate_bonus_round(pg_temp.v('r')) $$, '42501', null, 'work out');
select throws_ok($$ select public.bonus_round_outdated(pg_temp.v('r')) $$, '42501', null, 'check');
select throws_ok($$ select public.save_bonus_entry(pg_temp.v('r'), pg_temp.v('suresh'), '{}', true, null, null) $$, '42501', null, 'edit');
select throws_ok($$ select public.reopen_bonus_round(pg_temp.v('r')) $$, '42501', null, 'reopen');
select throws_ok($$ select public.set_bonus_paid(pg_temp.v('r'), pg_temp.v('suresh'), null) $$, '42501', null, 'pay');
select throws_ok($$ select public.delete_bonus_round(pg_temp.v('r')) $$, '42501', null, 'or delete');
select throws_ok($$ select public.save_bonus_round(pg_temp.v('r'), pg_temp.v('other'), 'x', '2027-01-01', '2027-02-28', '2027-03-01', pg_temp.i(), pg_temp.simple()) $$, '42501', null, 'nor take one over');
select throws_ok($$ update public.bonus_entries set amount = 1 $$, '42501', null, 'amounts are written only by functions');
select throws_ok($$ select private.eval_formula('{}', '{}') $$, '42501', null, 'the inner parts are closed');
set local role anon;
select throws_ok($$ select public.calculate_bonus_round(gen_random_uuid()) $$, '42501', null, 'not without signing in');
reset role;
select * from finish();
rollback;
