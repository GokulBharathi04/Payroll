-- Closing a chit group needs the owner. The front desk and payroll ask (request_chit_close); the owner closes it
-- (close_chit_group, with or without a request) or declines with a reason. Closing can't be undone.

create table public.chit_close_requests (
  id                uuid primary key default gen_random_uuid(),
  organisation_id   uuid not null references public.organisations (id),
  group_id          uuid not null,
  status            text not null default 'waiting' check (status in ('waiting', 'approved', 'declined', 'cancelled')),
  requested_by      uuid not null,
  -- Kept as it was: people can't look up each other's logins
  requested_by_name text not null,
  requested_at      timestamptz not null default clock_timestamp(),
  decided_by        uuid,
  decided_at        timestamptz,
  note              text,
  foreign key (group_id, organisation_id) references public.chit_groups (id, organisation_id) on delete cascade
);
create unique index chit_close_requests_one_waiting on public.chit_close_requests (group_id) where status = 'waiting';
create index chit_close_requests_group_idx on public.chit_close_requests (group_id, organisation_id);
create index chit_close_requests_organisation_idx on public.chit_close_requests (organisation_id, status);

alter table public.chit_close_requests enable row level security;
revoke all on public.chit_close_requests from anon, authenticated;
grant select on public.chit_close_requests to authenticated;
create policy chit_close_requests_select on public.chit_close_requests for select to authenticated
  using (organisation_id in (select private.chit_organisation_ids()));

create function private.check_chit_finished(p_group_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (select 1 from public.chit_tickets t where t.group_id = p_group_id and t.status = 'active'
             and not exists (select 1 from public.chit_draws d where d.ticket_id = t.id and d.voided_at is null)) then
    raise exception 'Some tickets haven''t taken the chit yet';
  end if;
  if exists (select 1 from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id
             where t.group_id = p_group_id and private.chit_due_left(d.id) > 0) then
    raise exception 'Some EMIs are still unpaid';
  end if;
end $$;

-- The name shown for the signed-in person: the employee, or the login without the internal domain.
create function private.my_name(p_organisation_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce((select e.full_name from public.employees e where e.organisation_id = p_organisation_id and e.user_id = auth.uid() limit 1),
                  (select regexp_replace(u.email, '@payroll\.local$', '') from auth.users u where u.id = auth.uid()), 'Someone') $$;

create function public.request_chit_close(p_group_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare g public.chit_groups; v_id uuid;
begin
  g := private.chit_group_for(p_group_id, 'running');
  if exists (select 1 from public.chit_close_requests r where r.group_id = g.id and r.status = 'waiting') then
    raise exception 'A request to close this chit group is already waiting for the owner';
  end if;
  perform private.check_chit_finished(g.id);
  insert into public.chit_close_requests (organisation_id, group_id, requested_by, requested_by_name)
  values (g.organisation_id, g.id, (select auth.uid()), private.my_name(g.organisation_id)) returning id into v_id;
  return v_id;
end $$;

-- p_request_id: the request the owner is looking at, so one cancelled meanwhile isn't approved.
drop function public.close_chit_group(uuid);
create function public.close_chit_group(p_group_id uuid, p_request_id uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare g public.chit_groups;
begin
  g := private.chit_group_for(p_group_id, 'running');
  if g.organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can close a chit group' using errcode = '42501';
  end if;
  if p_request_id is not null and not exists (
    select 1 from public.chit_close_requests r where r.id = p_request_id and r.group_id = g.id and r.status = 'waiting') then
    raise exception 'This request is no longer waiting';
  end if;
  perform private.check_chit_finished(g.id);
  update public.chit_close_requests set status = 'approved', decided_by = (select auth.uid()), decided_at = now()
  where group_id = g.id and status = 'waiting';
  if not found then
    insert into public.chit_close_requests (organisation_id, group_id, status, requested_by, requested_by_name, decided_by, decided_at)
    values (g.organisation_id, g.id, 'approved', (select auth.uid()), private.my_name(g.organisation_id), (select auth.uid()), now());
  end if;
  update public.chit_groups set status = 'closed' where id = g.id;
end $$;

-- A waiting request, with its group locked first, as closing does.
create function private.chit_close_request_for(p_request_id uuid)
returns public.chit_close_requests language plpgsql security definer set search_path = '' as $$
declare r public.chit_close_requests;
begin
  select * into r from public.chit_close_requests where id = p_request_id;
  if not found then raise exception 'Request not found'; end if;
  perform private.assert_desk_access(r.organisation_id);
  perform 1 from public.chit_groups where id = r.group_id for update;
  select * into r from public.chit_close_requests where id = p_request_id;
  if r.status <> 'waiting' then raise exception 'This request is no longer waiting'; end if;
  return r;
end $$;

create function public.decline_chit_close(p_request_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.chit_close_requests;
begin
  r := private.chit_close_request_for(p_request_id);
  if r.organisation_id not in (select private.owner_organisation_ids()) then
    raise exception 'Only the owner can decline this' using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give a reason'; end if;
  update public.chit_close_requests set status = 'declined', decided_by = (select auth.uid()), decided_at = now(), note = trim(p_reason) where id = r.id;
end $$;

create function public.cancel_chit_close(p_request_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.chit_close_requests;
begin
  r := private.chit_close_request_for(p_request_id);
  if r.requested_by is distinct from (select auth.uid()) then
    raise exception 'Only the person who asked can cancel this request';
  end if;
  update public.chit_close_requests set status = 'cancelled', decided_by = (select auth.uid()), decided_at = now() where id = r.id;
end $$;

revoke execute on function private.check_chit_finished(uuid), private.my_name(uuid), private.chit_close_request_for(uuid) from public, anon, authenticated;
revoke execute on function public.close_chit_group(uuid, uuid), public.request_chit_close(uuid), public.decline_chit_close(uuid, text), public.cancel_chit_close(uuid) from public, anon;
grant execute on function public.close_chit_group(uuid, uuid), public.request_chit_close(uuid), public.decline_chit_close(uuid, text), public.cancel_chit_close(uuid) to authenticated;
