-- Job roles, where each employee works over time, and labour cost by outlet.
--
-- employee_assignments is the record of where someone works. employees.outlet_id is only their current home
-- outlet, kept in step by the functions below and a daily job for transfers dated in the future. Payroll reads
-- the record, never employees.outlet_id, so a late job can't put a payslip in the wrong outlet.

create extension if not exists btree_gist with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

-- ---------------------------------------------------------------------------
-- Job roles
-- ---------------------------------------------------------------------------
create table public.job_roles (
  id                   uuid primary key default gen_random_uuid(),
  organisation_id      uuid not null references public.organisations(id) on delete cascade,
  title                text not null check (length(trim(title)) > 0),
  department           text,
  description          text,
  responsibilities     text,            -- one per line
  default_structure_id uuid,
  is_active            boolean not null default true,
  created_at           timestamptz not null default now(),
  foreign key (default_structure_id, organisation_id) references public.salary_structures (id, organisation_id),
  unique (id, organisation_id)
);
create unique index job_roles_title_idx on public.job_roles (organisation_id, lower(trim(title)));

alter table public.employees
  add column job_role_id uuid,
  add foreign key (job_role_id, organisation_id) references public.job_roles (id, organisation_id);
create index employees_job_role_idx on public.employees (job_role_id);

-- Designation and department are copies of the role's, so payslips and lists can keep reading them.
create function private.employee_role_fields()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.job_role_id is not null then
    select r.title, r.department into new.designation, new.department
    from public.job_roles r where r.id = new.job_role_id and r.organisation_id = new.organisation_id;
  elsif tg_op = 'UPDATE' and old.job_role_id is not null then
    new.designation := null;
    new.department := null;
  end if;
  return new;
end $$;
create trigger employee_role_fields before insert or update of job_role_id, designation, department on public.employees
  for each row execute function private.employee_role_fields();

create function private.job_role_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.employees set designation = new.title, department = new.department where job_role_id = new.id;
  return new;
end $$;
create trigger job_role_changed after update of title, department on public.job_roles
  for each row execute function private.job_role_changed();

-- Makes roles from the designations typed so far and links the employees. The same designation in another
-- department becomes its own role, "Cook (Service)", so nobody's department is lost.
create function private.link_job_roles(p_organisation_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  with pairs as (
    select trim(e.designation) as title, nullif(trim(e.department), '') as department,
           row_number() over (partition by lower(trim(e.designation))
             order by (nullif(trim(e.department), '') is null), count(*) desc, min(e.employee_no)) as n
    from public.employees e
    where e.organisation_id = p_organisation_id and e.job_role_id is null and trim(coalesce(e.designation, '')) <> ''
    group by 1, 2)
  insert into public.job_roles (organisation_id, title, department)
  select p_organisation_id, p.title, p.department from pairs p where p.n = 1
  on conflict do nothing;

  insert into public.job_roles (organisation_id, title, department)
  select distinct on (lower(trim(e.designation)), lower(trim(e.department)))
         p_organisation_id, r.title || ' (' || trim(e.department) || ')', trim(e.department)
  from public.employees e
  join public.job_roles r on r.organisation_id = e.organisation_id and lower(trim(r.title)) = lower(trim(e.designation))
  where e.organisation_id = p_organisation_id and e.job_role_id is null and trim(coalesce(e.department, '')) <> ''
    and lower(trim(e.department)) <> lower(coalesce(trim(r.department), ''))
  order by lower(trim(e.designation)), lower(trim(e.department)), e.employee_no
  on conflict do nothing;

  update public.employees e set job_role_id = (
    select r.id from public.job_roles r
    where r.organisation_id = e.organisation_id
      and lower(trim(r.title)) in (lower(trim(e.designation)), lower(trim(e.designation) || ' (' || coalesce(trim(e.department), '') || ')'))
    order by length(r.title) desc limit 1)
  where e.organisation_id = p_organisation_id and e.job_role_id is null and trim(coalesce(e.designation, '')) <> '';
end $$;

-- ---------------------------------------------------------------------------
-- Where each employee works
-- ---------------------------------------------------------------------------
create table public.employee_assignments (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  outlet_id       uuid not null,
  kind            text not null check (kind in ('home', 'temporary')),
  effective_from  date not null,
  effective_to    date,
  reason          text,
  created_by      uuid,
  created_at      timestamptz not null default now(),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (outlet_id, organisation_id)   references public.outlets (id, organisation_id),
  check (effective_to is null or effective_to >= effective_from),
  check (kind = 'home' or effective_to is not null),
  constraint employee_assignments_one_home exclude using gist
    (employee_id with =, daterange(effective_from, effective_to, '[]') with &&) where (kind = 'home'),
  constraint employee_assignments_one_visit exclude using gist
    (employee_id with =, outlet_id with =, daterange(effective_from, effective_to, '[]') with &&) where (kind = 'temporary')
);
create index employee_assignments_outlet_idx on public.employee_assignments (organisation_id, outlet_id);

insert into public.employee_assignments (organisation_id, employee_id, outlet_id, kind, effective_from)
select e.organisation_id, e.id, e.outlet_id, 'home', e.date_of_joining from public.employees e;

create function private.home_outlet_on(p_employee_id uuid, p_on date)
returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select a.outlet_id from public.employee_assignments a
     where a.employee_id = p_employee_id and a.kind = 'home' and a.effective_from <= p_on
     order by a.effective_from desc limit 1),
    (select e.outlet_id from public.employees e where e.id = p_employee_id));
$$;

-- ---------------------------------------------------------------------------
-- The outlet a payslip belongs to: the home outlet on the last day of the month, or on the leaving date.
-- One in a payroll for a single outlet stays with that outlet.
-- ---------------------------------------------------------------------------
alter table public.payslips add column outlet_id uuid;
alter table public.payslips disable trigger payslips_guard;
update public.payslips p set outlet_id = coalesce(r.outlet_id, e.outlet_id)
from public.payroll_runs r, public.employees e where r.id = p.run_id and e.id = p.employee_id;
alter table public.payslips enable trigger payslips_guard;

create function private.payslip_outlet()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  select coalesce(r.outlet_id, private.home_outlet_on(e.id, least(private.month_end(new.period_month), e.date_of_leaving)))
  into new.outlet_id
  from public.payroll_runs r, public.employees e where r.id = new.run_id and e.id = new.employee_id;
  return new;
end $$;
create trigger payslip_outlet before insert on public.payslips
  for each row execute function private.payslip_outlet();

alter table public.payslips
  alter column outlet_id set not null,
  add foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id);
create index payslips_outlet_idx on public.payslips (organisation_id, period_month, outlet_id);

-- After a move or a new leaving date: the employee's current outlet, and payslips not approved yet.
create function private.refresh_outlet(p_employee_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.employees e set outlet_id = o.id, state_code = o.state_code
  from public.outlets o
  where e.id = p_employee_id and o.id = private.home_outlet_on(e.id, least(private.today_in_india(), e.date_of_leaving)) and o.id <> e.outlet_id;
  update public.payslips p set outlet_id = x.outlet_id
  from (select s.id, private.home_outlet_on(e.id, least(private.month_end(s.period_month), e.date_of_leaving)) as outlet_id
        from public.payslips s join public.employees e on e.id = s.employee_id join public.payroll_runs r on r.id = s.run_id
        where s.employee_id = p_employee_id and r.outlet_id is null and r.status in ('draft', 'calculated')) x
  where p.id = x.id and p.outlet_id <> x.outlet_id;
end $$;

create function private.employee_dates_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
declare a public.employee_assignments;
begin
  if tg_op = 'INSERT' then
    insert into public.employee_assignments (organisation_id, employee_id, outlet_id, kind, effective_from, created_by)
    values (new.organisation_id, new.id, new.outlet_id, 'home', new.date_of_joining, (select auth.uid()));
    return new;
  end if;
  if new.date_of_joining is distinct from old.date_of_joining then
    select * into a from public.employee_assignments x where x.employee_id = new.id and x.kind = 'home' order by x.effective_from limit 1;
    if a.effective_to < new.date_of_joining then
      raise exception 'There is a transfer on %. The joining date must be before it.', to_char(a.effective_to + 1, 'DD Mon YYYY');
    end if;
    update public.employee_assignments set effective_from = new.date_of_joining where id = a.id;
  end if;
  if new.date_of_leaving is distinct from old.date_of_leaving then
    perform private.refresh_outlet(new.id);
  end if;
  return new;
end $$;
create trigger employee_dates_changed after insert or update of date_of_joining, date_of_leaving on public.employees
  for each row execute function private.employee_dates_changed();

-- Transfers dated in the future take effect on the day (scheduled just after midnight in India).
create function private.apply_due_transfers()
returns void language plpgsql security definer set search_path = '' as $$
declare e record;
begin
  for e in select x.id from public.employees x where x.outlet_id <> private.home_outlet_on(x.id, least(private.today_in_india(), x.date_of_leaving)) loop
    perform private.refresh_outlet(e.id);
  end loop;
end $$;
select cron.schedule('payroll-apply-due-transfers', '35 18 * * *', 'select private.apply_due_transfers()');

-- Replaces the payroll model's version: a payroll for one outlet picks people by their home outlet for that month.
create or replace function private.add_run_payslips(p_run_id uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_run     public.payroll_runs;
  v_end     date;
  v_days    integer;
  v_lop     integer;
  v_version uuid;
  v_payslip uuid;
  v_count   integer := 0;
  e         record;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  v_end  := (v_run.period_month + interval '1 month' - interval '1 day')::date;
  v_days := extract(day from v_end)::integer;

  for e in
    select emp.id, emp.full_name, emp.date_of_joining, emp.date_of_leaving, c.id as contract_id, c.structure_id, s.name as structure_name
    from public.employees emp
    join lateral (
      select c.* from public.employee_contracts c
      where c.employee_id = emp.id and c.effective_from <= v_end
        and (c.effective_to is null or c.effective_to >= v_run.period_month)
      order by c.effective_from desc limit 1
    ) c on true
    join public.salary_structures s on s.id = c.structure_id
    where emp.organisation_id = v_run.organisation_id
      and (v_run.outlet_id is null or private.home_outlet_on(emp.id, least(v_end, emp.date_of_leaving)) = v_run.outlet_id)
      and emp.date_of_joining <= v_end
      and (emp.date_of_leaving is null or emp.date_of_leaving >= v_run.period_month)
      and (emp.is_active or emp.date_of_leaving is not null)
      and not exists (select 1 from public.payslips p where p.employee_id = emp.id and p.period_month = v_run.period_month)
    order by emp.employee_no
  loop
    select v.id into v_version from public.structure_versions v
    where v.structure_id = e.structure_id and v.status = 'active';
    if v_version is null then
      raise exception 'Salary structure "%" (used by %) has no active version', e.structure_name, e.full_name;
    end if;

    v_lop := greatest(0, e.date_of_joining - v_run.period_month)
           + case when e.date_of_leaving is not null and e.date_of_leaving < v_end then v_end - e.date_of_leaving else 0 end;

    insert into public.payslips (organisation_id, run_id, employee_id, contract_id, version_id, period_month, month_days, paid_days)
    values (v_run.organisation_id, p_run_id, e.id, e.contract_id, v_version, v_run.period_month, v_days, v_days - v_lop)
    returning id into v_payslip;
    insert into public.payslip_worked_days (payslip_id, organisation_id, code, days, hours) values
      (v_payslip, v_run.organisation_id, 'LOP', v_lop, 0),
      (v_payslip, v_run.organisation_id, 'OT_HOURS', 0, 0);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- People with pay set for the month but no payslip in any payroll, though a payroll covering their outlet exists.
-- It happens when someone is added, or moves in, after that payroll was made.
create function public.payroll_run_missing(p_run_id uuid)
returns table (employee_id uuid, employee_no text, full_name text, outlet_id uuid)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_run public.payroll_runs;
  v_end date;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  v_end := private.month_end(v_run.period_month);
  return query
  select e.id, e.employee_no, e.full_name, h.outlet_id
  from public.employees e
  cross join lateral (select private.home_outlet_on(e.id, least(v_end, e.date_of_leaving)) as outlet_id) h
  where e.organisation_id = v_run.organisation_id and e.date_of_joining <= v_end
    and (e.date_of_leaving is null or e.date_of_leaving >= v_run.period_month)
    and (e.is_active or e.date_of_leaving is not null)
    and exists (select 1 from public.employee_contracts c where c.employee_id = e.id and c.effective_from <= v_end
                and (c.effective_to is null or c.effective_to >= v_run.period_month))
    and not exists (select 1 from public.payslips p where p.employee_id = e.id and p.period_month = v_run.period_month)
    and exists (select 1 from public.payroll_runs r where r.organisation_id = e.organisation_id and r.period_month = v_run.period_month
                and (r.outlet_id is null or r.outlet_id = h.outlet_id))
  order by e.employee_no;
end $$;

-- ---------------------------------------------------------------------------
-- Moving people (owner and payroll)
-- ---------------------------------------------------------------------------
-- Checks access and that the move can be made, and returns the employee, locked.
create function private.employee_for_move(p_employee_id uuid, p_outlet_id uuid, p_from date)
returns public.employees language plpgsql security definer set search_path = '' as $$
declare
  e public.employees;
  o public.outlets;
begin
  select * into e from public.employees where id = p_employee_id for update;
  perform private.assert_payroll_access(e.organisation_id);
  select * into o from public.outlets where id = p_outlet_id and organisation_id = e.organisation_id;
  if not found then raise exception 'Choose an outlet'; end if;
  if not o.is_active then raise exception 'This outlet is closed'; end if;
  if p_from is null then raise exception 'Give the date it starts'; end if;
  if not e.is_active or e.date_of_leaving < p_from then raise exception '% has left by then', e.full_name; end if;
  if p_from < e.date_of_joining then raise exception '% joined on %', e.full_name, to_char(e.date_of_joining, 'DD Mon YYYY'); end if;
  perform private.check_move_month(p_employee_id, p_from);
  return e;
end $$;

-- An approved payslip's outlet is final, so nothing about that month can move any more.
create function private.check_move_month(p_employee_id uuid, p_from date)
returns void language plpgsql security definer set search_path = '' as $$
declare v_month date;
begin
  -- Nobody approves these payrolls until the move is finished.
  perform 1 from public.payroll_runs r
  where r.id in (select p.run_id from public.payslips p where p.employee_id = p_employee_id and private.month_end(p.period_month) >= p_from)
  order by r.id for share;
  select max(p.period_month) into v_month
  from public.payslips p join public.payroll_runs r on r.id = p.run_id
  where p.employee_id = p_employee_id and private.month_end(p.period_month) >= p_from and r.status in ('approved', 'locked');
  if v_month is not null then
    raise exception 'The payroll for % is already approved. Choose a date after it.', to_char(v_month, 'FMMonth YYYY');
  end if;
end $$;

create function public.transfer_employee(p_employee_id uuid, p_outlet_id uuid, p_from date, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  e    public.employees;
  h    public.employee_assignments;
  v_id uuid;
begin
  e := private.employee_for_move(p_employee_id, p_outlet_id, p_from);
  select * into h from public.employee_assignments where employee_id = p_employee_id and kind = 'home' and effective_to is null;
  if h.outlet_id = p_outlet_id then raise exception '% is already at this outlet', e.full_name; end if;
  if p_from < h.effective_from then
    raise exception 'The date must be on or after %, when the last move started', to_char(h.effective_from, 'DD Mon YYYY');
  end if;
  if p_from = h.effective_from then     -- the wrong outlet was chosen
    if exists (select 1 from public.employee_assignments a where a.employee_id = p_employee_id and a.kind = 'home'
               and a.effective_to = h.effective_from - 1 and a.outlet_id = p_outlet_id) then
      raise exception 'Cancel the last transfer to put % back', e.full_name;
    end if;
    update public.employee_assignments set outlet_id = p_outlet_id, reason = coalesce(nullif(trim(p_reason), ''), reason),
      created_by = (select auth.uid()) where id = h.id returning id into v_id;
  else
    update public.employee_assignments set effective_to = p_from - 1 where id = h.id;
    insert into public.employee_assignments (organisation_id, employee_id, outlet_id, kind, effective_from, reason, created_by)
    values (e.organisation_id, p_employee_id, p_outlet_id, 'home', p_from, nullif(trim(p_reason), ''), (select auth.uid()))
    returning id into v_id;
  end if;
  perform private.refresh_outlet(p_employee_id);
  return v_id;
end $$;

create function public.cancel_transfer(p_assignment_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.employee_assignments;
begin
  select * into a from public.employee_assignments where id = p_assignment_id;
  perform private.assert_payroll_access(a.organisation_id);
  perform 1 from public.employees where id = a.employee_id for update;
  if a.kind <> 'home' or a.effective_to is not null then raise exception 'Only the newest transfer can be cancelled'; end if;
  if not exists (select 1 from public.employee_assignments x where x.employee_id = a.employee_id and x.kind = 'home' and x.id <> a.id) then
    raise exception 'This is their first outlet, so there is no transfer to cancel';
  end if;
  perform private.check_move_month(a.employee_id, a.effective_from);
  delete from public.employee_assignments where id = a.id;
  update public.employee_assignments set effective_to = null
  where employee_id = a.employee_id and kind = 'home' and effective_to = a.effective_from - 1;
  perform private.refresh_outlet(a.employee_id);
end $$;

create function public.reassign_employee(p_employee_id uuid, p_outlet_id uuid, p_from date, p_to date, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  e    public.employees;
  v_id uuid;
begin
  e := private.employee_for_move(p_employee_id, p_outlet_id, p_from);
  if p_to is null or p_to < p_from then raise exception 'Give the last day, on or after the first'; end if;
  if e.date_of_leaving < p_to then raise exception '% has left by then', e.full_name; end if;
  if private.home_outlet_on(p_employee_id, p_from) = p_outlet_id then
    raise exception 'That is already % home outlet', e.full_name || '''s';
  end if;
  if exists (select 1 from public.employee_assignments a where a.employee_id = p_employee_id and a.kind = 'temporary'
             and a.outlet_id = p_outlet_id and a.effective_from <= p_to and a.effective_to >= p_from) then
    raise exception '% is already working there on some of those days', e.full_name;
  end if;
  insert into public.employee_assignments (organisation_id, employee_id, outlet_id, kind, effective_from, effective_to, reason, created_by)
  values (e.organisation_id, p_employee_id, p_outlet_id, 'temporary', p_from, p_to, nullif(trim(p_reason), ''), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

-- Ends a temporary move early; p_on is the last day there. A day before it starts removes it.
create function public.end_assignment(p_assignment_id uuid, p_on date)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.employee_assignments;
begin
  select * into a from public.employee_assignments where id = p_assignment_id for update;
  perform private.assert_payroll_access(a.organisation_id);
  if a.kind <> 'temporary' then raise exception 'A home outlet changes with a transfer'; end if;
  if p_on is null then raise exception 'Give the last day'; end if;
  if p_on >= a.effective_to then raise exception 'This already ends on %', to_char(a.effective_to, 'DD Mon YYYY'); end if;
  perform private.check_move_month(a.employee_id, greatest(p_on + 1, a.effective_from));
  if p_on < a.effective_from then
    delete from public.employee_assignments where id = a.id;
  else
    update public.employee_assignments set effective_to = p_on where id = a.id;
  end if;
end $$;

-- The signed-in employee's coming moves and where they are helping out now, without the reasons.
create function public.my_outlet_moves()
returns table (outlet_id uuid, kind text, effective_from date, effective_to date)
language sql stable security definer set search_path = '' as $$
  select a.outlet_id, a.kind, a.effective_from, a.effective_to
  from public.employee_assignments a
  where a.employee_id in (select private.my_employee_ids())
    and case a.kind when 'home' then a.effective_from > private.today_in_india()
        else a.effective_to >= private.today_in_india() and a.outlet_id <> private.home_outlet_on(a.employee_id, greatest(a.effective_from, private.today_in_india())) end
  order by a.effective_from;
$$;

-- ---------------------------------------------------------------------------
-- Labour cost
-- ---------------------------------------------------------------------------
-- What each outlet's staff cost in a month. Runs as the caller, so only owner and payroll get rows.
-- All of a payslip goes to its outlet; phase 4 splits it by the days worked at each.
create function public.labour_cost_by_outlet(p_organisation_id uuid, p_month date)
returns table (outlet_id uuid, payslips integer, gross numeric, employer_cost numeric, is_final boolean)
language sql stable set search_path = '' as $$
  select p.outlet_id, count(*)::integer, sum(p.gross), sum(p.employer_cost), bool_and(r.status in ('approved', 'locked'))
  from public.payslips p join public.payroll_runs r on r.id = p.run_id
  where p.organisation_id = p_organisation_id and p.period_month = date_trunc('month', p_month::timestamp)::date
  group by p.outlet_id;
$$;

-- ---------------------------------------------------------------------------
-- Managers: role picker, and people helping out at their outlets
-- ---------------------------------------------------------------------------
drop function public.outlet_staff(uuid);
create function public.outlet_staff(p_organisation_id uuid)
returns table (employee_id uuid, employee_no text, full_name text, designation text, department text, phone text,
               outlet_id uuid, date_of_joining date, visiting_until date)
language sql stable security definer set search_path = '' as $$
  select e.id, e.employee_no, e.full_name, e.designation, e.department, e.phone, w.outlet_id, e.date_of_joining, w.visiting_until
  from public.employees e
  cross join lateral (
    select e.outlet_id, null::date as visiting_until
    union all
    select a.outlet_id, a.effective_to from public.employee_assignments a
    where a.employee_id = e.id and a.kind = 'temporary' and a.outlet_id <> e.outlet_id
      and private.today_in_india() between a.effective_from and a.effective_to
  ) w
  where e.organisation_id = p_organisation_id and e.is_active and w.outlet_id in (select private.managed_outlet_ids())
  order by e.employee_no, w.visiting_until nulls first;
$$;

drop function public.add_employee(uuid, text, text, text, date, text);
create function public.add_employee(p_outlet_id uuid, p_full_name text, p_job_role_id uuid, p_date_of_joining date, p_phone text)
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
  if p_job_role_id is not null and not exists (
    select 1 from public.job_roles r where r.id = p_job_role_id and r.organisation_id = o.organisation_id and r.is_active) then
    raise exception 'Choose a job role from the list';
  end if;
  insert into public.employees (organisation_id, outlet_id, full_name, job_role_id, state_code, date_of_joining, phone)
  values (o.organisation_id, o.id, trim(p_full_name), p_job_role_id, o.state_code, p_date_of_joining, nullif(trim(p_phone), ''))
  returning employee_no into v_no;
  return v_no;
end $$;

-- ---------------------------------------------------------------------------
-- Existing people, and sample data (which types designations): the old function builds it, then roles are made
-- ---------------------------------------------------------------------------
select private.link_job_roles(o.id) from public.organisations o;

alter function public.load_sample_data(uuid) rename to build_sample_data;
alter function public.build_sample_data(uuid) set schema private;
create function public.load_sample_data(p_organisation_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.build_sample_data(p_organisation_id);   -- checks access
  perform private.link_job_roles(p_organisation_id);
end $$;

-- ---------------------------------------------------------------------------
-- Row-level security and privileges
-- ---------------------------------------------------------------------------
alter table public.job_roles enable row level security;
alter table public.employee_assignments enable row level security;
revoke all on public.job_roles, public.employee_assignments from anon, authenticated;
grant select on public.job_roles, public.employee_assignments to authenticated;
grant insert (organisation_id, title, department, description, responsibilities, default_structure_id),
      update (title, department, description, responsibilities, default_structure_id, is_active)
  on public.job_roles to authenticated;
grant insert (job_role_id), update (job_role_id) on public.employees to authenticated;
revoke update (outlet_id) on public.employees from authenticated;     -- transfer_employee does it

create policy job_roles_select on public.job_roles for select to authenticated
  using (organisation_id in (select m.organisation_id from public.organisation_members m
                             where m.user_id = (select auth.uid()) and m.role in ('owner', 'payroll', 'manager', 'supervisor')));
create policy job_roles_select_self on public.job_roles for select to authenticated
  using (id in (select e.job_role_id from public.employees e where e.id in (select private.my_employee_ids())));
create policy job_roles_insert on public.job_roles for insert to authenticated
  with check (organisation_id in (select private.payroll_organisation_ids()));
create policy job_roles_update on public.job_roles for update to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()))
  with check (organisation_id in (select private.payroll_organisation_ids()));
create policy employee_assignments_select on public.employee_assignments for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));

revoke execute on function
  private.employee_role_fields(), private.job_role_changed(), private.link_job_roles(uuid), private.home_outlet_on(uuid, date),
  private.payslip_outlet(), private.refresh_outlet(uuid), private.employee_dates_changed(), private.apply_due_transfers(),
  private.employee_for_move(uuid, uuid, date), private.check_move_month(uuid, date), private.build_sample_data(uuid)
from public, anon, authenticated;
revoke execute on function
  public.transfer_employee(uuid, uuid, date, text), public.cancel_transfer(uuid),
  public.reassign_employee(uuid, uuid, date, date, text), public.end_assignment(uuid, date), public.my_outlet_moves(),
  public.labour_cost_by_outlet(uuid, date), public.payroll_run_missing(uuid), public.outlet_staff(uuid), public.add_employee(uuid, text, uuid, date, text),
  public.load_sample_data(uuid)
from public, anon;
grant execute on function
  public.transfer_employee(uuid, uuid, date, text), public.cancel_transfer(uuid),
  public.reassign_employee(uuid, uuid, date, date, text), public.end_assignment(uuid, date), public.my_outlet_moves(),
  public.labour_cost_by_outlet(uuid, date), public.payroll_run_missing(uuid), public.outlet_staff(uuid), public.add_employee(uuid, text, uuid, date, text),
  public.load_sample_data(uuid)
to authenticated;
