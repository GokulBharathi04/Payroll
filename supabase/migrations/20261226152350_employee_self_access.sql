-- Employees read their own payslips.
--
-- A signed-in employee can read their own payslips once the payroll is approved or locked, the lines printed
-- on them (not the working lines), their worked days, and their own photo. Runs, inputs, contracts and salary
-- structures stay with payroll staff, and so does every change: these are select policies only.

create function private.my_payslip_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select p.id
  from public.payslips p
  join public.payroll_runs r on r.id = p.run_id
  where p.employee_id in (select private.my_employee_ids())
    and r.status in ('approved', 'locked');
$$;

revoke execute on function private.my_payslip_ids() from public, anon, authenticated;
grant execute on function private.my_payslip_ids() to authenticated;

create policy payslips_select_self on public.payslips for select to authenticated
  using (id in (select private.my_payslip_ids()));
create policy payslip_lines_select_self on public.payslip_lines for select to authenticated
  using (on_payslip and payslip_id in (select private.my_payslip_ids()));
create policy payslip_worked_days_select_self on public.payslip_worked_days for select to authenticated
  using (payslip_id in (select private.my_payslip_ids()));

-- Files are named <organisation_id>/<employee_id>/<kind>-<time>.<ext>. Own photo only, not the ID card.
create policy employee_files_select_self on storage.objects for select to authenticated
  using (bucket_id = 'employee-files'
         and exists (
           select 1 from public.employees e
           where e.id in (select private.my_employee_ids())
             and storage.objects.name like e.organisation_id::text || '/' || e.id::text || '/photo-%'
         ));
