-- Deductions: switches per organisation and employee, parcel bills entered one by one, and the legal limit
-- on deductions (half of statutory wages) with whatever doesn't fit carried to the next month.
--
-- How a payslip's deductions are worked out:
--   1. A rule with employee_switch runs only if the organisation uses that deduction and it is on for the employee.
--   2. An amount entered for the month becomes items in payslip_line_items: amounts carried from earlier
--      months, the amount typed in, and (for PARCEL) each unpaid bill.
--   3. private.fit_deductions keeps the total within the limit. Rules without a deduction_priority are never cut.
--   4. Locking the payroll settles the bills and creates the carried amounts (private.settle_payroll_run).

-- ---------------------------------------------------------------------------
-- Settings and statutory values
-- ---------------------------------------------------------------------------
create table public.organisation_settings (
  organisation_id    uuid primary key references public.organisations(id) on delete cascade,
  deductions_enabled text[] not null default '{CHIT,PARCEL,ADVANCE}',
  chit_desk_due_day  integer not null default 10 check (chit_desk_due_day between 1 and 28)
);

create function private.add_organisation_settings()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.organisation_settings (organisation_id) values (new.id) on conflict do nothing;
  return new;
end $$;
create trigger add_organisation_settings after insert on public.organisations
  for each row execute function private.add_organisation_settings();

-- Shared reference data, changed only by migrations. PF and ESI values come with phase 6.
create table public.statutory_parameters (
  code           text not null,
  effective_from date not null,
  value          numeric(18,6) not null,
  note           text,
  primary key (code, effective_from)
);
insert into public.statutory_parameters (code, effective_from, value, note) values
  ('DEDUCTION_CAP_PERCENT', '2025-11-21', 50, 'Code on Wages, section 18: deductions are at most this share of the month''s wages');

create function private.statutory_parameter(p_code text, p_on date)
returns numeric language sql stable security definer set search_path = '' as $$
  select s.value from public.statutory_parameters s
  where s.code = p_code and s.effective_from <= p_on
  order by s.effective_from desc limit 1;
$$;

-- ---------------------------------------------------------------------------
-- Rules: which switch, how the earning counts, and the order of cutting
-- ---------------------------------------------------------------------------
alter table public.salary_rules
  add column employee_switch    text check (employee_switch ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  -- null = the category's usual treatment: Basic and DA are wages, allowances are excluded
  add column wage_treatment     text check (wage_treatment in ('wages', 'excluded_allowance', 'not_counted')),
  -- higher numbers are cut first; null = never cut
  add column deduction_priority smallint check (deduction_priority > 0);

-- Existing rules, including active versions: the same amounts as before, now with switches.
alter table public.salary_rules disable trigger salary_rules_draft_only;
update public.salary_rules set
  employee_switch    = case when amount_type = 'input' then input_code when amount_type = 'slab' and slab_code = 'PT' then 'PT' end,
  deduction_priority = case when amount_type <> 'input' then null when input_code = 'ADVANCE' then 20 else 30 end
where category_code = 'DED' and sign = -1;
update public.salary_rules set wage_treatment = 'wages' where code = 'ARREARS' and category_code = 'ALW';
alter table public.salary_rules enable trigger salary_rules_draft_only;

-- Organisations keep every deduction their rules already use.
insert into public.organisation_settings (organisation_id, deductions_enabled)
select o.id, (select array_agg(distinct c order by c) from (
    select unnest('{CHIT,PARCEL,ADVANCE}'::text[]) as c
    union
    select r.employee_switch from public.salary_rules r where r.organisation_id = o.id and r.employee_switch is not null) x)
from public.organisations o;

-- ---------------------------------------------------------------------------
-- Per-employee switches, dated from the 1st of a month. No row means on, except PF and ESI.
-- ---------------------------------------------------------------------------
create table public.employee_deductions (
  organisation_id uuid not null,
  employee_id     uuid not null,
  code            text not null check (code ~ '^[A-Z][A-Z0-9_]{0,19}$'),
  enabled         boolean not null,
  effective_from  date not null check (extract(day from effective_from) = 1),
  note            text,
  set_by          uuid,
  set_at          timestamptz not null default now(),
  primary key (employee_id, code, effective_from),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade
);

-- ---------------------------------------------------------------------------
-- Parcel bills, items on a payslip line, and carried amounts
-- ---------------------------------------------------------------------------
create table public.parcel_bills (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  bill_date       date not null,
  bill_no         text,
  amount          numeric(14,2) not null check (amount > 0),
  note            text,
  entered_by      uuid,
  entered_at      timestamptz not null default now(),
  payslip_id      uuid,          -- the locked payslip that settled it
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (payslip_id, organisation_id)  references public.payslips (id, organisation_id),
  unique (id, organisation_id)
);
create index parcel_bills_employee_idx on public.parcel_bills (employee_id, bill_date);
create index parcel_bills_organisation_idx on public.parcel_bills (organisation_id, bill_date);

create table public.payslip_line_items (
  payslip_id      uuid not null,
  organisation_id uuid not null,
  rule_code       text not null,
  item_no         integer not null,
  source          text not null check (source in ('input', 'parcel_bill', 'carry_forward', 'chit')),
  ref_id          uuid,
  label           text not null,
  amount_due      numeric(14,2) not null,
  amount_taken    numeric(14,2) not null,
  amount_carried  numeric(14,2) not null default 0,
  primary key (payslip_id, rule_code, item_no),
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id) on delete cascade
);
create index payslip_line_items_ref_idx on public.payslip_line_items (ref_id) where ref_id is not null;

create table public.deduction_carry_forwards (
  id                 uuid primary key default gen_random_uuid(),
  organisation_id    uuid not null,
  employee_id        uuid not null,
  code               text not null,          -- the input code it is deducted under
  amount             numeric(14,2) not null check (amount > 0),
  from_payslip_id    uuid not null,
  to_month           date not null,
  settled_payslip_id uuid,
  foreign key (employee_id, organisation_id)        references public.employees (id, organisation_id) on delete cascade,
  foreign key (from_payslip_id, organisation_id)    references public.payslips (id, organisation_id),
  foreign key (settled_payslip_id, organisation_id) references public.payslips (id, organisation_id),
  unique (id, organisation_id)
);
create index deduction_carry_forwards_open_idx on public.deduction_carry_forwards (employee_id) where settled_payslip_id is null;

alter table public.payslips
  add column statutory_wages numeric(14,2),
  add column deduction_limit numeric(14,2);

create trigger payslip_line_items_guard before insert or update or delete on public.payslip_line_items
  for each row execute function private.payslip_result_guard();

-- ---------------------------------------------------------------------------
-- Access helpers
-- ---------------------------------------------------------------------------
create function private.chit_organisation_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select distinct m.organisation_id from public.organisation_members m
  where m.user_id = (select auth.uid()) and m.role in ('owner', 'payroll', 'front_desk');
$$;

create function private.assert_desk_access(p_organisation_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if p_organisation_id is null or p_organisation_id not in (select private.chit_organisation_ids()) then
    raise exception 'You don''t have access to chits and parcel bills for this organisation' using errcode = '42501';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Calculation helpers
-- ---------------------------------------------------------------------------
create function private.today_in_india()
returns date language sql stable set search_path = '' as $$
  select (now() at time zone 'Asia/Kolkata')::date;
$$;

create function private.month_end(p_month date)
returns date language sql immutable set search_path = '' as $$
  select (date_trunc('month', p_month::timestamp) + interval '1 month' - interval '1 day')::date;
$$;

create function private.deduction_on(p_organisation_id uuid, p_employee_id uuid, p_code text, p_month date)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.organisation_settings s
                 where s.organisation_id = p_organisation_id and p_code = any (s.deductions_enabled))
     and coalesce((select d.enabled from public.employee_deductions d
                   where d.employee_id = p_employee_id and d.code = p_code and d.effective_from <= private.month_end(p_month)
                   order by d.effective_from desc limit 1),
                  p_code not in ('PF', 'ESI'));
$$;

-- Something a payslip depends on has changed: worked-out payrolls from that month on need calculating again.
-- No employee = everyone. Approved and locked payrolls are left alone.
create function private.mark_payrolls_stale(p_organisation_id uuid, p_employee_id uuid, p_from_month date)
returns void language sql security definer set search_path = '' as $$
  update public.payroll_runs r set status = 'draft'
  where r.organisation_id = p_organisation_id and r.status = 'calculated'
    and r.period_month >= date_trunc('month', p_from_month::timestamp)::date
    and (p_employee_id is null or exists (
      select 1 from public.payslips p where p.run_id = r.id and p.employee_id = p_employee_id));
$$;

create function private.organisation_settings_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.deductions_enabled is distinct from old.deductions_enabled then
    if exists (select 1 from unnest(new.deductions_enabled) c where c is null or c !~ '^[A-Z][A-Z0-9_]{0,19}$') then
      raise exception 'That isn''t a deduction code';
    end if;
    perform private.mark_payrolls_stale(new.organisation_id, null, '2000-01-01');
  end if;
  return new;
end $$;
create trigger organisation_settings_changed before update on public.organisation_settings
  for each row execute function private.organisation_settings_changed();

-- Is this bill, carried amount or EMI in an approved payroll?
create function private.in_approved_payroll(p_ref_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.payslip_line_items i
                 join public.payslips p on p.id = i.payslip_id
                 join public.payroll_runs r on r.id = p.run_id
                 where i.ref_id = p_ref_id and r.status = 'approved');
$$;

-- What a deduction rule takes this month, oldest first.
create function private.deduction_items(p_payslip_id uuid, p_amount_type text, p_input_code text)
returns table (source text, ref_id uuid, label text, amount_due numeric)
language sql stable security definer set search_path = '' as $$
  with ps as (select p.id, p.employee_id, p.period_month from public.payslips p where p.id = p_payslip_id),
  items as (
    select 1 as grp, f.period_month as on_date, c.id::text as tie, 'carry_forward' as source, c.id as ref_id,
           'Carried from ' || to_char(f.period_month, 'FMMonth YYYY') as label, c.amount as amount_due
    from ps
    join public.deduction_carry_forwards c on c.employee_id = ps.employee_id and c.code = p_input_code
      and c.settled_payslip_id is null and c.to_month <= ps.period_month
    join public.payslips f on f.id = c.from_payslip_id
    union all
    select 2, ps.period_month, '', 'input', null::uuid, 'Entered for the month', i.amount
    from ps join public.payslip_inputs i on i.payslip_id = ps.id and i.code = p_input_code and i.amount <> 0
    union all
    select 3, b.bill_date, coalesce(b.bill_no, '') || b.id::text, 'parcel_bill', b.id,
           'Bill ' || coalesce(b.bill_no || ', ', '') || to_char(b.bill_date, 'DD Mon YYYY'), b.amount
    from ps join public.parcel_bills b on b.employee_id = ps.employee_id and b.payslip_id is null
      and b.bill_date <= private.month_end(ps.period_month)
    where p_input_code = 'PARCEL'
  )
  select i.source, i.ref_id, i.label, i.amount_due from items i
  where p_amount_type = 'input'
  order by i.grp, i.on_date, i.tie;
$$;

-- Keeps deductions within the limit. Rules are served by priority (lowest number first); within a rule, items
-- are served in order. Returns how much has to come off each rule: {"PARCEL": 1000}.
create function private.fit_deductions(p_payslip_id uuid, p_version_id uuid, p_total numeric, p_limit numeric)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_room   numeric;
  v_take   numeric;
  v_before numeric;
  v_after  numeric;
  v_cut    jsonb := '{}';
  r        record;
  i        record;
begin
  -- Room left after everything that is never cut.
  select p_limit - (p_total - coalesce(sum(l.amount), 0)) into v_room
  from public.payslip_lines l
  join public.salary_rules s on s.version_id = p_version_id and s.code = l.rule_code
  where l.payslip_id = p_payslip_id and s.category_code = 'DED' and s.sign = -1
    and s.deduction_priority is not null and s.amount_type in ('input', 'chit') and l.amount > 0;
  v_room := greatest(v_room, 0);

  for r in
    select s.code, s.rounding, s.amount_type, l.amount
    from public.payslip_lines l
    join public.salary_rules s on s.version_id = p_version_id and s.code = l.rule_code
    where l.payslip_id = p_payslip_id and s.category_code = 'DED' and s.sign = -1
      and s.deduction_priority is not null and s.amount_type in ('input', 'chit') and l.amount > 0
    order by s.deduction_priority, s.sequence
  loop
    v_before := r.amount;
    if r.rounding = 'rupee' then v_room := floor(v_room); end if;
    v_after := 0;
    for i in select * from public.payslip_line_items x
             where x.payslip_id = p_payslip_id and x.rule_code = r.code order by x.item_no loop
      v_take := i.amount_due;
      if v_take > 0 then
        if v_take > v_room then v_take := case when i.source = 'chit' then 0 else v_room end; end if;
        v_room := v_room - v_take;
      end if;
      v_after := v_after + v_take;
      if v_take <> i.amount_due then
        update public.payslip_line_items set amount_taken = v_take, amount_carried = i.amount_due - v_take
        where payslip_id = p_payslip_id and rule_code = r.code and item_no = i.item_no;
      end if;
    end loop;
    v_after := round(v_after, case r.rounding when 'rupee' then 0 else 2 end);
    if v_after <> v_before then
      update public.payslip_lines set amount = v_after where payslip_id = p_payslip_id and rule_code = r.code;
      v_cut := v_cut || jsonb_build_object(r.code, v_before - v_after);
    end if;
  end loop;
  return v_cut;
end $$;

-- Replaces the payroll model's version: switches, items and the limit.
create or replace function private.calculate_payslip(p_payslip_id uuid)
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
  v_wages    numeric := 0;      -- earnings that count as wages
  v_excluded numeric := 0;      -- allowances left out of wages, up to half of the total
  v_cap      numeric;
  v_limit    numeric;
  v_last_ded integer;           -- the limit is applied once the last deduction is worked out
  v_fitted   boolean := false;
  v_cut      jsonb;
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
  delete from public.payslip_line_items where payslip_id = p_payslip_id;
  v_cap := private.statutory_parameter('DEDUCTION_CAP_PERCENT', private.month_end(ps.period_month));
  select coalesce(max(s.sequence), 0) into v_last_ded
  from public.salary_rules s where s.version_id = ps.version_id and s.category_code = 'DED';

  for r in select * from public.salary_rules where version_id = ps.version_id order by sequence loop
    v_base := null; v_rate := null; v_qty := null; v_amount := 0;

    if not v_fitted and r.sequence > v_last_ded and r.category_code not in ('BASIC', 'DA', 'ALW') then
      v_fitted := true;
      v_wages  := v_wages + greatest(0, v_excluded - (v_wages + v_excluded) / 2);
      if v_cap is not null then
        v_limit := floor(greatest(v_wages, 0) * v_cap / 100);
        v_cut   := private.fit_deductions(p_payslip_id, ps.version_id, -coalesce((v_cats ->> 'DED')::numeric, 0), v_limit);
        select v_rules || coalesce(jsonb_object_agg(k.key, (v_rules ->> k.key)::numeric + k.value::numeric), '{}'::jsonb),
               v_cats || jsonb_build_object('DED', coalesce((v_cats ->> 'DED')::numeric, 0) + coalesce(sum(k.value::numeric), 0))
        into v_rules, v_cats from jsonb_each_text(v_cut) k;
      end if;
    end if;

    if r.employee_switch is not null
       and not private.deduction_on(ps.organisation_id, ps.employee_id, r.employee_switch, ps.period_month) then
      v_rules := v_rules || jsonb_build_object(r.code, 0);
      continue;
    end if;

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
      when 'input', 'chit' then
        if r.category_code = 'DED' and r.sign = -1 then
          insert into public.payslip_line_items
            (payslip_id, organisation_id, rule_code, item_no, source, ref_id, label, amount_due, amount_taken)
          select p_payslip_id, ps.organisation_id, r.code, d.n, d.source, d.ref_id, d.label, d.amount_due, d.amount_due
          from private.deduction_items(p_payslip_id, r.amount_type, r.input_code)
               with ordinality as d(source, ref_id, label, amount_due, n);
          select coalesce(sum(i.amount_due), 0) into v_amount
          from public.payslip_line_items i where i.payslip_id = p_payslip_id and i.rule_code = r.code;
        else
          select coalesce(sum(i.amount), 0) into v_amount
          from public.payslip_inputs i where i.payslip_id = p_payslip_id and i.code = r.input_code;
        end if;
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

    if r.category_code in ('BASIC', 'DA', 'ALW') then
      case coalesce(r.wage_treatment, case when r.category_code = 'ALW' then 'excluded_allowance' else 'wages' end)
        when 'wages' then v_wages := v_wages + v_signed;
        when 'excluded_allowance' then v_excluded := v_excluded + v_signed;
        else null;
      end case;
    end if;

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
    statutory_wages  = round(v_wages, 2),
    deduction_limit  = v_limit,
    calculated_at    = now()
  where id = p_payslip_id;
end $$;

-- Monthly amounts typed in for a deduction that is switched off, so nothing took them.
create function private.switched_off_amounts(p_payslip_id uuid)
returns table (code text, amount numeric)
language sql stable security definer set search_path = '' as $$
  select i.code, i.amount
  from public.payslips p join public.payslip_inputs i on i.payslip_id = p.id and i.amount <> 0
  where p.id = p_payslip_id
    and exists (select 1 from public.salary_rules s
                where s.version_id = p.version_id and s.amount_type = 'input' and s.input_code = i.code
                  and s.category_code = 'DED' and s.sign = -1 and s.employee_switch is not null
                  and not private.deduction_on(p.organisation_id, p.employee_id, s.employee_switch, p.period_month));
$$;

-- Before a payroll is approved: nobody else can settle or change what it deducts until this transaction ends.
create function private.hold_deductions(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.parcel_bills b
  where b.id in (select i.ref_id from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
                 where p.run_id = p_run_id and i.source = 'parcel_bill')
  order by b.id for update;
end $$;

-- Whether something in this payroll has been taken or paid since it was worked out.
create function private.deductions_gone(p_run_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
    where p.run_id = p_run_id and (
      (i.source = 'parcel_bill' and not exists (select 1 from public.parcel_bills b where b.id = i.ref_id and b.payslip_id is null))
      or (i.source = 'carry_forward' and not exists (
        select 1 from public.deduction_carry_forwards c where c.id = i.ref_id and c.settled_payslip_id is null))));
$$;

-- Locking makes the deductions final: bills are settled and what wasn't taken goes to the next month.
create function private.settle_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  e     record;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;

  update public.parcel_bills b set payslip_id = i.payslip_id
  from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
  where p.run_id = p_run_id and i.source = 'parcel_bill' and b.id = i.ref_id;

  update public.deduction_carry_forwards c set settled_payslip_id = i.payslip_id
  from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
  where p.run_id = p_run_id and i.source = 'carry_forward' and c.id = i.ref_id;

  insert into public.deduction_carry_forwards (organisation_id, employee_id, code, amount, from_payslip_id, to_month)
  select p.organisation_id, p.employee_id, s.input_code, sum(i.amount_carried), p.id, (p.period_month + interval '1 month')::date
  from public.payslip_line_items i
  join public.payslips p on p.id = i.payslip_id
  join public.salary_rules s on s.version_id = p.version_id and s.code = i.rule_code
  where p.run_id = p_run_id and i.source <> 'chit'
  group by p.organisation_id, p.employee_id, s.input_code, p.id, p.period_month
  having sum(i.amount_carried) > 0;

  -- Amounts typed in while their deduction is switched off wait too.
  insert into public.deduction_carry_forwards (organisation_id, employee_id, code, amount, from_payslip_id, to_month)
  select p.organisation_id, p.employee_id, o.code, o.amount, p.id, (p.period_month + interval '1 month')::date
  from public.payslips p cross join lateral private.switched_off_amounts(p.id) o
  where p.run_id = p_run_id and o.amount > 0;

  -- Any other month still being worked on, earlier or later, may hold the same items.
  for e in select p.employee_id from public.payslips p where p.run_id = p_run_id loop
    perform private.mark_payrolls_stale(v_run.organisation_id, e.employee_id, '-infinity');
  end loop;
end $$;

-- Replaces the payroll model's version: refuses to approve the same item twice.
create or replace function public.approve_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_run   public.payroll_runs;
  v_other text;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  perform private.hold_deductions(p_run_id);   -- before the payroll itself, the order bills and chits use
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if v_run.status <> 'calculated' then
    raise exception 'Calculate the payroll before approving it';
  end if;
  -- The same bill, carried amount or EMI must not be deducted in two months.
  select to_char(r.period_month, 'FMMonth YYYY') into v_other
  from public.payslip_line_items i
  join public.payslips p on p.id = i.payslip_id and p.run_id = p_run_id
  join public.payslip_line_items o on o.ref_id = i.ref_id and o.payslip_id <> i.payslip_id
  join public.payslips op on op.id = o.payslip_id
  join public.payroll_runs r on r.id = op.run_id
  where r.status = 'approved' or (r.status in ('draft', 'calculated') and r.period_month < v_run.period_month)
  order by r.period_month limit 1;
  if private.deductions_gone(p_run_id) then
    raise exception 'Some deductions in this payroll have already been taken or paid. Calculate it again.';
  end if;
  if v_other is not null then
    raise exception 'The payroll for % has some of the same deductions. Lock it first, then calculate this one again.', v_other;
  end if;
  update public.payroll_runs set status = 'approved', approved_by = (select auth.uid()), approved_at = now()
  where id = p_run_id;
end $$;

-- Replaces the payroll model's version: settles deductions first.
create or replace function public.lock_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if v_run.status <> 'approved' then
    raise exception 'Approve the payroll before locking it';
  end if;
  if private.deductions_gone(p_run_id) then
    raise exception 'Some deductions in this payroll have already been taken or paid. Reopen it and calculate it again.';
  end if;
  perform private.settle_payroll_run(p_run_id);
  update public.payroll_runs set status = 'locked', locked_by = (select auth.uid()), locked_at = now() where id = p_run_id;
end $$;

-- ---------------------------------------------------------------------------
-- Structure functions: copy and check the new columns
-- ---------------------------------------------------------------------------
create or replace function public.new_structure_version(p_structure_id uuid)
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
    slab_code, input_code, unit_divisor, prorate, rounding, sign, employee_switch, wage_treatment, deduction_priority)
  select organisation_id, v_new, sequence, code, name, category_code, on_payslip,
    condition_type, condition_base, condition_value, amount_type, base_codes, percent_value, fixed_amount,
    slab_code, input_code, unit_divisor, prorate, rounding, sign, employee_switch, wage_treatment, deduction_priority
  from public.salary_rules where version_id = v_src;
  return v_new;
end $$;

create or replace function public.activate_structure_version(p_version_id uuid, p_effective_from date)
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
    if (r.employee_switch is not null or r.deduction_priority is not null) and (r.category_code <> 'DED' or r.sign <> -1) then
      raise exception 'Rule % has a deduction switch or order, but it isn''t a deduction', r.code;
    end if;
    if r.deduction_priority is not null and r.amount_type not in ('input', 'chit') then
      raise exception 'Rule % can''t be cut back under the limit: only amounts entered for the month and chits can', r.code;
    end if;
    if r.wage_treatment is not null and r.category_code not in ('BASIC', 'DA', 'ALW') then
      raise exception 'Rule % isn''t an earning, so it can''t count as wages', r.code;
    end if;
    if r.category_code = 'NET' and exists (select 1 from public.salary_rules x
        where x.version_id = p_version_id and x.category_code = 'DED' and x.sequence > r.sequence) then
      raise exception 'Net pay (%) must come after every deduction', r.code;
    end if;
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

-- A bill that can still change: this caller's organisation, not settled and not in an approved payroll.
create function private.open_parcel_bill(p_id uuid)
returns public.parcel_bills language plpgsql security definer set search_path = '' as $$
declare v_bill public.parcel_bills;
begin
  select * into v_bill from public.parcel_bills where id = p_id for update;
  if not found then raise exception 'Bill not found'; end if;
  perform private.assert_desk_access(v_bill.organisation_id);
  if v_bill.payslip_id is not null then raise exception 'This bill has already been deducted from a salary'; end if;
  if private.in_approved_payroll(p_id) then
    raise exception 'This bill is in an approved payroll. Reopen the payroll to change it.';
  end if;
  return v_bill;
end $$;

-- ---------------------------------------------------------------------------
-- Switches
-- ---------------------------------------------------------------------------
create function public.set_employee_deduction(
  p_employee_id uuid, p_code text, p_enabled boolean, p_from_month date, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_org   uuid;
  v_from  date := date_trunc('month', p_from_month::timestamp)::date;
  v_month date;
begin
  select e.organisation_id into v_org from public.employees e where e.id = p_employee_id;
  if v_org is null then raise exception 'Employee not found'; end if;
  perform private.assert_payroll_access(v_org);
  if v_from is null or p_enabled is null then raise exception 'Choose the month it starts from'; end if;
  select max(p.period_month) into v_month
  from public.payslips p join public.payroll_runs r on r.id = p.run_id
  where p.employee_id = p_employee_id and p.period_month >= v_from and r.status in ('approved', 'locked');
  if v_month is not null then
    raise exception 'The payroll for % is already approved. Choose a later month.', to_char(v_month, 'FMMonth YYYY');
  end if;
  insert into public.employee_deductions (organisation_id, employee_id, code, enabled, effective_from, note, set_by)
  values (v_org, p_employee_id, upper(trim(p_code)), p_enabled, v_from, nullif(trim(p_note), ''), (select auth.uid()))
  on conflict (employee_id, code, effective_from) do update
    set enabled = excluded.enabled, note = excluded.note, set_by = excluded.set_by, set_at = now();
  perform private.mark_payrolls_stale(v_org, p_employee_id, v_from);
end $$;

-- The deductions the organisation uses, and whether each is on for this employee.
create function public.employee_deduction_state(p_employee_id uuid, p_month date)
returns table (code text, enabled boolean, since date, note text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_org uuid;
begin
  select e.organisation_id into v_org from public.employees e where e.id = p_employee_id;
  perform private.assert_payroll_access(v_org);
  return query
  select c.code, private.deduction_on(v_org, p_employee_id, c.code, p_month), d.effective_from, d.note
  from public.organisation_settings s
  cross join lateral unnest(s.deductions_enabled) as c(code)
  left join lateral (
    select x.effective_from, x.note from public.employee_deductions x
    where x.employee_id = p_employee_id and x.code = c.code and x.effective_from <= private.month_end(p_month)
    order by x.effective_from desc limit 1) d on true
  where s.organisation_id = v_org
  order by c.code;
end $$;

-- ---------------------------------------------------------------------------
-- Parcel bills (owner, payroll and front desk)
-- ---------------------------------------------------------------------------
create function public.save_parcel_bill(
  p_id uuid, p_organisation_id uuid, p_employee_id uuid, p_bill_date date, p_bill_no text, p_amount numeric, p_note text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_old public.parcel_bills;
  v_id  uuid;
begin
  perform private.assert_desk_access(p_organisation_id);
  if not exists (select 1 from public.employees e where e.id = p_employee_id and e.organisation_id = p_organisation_id) then
    raise exception 'Choose an employee';
  end if;
  if p_bill_date is null then raise exception 'Give the bill date'; end if;
  if p_bill_date > private.today_in_india() then raise exception 'The bill date can''t be in the future'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Enter an amount above 0'; end if;

  if p_id is null then
    insert into public.parcel_bills (organisation_id, employee_id, bill_date, bill_no, amount, note, entered_by)
    values (p_organisation_id, p_employee_id, p_bill_date, nullif(trim(p_bill_no), ''), round(p_amount, 2),
            nullif(trim(p_note), ''), (select auth.uid()))
    returning id into v_id;
  else
    v_old := private.open_parcel_bill(p_id);
    if v_old.organisation_id <> p_organisation_id then raise exception 'Bill not found'; end if;
    update public.parcel_bills set employee_id = p_employee_id, bill_date = p_bill_date, bill_no = nullif(trim(p_bill_no), ''),
      amount = round(p_amount, 2), note = nullif(trim(p_note), '') where id = p_id returning id into v_id;
    perform private.mark_payrolls_stale(p_organisation_id, v_old.employee_id, v_old.bill_date);
  end if;
  perform private.mark_payrolls_stale(p_organisation_id, p_employee_id, p_bill_date);
  return v_id;
end $$;

create function public.delete_parcel_bill(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_old public.parcel_bills;
begin
  v_old := private.open_parcel_bill(p_id);
  delete from public.parcel_bills where id = p_id;
  perform private.mark_payrolls_stale(v_old.organisation_id, v_old.employee_id, v_old.bill_date);
end $$;

-- Names and phone numbers for the front desk, which can't read the employees table (it has pay and bank details).
create function public.people_directory(p_organisation_id uuid)
returns table (employee_id uuid, employee_no text, full_name text, phone text, outlet_id uuid, is_active boolean)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
begin
  perform private.assert_desk_access(p_organisation_id);
  return query select e.id, e.employee_no, e.full_name, e.phone, e.outlet_id, e.is_active
  from public.employees e where e.organisation_id = p_organisation_id order by e.full_name, e.employee_no;
end $$;

-- ---------------------------------------------------------------------------
-- What to look at before approving a payroll
-- ---------------------------------------------------------------------------
create function public.payroll_run_warnings(p_run_id uuid)
returns table (payslip_id uuid, kind text, amount numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  return query
  -- deductions that can't be cut are more than the limit on their own
  select p.id, 'over_limit'::text, p.total_deductions - p.deduction_limit
  from public.payslips p where p.run_id = p_run_id and p.total_deductions > p.deduction_limit
  union all
  select p.id, 'carried', sum(i.amount_carried)
  from public.payslips p join public.payslip_line_items i on i.payslip_id = p.id
  where p.run_id = p_run_id group by p.id having sum(i.amount_carried) > 0
  union all
  -- typed in, but the deduction is switched off
  select p.id, 'switched_off', sum(o.amount)
  from public.payslips p cross join lateral private.switched_off_amounts(p.id) o
  where p.run_id = p_run_id group by p.id having sum(o.amount) > 0
  union all
  -- bills waiting, but the salary structure has no rule to deduct them
  select p.id, 'no_parcel_rule', sum(b.amount)
  from public.payslips p
  join public.parcel_bills b on b.employee_id = p.employee_id and b.payslip_id is null
    and b.bill_date <= private.month_end(p.period_month)
  where p.run_id = p_run_id and v_run.status <> 'locked'
    and not exists (select 1 from public.salary_rules s
                    where s.version_id = p.version_id and s.amount_type = 'input' and s.input_code = 'PARCEL')
  group by p.id;
end $$;

-- ---------------------------------------------------------------------------
-- Row-level security and privileges
-- ---------------------------------------------------------------------------
alter table public.organisation_settings    enable row level security;
alter table public.statutory_parameters     enable row level security;
alter table public.employee_deductions      enable row level security;
alter table public.parcel_bills             enable row level security;
alter table public.payslip_line_items       enable row level security;
alter table public.deduction_carry_forwards enable row level security;

revoke all on public.organisation_settings, public.statutory_parameters, public.employee_deductions, public.parcel_bills,
  public.payslip_line_items, public.deduction_carry_forwards from anon, authenticated;
grant select on public.organisation_settings, public.statutory_parameters, public.employee_deductions, public.parcel_bills,
  public.payslip_line_items, public.deduction_carry_forwards to authenticated;
grant update (deductions_enabled, chit_desk_due_day) on public.organisation_settings to authenticated;
grant insert (employee_switch, wage_treatment, deduction_priority), update (employee_switch, wage_treatment, deduction_priority)
  on public.salary_rules to authenticated;

create policy organisation_settings_select on public.organisation_settings for select to authenticated
  using (organisation_id in (select private.my_organisation_ids()));
create policy organisation_settings_update on public.organisation_settings for update to authenticated
  using (organisation_id in (select private.owner_organisation_ids()))
  with check (organisation_id in (select private.owner_organisation_ids()));
create policy statutory_parameters_select on public.statutory_parameters for select to authenticated using (true);
create policy employee_deductions_select on public.employee_deductions for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));
create policy parcel_bills_select on public.parcel_bills for select to authenticated
  using (organisation_id in (select private.chit_organisation_ids()));
create policy payslip_line_items_select on public.payslip_line_items for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));
-- Employees: only items of lines printed on their own payslips.
create policy payslip_line_items_select_self on public.payslip_line_items for select to authenticated
  using (payslip_id in (select private.my_payslip_ids())
         and exists (select 1 from public.payslip_lines l
                     where l.payslip_id = payslip_line_items.payslip_id and l.rule_code = payslip_line_items.rule_code and l.on_payslip));
create policy deduction_carry_forwards_select on public.deduction_carry_forwards for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));

revoke execute on function
  private.add_organisation_settings(), private.statutory_parameter(text, date), private.chit_organisation_ids(),
  private.assert_desk_access(uuid), private.today_in_india(), private.month_end(date),
  private.deduction_on(uuid, uuid, text, date), private.mark_payrolls_stale(uuid, uuid, date),
  private.organisation_settings_changed(), private.in_approved_payroll(uuid),
  private.deduction_items(uuid, text, text), private.fit_deductions(uuid, uuid, numeric, numeric),
  private.settle_payroll_run(uuid), private.switched_off_amounts(uuid), private.hold_deductions(uuid),
  private.deductions_gone(uuid), private.open_parcel_bill(uuid)
from public, anon, authenticated;
grant execute on function private.chit_organisation_ids() to authenticated;

revoke execute on function
  public.set_employee_deduction(uuid, text, boolean, date, text), public.employee_deduction_state(uuid, date),
  public.save_parcel_bill(uuid, uuid, uuid, date, text, numeric, text), public.delete_parcel_bill(uuid),
  public.people_directory(uuid), public.payroll_run_warnings(uuid)
from public, anon;
grant execute on function
  public.set_employee_deduction(uuid, text, boolean, date, text), public.employee_deduction_state(uuid, date),
  public.save_parcel_bill(uuid, uuid, uuid, date, text, numeric, text), public.delete_parcel_bill(uuid),
  public.people_directory(uuid), public.payroll_run_warnings(uuid)
to authenticated;
