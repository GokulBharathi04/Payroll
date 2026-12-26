-- When payroll can be changed, and the Manager role.
--
-- Payroll runs, attendance and monthly amounts can be added or changed only from the 1st to the 15th (the date in
-- India), and only for last month and this month. Calculating, approving and locking stay open, so work that has
-- been entered can always be finished. Each case has its own error code:
--   PR001 outside the 1st to 15th · PR002 the month is too old · PR003 the month hasn't started

-- ---------------------------------------------------------------------------
-- The dates
-- ---------------------------------------------------------------------------
create function private.check_payroll_month(p_month date)
returns void language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := private.today_in_india();
  v_this  date := date_trunc('month', v_today::timestamp)::date;
  v_last  date := (v_this - interval '1 month')::date;
  v_only  text := format('Only %s and %s can be worked on now.', to_char(v_last, 'FMMonth YYYY'), to_char(v_this, 'FMMonth YYYY'));
begin
  if p_month is null then raise exception 'Choose the month'; end if;
  if p_month < v_last then
    raise exception '% is too old to change. %', to_char(p_month, 'FMMonth YYYY'), v_only using errcode = 'PR002';
  end if;
  if p_month >= v_this + interval '1 month' then
    raise exception '% hasn''t started yet. %', to_char(p_month, 'FMMonth YYYY'), v_only using errcode = 'PR003';
  end if;
  if extract(day from v_today) > 15 and p_month = v_last then
    raise exception '% could be changed until %. Put corrections in the % payroll as arrears; it opens on %.', to_char(v_last, 'FMMonth YYYY'),
      to_char(v_this + 14, 'DD Mon YYYY'), to_char(v_this, 'FMMonth YYYY'), to_char(v_this + interval '1 month', 'DD Mon YYYY') using errcode = 'PR001';
  elsif extract(day from v_today) > 15 then
    raise exception 'Payroll can be added or changed only from the 1st to the 15th. It opens again on %.',
      to_char(v_this + interval '1 month', 'DD Mon YYYY') using errcode = 'PR001';
  end if;
end $$;

create function private.check_payroll_run_open(p_run_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if v_run.status = 'locked' then
    raise exception 'This payroll is locked. Correct it in next month''s payroll as arrears.';
  end if;
  perform private.check_payroll_month(v_run.period_month);
end $$;

-- For the screens: whether payroll can be changed today, for which months, and when it opens next.
create function public.payroll_window()
returns table (is_open boolean, first_month date, last_month date, closes_on date, next_open date)
language sql stable security definer set search_path = '' as $$
  select extract(day from t.today) <= 15, (t.month - interval '1 month')::date, t.month, t.month + 14, (t.month + interval '1 month')::date
  from (select d.today, date_trunc('month', d.today::timestamp)::date as month from (select private.today_in_india() as today) d) t;
$$;

-- The functions below replace earlier versions; each gets the date check; reopening and deleting also change as noted.
create or replace function public.create_payroll_run(p_organisation_id uuid, p_outlet_id uuid, p_period_month date)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  perform private.assert_payroll_access(p_organisation_id);
  perform private.check_payroll_month(date_trunc('month', p_period_month::timestamp)::date);
  return private.build_payroll_run(p_organisation_id, p_outlet_id, p_period_month);
end $$;

create or replace function public.refresh_payroll_run(p_run_id uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  v_n   integer;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  perform private.check_payroll_run_open(p_run_id);
  if v_run.status not in ('draft', 'calculated') then
    raise exception 'This payroll is %. Reopen it to add employees.', v_run.status;
  end if;
  v_n := private.add_run_payslips(p_run_id);
  if v_n > 0 then perform public.calculate_payroll_run(p_run_id); end if;
  return v_n;
end $$;

create or replace function public.reopen_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status <> 'approved' then
    raise exception 'Only an approved payroll can be reopened';
  end if;
  perform private.check_payroll_run_open(p_run_id);
  -- Back to draft: switches, bills or EMIs may have changed since. approved_at stays, so a payroll that was once
  -- approved can be told from one that never was (see delete_payroll_run).
  update public.payroll_runs set status = 'draft', approved_by = null where id = p_run_id;
end $$;

create or replace function public.delete_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  -- One forgotten in an older month and never approved can go; otherwise it would hold up later payrolls.
  if v_run.status not in ('draft', 'calculated') or v_run.approved_at is not null
     or v_run.period_month >= (select w.first_month from public.payroll_window() w) then
    perform private.check_payroll_run_open(p_run_id);
  end if;
  delete from public.payroll_runs where id = p_run_id;
end $$;

create or replace function private.run_payslip_map(p_run_id uuid, p_rows jsonb)
returns table (employee_no text, payslip_id uuid, organisation_id uuid, month_days integer, row_data jsonb)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_run     public.payroll_runs;
  v_missing text;
  v_dupes   text;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll run not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  perform private.check_payroll_run_open(p_run_id);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'The file has no rows to import';
  end if;

  select string_agg(n, ', ') into v_dupes from (
    select upper(trim(r ->> 'employee_no')) n from jsonb_array_elements(p_rows) r
    group by 1 having count(*) > 1) d;
  if v_dupes is not null then raise exception 'These employee numbers appear more than once: %', v_dupes; end if;

  select string_agg(upper(trim(r ->> 'employee_no')), ', ') into v_missing
  from jsonb_array_elements(p_rows) r
  where not exists (select 1 from public.payslips p join public.employees e on e.id = p.employee_id
                    where p.run_id = p_run_id and e.employee_no = upper(trim(r ->> 'employee_no')));
  if v_missing is not null then
    raise exception 'These employee numbers are not in this payroll run: %', v_missing;
  end if;

  return query
    select e.employee_no, p.id, p.organisation_id, p.month_days, r
    from jsonb_array_elements(p_rows) r
    join public.employees e on e.employee_no = upper(trim(r ->> 'employee_no')) and e.organisation_id = v_run.organisation_id
    join public.payslips p on p.employee_id = e.id and p.run_id = p_run_id;
end $$;

create or replace function public.save_payslip_entries(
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
  perform private.check_payroll_run_open(v_ps.run_id);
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

-- Attendance and monthly amounts are written only by the functions above, so the dates can't be skipped.
revoke insert, update, delete on public.payslip_worked_days, public.payslip_inputs from authenticated;
-- Column grants are separate from table grants.
revoke insert (payslip_id, organisation_id, code, days, hours), update (days, hours) on public.payslip_worked_days from authenticated;
revoke insert (payslip_id, organisation_id, code, amount, note), update (amount, note) on public.payslip_inputs from authenticated;

-- ---------------------------------------------------------------------------
-- Manager: a role with outlets, like a supervisor
-- ---------------------------------------------------------------------------
alter table public.organisation_members drop constraint organisation_members_role_check;
alter table public.organisation_members add constraint organisation_members_role_check
  check (role in ('owner', 'payroll', 'front_desk', 'manager', 'supervisor', 'device'));

create or replace function private.check_team_roles(p_organisation_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text;
begin
  if coalesce(cardinality(p_roles), 0) = 0 then
    raise exception 'Choose at least one role';
  end if;
  foreach v_role in array p_roles loop
    if v_role is null or v_role not in ('owner', 'payroll', 'front_desk', 'manager', 'supervisor') then
      raise exception 'Unknown role: %', coalesce(v_role, '');
    end if;
  end loop;
  if 'supervisor' = any (p_roles) and coalesce(cardinality(p_outlet_ids), 0) = 0 then
    raise exception 'A supervisor needs at least one outlet';
  end if;
  if 'manager' = any (p_roles) and coalesce(cardinality(p_outlet_ids), 0) = 0 then
    raise exception 'A manager needs at least one outlet';
  end if;
  if exists (
    select 1 from unnest(coalesce(p_outlet_ids, '{}'::uuid[])) as o(id)
    where not exists (
      select 1 from public.outlets t where t.id = o.id and t.organisation_id = p_organisation_id
    )
  ) then
    raise exception 'That outlet isn''t in this organisation';
  end if;
end $$;

create or replace function public.set_member_roles(
  p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_staff boolean;
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  -- A staff login is one linked to an employee of this organisation (whether or not they have left).
  v_staff := exists (
    select 1 from public.employees e
    where e.organisation_id = p_organisation_id and e.user_id = p_user_id
  );
  if not v_staff and not exists (
    select 1 from public.organisation_members m
    where m.organisation_id = p_organisation_id and m.user_id = p_user_id
  ) then
    raise exception 'That person has no login in this organisation';
  end if;

  if not v_staff then
    perform private.check_team_roles(p_organisation_id, p_roles, p_outlet_ids);
  elsif coalesce(cardinality(p_roles), 0) = 0 then
    -- Taking every role off a staff login keeps their employee login.
    p_roles := '{}';
    p_outlet_ids := '{}';
  else
    perform private.check_team_roles(p_organisation_id, p_roles, p_outlet_ids);
    if exists (select 1 from unnest(p_roles) as r where r not in ('manager', 'supervisor', 'front_desk')) then
      raise exception 'Staff logins can only be managers, supervisors or front desk';
    end if;
  end if;
  perform private.replace_member_roles(p_organisation_id, p_user_id, p_roles, p_outlet_ids, (select auth.uid()));
end $$;

create function private.managed_outlet_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select o.outlet_id from public.member_outlets o
  where o.user_id = (select auth.uid())
    and exists (select 1 from public.organisation_members m
                where m.organisation_id = o.organisation_id and m.user_id = o.user_id and m.role = 'manager');
$$;

-- Who works at the manager's outlets. No pay, bank or ID details.
create function public.outlet_staff(p_organisation_id uuid)
returns table (employee_id uuid, employee_no text, full_name text, designation text, department text, phone text,
               outlet_id uuid, date_of_joining date)
language sql stable security definer set search_path = '' as $$
  select e.id, e.employee_no, e.full_name, e.designation, e.department, e.phone, e.outlet_id, e.date_of_joining
  from public.employees e
  where e.organisation_id = p_organisation_id and e.is_active and e.outlet_id in (select private.managed_outlet_ids())
  order by e.employee_no;
$$;

-- A manager adds someone to one of their outlets; payroll sets the pay, bank and ID details. Returns the employee number.
create function public.add_employee(
  p_outlet_id uuid, p_full_name text, p_designation text, p_department text, p_date_of_joining date, p_phone text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  o    public.outlets;
  v_no text;
begin
  if p_outlet_id is null or p_outlet_id not in (select private.managed_outlet_ids()) then
    raise exception 'You can add employees only to your own outlets' using errcode = '42501';
  end if;
  select * into o from public.outlets where id = p_outlet_id;
  if not o.is_active then raise exception 'This outlet is closed'; end if;
  if coalesce(trim(p_full_name), '') = '' then raise exception 'Enter the employee''s name'; end if;
  if p_date_of_joining is null then raise exception 'Give the date of joining'; end if;
  insert into public.employees (organisation_id, outlet_id, full_name, designation, department, state_code, date_of_joining, phone)
  values (o.organisation_id, o.id, trim(p_full_name), nullif(trim(p_designation), ''), nullif(trim(p_department), ''),
          o.state_code, p_date_of_joining, nullif(trim(p_phone), ''))
  returning employee_no into v_no;
  return v_no;
end $$;

revoke execute on function private.check_payroll_month(date), private.check_payroll_run_open(uuid), private.managed_outlet_ids()
  from public, anon, authenticated;
revoke execute on function public.payroll_window(), public.outlet_staff(uuid),
  public.add_employee(uuid, text, text, text, date, text) from public, anon;
grant execute on function public.payroll_window(), public.outlet_staff(uuid),
  public.add_employee(uuid, text, text, text, date, text) to authenticated;
