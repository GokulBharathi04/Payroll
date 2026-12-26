-- Attendance and advance uploads, and employee file access between organisations.
begin;
select plan(9);

insert into auth.users (id, email, aud, role) values
  ('33333333-3333-3333-3333-333333333333', 'owner3@example.com', 'authenticated', 'authenticated'),
  ('44444444-4444-4444-4444-444444444444', 'owner4@example.com', 'authenticated', 'authenticated');

-- The payroll dates: the tests run as if today were the 10th of this month.
create or replace function private.today_in_india() returns date language sql stable set search_path = '' as $$
  select (date_trunc('month', now() at time zone 'Asia/Kolkata'))::date + 9 $$;

select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', true);
set local role authenticated;
select set_config('test.org', public.create_organisation('Upload kitchen', 'KL')::text, true);
select public.load_sample_data(current_setting('test.org')::uuid);
select set_config('test.run', (select id from public.payroll_runs where status <> 'locked')::text, true);
select set_config('test.locked', (select id from public.payroll_runs where status = 'locked')::text, true);
select set_config('test.emp', (select e.employee_no from public.employees e join public.payslips p on p.employee_id = e.id
  where p.run_id = current_setting('test.run')::uuid order by e.employee_no limit 1), true);

select is(
  public.import_attendance(current_setting('test.run')::uuid,
    jsonb_build_array(jsonb_build_object('employee_no', lower(current_setting('test.emp')), 'lop_days', 2.5, 'ot_hours', 6))),
  1, 'attendance rows are saved, employee numbers in any case');
select is(
  (select w.days from public.payslip_worked_days w join public.payslips p on p.id = w.payslip_id join public.employees e on e.id = p.employee_id
   where p.run_id = current_setting('test.run')::uuid and e.employee_no = current_setting('test.emp') and w.code = 'LOP'),
  2.50::numeric, 'unpaid days saved');
select is((select status from public.payroll_runs where id = current_setting('test.run')::uuid), 'draft', 'an upload needs a recalculation');

select throws_like(
  $$ select public.import_attendance(current_setting('test.run')::uuid, '[{"employee_no":"E9999","lop_days":1}]') $$,
  '%not in this payroll run: E9999%', 'unknown employee numbers are refused');
select throws_like(
  $$ select public.import_attendance(current_setting('test.locked')::uuid,
       jsonb_build_array(jsonb_build_object('employee_no', current_setting('test.emp'), 'lop_days', 1))) $$,
  '%locked%', 'a locked run can''t take uploads');

select is(
  public.import_advances(current_setting('test.run')::uuid,
    jsonb_build_array(jsonb_build_object('employee_no', current_setting('test.emp'), 'amount', 1200, 'note', 'Nov advance'))),
  1, 'advance rows are saved');
select is(
  (select i.amount from public.payslip_inputs i join public.payslips p on p.id = i.payslip_id join public.employees e on e.id = p.employee_id
   where p.run_id = current_setting('test.run')::uuid and e.employee_no = current_setting('test.emp') and i.code = 'ADVANCE'),
  1200.00::numeric, 'advance recovery saved');

-- Another organisation's owner can't upload into this run or see its files
reset role;
insert into storage.objects (bucket_id, name, owner_id)
values ('employee-files', current_setting('test.org') || '/x/photo-1.png', '33333333-3333-3333-3333-333333333333');
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-4444-444444444444","role":"authenticated"}', true);
set local role authenticated;
select throws_like(
  $$ select public.import_advances(current_setting('test.run')::uuid,
       jsonb_build_array(jsonb_build_object('employee_no', current_setting('test.emp'), 'amount', 1))) $$,
  '%access%', 'other organisations can''t upload');
select is((select count(*)::int from storage.objects where bucket_id = 'employee-files'), 0, 'other organisations can''t see employee files');

select * from finish();
rollback;
