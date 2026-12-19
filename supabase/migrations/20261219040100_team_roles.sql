-- Team roles, outlet scope and the organisation login code.
--
-- Roles (replaces the foundation's list): owner (everything and the team), payroll (runs payroll),
-- front_desk, supervisor (limited to the outlets in member_outlets) and device (a shared outlet
-- device login). The old reserved role manager becomes supervisor.

-- ---------------------------------------------------------------------------
-- Roles: one row per person, organisation and role
-- ---------------------------------------------------------------------------
alter table public.organisation_members drop constraint organisation_members_role_check;
update public.organisation_members set role = 'supervisor' where role = 'manager';
alter table public.organisation_members
  add constraint organisation_members_role_check
  check (role in ('owner', 'payroll', 'front_desk', 'supervisor', 'device'));

alter table public.organisation_members drop constraint organisation_members_pkey;
alter table public.organisation_members add primary key (organisation_id, user_id, role);
alter table public.organisation_members add column created_by uuid;

-- ---------------------------------------------------------------------------
-- Outlet scope, and the link from an employee to a login
-- ---------------------------------------------------------------------------
create table public.member_outlets (
  organisation_id uuid not null,
  user_id         uuid not null references auth.users(id) on delete cascade,
  outlet_id       uuid not null,
  primary key (organisation_id, user_id, outlet_id),
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id) on delete cascade
);
create index member_outlets_user_idx on public.member_outlets (user_id);

alter table public.employees
  add column user_id uuid unique references auth.users(id) on delete set null;

-- ---------------------------------------------------------------------------
-- Login code: what staff type at sign-in to find their organisation
-- ---------------------------------------------------------------------------
alter table public.organisations
  add column login_code text unique check (login_code ~ '^[a-z0-9]{3,20}$');

-- ---------------------------------------------------------------------------
-- Private functions
-- ---------------------------------------------------------------------------
create function private.check_team_roles(p_organisation_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text;
begin
  if coalesce(cardinality(p_roles), 0) = 0 then
    raise exception 'Choose at least one role';
  end if;
  foreach v_role in array p_roles loop
    if v_role is null or v_role not in ('owner', 'payroll', 'front_desk', 'supervisor') then
      raise exception 'Unknown role: %', coalesce(v_role, '');
    end if;
  end loop;
  if 'supervisor' = any (p_roles) and coalesce(cardinality(p_outlet_ids), 0) = 0 then
    raise exception 'A supervisor needs at least one outlet';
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

create function private.replace_member_roles(
  p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[], p_by uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  delete from public.member_outlets where organisation_id = p_organisation_id and user_id = p_user_id;
  delete from public.organisation_members where organisation_id = p_organisation_id and user_id = p_user_id;

  insert into public.organisation_members (organisation_id, user_id, role, created_by)
  select p_organisation_id, p_user_id, r, p_by from unnest(p_roles) as r group by r;

  insert into public.member_outlets (organisation_id, user_id, outlet_id)
  select p_organisation_id, p_user_id, o from unnest(coalesce(p_outlet_ids, '{}'::uuid[])) as o group by o;

  if not exists (
    select 1 from public.organisation_members m where m.organisation_id = p_organisation_id and m.role = 'owner'
  ) then
    raise exception 'An organisation needs at least one owner';
  end if;
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.my_organisation_ids(), private.payroll_organisation_ids(),
  private.owner_organisation_ids() to authenticated;

-- ---------------------------------------------------------------------------
-- Public functions (owner only)
-- ---------------------------------------------------------------------------
create function public.set_member_roles(
  p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.organisation_members m
    where m.organisation_id = p_organisation_id and m.user_id = p_user_id
  ) and not exists (
    select 1 from public.employees e
    where e.organisation_id = p_organisation_id and e.user_id = p_user_id
  ) then
    raise exception 'That person has no login in this organisation';
  end if;
  perform private.check_team_roles(p_organisation_id, p_roles, p_outlet_ids);
  perform private.replace_member_roles(p_organisation_id, p_user_id, p_roles, p_outlet_ids, (select auth.uid()));
end $$;

create function public.team_logins(p_organisation_id uuid)
returns table (user_id uuid, login text, roles text[], outlet_ids uuid[],
               employee_id uuid, employee_no text, employee_name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  return query
  with people as (
    select m.user_id from public.organisation_members m where m.organisation_id = p_organisation_id
    union
    select e.user_id from public.employees e where e.organisation_id = p_organisation_id and e.user_id is not null
  )
  select p.user_id,
         regexp_replace(u.email, '@payroll\.local$', ''),
         coalesce((select array_agg(m.role order by m.role) from public.organisation_members m
                   where m.organisation_id = p_organisation_id and m.user_id = p.user_id), '{}'::text[]),
         coalesce((select array_agg(o.outlet_id order by o.outlet_id) from public.member_outlets o
                   where o.organisation_id = p_organisation_id and o.user_id = p.user_id), '{}'::uuid[]),
         emp.id, emp.employee_no, emp.full_name
  from people p
  join auth.users u on u.id = p.user_id
  left join lateral (
    select e.id, e.employee_no, e.full_name from public.employees e
    where e.organisation_id = p_organisation_id and e.user_id = p.user_id and e.is_active
    limit 1
  ) emp on true
  order by 2;
end $$;

revoke execute on function public.set_member_roles(uuid, uuid, text[], uuid[]) from public, anon;
grant execute on function public.set_member_roles(uuid, uuid, text[], uuid[]) to authenticated;
revoke execute on function public.team_logins(uuid) from public, anon;
grant execute on function public.team_logins(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Row-level security and privileges
-- ---------------------------------------------------------------------------
alter table public.member_outlets enable row level security;

drop policy organisation_members_select on public.organisation_members;
create policy organisation_members_select on public.organisation_members for select to authenticated
  using (organisation_id in (select private.owner_organisation_ids()) or user_id = (select auth.uid()));
create policy member_outlets_select on public.member_outlets for select to authenticated
  using (organisation_id in (select private.owner_organisation_ids()) or user_id = (select auth.uid()));

revoke all on public.member_outlets from anon, authenticated;
grant select on public.member_outlets to authenticated;
grant update (login_code) on public.organisations to authenticated;
