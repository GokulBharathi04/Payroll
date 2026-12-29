-- Employees see two amounts a month: their salary (take-home pay) and what was taken for chits. Full payslips are for
-- the owner and payroll (Pixie's rule, 28 Dec 2026), so the policies that let employees read their own payslips go.
drop policy payslips_select_self on public.payslips;
drop policy payslip_lines_select_self on public.payslip_lines;
drop policy payslip_worked_days_select_self on public.payslip_worked_days;
drop policy payslip_line_items_select_self on public.payslip_line_items;

-- One row for each approved or locked payroll of this employee, newest first; nothing for anyone else's record.
create function public.my_salaries(p_employee_id uuid)
returns table (period_month date, salary numeric, chit numeric)
language sql stable security definer set search_path = '' as $$
  select p.period_month, p.net_pay,
    coalesce((select abs(sum(l.amount))
              from public.payslip_lines l
              join public.salary_rules s on s.version_id = p.version_id and s.code = l.rule_code and s.amount_type = 'chit'
              where l.payslip_id = p.id), 0)
  from public.payslips p
  where p.employee_id = p_employee_id and p.id in (select private.my_payslip_ids())
  order by p.period_month desc;
$$;
revoke execute on function public.my_salaries(uuid) from public, anon;
grant execute on function public.my_salaries(uuid) to authenticated;
revoke execute on function private.my_payslip_ids() from authenticated;
