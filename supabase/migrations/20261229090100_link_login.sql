-- A manager, supervisor or front desk login made in Settings has no employee record behind it, so it shows no salary.
-- The owner can link it to the person's record; they then see their own salary, chit amount, attendance and leave.

create function public.link_login(p_organisation_id uuid, p_user_id uuid, p_employee_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_roles text[];
  e       public.employees;
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  -- One change at a time per organisation (see private.replace_member_roles).
  perform 1 from public.organisations o where o.id = p_organisation_id for update;
  if exists (select 1 from public.employees x where x.organisation_id = p_organisation_id and x.user_id = p_user_id) then
    raise exception 'This login is already linked to an employee';
  end if;
  select array_agg(m.role) into v_roles from public.organisation_members m where m.organisation_id = p_organisation_id and m.user_id = p_user_id;
  if v_roles is null then raise exception 'That person has no login in this organisation'; end if;
  if not v_roles <@ '{manager,supervisor,front_desk}'::text[] then
    raise exception 'Only manager, supervisor and front desk logins can be linked';
  end if;
  if private.login_in_use(p_user_id, p_organisation_id) then raise exception 'This login is also used by another organisation'; end if;
  select * into e from public.employees x where x.id = p_employee_id and x.organisation_id = p_organisation_id for update;
  if not found then raise exception 'That person isn''t in this organisation'; end if;
  if not e.is_active then raise exception 'This person has left'; end if;
  if e.user_id is not null then raise exception 'This person already has a login'; end if;
  update public.employees set user_id = p_user_id where id = e.id;
end $$;

-- Undoes a wrong link. A login made on the employee page carries their number, so it stays theirs.
create function public.unlink_login(p_organisation_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  perform 1 from public.organisations o where o.id = p_organisation_id for update;
  select * into e from public.employees x where x.organisation_id = p_organisation_id and x.user_id = p_user_id for update;
  if not found then raise exception 'This login isn''t linked to an employee'; end if;
  if exists (select 1 from auth.users u join public.organisations o on o.id = p_organisation_id
             where u.id = p_user_id and lower(u.email) = o.login_code || '-' || lower(e.employee_no) || '@payroll.local') then
    raise exception 'This login was made for this employee. Remove its access instead.';
  end if;
  if not exists (select 1 from public.organisation_members m where m.organisation_id = p_organisation_id and m.user_id = p_user_id) then
    raise exception 'Give this login a role first, or remove its access';
  end if;
  update public.employees set user_id = null where id = e.id;
end $$;

-- As before, with the organisation locked first.
create or replace function public.set_member_roles(p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_staff boolean;
begin
  if p_organisation_id is null or p_organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can manage logins' using errcode = '42501';
  end if;
  if exists (select 1 from public.organisation_members m
             where m.organisation_id = p_organisation_id and m.user_id = p_user_id and m.role = 'device') then
    raise exception 'An outlet phone can''t have another role. Remove it and add a login.';
  end if;
  -- Before looking at the link, which link_login and unlink_login change under the same lock.
  perform 1 from public.organisations o where o.id = p_organisation_id for update;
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

-- What an employee signs in with, for the owner and payroll; null when they have no login.
create function public.employee_login_name(p_employee_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select regexp_replace(u.email, '@payroll\.local$', '')
  from public.employees e join auth.users u on u.id = e.user_id
  where e.id = p_employee_id and e.organisation_id in (select private.payroll_organisation_ids());
$$;

revoke execute on function public.link_login(uuid, uuid, uuid), public.unlink_login(uuid, uuid), public.employee_login_name(uuid) from public, anon;
grant execute on function public.link_login(uuid, uuid, uuid), public.unlink_login(uuid, uuid), public.employee_login_name(uuid) to authenticated;
