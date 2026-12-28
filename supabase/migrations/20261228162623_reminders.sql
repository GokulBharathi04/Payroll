-- Reminders to mark attendance, for supervisors about late people, and for employees about decided overtime.
-- Each person turns them on for their own phone or browser. pg_cron works out every 5 minutes what is due and calls the
-- Edge Function send-reminders only when there is something to send.

-- Empty = that reminder is off.
alter table public.organisation_settings
  add column remind_before_start_min integer default 10 check (remind_before_start_min between 5 and 60),
  add column remind_after_start_min  integer default 15 check (remind_after_start_min between 5 and 120),
  add column remind_after_end_min    integer default 30 check (remind_after_end_min between 5 and 180);
grant update (remind_before_start_min, remind_after_start_min, remind_after_end_min) on public.organisation_settings to authenticated;

-- One row for each phone or browser. The address works like a key to it, so no screen reads this table.
create table private.reminder_targets (
  address      text primary key,          -- Firebase token, or the browser's push address
  user_id      uuid not null references auth.users(id) on delete cascade,
  platform     text not null check (platform in ('android', 'web')),
  web_keys     jsonb,                     -- p256dh and auth, to encrypt for that browser
  last_seen_at timestamptz not null default now(),
  check ((platform = 'web') = (web_keys is not null))
);
create index reminder_targets_user_idx on private.reminder_targets (user_id);

-- What was sent. Unique, so the same reminder never goes twice. Kept for 30 days.
create table private.reminders (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  user_id         uuid not null references auth.users(id) on delete cascade,
  kind            text not null check (kind in ('mark_in', 'mark_in_late', 'mark_out', 'staff_late', 'ot_decided')),
  ref_date        date not null,
  subject         text not null default '',   -- the shift or the request, where a day can have several
  title           text not null,
  body            text not null,
  path            text not null,              -- the page a tap opens
  status          text not null default 'waiting' check (status in ('waiting', 'sending', 'sent', 'failed')),
  created_at      timestamptz not null default now(),
  unique (user_id, kind, ref_date, subject)
);
create index reminders_status_idx on private.reminders (status, created_at);
create index reminders_organisation_idx on private.reminders (organisation_id);
alter table private.reminder_targets enable row level security;
alter table private.reminders enable row level security;
revoke all on private.reminder_targets, private.reminders from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Turning them on and off for one phone or browser
-- ---------------------------------------------------------------------------
create function public.save_reminder_target(p_platform text, p_address text, p_web_keys jsonb default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if p_platform = 'android' then
    if coalesce(p_address, '') !~ '^[A-Za-z0-9:_-]+$' or length(p_address) not between 10 and 1000 then raise exception 'This phone gave no address for reminders'; end if;
    p_web_keys := null;
  elsif p_platform = 'web' then
    -- only the browsers' own services: the function sends to this address
    if length(p_address) > 1000 or coalesce(p_address, '') !~
       '^https://(fcm\.googleapis\.com|([a-z0-9-]+\.)*push\.services\.mozilla\.com|([a-z0-9-]+\.)*push\.apple\.com|([a-z0-9-]+\.)*notify\.windows\.com)/[!-~]+$' then
      raise exception 'Reminders don''t work in this browser';
    end if;
    if coalesce(p_web_keys ->> 'p256dh', '') !~ '^[A-Za-z0-9_=-]{1,200}$' or coalesce(p_web_keys ->> 'auth', '') !~ '^[A-Za-z0-9_=-]{1,100}$' then
      raise exception 'This browser gave no keys for reminders';
    end if;
    p_web_keys := jsonb_build_object('p256dh', p_web_keys ->> 'p256dh', 'auth', p_web_keys ->> 'auth');
  else
    raise exception 'Reminders work on Android and in browsers';
  end if;
  -- a phone passed on reminds whoever signed in last
  insert into private.reminder_targets as t (address, user_id, platform, web_keys) values (p_address, v_uid, p_platform, p_web_keys)
  on conflict (address) do update set user_id = excluded.user_id, platform = excluded.platform, web_keys = excluded.web_keys, last_seen_at = clock_timestamp();
  delete from private.reminder_targets where address in (
    select t.address from private.reminder_targets t where t.user_id = v_uid order by (t.address = p_address) desc, t.last_seen_at desc offset 10);
end $$;

create function public.remove_reminder_target(p_address text)
returns void language sql security definer set search_path = '' as $$
  delete from private.reminder_targets where address = p_address and user_id = (select auth.uid());
$$;

create function public.has_reminder_target(p_address text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.reminder_targets where address = p_address and user_id = (select auth.uid()));
$$;

-- The public key a browser needs to accept reminders from this project. Empty until send-reminders has made the pair.
create function public.reminder_key()
returns text language sql stable security definer set search_path = '' as $$
  select s.value::jsonb ->> 'publicKey' from private.app_settings s where s.key = 'vapid_keys';
$$;

-- ---------------------------------------------------------------------------
-- What is due
-- ---------------------------------------------------------------------------
-- Shifts people are expected at, around now. in_at / out_at: what they marked, also when it waits for a check.
create function private.expected_shifts(p_now timestamptz)
returns table (organisation_id uuid, employee_id uuid, user_id uuid, full_name text, work_date date, outlet_id uuid, outlet_name text,
  starts_at timestamptz, ends_at timestamptz, marked_in boolean, still_in boolean)
language sql stable security definer set search_path = '' as $$
  with days as (select ((p_now at time zone 'Asia/Kolkata')::date + n) as d from generate_series(-1, 1) n),
  shifts as (
    select e.organisation_id, e.id, e.user_id, e.full_name, days.d, private.work_outlet_on(e.id, days.d) as outlet_id,
      (days.d + s.start_time) at time zone 'Asia/Kolkata' as starts_at,
      (days.d + s.end_time + case when s.end_time < s.start_time then interval '1 day' else interval '0' end) at time zone 'Asia/Kolkata' as ends_at,
      (select x.usual_off_day from public.employee_schedules x where x.employee_id = e.id and x.effective_from <= days.d
       order by x.effective_from desc limit 1) as usual_off
    from days
    join public.employees e on e.is_active and days.d >= e.date_of_joining and (e.date_of_leaving is null or days.d <= e.date_of_leaving)
    join public.shifts s on s.id = private.shift_on(e.id, days.d))
  select x.organisation_id, x.id, x.user_id, x.full_name, x.d, x.outlet_id, o.name, x.starts_at, x.ends_at,
    exists (select 1 from public.attendance_marks m where m.employee_id = x.id and m.kind = 'in' and m.review_status <> 'rejected'
            and (m.work_date = x.d or m.marked_at between x.starts_at - interval '3 hours' and x.ends_at)),
    coalesce((select m.kind = 'in' and (m.work_date = x.d or m.marked_at >= x.starts_at - interval '3 hours')
              from public.attendance_marks m where m.employee_id = x.id and m.review_status <> 'rejected' order by m.marked_at desc limit 1), false)
  from shifts x join public.outlets o on o.id = x.outlet_id
  where not exists (select 1 from public.attendance_corrections c where c.employee_id = x.id and c.work_date = x.d)
    and not exists (select 1 from public.off_days f where f.employee_id = x.id and f.off_date = x.d)
    -- a planned day off replaces that week's usual one
    and (x.usual_off is distinct from extract(dow from x.d) or exists (
      select 1 from public.off_days f where f.employee_id = x.id
        and f.off_date between date_trunc('week', x.d::timestamp)::date and date_trunc('week', x.d::timestamp)::date + 6))
    and not exists (select 1 from public.holidays h where h.organisation_id = x.organisation_id and h.holiday_date = x.d
                    and (h.outlet_id is null or h.outlet_id = x.outlet_id))
    and not exists (select 1 from public.leave_requests l where l.employee_id = x.id and l.status = 'approved' and x.d between l.from_date and l.to_date);
$$;

-- Adds the reminders that came due in the last 15 minutes. Older ones are of no use any more.
create function private.queue_reminders()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_now  timestamptz := private.mark_time();
  v_late interval := interval '15 minutes';
begin
  delete from private.reminders where created_at < v_now - interval '30 days';
  if not exists (select 1 from private.reminder_targets) then return; end if;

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

create function private.send_reminders()
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  v_url   text := (select s.value from private.app_settings s where s.key = 'functions_url');
  v_token uuid;
begin
  if v_url is null then return null; end if;
  perform private.queue_reminders();
  -- the first call makes the keys for browsers
  if exists (select 1 from private.app_settings s where s.key = 'vapid_keys')
     and not exists (select 1 from private.reminders r where r.status = 'waiting' and r.created_at > private.mark_time() - interval '15 minutes') then
    return null;
  end if;
  delete from private.job_tokens where created_at < now() - interval '10 minutes';
  insert into private.job_tokens (job) values ('reminders') returning token into v_token;
  return net.http_post(url := v_url || '/send-reminders', body := jsonb_build_object('token', v_token), timeout_milliseconds := 60000);
end $$;
select cron.schedule('payroll-send-reminders', '*/5 * * * *', 'select private.send_reminders()');

-- ---------------------------------------------------------------------------
-- For the Edge Function
-- ---------------------------------------------------------------------------
-- The key pair that proves to browsers' push services who is sending. The function makes it once and nobody else sees it.
create function public.admin_browser_keys(p_token uuid, p_new jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.check_job_token(p_token, 'reminders');
  if p_new ->> 'publicKey' <> '' and p_new ->> 'privateKey' <> '' then
    insert into private.app_settings (key, value) values ('vapid_keys', p_new::text) on conflict (key) do nothing;
  end if;
  return (select s.value::jsonb from private.app_settings s where s.key = 'vapid_keys');
end $$;

-- Hands over what waits, one entry for each device, as one array: the API cuts lists at 1,000 rows. Taken before it is sent: better missed than sent twice.
create function public.admin_take_reminders(p_token uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  perform private.check_job_token(p_token, 'reminders');
  with taken as (
    update private.reminders r set status = 'sending'
    where r.status = 'waiting' and r.created_at > private.mark_time() - interval '15 minutes' returning r.*)
  select jsonb_agg(jsonb_build_object('id', k.id, 'platform', t.platform, 'address', t.address, 'web_keys', t.web_keys,
    'title', k.title, 'body', k.body, 'path', k.path)) into v
  from taken k join private.reminder_targets t on t.user_id = k.user_id;
  return coalesce(v, '[]');
end $$;

-- p_taken: what was handed over. p_sent: what at least one device accepted. p_gone: devices that don't exist any more.
create function public.admin_reminders_sent(p_token uuid, p_taken uuid[], p_sent uuid[], p_gone text[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.check_job_token(p_token, 'reminders');
  update private.reminders r set status = case when r.id = any (p_sent) then 'sent' else 'failed' end
  where r.id = any (p_taken) and r.status = 'sending';
  delete from private.reminder_targets where address = any (p_gone);
end $$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
revoke execute on function private.expected_shifts(timestamptz), private.queue_reminders(), private.send_reminders() from public, anon, authenticated;
revoke execute on function public.save_reminder_target(text, text, jsonb), public.remove_reminder_target(text), public.has_reminder_target(text),
  public.reminder_key() from public, anon;
grant execute on function public.save_reminder_target(text, text, jsonb), public.remove_reminder_target(text), public.has_reminder_target(text),
  public.reminder_key() to authenticated;
revoke execute on function public.admin_browser_keys(uuid, jsonb), public.admin_take_reminders(uuid), public.admin_reminders_sent(uuid, uuid[], uuid[], text[]) from public, anon, authenticated;
grant execute on function public.admin_browser_keys(uuid, jsonb), public.admin_take_reminders(uuid), public.admin_reminders_sent(uuid, uuid[], uuid[], text[]) to service_role;
