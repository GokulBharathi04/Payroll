-- Saves a payslip's attendance and monthly amounts in one step, and gives a
-- locked payroll its own message (it can't be reopened, unlike an approved one).

create or replace function private.payslip_input_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_payslip uuid;
  v_run     uuid;
  v_status  text;
begin
  if tg_op = 'DELETE' then v_payslip := old.payslip_id; else v_payslip := new.payslip_id; end if;
  select p.run_id into v_run from public.payslips p where p.id = v_payslip;
  select r.status into v_status from public.payroll_runs r where r.id = v_run;
  if v_status = 'locked' then
    raise exception 'This payroll is locked. Correct it in next month''s payroll as arrears.';
  end if;
  if v_status = 'approved' then
    raise exception 'This payroll is approved. Reopen it to change attendance or amounts.';
  end if;
  if v_status = 'calculated' then
    update public.payroll_runs set status = 'draft' where id = v_run;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create function public.save_payslip_entries(
  p_payslip_id uuid,
  p_lop_days   numeric,
  p_ot_hours   numeric,
  p_inputs     jsonb      -- {"INCENTIVE": 1500, "MEALS": 600}; 0 or null removes the amount
) returns void language plpgsql security definer set search_path = '' as $$
declare
  v_ps  public.payslips;
  k     text;
  val   jsonb;
  v_amt numeric;
begin
  select * into v_ps from public.payslips where id = p_payslip_id;
  if not found then raise exception 'Payslip not found'; end if;
  perform private.assert_payroll_access(v_ps.organisation_id);
  if coalesce(p_lop_days, 0) < 0 or coalesce(p_lop_days, 0) > v_ps.month_days then
    raise exception 'Unpaid days must be between 0 and %', v_ps.month_days;
  end if;
  if coalesce(p_ot_hours, 0) < 0 then raise exception 'Overtime hours can''t be negative'; end if;

  insert into public.payslip_worked_days (payslip_id, organisation_id, code, days, hours) values
    (p_payslip_id, v_ps.organisation_id, 'LOP', coalesce(p_lop_days, 0), 0),
    (p_payslip_id, v_ps.organisation_id, 'OT_HOURS', 0, coalesce(p_ot_hours, 0))
  on conflict (payslip_id, code) do update set days = excluded.days, hours = excluded.hours;

  for k, val in select * from jsonb_each(coalesce(p_inputs, '{}'::jsonb)) loop
    v_amt := case when jsonb_typeof(val) = 'number' then (val #>> '{}')::numeric else null end;
    if v_amt is null or v_amt = 0 then
      delete from public.payslip_inputs where payslip_id = p_payslip_id and code = upper(k);
    else
      insert into public.payslip_inputs (payslip_id, organisation_id, code, amount)
      values (p_payslip_id, v_ps.organisation_id, upper(k), v_amt)
      on conflict (payslip_id, code) do update set amount = excluded.amount;
    end if;
  end loop;
end $$;

revoke execute on function private.payslip_input_guard() from public, anon, authenticated;
revoke execute on function public.save_payslip_entries(uuid, numeric, numeric, jsonb) from public, anon;
grant execute on function public.save_payslip_entries(uuid, numeric, numeric, jsonb) to authenticated;
