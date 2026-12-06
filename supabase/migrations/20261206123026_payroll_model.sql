-- Payroll model: salary rules, employees and contracts, payroll runs and payslips.
--
-- Salary is worked out by rules kept as data (no code in the database to
-- evaluate): each rule has a sequence, a category and an amount type, and can
-- use the results of earlier rules. PF and ESI are worked out in a separate
-- system, so there are no PF or ESI rules here; the payslip only mentions it.

-- ---------------------------------------------------------------------------
-- Rule categories (shared reference data)
-- ---------------------------------------------------------------------------
create table public.salary_rule_categories (
  code text primary key,
  name text not null,
  sort smallint not null
);
insert into public.salary_rule_categories (code, name, sort) values
  ('BASIC',    'Basic',               10),
  ('DA',       'Dearness allowance',  20),
  ('ALW',      'Allowances',          30),
  ('GROSS',    'Gross pay',           40),
  ('DED',      'Deductions',          50),
  ('NET',      'Net pay',             60),
  ('EMPLOYER', 'Employer cost',       70);

-- ---------------------------------------------------------------------------
-- Slab tables (Professional Tax and similar), per organisation
-- A slab row applies from its amount up to the next row's amount.
-- ---------------------------------------------------------------------------
create table public.slab_tables (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  code            text not null check (code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  name            text not null check (length(trim(name)) > 0),
  state_code      text check (state_code ~ '^[A-Z]{2}$'),
  effective_from  date not null default date '2000-01-01',
  created_at      timestamptz not null default now(),
  unique (organisation_id, code, effective_from),
  unique (id, organisation_id)
);

create table public.slab_rows (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  slab_table_id   uuid not null,
  from_amount     numeric(14,2) not null check (from_amount >= 0),
  amount          numeric(14,2) not null check (amount >= 0),
  foreign key (slab_table_id, organisation_id) references public.slab_tables (id, organisation_id) on delete cascade,
  unique (slab_table_id, from_amount)
);

-- ---------------------------------------------------------------------------
-- Salary structures, versions and rules
-- Versioned like recipes: only drafts change, one version is active,
-- activating retires the previous one.
-- ---------------------------------------------------------------------------
create table public.salary_structures (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  name            text not null check (length(trim(name)) > 0),
  description     text,
  is_active       boolean not null default true,
  created_at      timestamptz not null default now(),
  unique (organisation_id, name),
  unique (id, organisation_id)
);

create table public.structure_versions (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  structure_id    uuid not null,
  version_no      integer not null check (version_no > 0),
  status          text not null default 'draft' check (status in ('draft', 'active', 'retired')),
  effective_from  date,
  activated_at    timestamptz,
  created_at      timestamptz not null default now(),
  foreign key (structure_id, organisation_id) references public.salary_structures (id, organisation_id) on delete cascade,
  unique (structure_id, version_no),
  unique (id, organisation_id)
);
create unique index structure_versions_one_active on public.structure_versions (structure_id) where status = 'active';
create unique index structure_versions_one_draft  on public.structure_versions (structure_id) where status = 'draft';

create table public.salary_rules (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null,
  version_id       uuid not null,
  sequence         integer not null check (sequence > 0),
  code             text not null check (code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  name             text not null check (length(trim(name)) > 0),
  category_code    text not null references public.salary_rule_categories(code),
  on_payslip       boolean not null default true,

  -- When the rule applies
  condition_type   text not null default 'always' check (condition_type in ('always', 'base_at_most', 'base_above')),
  condition_base   text[],
  condition_value  numeric(14,2),

  -- How much
  amount_type      text not null check (amount_type in ('contract', 'fixed', 'percent', 'slab', 'input', 'per_unit', 'sum')),
  base_codes       text[],
  percent_value    numeric(9,4),
  fixed_amount     numeric(14,2),
  slab_code        text,
  input_code       text check (input_code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  unit_divisor     numeric(10,2) check (unit_divisor > 0),
  prorate          boolean not null default false,
  rounding         text not null default 'rupee' check (rounding in ('rupee', 'paise')),
  sign             smallint not null default 1 check (sign in (1, -1)),

  foreign key (version_id, organisation_id) references public.structure_versions (id, organisation_id) on delete cascade,
  unique (version_id, code),
  unique (version_id, sequence),
  constraint salary_rules_condition check (
    condition_type = 'always' or (coalesce(cardinality(condition_base), 0) > 0 and condition_value is not null)),
  constraint salary_rules_amount check (case amount_type
    when 'contract' then true
    when 'fixed'    then fixed_amount is not null
    when 'percent'  then coalesce(cardinality(base_codes), 0) > 0 and percent_value is not null
    when 'slab'     then coalesce(cardinality(base_codes), 0) > 0 and slab_code is not null
    when 'input'    then input_code is not null
    when 'per_unit' then coalesce(cardinality(base_codes), 0) > 0 and percent_value is not null
                         and unit_divisor is not null and input_code is not null
    when 'sum'      then coalesce(cardinality(base_codes), 0) > 0
  end)
);

create function private.salary_rules_draft_only()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_version uuid;
  v_status  text;
begin
  if tg_op = 'DELETE' then
    v_version := old.version_id;
  else
    v_version := new.version_id;
    if tg_op = 'UPDATE' and new.version_id <> old.version_id then
      raise exception 'A rule can''t move to another version';
    end if;
  end if;
  select v.status into v_status from public.structure_versions v where v.id = v_version;
  -- v_status is null while a whole draft version is being deleted.
  if v_status is not null and v_status <> 'draft' then
    raise exception 'Only a draft version can be changed. Start a new draft to change the rules.';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create trigger salary_rules_draft_only before insert or update or delete on public.salary_rules
  for each row execute function private.salary_rules_draft_only();

-- ---------------------------------------------------------------------------
-- Employees and contracts
-- ---------------------------------------------------------------------------
create table public.employees (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null references public.organisations(id) on delete cascade,
  outlet_id        uuid not null,
  employee_no      text not null,
  full_name        text not null check (length(trim(full_name)) > 0),
  designation      text,
  department       text,
  state_code       text not null check (state_code ~ '^[A-Z]{2}$'),
  date_of_joining  date not null,
  date_of_leaving  date,
  phone            text,
  pan              text,
  uan              text,          -- PF number, for reference: PF is worked out elsewhere
  esi_no           text,          -- ESI number, for reference: ESI is worked out elsewhere
  bank_account     text,
  ifsc             text,
  is_active        boolean not null default true,
  created_at       timestamptz not null default now(),
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  check (date_of_leaving is null or date_of_leaving >= date_of_joining),
  unique (organisation_id, employee_no),
  unique (id, organisation_id)
);

create function private.assign_employee_no()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.employee_no := 'E' || lpad(private.next_no(new.organisation_id, 'employee')::text, 4, '0');
  return new;
end $$;

create trigger assign_employee_no before insert on public.employees
  for each row execute function private.assign_employee_no();

-- A pay change is a new contract from a later date; the previous one is closed.
create table public.employee_contracts (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null,
  employee_id      uuid not null,
  structure_id     uuid not null,
  effective_from   date not null,
  effective_to     date,
  pay_basis        text not null default 'monthly' check (pay_basis in ('monthly', 'daily')),
  created_at       timestamptz not null default now(),
  foreign key (employee_id, organisation_id)  references public.employees (id, organisation_id) on delete cascade,
  foreign key (structure_id, organisation_id) references public.salary_structures (id, organisation_id),
  check (effective_to is null or effective_to >= effective_from),
  unique (employee_id, effective_from),
  unique (id, organisation_id)
);

create table public.contract_components (
  contract_id      uuid not null,
  organisation_id  uuid not null,
  rule_code        text not null,
  amount           numeric(14,2) not null check (amount >= 0),   -- per month, or per day for daily pay
  foreign key (contract_id, organisation_id) references public.employee_contracts (id, organisation_id) on delete cascade,
  primary key (contract_id, rule_code)
);

-- ---------------------------------------------------------------------------
-- Payroll runs and payslips
-- ---------------------------------------------------------------------------
create table public.payroll_runs (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null references public.organisations(id) on delete cascade,
  outlet_id        uuid,                                  -- null = the whole organisation
  period_month     date not null check (extract(day from period_month) = 1),
  run_no           text not null,
  status           text not null default 'draft' check (status in ('draft', 'calculated', 'approved', 'locked')),
  calculated_at    timestamptz,
  approved_by      uuid,
  approved_at      timestamptz,
  locked_by        uuid,
  locked_at        timestamptz,
  created_by       uuid,
  created_at       timestamptz not null default now(),
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  unique (organisation_id, run_no),
  unique (id, organisation_id)
);
create unique index payroll_runs_one_per_month on public.payroll_runs
  (organisation_id, period_month, coalesce(outlet_id, '00000000-0000-0000-0000-000000000000'::uuid));

create table public.payslips (
  id                uuid primary key default gen_random_uuid(),
  organisation_id   uuid not null,
  run_id            uuid not null,
  employee_id       uuid not null,
  contract_id       uuid not null,
  version_id        uuid not null,
  period_month      date not null,
  month_days        integer not null check (month_days between 28 and 31),
  paid_days         numeric(5,2) not null default 0,
  gross             numeric(14,2),
  total_deductions  numeric(14,2),
  net_pay           numeric(14,2),
  employer_cost     numeric(14,2),
  calculated_at     timestamptz,
  foreign key (run_id, organisation_id)      references public.payroll_runs (id, organisation_id) on delete cascade,
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id),
  foreign key (contract_id, organisation_id) references public.employee_contracts (id, organisation_id),
  foreign key (version_id, organisation_id)  references public.structure_versions (id, organisation_id),
  unique (employee_id, period_month),
  unique (id, organisation_id)
);
create index payslips_run_idx on public.payslips (run_id);

-- Attendance for the month: LOP (days not paid), OT_HOURS, and leave taken.
create table public.payslip_worked_days (
  payslip_id       uuid not null,
  organisation_id  uuid not null,
  code             text not null check (code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  days             numeric(5,2) not null default 0 check (days >= 0),
  hours            numeric(6,2) not null default 0 check (hours >= 0),
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id) on delete cascade,
  primary key (payslip_id, code)
);

-- One-off amounts for the month: incentive, tips, advance recovery, meals.
create table public.payslip_inputs (
  payslip_id       uuid not null,
  organisation_id  uuid not null,
  code             text not null check (code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  amount           numeric(14,2) not null,
  note             text,
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id) on delete cascade,
  primary key (payslip_id, code)
);

-- The result: one row per rule, with what it was worked out on.
create table public.payslip_lines (
  payslip_id       uuid not null,
  organisation_id  uuid not null,
  sequence         integer not null,
  rule_code        text not null,
  name             text not null,
  category_code    text not null,
  on_payslip       boolean not null default true,
  base             numeric(14,2),
  rate             numeric(18,6),
  quantity         numeric(10,2),
  amount           numeric(14,2) not null,
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id) on delete cascade,
  primary key (payslip_id, rule_code)
);

-- ---------------------------------------------------------------------------
-- Locking
-- ---------------------------------------------------------------------------
create function private.payroll_runs_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status = 'locked' then
    raise exception 'This payroll is locked. Correct it in next month''s payroll as arrears.';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create trigger payroll_runs_guard before update or delete on public.payroll_runs
  for each row execute function private.payroll_runs_guard();

-- Payslips and lines can't change once the run is locked.
create function private.payslip_result_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_run    uuid;
  v_status text;
begin
  if tg_table_name = 'payslips' then
    if tg_op = 'DELETE' then v_run := old.run_id; else v_run := new.run_id; end if;
  else
    if tg_op = 'DELETE' then
      select p.run_id into v_run from public.payslips p where p.id = old.payslip_id;
    else
      select p.run_id into v_run from public.payslips p where p.id = new.payslip_id;
    end if;
  end if;
  select r.status into v_status from public.payroll_runs r where r.id = v_run;
  if v_status = 'locked' then
    raise exception 'This payroll is locked. Correct it in next month''s payroll as arrears.';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create trigger payslips_guard before insert or update or delete on public.payslips
  for each row execute function private.payslip_result_guard();
create trigger payslip_lines_guard before insert or update or delete on public.payslip_lines
  for each row execute function private.payslip_result_guard();

-- Attendance and inputs change only before approval; a change needs a recalculation.
create function private.payslip_input_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_payslip uuid;
  v_run     uuid;
  v_status  text;
begin
  if tg_op = 'DELETE' then v_payslip := old.payslip_id; else v_payslip := new.payslip_id; end if;
  select p.run_id into v_run from public.payslips p where p.id = v_payslip;
  select r.status into v_status from public.payroll_runs r where r.id = v_run;
  if v_status in ('approved', 'locked') then
    raise exception 'This payroll is %. Reopen it to change attendance or amounts.', v_status;
  end if;
  if v_status = 'calculated' then
    update public.payroll_runs set status = 'draft' where id = v_run;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create trigger payslip_worked_days_guard before insert or update or delete on public.payslip_worked_days
  for each row execute function private.payslip_input_guard();
create trigger payslip_inputs_guard before insert or update or delete on public.payslip_inputs
  for each row execute function private.payslip_input_guard();

-- ---------------------------------------------------------------------------
-- Calculation helpers
-- ---------------------------------------------------------------------------

-- Sum of rule results or category totals. A code that is a rule wins over a
-- category of the same name.
create function private.sum_codes(p_codes text[], p_rules jsonb, p_cats jsonb)
returns numeric language sql immutable set search_path = '' as $$
  select coalesce(sum(case when p_rules ? c then (p_rules ->> c)::numeric
                           else coalesce((p_cats ->> c)::numeric, 0) end), 0)
  from unnest(coalesce(p_codes, '{}'::text[])) as c;
$$;

-- The slab row with the highest starting amount at or below the base.
create function private.slab_amount(p_organisation_id uuid, p_code text, p_on date, p_base numeric)
returns numeric language sql stable set search_path = '' as $$
  select coalesce((
    select r.amount
    from public.slab_rows r
    where r.slab_table_id = (
        select t.id from public.slab_tables t
        where t.organisation_id = p_organisation_id and t.code = p_code and t.effective_from <= p_on
        order by t.effective_from desc limit 1)
      and r.from_amount <= p_base
    order by r.from_amount desc
    limit 1), 0);
$$;

-- Works out one payslip from its contract, attendance, inputs and rules.
create function private.calculate_payslip(p_payslip_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  ps        record;
  r         record;
  v_rules   jsonb := '{}';
  v_cats    jsonb := '{}';
  v_lop     numeric;
  v_paid    numeric;
  v_factor  numeric;
  v_base    numeric;
  v_rate    numeric;
  v_qty     numeric;
  v_amount  numeric;
  v_signed  numeric;
begin
  select p.*, c.pay_basis into ps
  from public.payslips p
  join public.employee_contracts c on c.id = p.contract_id
  where p.id = p_payslip_id;

  select coalesce(sum(w.days), 0) into v_lop
  from public.payslip_worked_days w where w.payslip_id = p_payslip_id and w.code = 'LOP';
  v_paid   := greatest(ps.month_days - v_lop, 0);
  v_factor := v_paid / ps.month_days;

  delete from public.payslip_lines where payslip_id = p_payslip_id;

  for r in select * from public.salary_rules where version_id = ps.version_id order by sequence loop
    v_base := null; v_rate := null; v_qty := null; v_amount := 0;

    if r.condition_type <> 'always' then
      v_base := private.sum_codes(r.condition_base, v_rules, v_cats);
      if (r.condition_type = 'base_at_most' and v_base > r.condition_value)
         or (r.condition_type = 'base_above' and v_base <= r.condition_value) then
        v_rules := v_rules || jsonb_build_object(r.code, 0);
        continue;
      end if;
      v_base := null;
    end if;

    case r.amount_type
      when 'contract' then
        select coalesce(sum(cc.amount), 0) into v_base
        from public.contract_components cc where cc.contract_id = ps.contract_id and cc.rule_code = r.code;
        if ps.pay_basis = 'daily' then
          v_rate := v_base; v_qty := v_paid; v_amount := v_base * v_paid;
        elsif r.prorate then
          v_qty := v_paid; v_amount := v_base * v_factor;
        else
          v_amount := v_base;
        end if;
      when 'fixed' then
        v_base := r.fixed_amount;
        if r.prorate then v_qty := v_paid; v_amount := v_base * v_factor; else v_amount := v_base; end if;
      when 'percent' then
        v_base := private.sum_codes(r.base_codes, v_rules, v_cats);
        v_rate := r.percent_value;
        v_amount := v_base * r.percent_value / 100;
      when 'slab' then
        v_base := private.sum_codes(r.base_codes, v_rules, v_cats);
        v_amount := private.slab_amount(ps.organisation_id, r.slab_code, ps.period_month, v_base);
      when 'input' then
        select coalesce(sum(i.amount), 0) into v_amount
        from public.payslip_inputs i where i.payslip_id = p_payslip_id and i.code = r.input_code;
      when 'per_unit' then
        -- The rate is on the full contract amounts, so leave taken doesn't lower it.
        select coalesce(sum(cc.amount), 0) into v_base
        from public.contract_components cc where cc.contract_id = ps.contract_id and cc.rule_code = any (r.base_codes);
        v_rate := v_base / r.unit_divisor * r.percent_value / 100;
        select coalesce(sum(case when w.hours <> 0 then w.hours else w.days end), 0) into v_qty
        from public.payslip_worked_days w where w.payslip_id = p_payslip_id and w.code = r.input_code;
        v_amount := v_rate * v_qty;
      when 'sum' then
        v_amount := private.sum_codes(r.base_codes, v_rules, v_cats);
    end case;

    v_amount := round(v_amount, case r.rounding when 'rupee' then 0 else 2 end);
    v_signed := v_amount * r.sign;
    v_rules  := v_rules || jsonb_build_object(r.code, v_signed);
    v_cats   := v_cats  || jsonb_build_object(r.category_code,
                  coalesce((v_cats ->> r.category_code)::numeric, 0) + v_signed);

    if v_amount <> 0 or r.amount_type in ('contract', 'sum') then
      insert into public.payslip_lines
        (payslip_id, organisation_id, sequence, rule_code, name, category_code, on_payslip, base, rate, quantity, amount)
      values
        (p_payslip_id, ps.organisation_id, r.sequence, r.code, r.name, r.category_code, r.on_payslip,
         round(v_base, 2), round(v_rate, 6), v_qty, v_amount);
    end if;
  end loop;

  update public.payslips set
    paid_days        = v_paid,
    gross            = coalesce((v_cats ->> 'GROSS')::numeric, 0),
    total_deductions = -coalesce((v_cats ->> 'DED')::numeric, 0),
    net_pay          = coalesce((v_cats ->> 'NET')::numeric, 0),
    employer_cost    = coalesce((v_cats ->> 'GROSS')::numeric, 0) + coalesce((v_cats ->> 'EMPLOYER')::numeric, 0),
    calculated_at    = now()
  where id = p_payslip_id;
end $$;

-- Adds a payslip for every employee who should be paid in the run's month
-- and isn't on another payslip for it. Days before joining and after leaving
-- start as LOP.
create function private.add_run_payslips(p_run_id uuid)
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
      and (v_run.outlet_id is null or emp.outlet_id = v_run.outlet_id)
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

-- ---------------------------------------------------------------------------
-- Payroll run functions
-- ---------------------------------------------------------------------------
create function public.calculate_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  p     record;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status not in ('draft', 'calculated') then
    raise exception 'This payroll is %. Reopen it to recalculate.', v_run.status;
  end if;
  for p in select id from public.payslips where run_id = p_run_id loop
    perform private.calculate_payslip(p.id);
  end loop;
  update public.payroll_runs set status = 'calculated', calculated_at = now() where id = p_run_id;
end $$;

create function public.create_payroll_run(p_organisation_id uuid, p_outlet_id uuid, p_period_month date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_month date := date_trunc('month', p_period_month)::date;
  v_id    uuid;
begin
  perform private.assert_payroll_access(p_organisation_id);
  if p_outlet_id is not null and not exists (
    select 1 from public.outlets o where o.id = p_outlet_id and o.organisation_id = p_organisation_id) then
    raise exception 'Outlet not found';
  end if;
  if exists (select 1 from public.payroll_runs r
             where r.organisation_id = p_organisation_id and r.period_month = v_month
               and r.outlet_id is not distinct from p_outlet_id) then
    raise exception 'A payroll for this month already exists';
  end if;

  insert into public.payroll_runs (organisation_id, outlet_id, period_month, run_no, created_by)
  values (p_organisation_id, p_outlet_id, v_month,
          'PAY-' || to_char(v_month, 'YYYY-MM') || '-' || lpad(private.next_no(p_organisation_id, 'payroll_run')::text, 3, '0'),
          (select auth.uid()))
  returning id into v_id;

  if private.add_run_payslips(v_id) = 0 then
    raise exception 'No one to pay for this month: no employee has a contract covering it';
  end if;
  perform public.calculate_payroll_run(v_id);
  return v_id;
end $$;

-- Adds employees who joined or got a contract after the run was created.
create function public.refresh_payroll_run(p_run_id uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  v_n   integer;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status not in ('draft', 'calculated') then
    raise exception 'This payroll is %. Reopen it to add employees.', v_run.status;
  end if;
  v_n := private.add_run_payslips(p_run_id);
  if v_n > 0 then perform public.calculate_payroll_run(p_run_id); end if;
  return v_n;
end $$;

create function public.approve_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status <> 'calculated' then
    raise exception 'Calculate the payroll before approving it';
  end if;
  update public.payroll_runs set status = 'approved', approved_by = (select auth.uid()), approved_at = now()
  where id = p_run_id;
end $$;

create function public.reopen_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status <> 'approved' then
    raise exception 'Only an approved payroll can be reopened';
  end if;
  update public.payroll_runs set status = 'calculated', approved_by = null, approved_at = null where id = p_run_id;
end $$;

create function public.lock_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status <> 'approved' then
    raise exception 'Approve the payroll before locking it';
  end if;
  update public.payroll_runs set status = 'locked', locked_by = (select auth.uid()), locked_at = now() where id = p_run_id;
end $$;

create function public.delete_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  delete from public.payroll_runs where id = p_run_id;
end $$;

-- ---------------------------------------------------------------------------
-- Salary structure functions
-- ---------------------------------------------------------------------------
create function public.create_salary_structure(p_organisation_id uuid, p_name text, p_description text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id      uuid;
  v_version uuid;
begin
  perform private.assert_payroll_access(p_organisation_id);
  insert into public.salary_structures (organisation_id, name, description)
  values (p_organisation_id, trim(p_name), nullif(trim(p_description), ''))
  returning id into v_id;
  insert into public.structure_versions (organisation_id, structure_id, version_no)
  values (p_organisation_id, v_id, 1) returning id into v_version;

  -- A starting set of rules to build on.
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, base_codes, prorate) values
    (p_organisation_id, v_version,  10, 'BASIC', 'Basic',                'BASIC', 'contract', null, true),
    (p_organisation_id, v_version,  20, 'DA',    'Dearness allowance',   'DA',    'contract', null, true),
    (p_organisation_id, v_version,  30, 'HRA',   'House rent allowance', 'ALW',   'contract', null, true),
    (p_organisation_id, v_version, 100, 'GROSS', 'Gross pay',            'GROSS', 'sum', '{BASIC,DA,ALW}', false),
    (p_organisation_id, v_version, 200, 'NET',   'Net pay',              'NET',   'sum', '{GROSS,DED}', false);
  return v_id;
end $$;

create function public.new_structure_version(p_structure_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_s     public.salary_structures;
  v_src   uuid;
  v_no    integer;
  v_new   uuid;
begin
  select * into v_s from public.salary_structures where id = p_structure_id;
  if not found then raise exception 'Salary structure not found'; end if;
  perform private.assert_payroll_access(v_s.organisation_id);
  if exists (select 1 from public.structure_versions where structure_id = p_structure_id and status = 'draft') then
    raise exception 'This structure already has a draft. Finish or delete it first.';
  end if;
  select id into v_src from public.structure_versions where structure_id = p_structure_id
  order by (status = 'active') desc, version_no desc limit 1;
  select coalesce(max(version_no), 0) + 1 into v_no from public.structure_versions where structure_id = p_structure_id;

  insert into public.structure_versions (organisation_id, structure_id, version_no)
  values (v_s.organisation_id, p_structure_id, v_no) returning id into v_new;

  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, on_payslip,
    condition_type, condition_base, condition_value, amount_type, base_codes, percent_value, fixed_amount,
    slab_code, input_code, unit_divisor, prorate, rounding, sign)
  select organisation_id, v_new, sequence, code, name, category_code, on_payslip,
    condition_type, condition_base, condition_value, amount_type, base_codes, percent_value, fixed_amount,
    slab_code, input_code, unit_divisor, prorate, rounding, sign
  from public.salary_rules where version_id = v_src;
  return v_new;
end $$;

create function public.activate_structure_version(p_version_id uuid, p_effective_from date)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v   public.structure_versions;
  r   record;
  c   text;
begin
  select * into v from public.structure_versions where id = p_version_id for update;
  if not found then raise exception 'Version not found'; end if;
  perform private.assert_payroll_access(v.organisation_id);
  if v.status <> 'draft' then raise exception 'Only a draft can be activated'; end if;

  for r in select * from public.salary_rules where version_id = p_version_id order by sequence loop
    foreach c in array coalesce(r.base_codes, '{}'::text[]) || coalesce(r.condition_base, '{}'::text[]) loop
      if r.amount_type = 'per_unit' and c = any (coalesce(r.base_codes, '{}'::text[])) then
        -- per_unit works on contract amounts: the code must be a contract rule
        if not exists (select 1 from public.salary_rules x
                       where x.version_id = p_version_id and x.code = c and x.amount_type = 'contract') then
          raise exception 'Rule % works out its rate from %, which isn''t a contract amount', r.code, c;
        end if;
      elsif exists (select 1 from public.salary_rules x where x.version_id = p_version_id and x.code = c) then
        if not exists (select 1 from public.salary_rules x
                       where x.version_id = p_version_id and x.code = c and x.sequence < r.sequence) then
          raise exception 'Rule % uses %, which comes later. Move it after %.', r.code, c, c;
        end if;
      elsif exists (select 1 from public.salary_rule_categories k where k.code = c) then
        if exists (select 1 from public.salary_rules x
                   where x.version_id = p_version_id and x.category_code = c and x.sequence >= r.sequence) then
          raise exception 'Rule % adds up category %, but a rule in that category comes at or after it', r.code, c;
        end if;
      else
        raise exception 'Rule % uses %, which isn''t a rule or a category', r.code, c;
      end if;
    end loop;
    if r.amount_type = 'slab' and not exists (
      select 1 from public.slab_tables t where t.organisation_id = v.organisation_id and t.code = r.slab_code) then
      raise exception 'Rule % uses slab table %, which doesn''t exist. Add it in Settings.', r.code, r.slab_code;
    end if;
  end loop;

  if (select count(*) from public.salary_rules where version_id = p_version_id and category_code = 'GROSS') <> 1 then
    raise exception 'A structure needs exactly one gross pay rule';
  end if;
  if (select count(*) from public.salary_rules where version_id = p_version_id and category_code = 'NET') <> 1 then
    raise exception 'A structure needs exactly one net pay rule';
  end if;

  update public.structure_versions set status = 'retired'
  where structure_id = v.structure_id and status = 'active';
  update public.structure_versions set status = 'active',
    effective_from = coalesce(p_effective_from, current_date), activated_at = now()
  where id = p_version_id;
end $$;

create function public.delete_structure_draft(p_version_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v public.structure_versions;
begin
  select * into v from public.structure_versions where id = p_version_id;
  if not found then raise exception 'Version not found'; end if;
  perform private.assert_payroll_access(v.organisation_id);
  if v.status <> 'draft' then raise exception 'Only a draft can be deleted'; end if;
  delete from public.structure_versions where id = p_version_id;
end $$;

-- ---------------------------------------------------------------------------
-- Contracts: a pay change starts a new contract and closes the previous one
-- ---------------------------------------------------------------------------
create function public.save_contract(
  p_employee_id    uuid,
  p_structure_id   uuid,
  p_effective_from date,
  p_pay_basis      text,
  p_components     jsonb      -- {"BASIC": 12000, "DA": 2500, "HRA": 3000}
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_emp      public.employees;
  v_existing public.employee_contracts;
  v_id       uuid;
  k          text;
  val        jsonb;
begin
  select * into v_emp from public.employees where id = p_employee_id;
  if not found then raise exception 'Employee not found'; end if;
  perform private.assert_payroll_access(v_emp.organisation_id);
  if not exists (select 1 from public.salary_structures s
                 where s.id = p_structure_id and s.organisation_id = v_emp.organisation_id and s.is_active) then
    raise exception 'Choose an active salary structure';
  end if;
  if p_effective_from is null then raise exception 'Give the date the contract starts'; end if;
  if p_effective_from < v_emp.date_of_joining then
    raise exception 'A contract can''t start before the employee joined (%)', to_char(v_emp.date_of_joining, 'DD Mon YYYY');
  end if;

  select * into v_existing from public.employee_contracts
  where employee_id = p_employee_id and effective_from = p_effective_from;

  if found then
    if exists (select 1 from public.payslips p where p.contract_id = v_existing.id) then
      raise exception 'This contract has been used in a payroll already. Start a new contract from a later date.';
    end if;
    update public.employee_contracts set structure_id = p_structure_id, pay_basis = p_pay_basis where id = v_existing.id;
    delete from public.contract_components where contract_id = v_existing.id;
    v_id := v_existing.id;
  else
    if exists (select 1 from public.employee_contracts
               where employee_id = p_employee_id and effective_from > p_effective_from) then
      raise exception 'A later contract exists. A new contract must start after it.';
    end if;
    update public.employee_contracts set effective_to = p_effective_from - 1
    where employee_id = p_employee_id and (effective_to is null or effective_to >= p_effective_from);
    insert into public.employee_contracts (organisation_id, employee_id, structure_id, effective_from, pay_basis)
    values (v_emp.organisation_id, p_employee_id, p_structure_id, p_effective_from, p_pay_basis)
    returning id into v_id;
  end if;

  for k, val in select * from jsonb_each(coalesce(p_components, '{}'::jsonb)) loop
    if val is not null and jsonb_typeof(val) = 'number' and (val #>> '{}')::numeric > 0 then
      insert into public.contract_components (contract_id, organisation_id, rule_code, amount)
      values (v_id, v_emp.organisation_id, upper(k), (val #>> '{}')::numeric);
    end if;
  end loop;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- Row-level security: everything here is for owner and payroll roles
-- ---------------------------------------------------------------------------
alter table public.salary_rule_categories enable row level security;
create policy salary_rule_categories_select on public.salary_rule_categories for select to authenticated using (true);

do $$
declare t text;
begin
  foreach t in array array['slab_tables', 'slab_rows', 'salary_structures', 'structure_versions', 'salary_rules',
                           'employees', 'employee_contracts', 'contract_components', 'payroll_runs', 'payslips',
                           'payslip_worked_days', 'payslip_inputs', 'payslip_lines'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated
                    using (organisation_id in (select private.payroll_organisation_ids()))', t || '_select', t);
  end loop;
  foreach t in array array['slab_tables', 'slab_rows', 'salary_rules', 'employees', 'payslip_worked_days', 'payslip_inputs'] loop
    execute format('create policy %I on public.%I for insert to authenticated
                    with check (organisation_id in (select private.payroll_organisation_ids()))', t || '_insert', t);
    execute format('create policy %I on public.%I for update to authenticated
                    using (organisation_id in (select private.payroll_organisation_ids()))
                    with check (organisation_id in (select private.payroll_organisation_ids()))', t || '_update', t);
  end loop;
  foreach t in array array['slab_tables', 'slab_rows', 'salary_rules', 'payslip_worked_days', 'payslip_inputs'] loop
    execute format('create policy %I on public.%I for delete to authenticated
                    using (organisation_id in (select private.payroll_organisation_ids()))', t || '_delete', t);
  end loop;
end $$;

create policy salary_structures_update on public.salary_structures for update to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()))
  with check (organisation_id in (select private.payroll_organisation_ids()));

revoke all on public.salary_rule_categories, public.slab_tables, public.slab_rows, public.salary_structures,
  public.structure_versions, public.salary_rules, public.employees, public.employee_contracts,
  public.contract_components, public.payroll_runs, public.payslips, public.payslip_worked_days,
  public.payslip_inputs, public.payslip_lines from anon, authenticated;

grant select on public.salary_rule_categories, public.slab_tables, public.slab_rows, public.salary_structures,
  public.structure_versions, public.salary_rules, public.employees, public.employee_contracts,
  public.contract_components, public.payroll_runs, public.payslips, public.payslip_worked_days,
  public.payslip_inputs, public.payslip_lines to authenticated;

grant insert (organisation_id, code, name, state_code, effective_from), update (name, state_code, effective_from), delete
  on public.slab_tables to authenticated;
grant insert (organisation_id, slab_table_id, from_amount, amount), update (from_amount, amount), delete
  on public.slab_rows to authenticated;
grant update (name, description, is_active) on public.salary_structures to authenticated;
grant insert (organisation_id, version_id, sequence, code, name, category_code, on_payslip, condition_type,
              condition_base, condition_value, amount_type, base_codes, percent_value, fixed_amount, slab_code,
              input_code, unit_divisor, prorate, rounding, sign),
      update (sequence, code, name, category_code, on_payslip, condition_type, condition_base, condition_value,
              amount_type, base_codes, percent_value, fixed_amount, slab_code, input_code, unit_divisor, prorate,
              rounding, sign),
      delete
  on public.salary_rules to authenticated;
grant insert (organisation_id, outlet_id, full_name, designation, department, state_code, date_of_joining, phone,
              pan, uan, esi_no, bank_account, ifsc),
      update (outlet_id, full_name, designation, department, state_code, date_of_joining, date_of_leaving, phone,
              pan, uan, esi_no, bank_account, ifsc, is_active)
  on public.employees to authenticated;
grant insert (payslip_id, organisation_id, code, days, hours), update (days, hours), delete
  on public.payslip_worked_days to authenticated;
grant insert (payslip_id, organisation_id, code, amount, note), update (amount, note), delete
  on public.payslip_inputs to authenticated;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.my_organisation_ids(), private.payroll_organisation_ids(),
  private.owner_organisation_ids() to authenticated;

revoke execute on function
  public.calculate_payroll_run(uuid), public.create_payroll_run(uuid, uuid, date), public.refresh_payroll_run(uuid),
  public.approve_payroll_run(uuid), public.reopen_payroll_run(uuid), public.lock_payroll_run(uuid),
  public.delete_payroll_run(uuid), public.create_salary_structure(uuid, text, text),
  public.new_structure_version(uuid), public.activate_structure_version(uuid, date),
  public.delete_structure_draft(uuid), public.save_contract(uuid, uuid, date, text, jsonb)
from public, anon;
grant execute on function
  public.calculate_payroll_run(uuid), public.create_payroll_run(uuid, uuid, date), public.refresh_payroll_run(uuid),
  public.approve_payroll_run(uuid), public.reopen_payroll_run(uuid), public.lock_payroll_run(uuid),
  public.delete_payroll_run(uuid), public.create_salary_structure(uuid, text, text),
  public.new_structure_version(uuid), public.activate_structure_version(uuid, date),
  public.delete_structure_draft(uuid), public.save_contract(uuid, uuid, date, text, jsonb)
to authenticated;
