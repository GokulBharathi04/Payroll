-- Logins, part 2: employees can sign in (and see only themselves), a "must change password" flag,
-- and service-role-only admin functions the Edge Function calls to manage logins.
-- employees.user_id already exists (added with the team roles).

-- ---------------------------------------------------------------------------
-- Which employee rows belong to the signed-in user, and which organisations they can see
-- ---------------------------------------------------------------------------
create function private.my_employee_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select e.id from public.employees e where e.user_id = (select auth.uid()) and e.is_active;
$$;

create or replace function private.my_organisation_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select m.organisation_id from public.organisation_members m where m.user_id = (select auth.uid())
  union
  select e.organisation_id from public.employees e where e.user_id = (select auth.uid()) and e.is_active;
$$;

create policy employees_select_self on public.employees for select to authenticated
  using (id in (select private.my_employee_ids()));

-- ---------------------------------------------------------------------------
-- Logins that must change their password at next sign-in
-- ---------------------------------------------------------------------------
create table private.pending_password_changes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  set_at  timestamptz not null default now()
);
alter table private.pending_password_changes enable row level security;
revoke all on private.pending_password_changes from public, anon, authenticated;

-- Is the actor an owner (or, unless owner_only, payroll) of the organisation? A null actor has no access.
create function private.actor_has_access(p_actor uuid, p_organisation_id uuid, p_owner_only boolean)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.organisation_members m
    where m.organisation_id = p_organisation_id and m.user_id = p_actor
      and (m.role = 'owner' or (not p_owner_only and m.role = 'payroll'))
  );
$$;

create function private.flag_password_change(p_user_id uuid)
returns void language sql security definer set search_path = '' as $$
  insert into private.pending_password_changes (user_id) values (p_user_id)
  on conflict (user_id) do update set set_at = now();
$$;

-- Does this account already have a membership or employee link, optionally only outside one organisation?
create function private.login_in_use(p_user_id uuid, p_except_organisation_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.organisation_members m
                 where m.user_id = p_user_id and m.organisation_id is distinct from p_except_organisation_id)
      or exists (select 1 from public.employees e
                 where e.user_id = p_user_id and e.organisation_id is distinct from p_except_organisation_id);
$$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.my_organisation_ids(), private.payroll_organisation_ids(),
  private.owner_organisation_ids(), private.my_employee_ids() to authenticated;

-- ---------------------------------------------------------------------------
-- For the signed-in user
-- ---------------------------------------------------------------------------
create function public.my_login_state()
returns table (must_change_password boolean, employee_login boolean)
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.pending_password_changes p where p.user_id = (select auth.uid())),
         exists (select 1 from private.my_employee_ids());
$$;

create function public.mark_password_changed()
returns void language sql security definer set search_path = '' as $$
  delete from private.pending_password_changes where user_id = (select auth.uid());
$$;

revoke execute on function public.my_login_state(), public.mark_password_changed() from public, anon;
grant execute on function public.my_login_state(), public.mark_password_changed() to authenticated;

-- ---------------------------------------------------------------------------
-- Admin functions: service role only. p_actor is the signed-in caller's id, passed by the Edge Function.
-- ---------------------------------------------------------------------------
create function public.admin_assert_owner(p_actor uuid, p_organisation_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.actor_has_access(p_actor, p_organisation_id, true) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
end $$;

create function public.admin_office_username(p_actor uuid, p_organisation_id uuid, p_name text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  v_code text;
  v_name text := lower(trim(coalesce(p_name, '')));
begin
  perform public.admin_assert_owner(p_actor, p_organisation_id);
  select o.login_code into v_code from public.organisations o where o.id = p_organisation_id;
  if v_code is null then
    raise exception 'Set the organisation''s login code first';
  end if;
  if v_name !~ '^[a-z0-9]{2,20}$' then
    raise exception 'Use 2 to 20 letters or digits for the username';
  end if;
  if v_name ~ '^e[0-9]+$' then
    raise exception 'That looks like an employee username. Pick another name.';
  end if;
  return v_code || '-' || v_name;
end $$;

create function public.admin_add_office_login(
  p_actor uuid, p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.admin_assert_owner(p_actor, p_organisation_id);
  if private.login_in_use(p_user_id, null) then
    raise exception 'That login is already in use';
  end if;
  perform private.check_team_roles(p_organisation_id, p_roles, p_outlet_ids);
  perform private.replace_member_roles(p_organisation_id, p_user_id, p_roles, p_outlet_ids, p_actor);
  perform private.flag_password_change(p_user_id);
end $$;

create function public.admin_employee_login(p_actor uuid, p_employee_id uuid)
returns table (organisation_id uuid, username text, user_id uuid)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_emp  public.employees;
  v_code text;
begin
  select * into v_emp from public.employees e where e.id = p_employee_id;
  if not found or not private.actor_has_access(p_actor, v_emp.organisation_id, false) then
    raise exception 'You don''t have access to this person''s login' using errcode = '42501';
  end if;
  if not v_emp.is_active then
    raise exception 'This person has left';
  end if;
  select o.login_code into v_code from public.organisations o where o.id = v_emp.organisation_id;
  if v_code is null then
    raise exception 'Set the organisation''s login code first';
  end if;
  return query select v_emp.organisation_id, v_code || '-' || lower(v_emp.employee_no), v_emp.user_id;
end $$;

create function public.admin_link_employee_login(p_actor uuid, p_employee_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_emp public.employees;
begin
  select * into v_emp from public.employees e where e.id = p_employee_id for update;
  if not found or not private.actor_has_access(p_actor, v_emp.organisation_id, false) then
    raise exception 'You don''t have access to this person''s login' using errcode = '42501';
  end if;
  if not v_emp.is_active then
    raise exception 'This person has left';
  end if;
  if v_emp.user_id is not null then
    raise exception 'This person already has a login';
  end if;
  if private.login_in_use(p_user_id, null) then
    raise exception 'That login is already in use';
  end if;
  update public.employees set user_id = p_user_id where id = p_employee_id;
  perform private.flag_password_change(p_user_id);
end $$;

create function public.admin_prepare_reset(p_actor uuid, p_organisation_id uuid, p_user_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_kind text;
  v_member boolean;
  v_employee boolean;
begin
  if not private.actor_has_access(p_actor, p_organisation_id, false) then
    raise exception 'You don''t have access to this person''s login' using errcode = '42501';
  end if;
  v_member := exists (select 1 from public.organisation_members m
                      where m.organisation_id = p_organisation_id and m.user_id = p_user_id);
  v_employee := exists (select 1 from public.employees e
                        where e.organisation_id = p_organisation_id and e.user_id = p_user_id);
  if not v_member and not v_employee then
    raise exception 'That person has no login in this organisation';
  end if;
  -- A password belongs to the account, not the organisation: never reset one used elsewhere.
  if private.login_in_use(p_user_id, p_organisation_id) then
    raise exception 'This login is also used by another organisation, so it can''t be reset from here.';
  end if;
  if v_member and not private.actor_has_access(p_actor, p_organisation_id, true) then
    raise exception 'Only the owner can reset this login' using errcode = '42501';
  end if;
  v_kind := case when v_employee then 'employee' else 'office' end;
  perform private.flag_password_change(p_user_id);
  return v_kind;
end $$;

create function public.admin_remove_access(p_actor uuid, p_organisation_id uuid, p_user_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not private.actor_has_access(p_actor, p_organisation_id, false) then
    raise exception 'You don''t have access to this person''s login' using errcode = '42501';
  end if;
  if p_actor = p_user_id then
    raise exception 'You can''t remove your own access';
  end if;
  if exists (select 1 from public.organisation_members m
             where m.organisation_id = p_organisation_id and m.user_id = p_user_id) then
    if not private.actor_has_access(p_actor, p_organisation_id, true) then
      raise exception 'Only the owner can manage logins' using errcode = '42501';
    end if;
  elsif not exists (select 1 from public.employees e
                    where e.organisation_id = p_organisation_id and e.user_id = p_user_id) then
    raise exception 'That person has no login in this organisation';
  end if;

  delete from public.member_outlets where organisation_id = p_organisation_id and user_id = p_user_id;
  delete from public.organisation_members where organisation_id = p_organisation_id and user_id = p_user_id;
  update public.employees set user_id = null where organisation_id = p_organisation_id and user_id = p_user_id;

  if not exists (select 1 from public.organisation_members m
                 where m.organisation_id = p_organisation_id and m.role = 'owner') then
    raise exception 'An organisation needs at least one owner';
  end if;

  return not exists (select 1 from public.organisation_members m where m.user_id = p_user_id)
     and not exists (select 1 from public.employees e where e.user_id = p_user_id);
end $$;

revoke execute on function
  public.admin_assert_owner(uuid, uuid),
  public.admin_office_username(uuid, uuid, text),
  public.admin_add_office_login(uuid, uuid, uuid, text[], uuid[]),
  public.admin_employee_login(uuid, uuid),
  public.admin_link_employee_login(uuid, uuid, uuid),
  public.admin_prepare_reset(uuid, uuid, uuid),
  public.admin_remove_access(uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function
  public.admin_assert_owner(uuid, uuid),
  public.admin_office_username(uuid, uuid, text),
  public.admin_add_office_login(uuid, uuid, uuid, text[], uuid[]),
  public.admin_employee_login(uuid, uuid),
  public.admin_link_employee_login(uuid, uuid, uuid),
  public.admin_prepare_reset(uuid, uuid, uuid),
  public.admin_remove_access(uuid, uuid, uuid)
  to service_role;
