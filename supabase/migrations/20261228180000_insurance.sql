-- Group insurance the owners pay for: the policy, who it covers, and what it costs each outlet. Never on a payslip.

create table public.insurance_policies (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations (id) on delete cascade,
  insurer         text not null check (length(trim(insurer)) > 0),
  policy_no       text,
  kind            text not null check (kind in ('group_health', 'group_accident', 'other')),
  sum_insured     numeric(14,2) check (sum_insured >= 0),
  premium         numeric(14,2) not null check (premium >= 0),
  period_from     date not null,
  period_to       date not null check (period_to >= period_from),
  notes           text,
  document_path   text,   -- in the employee-files bucket, <organisation_id>/insurance/<file>
  created_at      timestamptz not null default now(),
  unique (id, organisation_id)
);
create index insurance_policies_organisation_idx on public.insurance_policies (organisation_id, period_to);

create table public.insurance_covers (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null,
  policy_id        uuid not null,
  employee_id      uuid not null,
  covered_from     date not null,
  covered_to       date check (covered_to >= covered_from),   -- empty: until the policy ends
  sum_insured      numeric(14,2) check (sum_insured >= 0),     -- empty: the policy's
  member_no        text,
  nominee_name     text,
  nominee_relation text,
  premium_share    numeric(14,2) check (premium_share >= 0),  -- of the whole premium; empty: an equal part of the rest
  foreign key (policy_id, organisation_id) references public.insurance_policies (id, organisation_id) on delete cascade,
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  constraint insurance_covers_no_overlap exclude using gist
    (policy_id with =, employee_id with =, daterange(covered_from, covered_to, '[]') with &&)
);
create index insurance_covers_employee_idx on public.insurance_covers (employee_id);

create function public.save_insurance_policy(p_id uuid, p_organisation_id uuid, p_insurer text, p_policy_no text, p_kind text,
  p_sum_insured numeric, p_premium numeric, p_from date, p_to date, p_notes text, p_document_path text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform private.assert_payroll_access(p_organisation_id);
  if coalesce(trim(p_insurer), '') = '' then raise exception 'Give the insurer''s name'; end if;
  if p_kind is null or p_kind not in ('group_health', 'group_accident', 'other') then raise exception 'Choose the kind of insurance'; end if;
  if p_from is null or p_to is null then raise exception 'Give the first and last day'; end if;
  if p_to < p_from then raise exception 'The policy ends before it starts'; end if;
  if p_premium is null then raise exception 'Give the premium'; end if;
  if p_premium < 0 then raise exception 'The premium can''t be negative'; end if;
  if p_sum_insured < 0 then raise exception 'The sum insured can''t be negative'; end if;
  if p_document_path is not null and p_document_path !~ ('^' || p_organisation_id::text || '/insurance/[A-Za-z0-9._-]+$') then
    raise exception 'Upload the file again';
  end if;
  if p_id is null then
    insert into public.insurance_policies (organisation_id, insurer, policy_no, kind, sum_insured, premium, period_from, period_to, notes, document_path)
    values (p_organisation_id, trim(p_insurer), nullif(trim(p_policy_no), ''), p_kind, p_sum_insured, p_premium, p_from, p_to, nullif(trim(p_notes), ''), p_document_path)
    returning id into v_id;
    return v_id;
  end if;
  perform 1 from public.insurance_policies where id = p_id and organisation_id = p_organisation_id for update;
  if not found then raise exception 'Policy not found'; end if;
  if exists (select 1 from public.insurance_covers c where c.policy_id = p_id and (c.covered_from < p_from or coalesce(c.covered_to, c.covered_from) > p_to)) then
    raise exception 'Someone is covered outside these dates. Change their cover first.';
  end if;
  update public.insurance_policies set insurer = trim(p_insurer), policy_no = nullif(trim(p_policy_no), ''), kind = p_kind, sum_insured = p_sum_insured,
    premium = p_premium, period_from = p_from, period_to = p_to, notes = nullif(trim(p_notes), ''), document_path = p_document_path
  where id = p_id;
  return p_id;
end $$;

-- The policy, locked, when the caller runs payroll there.
create function private.insurance_policy_for(p_id uuid)
returns public.insurance_policies language plpgsql security definer set search_path = '' as $$
declare p public.insurance_policies;
begin
  select * into p from public.insurance_policies where id = p_id;
  perform private.assert_payroll_access(p.organisation_id);
  select * into p from public.insurance_policies where id = p_id for update;
  if not found then raise exception 'Policy not found'; end if;
  return p;
end $$;

create function private.check_cover_dates(p public.insurance_policies, p_from date, p_to date)
returns void language plpgsql immutable set search_path = '' as $$
begin
  if p_from is null then raise exception 'Give the first day of the cover'; end if;
  if p_to < p_from then raise exception 'The cover ends before it starts'; end if;
  if p_from < p.period_from or coalesce(p_to, p_from) > p.period_to then
    raise exception 'The cover must be within the policy, % to %', to_char(p.period_from, 'DD Mon YYYY'), to_char(p.period_to, 'DD Mon YYYY');
  end if;
end $$;

create function public.delete_insurance_policy(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.insurance_policy_for(p_id);
  delete from public.insurance_policies where id = p_id;
end $$;

-- Adds people from a day. Those already covered then, or later in this policy, are left as they are. Returns how many were added.
create function public.add_insurance_covers(p_policy_id uuid, p_employee_ids uuid[], p_from date)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  p   public.insurance_policies := private.insurance_policy_for(p_policy_id);
  v_n integer;
begin
  perform private.check_cover_dates(p, p_from, null);
  if exists (select 1 from unnest(p_employee_ids) i where not exists (
       select 1 from public.employees e where e.id = i and e.organisation_id = p.organisation_id)) then
    raise exception 'Choose people from this organisation';
  end if;
  insert into public.insurance_covers (organisation_id, policy_id, employee_id, covered_from)
  select distinct p.organisation_id, p.id, i, p_from from unnest(p_employee_ids) i
  where not exists (select 1 from public.insurance_covers c
                    where c.policy_id = p.id and c.employee_id = i and coalesce(c.covered_to, 'infinity') >= p_from);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create function public.save_insurance_cover(p_id uuid, p_from date, p_to date, p_sum_insured numeric, p_member_no text,
  p_nominee_name text, p_nominee_relation text, p_premium_share numeric)
returns void language plpgsql security definer set search_path = '' as $$
declare p public.insurance_policies := private.insurance_policy_for((select c.policy_id from public.insurance_covers c where c.id = p_id));
begin
  perform private.check_cover_dates(p, p_from, p_to);
  if p_sum_insured < 0 or p_premium_share < 0 then raise exception 'Amounts can''t be negative'; end if;
  if p_premium_share + (select coalesce(sum(c.premium_share), 0) from public.insurance_covers c where c.policy_id = p.id and c.id <> p_id) > p.premium then
    raise exception 'The shares add up to more than the premium';
  end if;
  update public.insurance_covers set covered_from = p_from, covered_to = p_to, sum_insured = p_sum_insured, member_no = nullif(trim(p_member_no), ''),
    nominee_name = nullif(trim(p_nominee_name), ''), nominee_relation = nullif(trim(p_nominee_relation), ''), premium_share = p_premium_share
  where id = p_id;
exception when exclusion_violation then
  raise exception 'This person is already covered on some of these days';
end $$;

create function public.delete_insurance_cover(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.insurance_policy_for((select c.policy_id from public.insurance_covers c where c.id = p_id));
  delete from public.insurance_covers where id = p_id;
end $$;

-- What the premiums cost each outlet in a month, by the home outlet of the people covered. A person's own share is spread
-- over their cover; the rest of the premium over the policy, equally per covered day.
create function public.insurance_cost_by_outlet(p_organisation_id uuid, p_month date)
returns table (outlet_id uuid, people integer, cost numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_from date := date_trunc('month', p_month::timestamp)::date;
  v_to   date := private.month_end(date_trunc('month', p_month::timestamp)::date);
begin
  perform private.assert_payroll_access(p_organisation_id);
  return query
  with c as (
    select c.policy_id, c.employee_id, c.premium_share, c.covered_from as f, least(coalesce(c.covered_to, p.period_to), p.period_to) as t,
           p.premium, p.period_from as pf, p.period_to as pt
    from public.insurance_covers c join public.insurance_policies p on p.id = c.policy_id
    where p.organisation_id = p_organisation_id and p.period_from <= v_to and p.period_to >= v_from),
  m as (
    select c.*, (select coalesce(sum(o.premium_share), 0) from c o where o.policy_id = c.policy_id) as shares,
           greatest(least(c.t, v_to) - greatest(c.f, v_from) + 1, 0) as days
    from c),
  costs as (
    select m.employee_id,
      case when m.premium_share is not null then m.premium_share * m.days / (m.t - m.f + 1)
           else greatest(m.premium - m.shares, 0) * (least(m.pt, v_to) - greatest(m.pf, v_from) + 1) / (m.pt - m.pf + 1)
                * m.days / sum(m.days) filter (where m.premium_share is null) over (partition by m.policy_id) end as cost
    from m where m.days > 0)
  select private.home_outlet_on(x.employee_id, v_to), count(distinct x.employee_id)::integer, round(sum(x.cost), 2)
  from costs x group by 1;
end $$;

-- ---------------------------------------------------------------------------
-- The owner hears once, 30 days before a policy ends, unless a later one of the same kind is already there.
-- ---------------------------------------------------------------------------
alter table private.reminders drop constraint reminders_kind_check;
alter table private.reminders add constraint reminders_kind_check
  check (kind in ('mark_in', 'mark_in_late', 'mark_out', 'staff_late', 'ot_decided', 'insurance_renewal'));

create function private.queue_insurance_reminders()
returns void language sql security definer set search_path = '' as $$
  insert into private.reminders (organisation_id, user_id, kind, ref_date, subject, title, body, path, created_at)
  select p.organisation_id, m.user_id, 'insurance_renewal', p.period_to, p.id::text, 'Insurance ends on ' || to_char(p.period_to, 'DD Mon YYYY'),
    p.insurer || coalesce(', ' || p.policy_no, '') || '. Renew it to keep your staff covered.', '/insurance', private.mark_time()
  from public.insurance_policies p
  join public.organisation_members m on m.organisation_id = p.organisation_id and m.role = 'owner'
  where (private.mark_time() at time zone 'Asia/Kolkata')::time between '10:00' and '18:00'
    and private.today_in_india() >= p.period_to - 30 and private.today_in_india() < p.period_to
    and not exists (select 1 from public.insurance_policies n where n.organisation_id = p.organisation_id and n.kind = p.kind and n.period_to > p.period_to)
    and exists (select 1 from private.reminder_targets t where t.user_id = m.user_id)
  on conflict do nothing;
$$;

-- ---------------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------------
alter table public.insurance_policies enable row level security;
alter table public.insurance_covers enable row level security;
revoke all on public.insurance_policies, public.insurance_covers from anon, authenticated;
grant select on public.insurance_policies, public.insurance_covers to authenticated;
create policy insurance_policies_select on public.insurance_policies for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));
create policy insurance_covers_select on public.insurance_covers for select to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()));

revoke execute on function private.insurance_policy_for(uuid), private.check_cover_dates(public.insurance_policies, date, date),
  private.queue_insurance_reminders() from public, anon, authenticated;
do $$ declare f text; begin
  foreach f in array array[
    'save_insurance_policy(uuid, uuid, text, text, text, numeric, numeric, date, date, text, text)', 'delete_insurance_policy(uuid)',
    'add_insurance_covers(uuid, uuid[], date)', 'save_insurance_cover(uuid, date, date, numeric, text, text, text, numeric)',
    'delete_insurance_cover(uuid)', 'insurance_cost_by_outlet(uuid, date)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- As before, with the insurance reminders.
create or replace function private.queue_reminders()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_now  timestamptz := private.mark_time();
  v_late interval := interval '15 minutes';
begin
  delete from private.reminders where created_at < v_now - interval '30 days';
  if not exists (select 1 from private.reminder_targets) then return; end if;
  perform private.queue_insurance_reminders();

  with s as materialized (
    select x.*, to_char(x.starts_at at time zone 'Asia/Kolkata', 'FMHH12:MI am') as start_text, to_char(x.ends_at at time zone 'Asia/Kolkata', 'FMHH12:MI am') as end_text,
      x.starts_at - make_interval(mins => o.remind_before_start_min) as before_at,
      x.starts_at + make_interval(mins => o.remind_after_start_min) as late_at,
      x.ends_at + make_interval(mins => o.remind_after_end_min) as out_at
    from private.expected_shifts(v_now) x join public.organisation_settings o on o.organisation_id = x.organisation_id),
  due as (
    select s.organisation_id, s.user_id, 'mark_in' as kind, s.work_date, '' as subject, 'Your shift starts at ' || s.start_text as title,
      'Mark in when you reach ' || s.outlet_name || '.' as body, '/' as path
    from s where not s.marked_in and v_now >= s.before_at and v_now < s.before_at + v_late
    union all
    select s.organisation_id, s.user_id, 'mark_in_late', s.work_date, '', 'You haven''t marked in yet',
      'Your shift started at ' || s.start_text || '. Open the app to mark in.', '/'
    from s where not s.marked_in and v_now >= s.late_at and v_now < s.late_at + v_late
    union all
    select s.organisation_id, s.user_id, 'mark_out', s.work_date, '', 'You haven''t marked out',
      'Your shift ended at ' || s.end_text || '. Open the app to mark out.', '/'
    from s where s.still_in and v_now >= s.out_at and v_now < s.out_at + v_late
    union all
    select s.organisation_id, mo.user_id, 'staff_late', s.work_date, s.outlet_id::text || ' ' || s.start_text,
      case count(*) when 1 then '1 person hasn''t' else count(*) || ' people haven''t' end || ' marked in',
      s.outlet_name || ', ' || s.start_text || ': ' || array_to_string((array_agg(s.full_name order by s.full_name))[1:5], ', ')
        || case when count(*) > 5 then ' and ' || count(*) - 5 || ' more' else '' end, '/attendance'
    from s
    join public.member_outlets mo on mo.outlet_id = s.outlet_id and mo.user_id is distinct from s.user_id
    join public.organisation_members m on m.organisation_id = mo.organisation_id and m.user_id = mo.user_id and m.role = 'supervisor'
    where not s.marked_in and v_now >= s.late_at and v_now < s.late_at + v_late
    group by s.organisation_id, mo.user_id, s.work_date, s.outlet_id, s.outlet_name, s.start_text
    union all
    select r.organisation_id, e.user_id, 'ot_decided', r.work_date, r.id::text || ' ' || r.decided_at,
      case r.status when 'approved' then 'Overtime approved' else 'Overtime not approved' end,
      coalesce(r.decided_minutes, r.minutes) || ' minutes on ' || to_char(r.work_date, 'DD Mon YYYY'), '/my/attendance'
    from public.ot_requests r join public.employees e on e.id = r.employee_id and e.is_active
    where r.status in ('approved', 'rejected') and r.decided_at > v_now - v_late)
  insert into private.reminders (organisation_id, user_id, kind, ref_date, subject, title, body, path, created_at)
  select d.*, v_now from due d
  where exists (select 1 from private.reminder_targets t where t.user_id = d.user_id)
  on conflict do nothing;
end $$;
