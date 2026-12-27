-- Outlet phones: a shared phone at an outlet where staff mark attendance with their employee number and an attendance PIN.
-- Its login (role device, one outlet) reads no employee data: the device_ functions answer for one person, after their PIN.
-- Also deletes attendance photos after a time each organisation chooses.

create extension if not exists pg_net with schema extensions;

alter table public.organisation_settings
  add column photo_retention_days integer not null default 90 check (photo_retention_days between 60 and 365);
grant update (photo_retention_days) on public.organisation_settings to authenticated;

alter table public.attendance_marks
  drop constraint attendance_marks_source_check, drop constraint attendance_marks_review_reason_check,
  add constraint attendance_marks_source_check check (source in ('web', 'supervisor', 'device')),
  add constraint attendance_marks_review_reason_check
    check (review_reason in ('no_location', 'outlet_not_set', 'weak_gps', 'outside_area', 'other_outlet'));

-- ---------------------------------------------------------------------------
-- Attendance PINs: only for outlet phones, never for signing in
-- ---------------------------------------------------------------------------
create table private.attendance_pins (
  employee_id     uuid primary key,
  organisation_id uuid not null,
  pin_hash        text not null,
  failed_attempts integer not null default 0,
  locked_until    timestamptz,
  set_by          uuid,
  set_at          timestamptz not null default now(),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade
);
alter table private.attendance_pins enable row level security;
revoke all on private.attendance_pins from public, anon, authenticated;

create function private.easy_pin(p_pin text)
returns boolean language sql immutable set search_path = '' as $$
  select p_pin ~ '^(.)\1{3}$' or p_pin in ('1234', '4321');
$$;

create function private.save_attendance_pin(p_employee_id uuid, p_organisation_id uuid, p_pin text)
returns void language sql security definer set search_path = '' as $$
  insert into private.attendance_pins (employee_id, organisation_id, pin_hash, set_by)
  values (p_employee_id, p_organisation_id, extensions.crypt(p_pin, extensions.gen_salt('bf', 8)), (select auth.uid()))
  on conflict (employee_id) do update set pin_hash = excluded.pin_hash, set_by = excluded.set_by, set_at = now(),
    failed_attempts = 0, locked_until = null;
$$;

-- A new PIN for someone at one of the caller's outlets, shown once. It also unlocks.
create function public.set_attendance_pin(p_employee_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  e     public.employees;
  b     bytea;
  v_n   integer;
  v_pin text;
begin
  e := private.employee_for_attendance(p_employee_id,
    (select greatest(private.today_in_india(), x.date_of_joining) from public.employees x where x.id = p_employee_id), '{supervisor}');
  if not e.is_active then raise exception '% has left', e.full_name; end if;
  loop
    b := extensions.gen_random_bytes(2);
    v_n := get_byte(b, 0) * 256 + get_byte(b, 1);
    continue when v_n >= 60000;                            -- every PIN equally likely
    v_pin := lpad((v_n % 10000)::text, 4, '0');
    exit when not private.easy_pin(v_pin);
  end loop;
  perform private.save_attendance_pin(e.id, e.organisation_id, v_pin);
  return v_pin;
end $$;

create function public.set_my_attendance_pin(p_pin text)
returns void language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  select * into e from public.employees x where x.id in (select private.my_employee_ids());
  if not found then raise exception 'Only employees have an attendance PIN' using errcode = '42501'; end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then raise exception 'The PIN is 4 digits'; end if;
  if private.easy_pin(p_pin) then raise exception 'That PIN is too easy to guess'; end if;
  perform private.save_attendance_pin(e.id, e.organisation_id, p_pin);
end $$;

-- Who has a PIN: people at the caller's outlets, and the caller.
create function public.attendance_pin_status(p_organisation_id uuid)
returns table (employee_id uuid, set_at timestamptz, locked_until timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.employee_id, p.set_at, case when p.locked_until > private.mark_time() then p.locked_until end
  from private.attendance_pins p
  where p.organisation_id = p_organisation_id
    and (p.employee_id in (select private.attendance_employee_ids()) or p.employee_id in (select private.my_employee_ids()));
$$;

-- ---------------------------------------------------------------------------
-- Marking: one set of rules for a person's own phone and the outlet phone
-- ---------------------------------------------------------------------------
create function private.record_mark(e public.employees, p_kind text, p_latitude numeric, p_longitude numeric, p_accuracy_m numeric,
  p_photo_path text, p_device_outlet_id uuid)      -- null: their own phone
returns table (outlet_id uuid, marked_at timestamptz, review_status text, review_reason text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  st         public.organisation_settings;
  o          record;
  v_at       timestamptz := private.mark_time();
  v_today    date := (private.mark_time() at time zone 'Asia/Kolkata')::date;
  v_date     date;
  v_reason   text;
  v_distance numeric;
begin
  if e.date_of_leaving < v_today - 1 then raise exception 'Only employees can mark attendance' using errcode = '42501'; end if;
  if v_today < e.date_of_joining then raise exception 'You can mark attendance from %', to_char(e.date_of_joining, 'DD Mon YYYY'); end if;
  if p_kind is null or p_kind not in ('in', 'out') then raise exception 'Choose in or out'; end if;
  if e.attendance_consent_at is null then raise exception 'Read and accept the notice about location and photo first'; end if;
  select * into st from public.organisation_settings x where x.organisation_id = e.organisation_id;

  if p_photo_path is not null then
    -- A picture just taken for this person, and not used before.
    if p_photo_path not like e.organisation_id::text || '/' || e.id::text || '/%' or not exists (
         select 1 from storage.objects f where f.bucket_id = 'attendance-photos' and f.name = p_photo_path
         and f.created_at > now() - interval '15 minutes')
       or exists (select 1 from public.attendance_marks m where m.photo_path = p_photo_path) then
      raise exception 'Take a new photo and try again';
    end if;
  elsif st.photo_required then
    raise exception 'A photo is needed to mark attendance';
  end if;

  v_date := private.mark_work_date(e.id, p_kind, v_at);
  if e.date_of_leaving < v_date then raise exception 'Only employees can mark attendance' using errcode = '42501'; end if;
  perform private.hold_attendance(e.id, v_date, v_date);

  -- the outlets of the shift's day: an "out" after midnight belongs to last night
  select x.id, x.radius_m, private.distance_m(p_latitude, p_longitude, x.latitude, x.longitude) as distance into o
  from public.outlets x
  where case when p_device_outlet_id is null then x.id in (select private.work_outlets_on(e.id, v_date)) else x.id = p_device_outlet_id end
  order by 3 nulls last, (x.id = private.work_outlet_on(e.id, v_date)) desc limit 1;
  v_distance := o.distance;
  v_reason := case
    when p_device_outlet_id not in (select private.work_outlets_on(e.id, v_date)) then 'other_outlet'
    when p_latitude is null or p_longitude is null or p_accuracy_m is null then 'no_location'
    when v_distance is null then 'outlet_not_set'
    when p_accuracy_m > st.review_accuracy_m then 'weak_gps'
    when v_distance - least(p_accuracy_m, 100) > o.radius_m then 'outside_area' end;

  insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, latitude, longitude,
    accuracy_m, distance_m, photo_path, review_status, review_reason, recorded_by)
  values (e.organisation_id, e.id, o.id, v_date, p_kind, v_at, case when p_device_outlet_id is null then 'web' else 'device' end, p_latitude, p_longitude, case when p_accuracy_m is not null then least(p_accuracy_m, 9999999) end, v_distance,
    p_photo_path, case when v_reason is null then 'ok' else 'needs_review' end, v_reason, (select auth.uid()));
  perform private.compute_attendance(e.id, v_date, v_date);
  return query select o.id, v_at, case when v_reason is null then 'ok' else 'needs_review' end, v_reason;
end $$;

create or replace function public.mark_attendance(p_kind text, p_latitude numeric, p_longitude numeric, p_accuracy_m numeric, p_photo_path text)
returns table (outlet_id uuid, marked_at timestamptz, review_status text, review_reason text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare e public.employees;
begin
  select * into e from public.employees x where x.id in (select private.my_employee_ids()) for update;
  if not found then raise exception 'Only employees can mark attendance' using errcode = '42501'; end if;
  return query select * from private.record_mark(e, p_kind, p_latitude, p_longitude, p_accuracy_m, p_photo_path, null);
end $$;

-- ---------------------------------------------------------------------------
-- The outlet phone
-- ---------------------------------------------------------------------------
create function private.my_device()
returns table (organisation_id uuid, outlet_id uuid)
language sql stable security definer set search_path = '' as $$
  select mo.organisation_id, mo.outlet_id from public.organisation_members m
  join public.member_outlets mo on mo.organisation_id = m.organisation_id and mo.user_id = m.user_id
  where m.user_id = (select auth.uid()) and m.role = 'device' limit 1;
$$;

-- The person with this number. On a keypad the digits alone do, so 7 finds E0007, unless two people share them.
create function private.find_employee_no(p_organisation_id uuid, p_employee_no text)
returns uuid language sql stable security definer set search_path = '' as $$
  with typed as (select lower(trim(p_employee_no)) as no),
  exact as (select x.id from public.employees x, typed t where x.organisation_id = p_organisation_id and x.is_active and lower(x.employee_no) = t.no),
  digits as (select x.id from public.employees x, typed t where x.organisation_id = p_organisation_id and x.is_active
             and t.no ~ '^[0-9]*[1-9][0-9]*$' and ltrim(regexp_replace(x.employee_no, '[^0-9]', '', 'g'), '0') = ltrim(t.no, '0'))
  select coalesce((select id from exact), (select min(id::text)::uuid from digits having count(*) = 1));
$$;

-- The last PIN check of each outlet phone. A check and its answer are two calls, so two transactions: if one call did both,
-- a tampered phone could make it fail for a wrong PIN, which undoes the count of wrong tries, and guess without end.
create table private.device_checks (
  user_id         uuid primary key references auth.users (id) on delete cascade,
  organisation_id uuid not null references public.organisations (id) on delete cascade,
  employee_id     uuid,
  problem         text,
  checked_at      timestamptz not null,
  transaction_id  xid8 not null
);
alter table private.device_checks enable row level security;
revoke all on private.device_checks from public, anon, authenticated;

create function private.transaction_id()
returns xid8 language sql volatile set search_path = '' as $$ select pg_catalog.pg_current_xact_id() $$;

-- Checks a number and PIN and keeps the answer. It returns nothing and never fails for a wrong PIN.
create function public.device_check_pin(p_employee_no text, p_pin text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_org     uuid;
  v_id      uuid;
  v_right   boolean;
  v_problem text;
  k         private.attendance_pins;
begin
  select d.organisation_id into v_org from private.my_device() d;
  if v_org is null then raise exception 'This login isn''t an outlet phone' using errcode = '42501'; end if;
  v_id := private.find_employee_no(v_org, p_employee_no);
  select * into k from private.attendance_pins x where x.employee_id = v_id for update;
  if v_id is null then
    v_problem := 'The employee number or PIN is wrong';
  elsif k.employee_id is null then
    v_problem := 'No attendance PIN yet. Ask your supervisor for one.';
  else
    if k.locked_until is null or k.locked_until <= private.mark_time() then
      v_right := k.pin_hash = extensions.crypt(coalesce(p_pin, ''), k.pin_hash);
      update private.attendance_pins set
        failed_attempts = case when v_right or k.failed_attempts >= 4 then 0 else k.failed_attempts + 1 end,
        locked_until = case when not v_right and k.failed_attempts >= 4 then private.mark_time() + interval '15 minutes' end
      where employee_id = v_id returning * into k;
    end if;
    v_problem := case
      when k.locked_until is not null then format('Too many wrong tries. Try again at %s, or ask your supervisor for a new PIN.',
        to_char(k.locked_until at time zone 'Asia/Kolkata', 'FMHH12:MI am'))
      when not v_right then 'The employee number or PIN is wrong' end;
  end if;
  insert into private.device_checks as c (user_id, organisation_id, employee_id, problem, checked_at, transaction_id)
  values ((select auth.uid()), v_org, case when v_problem is null then v_id end, v_problem, private.mark_time(), private.transaction_id())
  on conflict (user_id) do update set organisation_id = excluded.organisation_id, employee_id = excluded.employee_id,
    problem = excluded.problem, checked_at = excluded.checked_at, transaction_id = excluded.transaction_id;
end $$;

-- Who the phone's last check found, for 5 minutes and until they mark, or what was wrong.
create function private.checked_person(out problem text, out person public.employees)
language plpgsql security definer set search_path = '' as $$
declare
  v_org uuid;
  c     private.device_checks;
begin
  select d.organisation_id into v_org from private.my_device() d;
  if v_org is null then raise exception 'This login isn''t an outlet phone' using errcode = '42501'; end if;
  select * into c from private.device_checks x where x.user_id = (select auth.uid()) and x.organisation_id = v_org;
  -- The same words whatever the check found
  if c.transaction_id = private.transaction_id() then raise exception 'Check the PIN first'; end if;
  if c.checked_at > private.mark_time() - interval '5 minutes' then
    if c.problem is not null then problem := c.problem; return; end if;
    select * into person from public.employees e where e.id = c.employee_id and e.organisation_id = v_org and e.is_active for update;
  end if;
  if person.id is null then problem := 'Type your number and PIN again'; end if;
end $$;

create function public.device_person()
returns table (problem text, employee_id uuid, full_name text, next_kind text, last_in_at timestamptz, agreed boolean, photo_required boolean)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  c    record;
  e    public.employees;
  last public.attendance_marks;
begin
  select * into c from private.checked_person();
  if c.problem is not null then
    problem := c.problem; return next; return;
  end if;
  e := c.person;
  select * into last from public.attendance_marks m
  where m.employee_id = e.id and m.review_status <> 'rejected' order by m.marked_at desc limit 1;
  employee_id := e.id; full_name := e.full_name; agreed := e.attendance_consent_at is not null;
  -- the same 14 hours as private.mark_work_date
  if last.kind = 'in' and last.marked_at > private.mark_time() - interval '14 hours' then
    next_kind := 'out'; last_in_at := last.marked_at;
  else next_kind := 'in'; end if;
  select s.photo_required into photo_required from public.organisation_settings s where s.organisation_id = e.organisation_id;
  return next;
end $$;

-- The person at the phone accepts the notice about location and photos. Returns what is wrong, or nothing.
-- p_employee_id is the person on the screen: it must still be the one whose PIN was checked.
create function public.device_agree(p_employee_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare c record;
begin
  select * into c from private.checked_person();
  if c.problem is not null then return c.problem; end if;
  if (c.person).id is distinct from p_employee_id then return 'Type your number and PIN again'; end if;
  update public.employees set attendance_consent_at = now() where id = p_employee_id and attendance_consent_at is null;
  return null;
end $$;

create function public.device_mark_attendance(p_employee_id uuid, p_kind text, p_latitude numeric, p_longitude numeric,
  p_accuracy_m numeric, p_photo_path text)
returns table (problem text, marked_at timestamptz, review_status text, review_reason text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  c record;
  e public.employees;
begin
  select * into c from private.checked_person();
  e := c.person;
  problem := case when c.problem is not null then c.problem when e.id is distinct from p_employee_id then 'Type your number and PIN again' end;
  if problem is not null then return next; return; end if;
  delete from private.device_checks where user_id = (select auth.uid());
  return query select null::text, r.marked_at, r.review_status, r.review_reason
  from private.record_mark(e, p_kind, p_latitude, p_longitude, p_accuracy_m, p_photo_path, (select d.outlet_id from private.my_device() d)) r;
end $$;

-- An outlet phone adds photos for people of its organisation who accepted the notice, and can't see any.
create function private.device_photo_ok(p_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.my_device() d join public.employees e on e.organisation_id = d.organisation_id
    where e.is_active and e.attendance_consent_at is not null
      and p_name ~ ('^' || e.organisation_id::text || '/' || e.id::text || '/[0-9]{4}-[0-9]{2}/[0-9a-f-]{36}[.]jpg$'));
$$;
create policy attendance_photos_device_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'attendance-photos' and private.device_photo_ok(name));

-- ---------------------------------------------------------------------------
-- Outlet phone logins: made by manage-users for the owner
-- ---------------------------------------------------------------------------
create function public.admin_device_username(p_actor uuid, p_organisation_id uuid, p_outlet_id uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  v_code text;
  v_n    integer;
begin
  perform public.admin_assert_owner(p_actor, p_organisation_id);
  if not exists (select 1 from public.outlets o where o.id = p_outlet_id and o.organisation_id = p_organisation_id) then
    raise exception 'Choose one of your outlets';
  end if;
  select o.login_code into v_code from public.organisations o where o.id = p_organisation_id;
  if v_code is null then raise exception 'Set the organisation''s login code first'; end if;
  select coalesce(max(substring(u.email from '-device-([0-9]{1,6})@')::integer), 0) + 1 into v_n
  from auth.users u where u.email ~ ('^' || v_code || '-device-[0-9]{1,6}@payroll[.]local$');
  return v_code || '-device-' || v_n;
end $$;

create function public.admin_add_device_login(p_actor uuid, p_organisation_id uuid, p_user_id uuid, p_outlet_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.admin_assert_owner(p_actor, p_organisation_id);
  if private.login_in_use(p_user_id, null) then raise exception 'That login is already in use'; end if;
  if not exists (select 1 from public.outlets o where o.id = p_outlet_id and o.organisation_id = p_organisation_id) then
    raise exception 'Choose one of your outlets';
  end if;
  perform private.replace_member_roles(p_organisation_id, p_user_id, '{device}', array[p_outlet_id], p_actor);
end $$;

-- Replaces the manager version: an outlet phone keeps its one role.
create or replace function public.set_member_roles(
  p_organisation_id uuid, p_user_id uuid, p_roles text[], p_outlet_ids uuid[])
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

-- Replaces the logins version: an outlet phone isn't asked to choose a new password.
create or replace function public.admin_prepare_reset(p_actor uuid, p_organisation_id uuid, p_user_id uuid)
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
  -- An outlet phone has nobody to choose a new password, so it keeps the one it is given.
  if exists (select 1 from public.organisation_members m
             where m.organisation_id = p_organisation_id and m.user_id = p_user_id and m.role = 'device') then
    return 'device';
  end if;
  v_kind := case when v_employee then 'employee' else 'office' end;
  perform private.flag_password_change(p_user_id);
  return v_kind;
end $$;

-- ---------------------------------------------------------------------------
-- Deleting old photos. SQL can't delete a stored file, so the clean-up-photos Edge Function does, asked by a nightly job.
-- The job sends a new token that works only for this, for 10 minutes; the function hands it back here to be checked.
-- ---------------------------------------------------------------------------
create table private.app_settings (key text primary key, value text not null);   -- functions_url: set by hand for each project
create table private.job_tokens (
  token      uuid primary key default gen_random_uuid(),
  job        text not null,
  created_at timestamptz not null default now()
);
alter table private.app_settings enable row level security;
alter table private.job_tokens enable row level security;
revoke all on private.app_settings, private.job_tokens from public, anon, authenticated;

create function private.request_photo_cleanup()
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  v_url   text := (select s.value from private.app_settings s where s.key = 'functions_url');
  v_token uuid;
begin
  if v_url is null then return null; end if;
  -- photos deleted on an earlier night whose marks weren't told
  update public.attendance_marks m set photo_path = null
  where m.photo_path is not null and m.marked_at < now() - interval '60 days'
    and not exists (select 1 from storage.objects f where f.bucket_id = 'attendance-photos' and f.name = m.photo_path);
  delete from private.job_tokens where created_at < now() - interval '10 minutes';
  insert into private.job_tokens (job) values ('photos') returning token into v_token;
  return net.http_post(url := v_url || '/clean-up-photos', body := jsonb_build_object('token', v_token), timeout_milliseconds := 60000);
end $$;
select cron.schedule('payroll-delete-old-photos', '50 20 * * *', 'select private.request_photo_cleanup()');   -- 02:20 India time

create function private.check_job_token(p_token uuid, p_job text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from private.job_tokens t where t.token = p_token and t.job = p_job and t.created_at > now() - interval '10 minutes') then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
end $$;

-- Photos older than their organisation keeps them, also ones taken but never used for a mark. p_skip: the ones that
-- couldn't be deleted, which come first again.
create function public.admin_old_photos(p_token uuid, p_limit integer, p_skip integer default 0)
returns setof text language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.check_job_token(p_token, 'photos');
  return query
  select f.name from storage.objects f
  left join public.organisation_settings s on s.organisation_id::text = split_part(f.name, '/', 1)
  where f.bucket_id = 'attendance-photos' and f.created_at < now() - make_interval(days => coalesce(s.photo_retention_days, 90))
  order by f.created_at limit p_limit offset p_skip;
end $$;

create function public.admin_photos_deleted(p_token uuid, p_names text[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.check_job_token(p_token, 'photos');
  update public.attendance_marks set photo_path = null where photo_path = any (p_names);
end $$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
revoke execute on function private.easy_pin(text), private.save_attendance_pin(uuid, uuid, text),
  private.record_mark(public.employees, text, numeric, numeric, numeric, text, uuid), private.my_device(), private.find_employee_no(uuid, text),
  private.checked_person(), private.transaction_id(), private.device_photo_ok(text), private.request_photo_cleanup(), private.check_job_token(uuid, text)
from public, anon, authenticated;
grant execute on function private.device_photo_ok(text) to authenticated;

revoke execute on function public.set_attendance_pin(uuid), public.set_my_attendance_pin(text), public.attendance_pin_status(uuid),
  public.device_check_pin(text, text), public.device_person(), public.device_agree(uuid),
  public.device_mark_attendance(uuid, text, numeric, numeric, numeric, text) from public, anon;
grant execute on function public.set_attendance_pin(uuid), public.set_my_attendance_pin(text), public.attendance_pin_status(uuid),
  public.device_check_pin(text, text), public.device_person(), public.device_agree(uuid),
  public.device_mark_attendance(uuid, text, numeric, numeric, numeric, text) to authenticated;

revoke execute on function public.admin_device_username(uuid, uuid, uuid), public.admin_add_device_login(uuid, uuid, uuid, uuid),
  public.admin_old_photos(uuid, integer, integer), public.admin_photos_deleted(uuid, text[]) from public, anon, authenticated;
grant execute on function public.admin_device_username(uuid, uuid, uuid), public.admin_add_device_login(uuid, uuid, uuid, uuid),
  public.admin_old_photos(uuid, integer, integer), public.admin_photos_deleted(uuid, text[]) to service_role;
