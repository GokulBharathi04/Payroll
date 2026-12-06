-- Payroll foundation: organisations, members, outlets and the access helpers.
--
-- Roles: owner (everything), payroll (runs payroll), manager (reserved for
-- outlet managers; sees the organisation and outlets, no salaries yet).

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table public.organisations (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(trim(name)) > 0),
  state_code  text not null check (state_code ~ '^[A-Z]{2}$'),
  created_at  timestamptz not null default now()
);

create table public.organisation_members (
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  user_id         uuid not null references auth.users(id) on delete cascade,
  role            text not null check (role in ('owner', 'payroll', 'manager')),
  created_at      timestamptz not null default now(),
  primary key (organisation_id, user_id)
);
create index organisation_members_user_idx on public.organisation_members (user_id);

create table public.outlets (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  name            text not null check (length(trim(name)) > 0),
  state_code      text not null check (state_code ~ '^[A-Z]{2}$'),
  is_active       boolean not null default true,
  created_at      timestamptz not null default now(),
  unique (organisation_id, name),
  unique (id, organisation_id)
);

-- Running numbers per organisation (employee numbers, payroll run numbers).
create table private.counters (
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  kind            text not null,
  last_value      integer not null default 0,
  primary key (organisation_id, kind)
);

create function private.next_no(p_organisation_id uuid, p_kind text)
returns integer language sql security definer set search_path = '' as $$
  insert into private.counters as c (organisation_id, kind, last_value)
  values (p_organisation_id, p_kind, 1)
  on conflict (organisation_id, kind) do update set last_value = c.last_value + 1
  returning c.last_value;
$$;

-- ---------------------------------------------------------------------------
-- Access helpers (security definer, so RLS on members doesn't recurse)
-- ---------------------------------------------------------------------------
create function private.my_organisation_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select m.organisation_id from public.organisation_members m where m.user_id = (select auth.uid());
$$;

create function private.payroll_organisation_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select m.organisation_id from public.organisation_members m
  where m.user_id = (select auth.uid()) and m.role in ('owner', 'payroll');
$$;

create function private.owner_organisation_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select m.organisation_id from public.organisation_members m
  where m.user_id = (select auth.uid()) and m.role = 'owner';
$$;

create function private.assert_payroll_access(p_organisation_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if p_organisation_id is null or not exists (
    select 1 from public.organisation_members m
    where m.organisation_id = p_organisation_id
      and m.user_id = (select auth.uid())
      and m.role in ('owner', 'payroll')
  ) then
    raise exception 'You don''t have access to payroll for this organisation' using errcode = '42501';
  end if;
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.my_organisation_ids(), private.payroll_organisation_ids(),
  private.owner_organisation_ids() to authenticated;

-- ---------------------------------------------------------------------------
-- Creating an organisation makes the caller its owner
-- ---------------------------------------------------------------------------
create function public.create_organisation(p_name text, p_state_code text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id  uuid;
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'Sign in first' using errcode = '42501';
  end if;
  if coalesce(trim(p_name), '') = '' then
    raise exception 'Give the organisation a name';
  end if;
  insert into public.organisations (name, state_code)
  values (trim(p_name), upper(trim(p_state_code)))
  returning id into v_id;
  insert into public.organisation_members (organisation_id, user_id, role) values (v_id, v_uid, 'owner');
  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- Row-level security and privileges
-- ---------------------------------------------------------------------------
alter table public.organisations        enable row level security;
alter table public.organisation_members enable row level security;
alter table public.outlets              enable row level security;

create policy organisations_select on public.organisations for select to authenticated
  using (id in (select private.my_organisation_ids()));
create policy organisations_update on public.organisations for update to authenticated
  using (id in (select private.owner_organisation_ids()))
  with check (id in (select private.owner_organisation_ids()));

create policy organisation_members_select on public.organisation_members for select to authenticated
  using (organisation_id in (select private.my_organisation_ids()));

create policy outlets_select on public.outlets for select to authenticated
  using (organisation_id in (select private.my_organisation_ids()));
create policy outlets_insert on public.outlets for insert to authenticated
  with check (organisation_id in (select private.payroll_organisation_ids()));
create policy outlets_update on public.outlets for update to authenticated
  using (organisation_id in (select private.payroll_organisation_ids()))
  with check (organisation_id in (select private.payroll_organisation_ids()));

revoke all on public.organisations, public.organisation_members, public.outlets from anon, authenticated;
grant select on public.organisations to authenticated;
grant update (name, state_code) on public.organisations to authenticated;
grant select on public.organisation_members to authenticated;
grant select on public.outlets to authenticated;
grant insert (organisation_id, name, state_code) on public.outlets to authenticated;
grant update (name, state_code, is_active) on public.outlets to authenticated;

revoke execute on function public.create_organisation(text, text) from public, anon;
grant execute on function public.create_organisation(text, text) to authenticated;
