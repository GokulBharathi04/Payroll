-- Bonus rounds: the owner's own formula over named inputs, one amount per person, paid through payroll or outside it.

create table public.bonus_rounds (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations (id) on delete cascade,
  name            text not null check (length(trim(name)) > 0),
  period_from     date not null check (extract(day from period_from) = 1),
  period_to       date not null check (extract(day from period_to + 1) = 1 and period_to > period_from),
  pay_month       date not null check (extract(day from pay_month) = 1),
  inputs          jsonb not null default '[]',   -- [{code, label, kind: auto | typed, source, limit (of pay, each month), default}]
  formula         jsonb not null,                -- a checked tree (private.formula_text), never run as code
  formula_text    text not null,
  status          text not null default 'draft' check (status in ('draft', 'approved')),
  calculated_at   timestamptz,                   -- empty after a change, until the amounts are worked out again
  created_by      uuid,
  created_at      timestamptz not null default now(),
  approved_by     uuid,
  approved_at     timestamptz,
  unique (id, organisation_id)
);
create index bonus_rounds_organisation_idx on public.bonus_rounds (organisation_id, pay_month);

-- Paid when payslip_id is in a locked payroll, or paid_on is set (paid outside payroll). Never both.
create table public.bonus_entries (
  round_id        uuid not null,
  employee_id     uuid not null,
  organisation_id uuid not null,
  inputs          jsonb not null default '{}',
  amount          numeric(14,2),                 -- empty while an input is missing
  override_amount numeric(14,2) check (override_amount >= 0),
  override_note   text,
  included        boolean not null default true,
  payslip_id      uuid,                          -- the payslip it is on; written by calculate_payslip
  paid_on         date,
  primary key (round_id, employee_id),
  check (payslip_id is null or paid_on is null),
  foreign key (round_id, organisation_id) references public.bonus_rounds (id, organisation_id) on delete cascade,
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id) on delete set null (payslip_id)
);
create index bonus_entries_employee_idx on public.bonus_entries (employee_id);
create index bonus_entries_payslip_idx on public.bonus_entries (payslip_id);

-- ---------------------------------------------------------------------------
-- The formula. Nodes: {t: num, v} {t: code, v} {t: op, v: + - * / % neg < <= > >= = <> and or, a} {t: fn, v: min max round if, a}
-- ---------------------------------------------------------------------------
-- Checks a tree and writes it out. How tightly each node binds decides where brackets go.
create function private.formula_part(p_tree jsonb, p_codes text[], p_depth integer, out txt text, out binds integer)
language plpgsql immutable set search_path = '' as $$
declare
  v    text := p_tree ->> 'v';
  n    integer;
  t    text[] := '{}';
  b    integer[] := '{}';
  part record;
begin
  if p_depth > 30 then raise exception 'The formula is too long'; end if;
  if jsonb_typeof(p_tree) is distinct from 'object' or v is null then raise exception 'The formula can''t be read'; end if;
  binds := 9;
  if p_tree ->> 't' = 'num' then
    if v !~ '^(0|[1-9][0-9]{0,11})([.][0-9]{1,6})?$' then raise exception 'The formula can''t be read'; end if;
    txt := v; return;
  elsif p_tree ->> 't' = 'code' then
    if not v = any (p_codes) then raise exception 'The formula uses %, which isn''t an input', left(v, 40); end if;
    txt := v; return;
  end if;
  if jsonb_typeof(p_tree -> 'a') is distinct from 'array' then raise exception 'The formula can''t be read'; end if;
  n := jsonb_array_length(p_tree -> 'a');
  if n > 20 then raise exception 'The formula is too long'; end if;
  for i in 0 .. n - 1 loop
    select * into part from private.formula_part(p_tree -> 'a' -> i, p_codes, p_depth + 1);
    t := t || part.txt; b := b || part.binds;
  end loop;
  if p_tree ->> 't' = 'fn' then
    if not (v in ('min', 'max') and n >= 1 or v = 'round' and n in (1, 2) or v = 'if' and n = 3) then raise exception 'The formula can''t be read'; end if;
    txt := v || '(' || array_to_string(t, ', ') || ')'; return;
  elsif p_tree ->> 't' = 'op' and v in ('neg', '%') and n = 1 then
    binds := case v when 'neg' then 6 else 7 end;
    if b[1] < binds then t[1] := '(' || t[1] || ')'; end if;
    txt := case v when 'neg' then '-' || t[1] else t[1] || '%' end; return;
  elsif p_tree ->> 't' = 'op' and n = 2 then
    binds := case when v = 'or' then 1 when v = 'and' then 2 when v in ('<', '<=', '>', '>=', '=', '<>') then 3
                  when v in ('+', '-') then 4 when v in ('*', '/') then 5 end;
    if binds is null then raise exception 'The formula can''t be read'; end if;
    if b[1] < binds or binds = 3 and b[1] = 3 then t[1] := '(' || t[1] || ')'; end if;
    if b[2] <= binds then t[2] := '(' || t[2] || ')'; end if;
    txt := t[1] || ' ' || v || ' ' || t[2]; return;
  end if;
  raise exception 'The formula can''t be read';
end $$;

create function private.formula_text(p_tree jsonb, p_codes text[])
returns text language plpgsql immutable set search_path = '' as $$
begin
  if length(p_tree::text) > 20000 then raise exception 'The formula is too long'; end if;
  return (select f.txt from private.formula_part(p_tree, p_codes, 1) f);
end $$;

-- Works out a checked tree. Comparisons give 1 or 0. Empty while an input it needs is empty.
create function private.eval_formula(p_tree jsonb, p_inputs jsonb)
returns numeric language plpgsql immutable set search_path = '' as $$
declare
  v text := p_tree ->> 'v';
  a jsonb := p_tree -> 'a';
  x numeric;
  y numeric;
begin
  if p_tree ->> 't' = 'num' then return v::numeric; end if;
  if p_tree ->> 't' = 'code' then return (p_inputs ->> v)::numeric; end if;
  x := private.eval_formula(a -> 0, p_inputs);
  if x is null then return null; end if;
  if v = 'if' then return private.eval_formula(a -> case when x <> 0 then 1 else 2 end, p_inputs); end if;
  if v in ('min', 'max') then
    for i in 1 .. jsonb_array_length(a) - 1 loop
      y := private.eval_formula(a -> i, p_inputs);
      if y is null then return null; end if;   -- least and greatest would skip it
      x := case v when 'min' then least(x, y) else greatest(x, y) end;
    end loop;
    return x;
  end if;
  if v = 'neg' then return -x; end if;
  if v = 'and' and x = 0 then return 0; end if;   -- the right side may only make sense when the left one holds
  if v = 'or' and x <> 0 then return 1; end if;
  if v = '%' then return x / 100; end if;
  if v = 'round' and jsonb_array_length(a) = 1 then return round(x); end if;
  y := private.eval_formula(a -> 1, p_inputs);
  if y is null then return null; end if;
  return case v
    when '+' then x + y when '-' then x - y when '*' then x * y when '/' then x / y
    when 'round' then round(x, greatest(0, least(y, 6))::integer)
    when '<' then (x < y)::integer when '<=' then (x <= y)::integer when '>' then (x > y)::integer when '>=' then (x >= y)::integer
    when '=' then (x = y)::integer when '<>' then (x <> y)::integer
    when 'and' then (x <> 0 and y <> 0)::integer when 'or' then (x <> 0 or y <> 0)::integer end;
end $$;

-- ---------------------------------------------------------------------------
-- Rounds
-- ---------------------------------------------------------------------------
-- The round, locked, when the caller runs payroll there and, for changes, it is still a draft.
create function private.bonus_round_for(p_id uuid, p_draft boolean)
returns public.bonus_rounds language plpgsql security definer set search_path = '' as $$
declare r public.bonus_rounds;
begin
  select * into r from public.bonus_rounds where id = p_id;
  perform private.assert_payroll_access(r.organisation_id);
  select * into r from public.bonus_rounds where id = p_id for update;
  if not found then raise exception 'Round not found'; end if;
  if p_draft and r.status <> 'draft' then raise exception 'This round is approved. Reopen it to change it.'; end if;
  return r;
end $$;

create function public.save_bonus_round(p_id uuid, p_organisation_id uuid, p_name text, p_from date, p_to date, p_pay_month date, p_inputs jsonb, p_formula jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  r       public.bonus_rounds;
  i       jsonb;
  c       text;
  v_codes text[] := '{}';
  v_in    jsonb := '[]';
  v_text  text;
  v_id    uuid;
begin
  perform private.assert_payroll_access(p_organisation_id);
  if p_id is not null then
    r := private.bonus_round_for(p_id, true);
    if r.organisation_id <> p_organisation_id then raise exception 'Round not found'; end if;
  end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the round a name'; end if;
  if p_from is null or p_to is null or p_pay_month is null then raise exception 'Choose the months'; end if;
  if extract(day from p_from) <> 1 or extract(day from p_to + 1) <> 1 or extract(day from p_pay_month) <> 1 then raise exception 'The period is in whole months'; end if;
  if p_to < p_from then raise exception 'The period ends before it starts'; end if;
  if p_to > p_from + interval '3 years' then raise exception 'The period can be at most 3 years'; end if;
  if jsonb_typeof(p_inputs) is distinct from 'array' or jsonb_array_length(p_inputs) > 20 then raise exception 'A round can have up to 20 inputs'; end if;
  for i in select * from jsonb_array_elements(p_inputs) loop
    c := i ->> 'code';
    if c is null or c !~ '^[A-Z][A-Z0-9_]{0,19}$' then raise exception 'A code is capital letters, digits and _, up to 20'; end if;
    if c in ('AND', 'OR', 'IF', 'MIN', 'MAX', 'ROUND') then raise exception '% can''t be used as a code', c; end if;
    if c = any (v_codes) then raise exception 'Two inputs have the code %', c; end if;
    if coalesce(trim(i ->> 'label'), '') = '' then raise exception 'Give % a name', c; end if;
    if i ->> 'kind' = 'auto' then
      if coalesce(i ->> 'source', '') not in ('DAYS_PRESENT', 'PAID_DAYS', 'WAGES_EARNED', 'GROSS_EARNED', 'BASIC_DA_EARNED', 'MONTHS_OF_SERVICE', 'MONTHS_IN_PERIOD') then
        raise exception 'Choose where % comes from', c;
      end if;
      if coalesce(jsonb_typeof(i -> 'limit'), 'null') <> 'null' and (jsonb_typeof(i -> 'limit') <> 'number' or (i ->> 'limit')::numeric <= 0) then
        raise exception 'The monthly limit of % must be a number above 0', c;
      end if;
      v_in := v_in || (jsonb_build_object('code', c, 'label', trim(i ->> 'label'), 'kind', 'auto', 'source', i ->> 'source')
        || case when i ->> 'source' in ('WAGES_EARNED', 'GROSS_EARNED', 'BASIC_DA_EARNED') and i ->> 'limit' is not null then jsonb_build_object('limit', i -> 'limit') else '{}' end);
    elsif i ->> 'kind' = 'typed' then
      if coalesce(jsonb_typeof(i -> 'default'), 'null') not in ('null', 'number') then raise exception 'The usual value of % must be a number', c; end if;
      v_in := v_in || jsonb_build_object('code', c, 'label', trim(i ->> 'label'), 'kind', 'typed', 'default', i -> 'default');
    else raise exception 'Choose how % is filled in', c;
    end if;
    v_codes := v_codes || c;
  end loop;
  if p_formula is null then raise exception 'Write the formula'; end if;
  v_text := private.formula_text(p_formula, v_codes);

  if p_id is null then
    insert into public.bonus_rounds (organisation_id, name, period_from, period_to, pay_month, inputs, formula, formula_text, created_by)
    values (p_organisation_id, trim(p_name), p_from, p_to, p_pay_month, v_in, p_formula, v_text, (select auth.uid())) returning id into v_id;
    return v_id;
  end if;
  -- an input that is gone, or filled in another way now, starts afresh
  for i in select o.v from jsonb_array_elements(r.inputs) o(v)
           where not exists (select 1 from jsonb_array_elements(v_in) n(v) where n.v ->> 'code' = o.v ->> 'code' and n.v ->> 'kind' = o.v ->> 'kind') loop
    update public.bonus_entries b set inputs = b.inputs - (i ->> 'code') where b.round_id = p_id;
  end loop;
  -- a new usual value also replaces the old one where nobody typed another
  for i in select n.v || jsonb_build_object('old', o.v -> 'default') from jsonb_array_elements(v_in) n(v) join jsonb_array_elements(r.inputs) o(v) on o.v ->> 'code' = n.v ->> 'code'
           where n.v ->> 'kind' = 'typed' and o.v ->> 'kind' = 'typed' and o.v -> 'default' <> n.v -> 'default' loop
    update public.bonus_entries b set inputs = b.inputs || jsonb_build_object(i ->> 'code', i -> 'default') where b.round_id = p_id and b.inputs -> (i ->> 'code') = i -> 'old';
  end loop;
  update public.bonus_rounds set name = trim(p_name), period_from = p_from, period_to = p_to, pay_month = p_pay_month, inputs = v_in,
    formula = p_formula, formula_text = v_text,
    calculated_at = case when (r.period_from, r.period_to, r.inputs, r.formula) = (p_from, p_to, v_in, p_formula) then r.calculated_at end
  where id = p_id;
  return p_id;
end $$;

-- Pay counts from approved and locked payrolls only, each month up to the limit if there is one (least ignores an empty one).
create function private.bonus_auto_input(p_input jsonb, e public.employees, p_from date, p_to date)
returns numeric language sql stable security definer set search_path = '' as $$
  select case p_input ->> 'source'
    when 'MONTHS_IN_PERIOD' then (extract(year from age(p_to + 1, p_from)) * 12 + extract(month from age(p_to + 1, p_from)))::numeric
    when 'MONTHS_OF_SERVICE' then
      (select (extract(year from a.g) * 12 + extract(month from a.g))::numeric
       from (select age(least(p_to, coalesce(e.date_of_leaving, p_to)) + 1, e.date_of_joining) as g) a)
    when 'DAYS_PRESENT' then
      (select coalesce(sum(case d.status when 'half_day' then 0.5 else 1 end), 0) from public.attendance_days d
       where d.employee_id = e.id and d.status in ('present', 'half_day') and d.work_date between p_from and p_to)
    when 'BASIC_DA_EARNED' then
      (select coalesce(sum(least((select sum(l.amount) from public.payslip_lines l where l.payslip_id = p.id and l.category_code in ('BASIC', 'DA')), (p_input ->> 'limit')::numeric)), 0)
       from public.payslips p join public.payroll_runs r on r.id = p.run_id and r.status in ('approved', 'locked')
       where p.employee_id = e.id and p.period_month between p_from and p_to)
    else
      (select coalesce(sum(case p_input ->> 'source' when 'PAID_DAYS' then p.paid_days
                             when 'WAGES_EARNED' then least(p.statutory_wages, (p_input ->> 'limit')::numeric)
                             when 'GROSS_EARNED' then least(p.gross, (p_input ->> 'limit')::numeric) end), 0)
       from public.payslips p join public.payroll_runs r on r.id = p.run_id and r.status in ('approved', 'locked')
       where p.employee_id = e.id and p.period_month between p_from and p_to)
  end;
$$;

create function private.bonus_amount(r public.bonus_rounds, p_inputs jsonb, p_name text)
returns numeric language plpgsql stable set search_path = '' as $$
declare v numeric;
begin
  v := private.eval_formula(r.formula, p_inputs);
  if v is null then return null; end if;   -- greatest would make it 0
  v := round(greatest(v, 0));
  if v > 10000000 then raise exception 'The bonus for % comes to more than ₹1,00,00,000. Check the formula.', p_name; end if;
  return v;
exception when division_by_zero then
  raise exception 'The formula divides by zero for %. Use if(…) to avoid it.', p_name;
end $$;

-- Everyone who worked in the period.
create function private.bonus_people(r public.bonus_rounds)
returns setof public.employees language sql stable security definer set search_path = '' as $$
  select * from public.employees x where x.organisation_id = r.organisation_id and x.date_of_joining <= r.period_to
    and (x.date_of_leaving is null and x.is_active or x.date_of_leaving >= r.period_from);
$$;

-- Has pay, attendance or the staff changed since the amounts were worked out?
create function private.bonus_outdated(r public.bonus_rounds)
returns boolean language sql stable security definer set search_path = '' as $$
  select r.calculated_at is not null and (
    exists (select 1 from public.bonus_entries b where b.round_id = r.id and b.employee_id not in (select p.id from private.bonus_people(r) p))
    or exists (
      select 1 from private.bonus_people(r) p left join public.bonus_entries b on b.round_id = r.id and b.employee_id = p.id
      where b.employee_id is null or exists (
        select 1 from jsonb_array_elements(r.inputs) i where i ->> 'kind' = 'auto'
          and (b.inputs ->> (i ->> 'code'))::numeric is distinct from
            private.bonus_auto_input(i, (select e from public.employees e where e.id = p.id), r.period_from, r.period_to))));
$$;

create function public.bonus_round_outdated(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  return private.bonus_outdated(private.bonus_round_for(p_id, false));
end $$;

-- One row for each of them. What was typed, left out or overridden is kept.
create function public.calculate_bonus_round(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r    public.bonus_rounds := private.bonus_round_for(p_id, true);
  e    public.employees;
  i    jsonb;
  v_old jsonb;
  v_in jsonb;
begin
  delete from public.bonus_entries b where b.round_id = p_id and b.employee_id not in (select p.id from private.bonus_people(r) p);
  for e in select * from private.bonus_people(r) loop
    select b.inputs into v_old from public.bonus_entries b where b.round_id = p_id and b.employee_id = e.id;
    v_in := '{}';
    for i in select * from jsonb_array_elements(r.inputs) loop
      v_in := v_in || jsonb_build_object(i ->> 'code', case
        when i ->> 'kind' = 'auto' then to_jsonb(private.bonus_auto_input(i, e, r.period_from, r.period_to))
        when v_old ? (i ->> 'code') then v_old -> (i ->> 'code') else i -> 'default' end);
    end loop;
    insert into public.bonus_entries as b (round_id, employee_id, organisation_id, inputs, amount)
    values (p_id, e.id, r.organisation_id, v_in, private.bonus_amount(r, v_in, e.full_name))
    on conflict (round_id, employee_id) do update set inputs = excluded.inputs, amount = excluded.amount;
  end loop;
  update public.bonus_rounds set calculated_at = now() where id = p_id;
end $$;

-- p_inputs: only typed inputs are taken; null empties one.
create function public.save_bonus_entry(p_round_id uuid, p_employee_id uuid, p_inputs jsonb, p_included boolean, p_override numeric, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r    public.bonus_rounds := private.bonus_round_for(p_round_id, true);
  i    jsonb;
  v_in jsonb;
begin
  select b.inputs into v_in from public.bonus_entries b where b.round_id = p_round_id and b.employee_id = p_employee_id;
  if not found or r.calculated_at is null then raise exception 'Work out the amounts first'; end if;
  if p_override < 0 then raise exception 'A bonus can''t be negative'; end if;
  if p_override is not null and coalesce(trim(p_note), '') = '' then raise exception 'Say why the amount is different'; end if;
  for i in select * from jsonb_array_elements(r.inputs) loop
    if i ->> 'kind' = 'typed' and p_inputs ? (i ->> 'code') then
      if jsonb_typeof(p_inputs -> (i ->> 'code')) not in ('null', 'number') then raise exception '% must be a number', i ->> 'label'; end if;
      v_in := v_in || jsonb_build_object(i ->> 'code', p_inputs -> (i ->> 'code'));
    end if;
  end loop;
  update public.bonus_entries set inputs = v_in, included = coalesce(p_included, true), override_amount = p_override,
    override_note = case when p_override is not null then trim(p_note) end,
    amount = private.bonus_amount(r, v_in, (select e.full_name from public.employees e where e.id = p_employee_id))
  where round_id = p_round_id and employee_id = p_employee_id;
end $$;

-- Locks the payrolls of a month, in the order every caller uses.
create function private.lock_month_runs(p_organisation_id uuid, p_month date)
returns void language sql security definer set search_path = '' as $$
  select 1 from public.payroll_runs r where r.organisation_id = p_organisation_id and r.period_month = p_month order by r.id for update;
$$;

create function public.approve_bonus_round(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r       public.bonus_rounds := private.bonus_round_for(p_id, true);
  v_names text;
begin
  if r.calculated_at is null then raise exception 'Work out the amounts first'; end if;
  perform private.check_payroll_month(r.pay_month);
  if private.bonus_outdated(r) then raise exception 'Pay, attendance or staff changed since the amounts were worked out. Work them out again.'; end if;
  select string_agg(e.full_name, ', ' order by e.full_name) into v_names from public.bonus_entries b join public.employees e on e.id = b.employee_id
  where b.round_id = p_id and b.included and coalesce(b.override_amount, b.amount) is null;
  if v_names is not null then raise exception 'Fill in the missing inputs for %', v_names; end if;
  if not exists (select 1 from public.bonus_entries b where b.round_id = p_id and b.included and coalesce(b.override_amount, b.amount) > 0) then
    raise exception 'There is no bonus to pay in this round';
  end if;
  perform private.lock_month_runs(r.organisation_id, r.pay_month);
  if exists (select 1 from public.bonus_entries b join public.payslips p on p.employee_id = b.employee_id and p.period_month = r.pay_month
             join public.payroll_runs x on x.id = p.run_id and x.status in ('approved', 'locked')
             where b.round_id = p_id and b.included and coalesce(b.override_amount, b.amount) > 0) then
    raise exception 'The payroll for % is already approved. Reopen it, or pay this bonus in a later month.', to_char(r.pay_month, 'FMMonth YYYY');
  end if;
  update public.bonus_rounds set status = 'approved', approved_by = (select auth.uid()), approved_at = now() where id = p_id;
  update public.payroll_runs x set status = 'draft' where x.organisation_id = r.organisation_id and x.period_month = r.pay_month and x.status = 'calculated';
end $$;

create function public.reopen_bonus_round(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.bonus_rounds := private.bonus_round_for(p_id, false);
begin
  if r.status <> 'approved' then raise exception 'This round isn''t approved'; end if;
  perform private.lock_month_runs(r.organisation_id, r.pay_month);
  if exists (select 1 from public.bonus_entries b left join public.payslips p on p.id = b.payslip_id left join public.payroll_runs x on x.id = p.run_id
             where b.round_id = p_id and (b.paid_on is not null or x.status in ('approved', 'locked'))) then
    raise exception 'Some of these bonuses are already paid';
  end if;
  perform private.check_payroll_month(r.pay_month);
  update public.bonus_entries set payslip_id = null where round_id = p_id;
  update public.bonus_rounds set status = 'draft', approved_by = null, approved_at = null where id = p_id;
  update public.payroll_runs x set status = 'draft' where x.organisation_id = r.organisation_id and x.period_month = r.pay_month and x.status = 'calculated';
end $$;

create function public.delete_bonus_round(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.bonus_round_for(p_id, true);
  delete from public.bonus_rounds where id = p_id;
end $$;

-- Records a bonus paid outside payroll, or takes that back (no date).
create function public.set_bonus_paid(p_round_id uuid, p_employee_id uuid, p_paid_on date)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r public.bonus_rounds := private.bonus_round_for(p_round_id, false);
  b public.bonus_entries;
begin
  if r.status <> 'approved' then raise exception 'Approve the round first'; end if;
  if p_paid_on > private.today_in_india() then raise exception 'The date can''t be in the future'; end if;
  perform private.lock_month_runs(r.organisation_id, r.pay_month);
  select * into b from public.bonus_entries where round_id = p_round_id and employee_id = p_employee_id for update;
  if not found or not b.included or coalesce(b.override_amount, b.amount, 0) = 0 then raise exception 'There is no bonus to pay'; end if;
  if exists (select 1 from public.payslips p join public.payroll_runs x on x.id = p.run_id where p.id = b.payslip_id and x.status in ('approved', 'locked')) then
    raise exception 'This bonus is in the approved payroll for %', to_char(r.pay_month, 'FMMonth YYYY');
  end if;
  update public.bonus_entries set paid_on = p_paid_on, payslip_id = null where round_id = p_round_id and employee_id = p_employee_id;
  update public.payroll_runs x set status = 'draft' where x.period_month = r.pay_month and x.status = 'calculated'
    and exists (select 1 from public.payslips p where p.run_id = x.id and p.employee_id = p_employee_id);
end $$;

-- ---------------------------------------------------------------------------
-- Into payroll
-- ---------------------------------------------------------------------------
-- Puts the approved bonuses of the month on this payslip and returns their total.
create function private.take_bonus(p_payslip_id uuid)
returns numeric language plpgsql security definer set search_path = '' as $$
declare v numeric;
begin
  with t as (
    update public.bonus_entries b set payslip_id = p_payslip_id
    from public.bonus_rounds r, public.payslips p
    where p.id = p_payslip_id and b.employee_id = p.employee_id and r.id = b.round_id and r.status = 'approved' and r.pay_month = p.period_month
      and b.included and b.paid_on is null and coalesce(b.override_amount, b.amount) > 0
    returning coalesce(b.override_amount, b.amount) as amount)
  select coalesce(sum(t.amount), 0) into v from t;
  return v;
end $$;

-- As before, with the approved bonuses in the rule that takes the input BONUS.
CREATE OR REPLACE FUNCTION private.calculate_payslip(p_payslip_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_bonus    boolean := false;   -- taken once, by the first bonus rule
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
  update public.bonus_entries set payslip_id = null where payslip_id = p_payslip_id;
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
          if r.input_code = 'BONUS' and r.category_code = 'ALW' and not v_bonus then
            v_bonus := true;
            v_amount := v_amount + private.take_bonus(p_payslip_id);
          end if;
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
end $function$
;

-- As before, with bonuses that have no rule to land on.
CREATE OR REPLACE FUNCTION public.payroll_run_warnings(p_run_id uuid)
 RETURNS TABLE(payslip_id uuid, kind text, amount numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  group by p.id
  union all
  -- EMIs set to come off the salary, but the salary structure has no chit rule
  select p.id, 'no_chit_rule', sum(c.amount_left)
  from public.payslips p cross join lateral private.chit_salary_dues(p.employee_id, p.period_month) c
  where p.run_id = p_run_id and v_run.status <> 'locked'
    and not exists (select 1 from public.salary_rules s where s.version_id = p.version_id and s.amount_type = 'chit')
  group by p.id
  union all
  -- bonuses to pay this month that the payslip doesn't have: no rule for them in the salary structure
  select p.id, 'no_bonus_rule', sum(coalesce(b.override_amount, b.amount))
  from public.payslips p
  join public.bonus_entries b on b.employee_id = p.employee_id and b.included and b.payslip_id is null and b.paid_on is null
  join public.bonus_rounds r on r.id = b.round_id and r.status = 'approved' and r.pay_month = p.period_month
  where p.run_id = p_run_id and v_run.status <> 'draft'
  group by p.id having sum(coalesce(b.override_amount, b.amount)) > 0;
end $function$
;

-- As before, with a bonus rule.
CREATE OR REPLACE FUNCTION private.sample_deduction_rules(p_version_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_org uuid;
begin
  select v.organisation_id into v_org from public.structure_versions v where v.id = p_version_id;
  update public.salary_rules set employee_switch = code,
    deduction_priority = case code when 'ADVANCE' then 20 when 'PARCEL' then 30 end
  where version_id = p_version_id and code in ('PT', 'ADVANCE', 'PARCEL');
  update public.salary_rules set wage_treatment = 'wages' where version_id = p_version_id and code = 'ARREARS';
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, input_code, wage_treatment)
  values (v_org, p_version_id, 80, 'BONUS', 'Bonus', 'ALW', 'input', 'BONUS', 'not_counted');
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, sign, employee_switch, deduction_priority)
  values (v_org, p_version_id, 115, 'CHIT', 'Chit', 'DED', 'chit', -1, 'CHIT', 10);
  if not exists (select 1 from public.salary_rules where version_id = p_version_id and code = 'PARCEL') then
    insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, input_code, sign, employee_switch, deduction_priority)
    values (v_org, p_version_id, 130, 'PARCEL', 'Parcel bill deductions', 'DED', 'input', 'PARCEL', -1, 'PARCEL', 30);
  end if;
end $function$
;

-- ---------------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------------
alter table public.bonus_rounds enable row level security;
alter table public.bonus_entries enable row level security;
revoke all on public.bonus_rounds, public.bonus_entries from anon, authenticated;
grant select on public.bonus_rounds, public.bonus_entries to authenticated;
create policy bonus_rounds_select on public.bonus_rounds for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));
create policy bonus_entries_select on public.bonus_entries for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));

revoke execute on function private.formula_part(jsonb, text[], integer), private.formula_text(jsonb, text[]), private.eval_formula(jsonb, jsonb),
  private.bonus_round_for(uuid, boolean), private.bonus_auto_input(jsonb, public.employees, date, date),
  private.bonus_people(public.bonus_rounds), private.bonus_outdated(public.bonus_rounds),
  private.bonus_amount(public.bonus_rounds, jsonb, text), private.lock_month_runs(uuid, date), private.take_bonus(uuid)
from public, anon, authenticated;
do $$ declare f text; begin
  foreach f in array array[
    'save_bonus_round(uuid, uuid, text, date, date, date, jsonb, jsonb)', 'calculate_bonus_round(uuid)',
    'save_bonus_entry(uuid, uuid, jsonb, boolean, numeric, text)', 'approve_bonus_round(uuid)', 'reopen_bonus_round(uuid)',
    'delete_bonus_round(uuid)', 'bonus_round_outdated(uuid)', 'set_bonus_paid(uuid, uuid, date)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
