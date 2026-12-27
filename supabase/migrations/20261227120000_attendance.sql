-- Attendance: shifts, marking in and out, corrections, overtime and leave requests, and unpaid days for payroll.
--
-- The records are marks, corrections, planned weekly offs, holidays, overtime and leave. attendance_days is worked
-- out from them, one row per person and day, by private.compute_attendance. calculate_payroll_run reads the days.
-- Nothing changes for an organisation until its owner sets organisation_settings.attendance_from.

-- ---------------------------------------------------------------------------
-- Settings, outlet locations and consent
-- ---------------------------------------------------------------------------
alter table public.organisation_settings
  add column attendance_from     date check (extract(day from attendance_from) = 1),   -- payrolls from this month use attendance
  add column photo_required      boolean not null default true,
  add column review_accuracy_m   integer not null default 100 check (review_accuracy_m between 10 and 1000),
  add column daily_paid_holidays boolean not null default false,
  add column ot_in_payroll       boolean not null default false;   -- off: overtime is paid separately, from the report

alter table public.outlets
  add column latitude  numeric(9,6) check (latitude between -90 and 90),
  add column longitude numeric(9,6) check (longitude between -180 and 180),
  add column radius_m  integer not null default 150 check (radius_m between 20 and 5000),
  add constraint outlets_location_check check ((latitude is null) = (longitude is null));

alter table public.employees add column attendance_consent_at timestamptz;

-- The time of a mark. Tests replace it to pick the moment.
create function private.mark_time()
returns timestamptz language sql stable set search_path = '' as $$ select now(); $$;

create function private.distance_m(p_lat1 numeric, p_lon1 numeric, p_lat2 numeric, p_lon2 numeric)
returns numeric language sql immutable strict set search_path = '' as $$
  select round((2 * 6371000 * asin(least(1, sqrt(
    power(sin(radians((p_lat2 - p_lat1)::float8) / 2), 2)
    + cos(radians(p_lat1::float8)) * cos(radians(p_lat2::float8)) * power(sin(radians((p_lon2 - p_lon1)::float8) / 2), 2)))))::numeric, 1);
$$;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table public.shifts (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null references public.organisations(id) on delete cascade,
  outlet_id        uuid,                                  -- null = any outlet
  name             text not null check (length(trim(name)) > 0),
  start_time       time not null,
  end_time         time not null,                         -- before the start = ends the next day
  break_minutes    integer not null default 0 check (break_minutes between 0 and 600),
  grace_minutes    integer not null default 10 check (grace_minutes between 0 and 240),
  half_day_minutes integer check (half_day_minutes between 1 and 1440),   -- worked less than this = half day
  is_active        boolean not null default true,
  created_at       timestamptz not null default now(),
  check (start_time <> end_time),
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  unique (id, organisation_id)
);
create index shifts_organisation_idx on public.shifts (organisation_id);

create table public.employee_schedules (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  shift_id        uuid,                                   -- null = not tracked from this date
  effective_from  date not null,
  usual_off_day   smallint check (usual_off_day between 0 and 6),   -- 0 = Sunday; used in weeks with nothing planned
  created_by      uuid,
  created_at      timestamptz not null default now(),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (shift_id, organisation_id) references public.shifts (id, organisation_id),
  unique (employee_id, effective_from)
);

create table public.off_days (
  organisation_id uuid not null,
  employee_id     uuid not null,
  off_date        date not null,
  set_by          uuid,
  set_at          timestamptz not null default now(),
  primary key (employee_id, off_date),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade
);

create table public.holidays (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null references public.organisations(id) on delete cascade,
  outlet_id       uuid,                                   -- null = every outlet
  holiday_date    date not null,
  name            text not null check (length(trim(name)) > 0),
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  unique nulls not distinct (organisation_id, holiday_date, outlet_id)
);

create table public.attendance_marks (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  outlet_id       uuid not null,
  work_date       date not null,                          -- the day the shift started
  kind            text not null check (kind in ('in', 'out')),
  marked_at       timestamptz not null,
  source          text not null check (source in ('web', 'supervisor')),
  latitude        numeric(9,6),
  longitude       numeric(9,6),
  accuracy_m      numeric(9,1),
  distance_m      numeric(10,1),
  photo_path      text unique,
  review_status   text not null check (review_status in ('ok', 'needs_review', 'approved', 'rejected')),
  review_reason   text check (review_reason in ('no_location', 'outlet_not_set', 'weak_gps', 'outside_area')),
  review_note     text,
  reviewed_by     uuid,
  reviewed_at     timestamptz,
  recorded_by     uuid,
  note            text,
  created_at      timestamptz not null default now(),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id)
);
create index attendance_marks_day_idx on public.attendance_marks (employee_id, work_date);
create index attendance_marks_review_idx on public.attendance_marks (organisation_id, work_date) where review_status = 'needs_review';

-- What a supervisor or payroll decided for a day, over what the marks say.
create table public.attendance_corrections (
  organisation_id uuid not null,
  employee_id     uuid not null,
  work_date       date not null,
  status          text not null check (status in ('present', 'half_day', 'absent', 'paid_leave', 'unpaid_leave')),
  first_in        timestamptz,
  last_out        timestamptz,
  reason          text not null,
  corrected_by    uuid,
  corrected_at    timestamptz not null default now(),
  primary key (employee_id, work_date),
  check (last_out > first_in),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade
);

create table public.attendance_day_changes (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  work_date       date not null,
  before          jsonb,
  after           jsonb,
  reason          text not null,
  changed_by      uuid,
  changed_at      timestamptz not null default now(),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade
);
create index attendance_day_changes_idx on public.attendance_day_changes (employee_id, work_date);

create table public.attendance_days (
  organisation_id uuid not null,
  employee_id     uuid not null,
  work_date       date not null,
  outlet_id       uuid not null,
  shift_id        uuid,
  status          text not null check (status in ('present', 'half_day', 'absent', 'weekly_off', 'holiday', 'paid_leave', 'unpaid_leave')),
  first_in        timestamptz,
  last_out        timestamptz,
  worked_minutes  integer,
  late_minutes    integer not null default 0,
  extra_minutes   integer not null default 0,
  ot_minutes      integer not null default 0,             -- approved overtime only
  pending_reviews integer not null default 0,
  on_off_day      boolean not null default false,         -- worked on the weekly off or a holiday
  no_out          boolean not null default false,         -- marked in, never out
  is_corrected    boolean not null default false,
  primary key (employee_id, work_date),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  foreign key (shift_id, organisation_id) references public.shifts (id, organisation_id)
);
create index attendance_days_date_idx on public.attendance_days (organisation_id, work_date, outlet_id);
create index attendance_days_shift_idx on public.attendance_days (shift_id);

create table public.ot_requests (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  outlet_id       uuid not null,
  work_date       date not null,
  minutes         integer not null check (minutes between 1 and 960),
  reason          text not null check (length(trim(reason)) > 0),
  status          text not null default 'requested' check (status in ('requested', 'approved', 'rejected', 'cancelled')),
  requested_by    uuid,
  requested_at    timestamptz not null default now(),
  decided_by      uuid,
  decided_at      timestamptz,
  decided_minutes integer check (decided_minutes between 1 and 960),
  decision_note   text,
  check ((status = 'approved') = (decided_minutes is not null)),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id)
);
create unique index ot_requests_one_open on public.ot_requests (employee_id, work_date) where status in ('requested', 'approved');
create index ot_requests_status_idx on public.ot_requests (organisation_id, status, work_date);

create table public.leave_requests (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  employee_id     uuid not null,
  outlet_id       uuid not null,
  from_date       date not null,
  to_date         date not null check (to_date >= from_date),
  reason          text not null check (length(trim(reason)) > 0),
  status          text not null default 'requested' check (status in ('requested', 'approved', 'rejected', 'cancelled')),
  is_paid         boolean,
  requested_by    uuid,
  requested_at    timestamptz not null default now(),
  decided_by      uuid,
  decided_at      timestamptz,
  decision_note   text,
  check (status <> 'approved' or is_paid is not null),
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id) on delete cascade,
  foreign key (outlet_id, organisation_id) references public.outlets (id, organisation_id),
  constraint leave_requests_no_overlap exclude using gist
    (employee_id with =, daterange(from_date, to_date, '[]') with &&) where (status in ('requested', 'approved'))
);
create index leave_requests_status_idx on public.leave_requests (organisation_id, status);

-- ---------------------------------------------------------------------------
-- Who can do what: owner and payroll everywhere, others at the outlets given to them
-- ---------------------------------------------------------------------------
create function private.role_outlet_ids(p_roles text[])
returns setof uuid language sql stable security definer set search_path = '' as $$
  select o.id from public.outlets o where o.organisation_id in (select private.payroll_organisation_ids())
  union
  select mo.outlet_id from public.member_outlets mo
  join public.organisation_members m on m.organisation_id = mo.organisation_id and m.user_id = mo.user_id
  where mo.user_id = (select auth.uid()) and m.role = any (p_roles);
$$;

-- Outlets a person may work at on a day: home, and wherever they are helping out.
create function private.work_outlets_on(p_employee_id uuid, p_on date)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select private.home_outlet_on(p_employee_id, p_on)
  union
  select a.outlet_id from public.employee_assignments a
  where a.employee_id = p_employee_id and a.kind = 'temporary' and p_on between a.effective_from and a.effective_to;
$$;

-- The one outlet a day without marks belongs to.
create function private.work_outlet_on(p_employee_id uuid, p_on date)
returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select a.outlet_id from public.employee_assignments a
     where a.employee_id = p_employee_id and a.kind = 'temporary' and p_on between a.effective_from and a.effective_to
     order by a.effective_from desc, a.created_at desc limit 1),
    private.home_outlet_on(p_employee_id, p_on));
$$;

-- People whose schedule and plan the signed-in supervisor or manager can read.
create function private.attendance_employee_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  with mine as (select private.role_outlet_ids('{supervisor,manager}') as id)
  select e.id from public.employees e where e.outlet_id in (select id from mine)
  union
  select a.employee_id from public.employee_assignments a
  where a.kind = 'temporary' and a.effective_to >= private.today_in_india() and a.outlet_id in (select id from mine);
$$;

-- Checks that the caller may act on this person's attendance for a day, and returns the employee, locked.
create function private.employee_for_attendance(p_employee_id uuid, p_on date, p_roles text[])
returns public.employees language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  if p_on is null then raise exception 'Give the date'; end if;
  if not exists (select 1 from private.work_outlets_on(p_employee_id, p_on) w where w in (select private.role_outlet_ids(p_roles))) then
    raise exception 'This person isn''t at one of your outlets' using errcode = '42501';
  end if;
  select * into e from public.employees where id = p_employee_id for update;
  if e.user_id = (select auth.uid()) then
    raise exception 'You can''t do this for yourself. Ask someone else to.' using errcode = '42501';
  end if;
  return e;
end $$;

-- ---------------------------------------------------------------------------
-- The dates attendance can be entered for, and approved payrolls
-- ---------------------------------------------------------------------------
create function private.check_attendance_date(p_on date)
returns void language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := private.today_in_india();
  v_this  date := date_trunc('month', v_today::timestamp)::date;
begin
  if p_on is null then raise exception 'Give the date'; end if;
  if p_on < v_this - interval '1 month' then
    raise exception 'Attendance for % is too old to change', to_char(p_on, 'FMMonth YYYY') using errcode = 'PR002';
  end if;
  if p_on < v_this and extract(day from v_today) > 15 then
    raise exception 'Attendance for % could be changed until %. Put corrections in the % payroll as arrears.',
      to_char(p_on, 'FMMonth YYYY'), to_char(v_this + 14, 'DD Mon YYYY'), to_char(v_this, 'FMMonth YYYY') using errcode = 'PR001';
  end if;
end $$;

create function private.attendance_frozen(p_employee_id uuid, p_on date)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.payslips p join public.payroll_runs r on r.id = p.run_id
                 where p.employee_id = p_employee_id and p.period_month = date_trunc('month', p_on::timestamp)::date
                   and r.status in ('approved', 'locked'));
$$;

-- Nobody approves this person's payrolls for these days until the change is finished.
create function private.lock_attendance(p_employee_id uuid, p_from date, p_to date)
returns void language sql security definer set search_path = '' as $$
  select 1 from public.payroll_runs r
  where r.id in (select p.run_id from public.payslips p where p.employee_id = p_employee_id
                 and p.period_month between date_trunc('month', p_from::timestamp)::date and p_to)
  order by r.id for update;
$$;

create function private.hold_attendance(p_employee_id uuid, p_from date, p_to date)
returns void language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  perform private.lock_attendance(p_employee_id, p_from, p_to);
  select x.status, x.period_month into r
  from public.payslips p join public.payroll_runs x on x.id = p.run_id
  where p.employee_id = p_employee_id and x.status in ('approved', 'locked')
    and p.period_month between date_trunc('month', p_from::timestamp)::date and p_to
  order by x.status desc limit 1;
  if r.status = 'locked' then
    raise exception 'The payroll for % is locked. Correct it in next month''s payroll as arrears.', to_char(r.period_month, 'FMMonth YYYY');
  elsif r.status = 'approved' then
    raise exception 'The payroll for % is approved. Reopen it first.', to_char(r.period_month, 'FMMonth YYYY');
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Working out the days
-- ---------------------------------------------------------------------------
create function private.shift_on(p_employee_id uuid, p_on date)
returns uuid language sql stable security definer set search_path = '' as $$
  select x.shift_id from public.employee_schedules x
  where x.employee_id = p_employee_id and x.effective_from <= p_on order by x.effective_from desc limit 1;
$$;

-- Works in whole weeks (Monday to Sunday), because one absence can be the week's off. Days in an approved payroll
-- or after today are left alone. Older months still open are worked out too, so a late review counts. A changed day sends a calculated payroll back to draft.
create function private.compute_attendance(p_employee_id uuid, p_from date, p_to date)
returns void language plpgsql security definer set search_path = '' as $$
declare
  e         public.employees;
  v_today   date := private.today_in_india();
  v_oldest  date;                -- nothing to work out before this
  v_week    date;
  d         date;
  r         public.attendance_days;
  v_rows    public.attendance_days[];
  c         public.attendance_corrections;
  s         public.shifts;
  m         record;
  v_usual   smallint;
  v_planned boolean;             -- the week has a planned off
  v_has_off boolean;             -- planned, usual, or already given
  v_tracked boolean;
  v_off     boolean;
  v_holiday boolean;
  v_leave   boolean;
  v_on_leave boolean;
  v_pairs   integer;
  v_open    timestamptz;
  v_start   timestamptz;
  v_end     timestamptz;
  i         integer;
  v_changed date[] := '{}';
begin
  select * into e from public.employees where id = p_employee_id;
  if not found or p_to < p_from then return; end if;
  v_oldest := least((select min(x.effective_from) from public.employee_schedules x where x.employee_id = e.id),
                    (select min(x.work_date) from public.attendance_marks x where x.employee_id = e.id),
                    (select min(x.work_date) from public.attendance_corrections x where x.employee_id = e.id),
                    (select min(x.work_date) from public.attendance_days x where x.employee_id = e.id));
  if v_oldest is null then return; end if;
  v_week := date_trunc('week', greatest(p_from, v_oldest)::timestamp)::date;
  perform private.lock_attendance(p_employee_id, v_week, v_today);

  while v_week <= least(p_to, v_today) loop
    v_rows := '{}';
    v_planned := exists (select 1 from public.off_days o where o.employee_id = e.id and o.off_date between v_week and v_week + 6);
    v_has_off := v_planned;
    for d in select g::date from generate_series(v_week::timestamp, least(v_week + 6, v_today)::timestamp, interval '1 day') g loop
      if private.attendance_frozen(e.id, d) then
        v_has_off := v_has_off or exists (
          select 1 from public.attendance_days x where x.employee_id = e.id and x.work_date = d and x.status = 'weekly_off');
        continue;
      end if;
      continue when d < e.date_of_joining or d > e.date_of_leaving;

      select x.usual_off_day into v_usual from public.employee_schedules x
      where x.employee_id = e.id and x.effective_from <= d order by x.effective_from desc limit 1;
      select * into s from public.shifts x where x.id = private.shift_on(e.id, d);
      v_tracked := found;
      v_has_off := v_has_off or v_usual is not null;

      r := null;
      r.organisation_id := e.organisation_id; r.employee_id := e.id; r.work_date := d; r.shift_id := s.id;
      r.late_minutes := 0; r.extra_minutes := 0; r.on_off_day := false; r.no_out := false; r.is_corrected := false;
      r.outlet_id := private.work_outlet_on(e.id, d);

      -- in to out, pair by pair
      v_pairs := 0; v_open := null;
      for m in select x.kind, x.marked_at, x.outlet_id from public.attendance_marks x
               where x.employee_id = e.id and x.work_date = d and x.review_status in ('ok', 'approved') order by x.marked_at loop
        if m.kind = 'in' then
          if r.first_in is null then r.first_in := m.marked_at; r.outlet_id := m.outlet_id; end if;
          v_open := m.marked_at;
        elsif v_open is not null then
          r.worked_minutes := coalesce(r.worked_minutes, 0) + floor(extract(epoch from m.marked_at - v_open) / 60)::integer;
          r.last_out := m.marked_at; v_pairs := v_pairs + 1; v_open := null;
        end if;
      end loop;
      r.no_out := v_open is not null and d < v_today;
      select count(*) into r.pending_reviews from public.attendance_marks x
      where x.employee_id = e.id and x.work_date = d and x.review_status = 'needs_review';
      select coalesce(sum(o.decided_minutes), 0) into r.ot_minutes from public.ot_requests o
      where o.employee_id = e.id and o.work_date = d and o.status = 'approved';

      select * into c from public.attendance_corrections x where x.employee_id = e.id and x.work_date = d;
      if found then
        r.is_corrected := true;
        r.no_out := false;
        if c.first_in is not null then
          r.first_in := c.first_in; r.last_out := c.last_out; v_pairs := 1;
          r.worked_minutes := floor(extract(epoch from c.last_out - c.first_in) / 60)::integer;
        end if;
      end if;
      if v_pairs = 1 and r.worked_minutes > s.break_minutes then r.worked_minutes := r.worked_minutes - s.break_minutes; end if;

      v_off := exists (select 1 from public.off_days o where o.employee_id = e.id and o.off_date = d)
               or (not v_planned and coalesce(v_usual = extract(dow from d), false));
      v_holiday := exists (select 1 from public.holidays h where h.organisation_id = e.organisation_id and h.holiday_date = d
                           and (h.outlet_id is null or h.outlet_id = r.outlet_id));
      v_leave := null;
      select l.is_paid into v_leave from public.leave_requests l
      where l.employee_id = e.id and l.status = 'approved' and d between l.from_date and l.to_date;
      v_on_leave := found;

      if r.is_corrected then
        r.status := c.status;
      elsif r.first_in is not null then
        r.status := case when r.worked_minutes < s.half_day_minutes and v_open is null then 'half_day' else 'present' end;
        if d = v_today then r.status := 'present'; end if;       -- the day isn't over
      elsif not v_tracked then continue;                         -- overtime alone doesn't make them absent
      elsif v_holiday then r.status := 'holiday';
      elsif v_off then r.status := 'weekly_off';
      elsif v_on_leave then r.status := case when v_leave then 'paid_leave' else 'unpaid_leave' end;
      elsif d < v_today then r.status := 'absent';
      else continue;                                             -- today, not marked yet
      end if;

      if r.status in ('present', 'half_day') then
        r.on_off_day := v_off or v_holiday;
        if s.id is not null then
          v_start := (d + s.start_time) at time zone 'Asia/Kolkata';
          v_end   := (d + s.end_time + case when s.end_time < s.start_time then interval '1 day' else interval '0' end) at time zone 'Asia/Kolkata';
          if r.first_in > v_start + make_interval(mins => s.grace_minutes) then
            r.late_minutes := floor(extract(epoch from r.first_in - v_start) / 60)::integer;
          end if;
          r.extra_minutes := greatest(0, coalesce(floor(extract(epoch from r.last_out - v_end) / 60)::integer, 0));
        end if;
      end if;
      v_rows := v_rows || r;
    end loop;

    -- No off planned: the first absence of the week is it.
    if not v_has_off then
      for i in 1 .. coalesce(array_length(v_rows, 1), 0) loop
        r := v_rows[i];
        if r.status = 'absent' and not r.is_corrected and r.pending_reviews = 0 and r.shift_id is not null then
          r.status := 'weekly_off'; v_rows[i] := r;
          exit;
        end if;
      end loop;
    end if;

    with gone as (
      delete from public.attendance_days a
      where a.employee_id = e.id and a.work_date between v_week and v_week + 6
        and not private.attendance_frozen(e.id, a.work_date)
        and not exists (select 1 from unnest(v_rows) n where n.work_date = a.work_date)
      returning a.work_date),
    saved as (
      insert into public.attendance_days as a select n.* from unnest(v_rows) n
      on conflict (employee_id, work_date) do update set
        outlet_id = excluded.outlet_id, shift_id = excluded.shift_id, status = excluded.status, first_in = excluded.first_in,
        last_out = excluded.last_out, worked_minutes = excluded.worked_minutes, late_minutes = excluded.late_minutes,
        extra_minutes = excluded.extra_minutes, ot_minutes = excluded.ot_minutes, pending_reviews = excluded.pending_reviews,
        on_off_day = excluded.on_off_day, no_out = excluded.no_out, is_corrected = excluded.is_corrected
      where a is distinct from excluded
      returning a.work_date)
    select v_changed || array(select work_date from gone union select work_date from saved) into v_changed;
    v_week := v_week + 7;
  end loop;

  update public.payroll_runs r2 set status = 'draft'
  where r2.status = 'calculated' and r2.organisation_id = e.organisation_id
    and r2.period_month in (select date_trunc('month', x::timestamp)::date from unnest(v_changed) x)
    and r2.period_month >= (select o.attendance_from from public.organisation_settings o where o.organisation_id = e.organisation_id)
    and exists (select 1 from public.payslips p where p.run_id = r2.id and p.employee_id = e.id);
end $$;

-- Just after midnight in India: yesterday is over, so whoever didn't come is absent.
create function private.close_attendance_day()
returns void language plpgsql security definer set search_path = '' as $$
declare e record;
begin
  for e in select distinct x.employee_id as id from public.employee_schedules x order by 1 loop
    begin   -- one person's trouble doesn't leave the day open for everybody
      perform 1 from public.employees x where x.id = e.id for update;
      perform private.compute_attendance(e.id, private.today_in_india() - 1, private.today_in_india());
    exception when others then
      raise warning 'Attendance of % not closed: %', e.id, sqlerrm;
    end;
  end loop;
end $$;
select cron.schedule('payroll-close-attendance-day', '40 18 * * *', 'select private.close_attendance_day()');

-- A move or a new joining or leaving date changes which days count and where.
create function private.attendance_moved()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    perform private.compute_attendance(old.employee_id, old.effective_from, private.today_in_india());
    return old;
  end if;
  perform private.compute_attendance(new.employee_id, case when tg_op = 'UPDATE' then least(old.effective_from, new.effective_from) else new.effective_from end,
    private.today_in_india());
  return new;
end $$;
create trigger attendance_moved after insert or update or delete on public.employee_assignments
  for each row execute function private.attendance_moved();

create function private.attendance_dates_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform private.compute_attendance(new.id, '2000-01-01', private.today_in_india());
  return new;
end $$;
create trigger attendance_dates_changed after update of date_of_joining, date_of_leaving on public.employees
  for each row when (old.date_of_joining is distinct from new.date_of_joining or old.date_of_leaving is distinct from new.date_of_leaving)
  execute function private.attendance_dates_changed();

-- ---------------------------------------------------------------------------
-- Shifts and planning (owner, payroll, supervisors for their outlets)
-- ---------------------------------------------------------------------------
create function private.assert_outlet_planning(p_organisation_id uuid, p_outlet_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if p_outlet_id is null then
    if p_organisation_id is null or p_organisation_id not in (select private.payroll_organisation_ids()) then
      raise exception 'Choose one of your outlets' using errcode = '42501';
    end if;
  elsif p_outlet_id not in (select private.role_outlet_ids('{supervisor}'))
     or not exists (select 1 from public.outlets o where o.id = p_outlet_id and o.organisation_id = p_organisation_id) then
    raise exception 'This isn''t one of your outlets' using errcode = '42501';
  end if;
end $$;

create function public.save_shift(p_id uuid, p_organisation_id uuid, p_outlet_id uuid, p_name text, p_start time, p_end time,
  p_break_minutes integer, p_grace_minutes integer, p_half_day_minutes integer, p_is_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  s    public.shifts;
  v_id uuid;
begin
  perform private.assert_outlet_planning(p_organisation_id, p_outlet_id);
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the shift a name'; end if;
  if p_start is null or p_end is null or p_start = p_end then raise exception 'Give the start and end times'; end if;
  if p_id is null then
    insert into public.shifts (organisation_id, outlet_id, name, start_time, end_time, break_minutes, grace_minutes, half_day_minutes)
    values (p_organisation_id, p_outlet_id, trim(p_name), p_start, p_end, coalesce(p_break_minutes, 0), coalesce(p_grace_minutes, 10), p_half_day_minutes)
    returning id into v_id;
    return v_id;
  end if;
  select * into s from public.shifts where id = p_id and organisation_id = p_organisation_id for update;
  if not found then raise exception 'Shift not found'; end if;
  perform private.assert_outlet_planning(s.organisation_id, s.outlet_id);
  if (s.start_time, s.end_time, s.break_minutes, s.grace_minutes, s.half_day_minutes)
       is distinct from (p_start, p_end, coalesce(p_break_minutes, 0), coalesce(p_grace_minutes, 10), p_half_day_minutes)
     and exists (select 1 from public.attendance_days a where a.shift_id = p_id) then
    raise exception 'People have already worked this shift. Add a new shift and give it to them from a date.';
  end if;
  update public.shifts set outlet_id = p_outlet_id, name = trim(p_name), start_time = p_start, end_time = p_end,
    break_minutes = coalesce(p_break_minutes, 0), grace_minutes = coalesce(p_grace_minutes, 10), half_day_minutes = p_half_day_minutes,
    is_active = coalesce(p_is_active, true) where id = p_id;
  return p_id;
end $$;

-- An empty shift stops tracking from that date. Only for people whose home is one of the caller's outlets.
create function public.set_schedule(p_employee_id uuid, p_shift_id uuid, p_from date, p_usual_off_day integer)
returns void language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  e := private.employee_for_attendance(p_employee_id, p_from, '{supervisor}');
  perform private.check_attendance_date(p_from);
  if p_from < e.date_of_joining then raise exception '% joined on %', e.full_name, to_char(e.date_of_joining, 'DD Mon YYYY'); end if;
  if private.home_outlet_on(e.id, p_from) not in (select private.role_outlet_ids('{supervisor}')) then
    raise exception '% is only helping out. Their home outlet sets the shift.', e.full_name using errcode = '42501';
  end if;
  if p_shift_id is not null and not exists (select 1 from public.shifts s where s.id = p_shift_id and s.organisation_id = e.organisation_id and s.is_active) then
    raise exception 'Choose a shift';
  end if;
  perform private.hold_attendance(e.id, p_from, greatest(p_from, private.today_in_india()));
  insert into public.employee_schedules (organisation_id, employee_id, shift_id, effective_from, usual_off_day, created_by)
  values (e.organisation_id, e.id, p_shift_id, p_from, case when p_shift_id is not null then p_usual_off_day end, (select auth.uid()))
  on conflict (employee_id, effective_from) do update set shift_id = excluded.shift_id, usual_off_day = excluded.usual_off_day, created_by = excluded.created_by;
  perform private.compute_attendance(e.id, p_from, private.today_in_india());
end $$;

-- The weekly off for the week p_week falls in; null takes the plan away.
create function public.set_week_off(p_employee_id uuid, p_week date, p_off_date date)
returns void language plpgsql security definer set search_path = '' as $$
declare
  e     public.employees;
  v_mon date := date_trunc('week', p_week::timestamp)::date;
  x     date;
begin
  if p_off_date not between v_mon and v_mon + 6 then raise exception 'Choose a day in this week'; end if;
  e := private.employee_for_attendance(p_employee_id, coalesce(p_off_date, p_week), '{supervisor}');
  for x in select o.off_date from public.off_days o where o.employee_id = e.id and o.off_date between v_mon and v_mon + 6
           union select p_off_date where p_off_date is not null loop
    perform private.check_attendance_date(x);
    perform private.hold_attendance(e.id, x, x);
  end loop;
  delete from public.off_days where employee_id = e.id and off_date between v_mon and v_mon + 6;
  if p_off_date is not null then
    insert into public.off_days (organisation_id, employee_id, off_date, set_by) values (e.organisation_id, e.id, p_off_date, (select auth.uid()));
  end if;
  perform private.compute_attendance(e.id, v_mon, v_mon + 6);
end $$;

create function private.holiday_changed(p_organisation_id uuid, p_date date)
returns void language plpgsql security definer set search_path = '' as $$
declare x record;
begin
  if p_date > private.today_in_india() then return; end if;
  for x in select distinct s.employee_id as id from public.employee_schedules s where s.organisation_id = p_organisation_id order by 1 loop
    perform private.compute_attendance(x.id, p_date, p_date);
  end loop;
end $$;

-- Shared by adding and deleting: the date must be open, and no payroll for that month approved. A day that has come
-- can change people's pay, a supervisor's own too, so only payroll changes it.
create function private.check_holiday_date(p_organisation_id uuid, p_date date)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.check_attendance_date(p_date);
  if p_date <= private.today_in_india() and p_organisation_id not in (select private.payroll_organisation_ids()) then
    raise exception 'Only the owner or payroll can change holidays up to today' using errcode = '42501';
  end if;
  perform 1 from public.payroll_runs r
  where r.organisation_id = p_organisation_id and r.period_month = date_trunc('month', p_date::timestamp)::date order by r.id for update;
  if exists (select 1 from public.payroll_runs r where r.organisation_id = p_organisation_id
             and r.period_month = date_trunc('month', p_date::timestamp)::date and r.status in ('approved', 'locked')) then
    raise exception 'A payroll for % is already approved', to_char(p_date, 'FMMonth YYYY');
  end if;
end $$;

create function public.save_holiday(p_organisation_id uuid, p_outlet_id uuid, p_date date, p_name text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform private.assert_outlet_planning(p_organisation_id, p_outlet_id);
  perform private.check_holiday_date(p_organisation_id, p_date);
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the holiday a name'; end if;
  insert into public.holidays (organisation_id, outlet_id, holiday_date, name) values (p_organisation_id, p_outlet_id, p_date, trim(p_name))
  on conflict (organisation_id, holiday_date, outlet_id) do update set name = excluded.name
  returning id into v_id;
  perform private.holiday_changed(p_organisation_id, p_date);
  return v_id;
end $$;

create function public.delete_holiday(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare h public.holidays;
begin
  select * into h from public.holidays where id = p_id;
  if not found then raise exception 'Holiday not found'; end if;
  perform private.assert_outlet_planning(h.organisation_id, h.outlet_id);
  perform private.check_holiday_date(h.organisation_id, h.holiday_date);
  delete from public.holidays where id = p_id;
  perform private.holiday_changed(h.organisation_id, h.holiday_date);
end $$;

-- People working at the caller's outlets at any time between two dates, with their shift. No pay.
create function public.attendance_staff(p_organisation_id uuid, p_from date, p_to date)
returns table (employee_id uuid, employee_no text, full_name text, designation text, outlet_id uuid, is_me boolean,
               date_of_joining date, date_of_leaving date, shift_id uuid, usual_off_day smallint, schedule_from date)
language sql stable security definer set search_path = '' as $$
  with mine as (select private.role_outlet_ids('{supervisor,manager}') as id),
  people as (
    select e.*, least(greatest(p_from, private.today_in_india()), p_to, e.date_of_leaving) as seen_on from public.employees e
    where e.organisation_id = p_organisation_id and e.date_of_joining <= p_to
      and coalesce(e.date_of_leaving, case when e.is_active then 'infinity'::date else p_from - 1 end) >= p_from
      and exists (select 1 from public.employee_assignments a where a.employee_id = e.id and a.outlet_id in (select id from mine)
                  and a.effective_from <= p_to and coalesce(a.effective_to, 'infinity') >= p_from))
  select e.id, e.employee_no, e.full_name, e.designation, private.work_outlet_on(e.id, e.seen_on), coalesce(e.user_id = (select auth.uid()), false),
         e.date_of_joining, e.date_of_leaving, s.shift_id, s.usual_off_day, s.effective_from
  from people e
  left join lateral (select x.shift_id, x.usual_off_day, x.effective_from from public.employee_schedules x
                     where x.employee_id = e.id and x.effective_from <= e.seen_on order by x.effective_from desc limit 1) s on true
  order by e.employee_no;
$$;

-- ---------------------------------------------------------------------------
-- Marking
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('attendance-photos', 'attendance-photos', false, 1048576, array['image/jpeg']) on conflict (id) do nothing;

create function public.give_attendance_consent()
returns void language sql security definer set search_path = '' as $$
  update public.employees set attendance_consent_at = now()
  where id in (select private.my_employee_ids()) and attendance_consent_at is null;
$$;

-- The day a mark belongs to: an "out" follows its "in"; an "in" after midnight can still belong to last night's shift.
create function private.mark_work_date(p_employee_id uuid, p_kind text, p_at timestamptz)
returns date language plpgsql stable security definer set search_path = '' as $$
declare
  v_local timestamp := p_at at time zone 'Asia/Kolkata';
  last    public.attendance_marks;
begin
  select * into last from public.attendance_marks m
  where m.employee_id = p_employee_id and m.review_status <> 'rejected' and m.marked_at <= p_at order by m.marked_at desc limit 1;
  if p_kind = 'out' then
    if last.kind is distinct from 'in' or last.marked_at < p_at - interval '18 hours' then
      raise exception 'There is no "in" mark to go with this "out"';
    end if;
    return last.work_date;
  end if;
  if last.kind = 'in' and last.marked_at > p_at - interval '14 hours' then
    raise exception 'Already marked in at %', to_char(last.marked_at at time zone 'Asia/Kolkata', 'FMHH12:MI am');
  end if;
  if exists (select 1 from public.shifts s where s.end_time < s.start_time and v_local::time < s.end_time
             and s.id = (select x.shift_id from public.employee_schedules x
                         where x.employee_id = p_employee_id and x.effective_from <= v_local::date - 1 order by x.effective_from desc limit 1)) then
    return v_local::date - 1;
  end if;
  return v_local::date;
end $$;

create function public.mark_attendance(p_kind text, p_latitude numeric, p_longitude numeric, p_accuracy_m numeric, p_photo_path text)
returns table (outlet_id uuid, marked_at timestamptz, review_status text, review_reason text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  e          public.employees;
  st         public.organisation_settings;
  o          record;
  v_at       timestamptz := private.mark_time();
  v_today    date := (private.mark_time() at time zone 'Asia/Kolkata')::date;
  v_date     date;
  v_reason   text;
  v_distance numeric;
begin
  select * into e from public.employees x where x.id in (select private.my_employee_ids()) for update;
  if not found or e.date_of_leaving < v_today - 1 then raise exception 'Only employees can mark attendance' using errcode = '42501'; end if;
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
  from public.outlets x where x.id in (select private.work_outlets_on(e.id, v_date))
  order by 3 nulls last, (x.id = private.work_outlet_on(e.id, v_date)) desc limit 1;
  v_distance := o.distance;
  v_reason := case
    when p_latitude is null or p_longitude is null or p_accuracy_m is null then 'no_location'
    when v_distance is null then 'outlet_not_set'
    when p_accuracy_m > st.review_accuracy_m then 'weak_gps'
    when v_distance - least(p_accuracy_m, 100) > o.radius_m then 'outside_area' end;

  insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, latitude, longitude,
    accuracy_m, distance_m, photo_path, review_status, review_reason, recorded_by)
  values (e.organisation_id, e.id, o.id, v_date, p_kind, v_at, 'web', p_latitude, p_longitude, case when p_accuracy_m is not null then least(p_accuracy_m, 9999999) end, v_distance,
    p_photo_path, case when v_reason is null then 'ok' else 'needs_review' end, v_reason, (select auth.uid()));
  perform private.compute_attendance(e.id, v_date, v_date);
  return query select o.id, v_at, case when v_reason is null then 'ok' else 'needs_review' end, v_reason;
end $$;

create function public.supervisor_mark_attendance(p_employee_id uuid, p_kind text, p_at timestamptz, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  e      public.employees;
  v_day  date := (p_at at time zone 'Asia/Kolkata')::date;
  v_date date;
begin
  -- Someone at the outlet that day or the evening before; then exactly the day the mark belongs to.
  if not exists (select 1 from private.work_outlets_on(p_employee_id, v_day) w where w in (select private.role_outlet_ids('{supervisor}'))) then
    v_day := v_day - 1;
  end if;
  e := private.employee_for_attendance(p_employee_id, v_day, '{supervisor}');
  if p_kind is null or p_kind not in ('in', 'out') then raise exception 'Choose in or out'; end if;
  if p_at > private.mark_time() then raise exception 'That time hasn''t come yet'; end if;
  if coalesce(trim(p_note), '') = '' then raise exception 'Say why you are marking for them'; end if;
  v_date := private.mark_work_date(e.id, p_kind, p_at);
  if v_date <> v_day then e := private.employee_for_attendance(p_employee_id, v_date, '{supervisor}'); end if;
  perform private.check_attendance_date(v_date);
  if v_date < e.date_of_joining or v_date > e.date_of_leaving then raise exception '% didn''t work here then', e.full_name; end if;
  perform private.hold_attendance(e.id, v_date, v_date);
  insert into public.attendance_marks (organisation_id, employee_id, outlet_id, work_date, kind, marked_at, source, review_status, recorded_by, note)
  values (e.organisation_id, e.id,
          (select w from private.work_outlets_on(e.id, v_date) w where w in (select private.role_outlet_ids('{supervisor}'))
           order by (w = private.work_outlet_on(e.id, v_date)) desc limit 1),
          v_date, p_kind, p_at, 'supervisor', 'ok', (select auth.uid()), trim(p_note));
  perform private.compute_attendance(e.id, v_date, v_date);
end $$;

create function public.review_mark(p_mark_id uuid, p_approve boolean, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare m public.attendance_marks;
begin
  select * into m from public.attendance_marks where id = p_mark_id;
  if not found or m.outlet_id not in (select private.role_outlet_ids('{supervisor}')) then
    raise exception 'This mark isn''t from one of your outlets' using errcode = '42501';
  end if;
  perform 1 from public.employees x where x.id = m.employee_id for update;
  if exists (select 1 from public.employees x where x.id = m.employee_id and x.user_id = (select auth.uid())) then
    raise exception 'You can''t review your own marks' using errcode = '42501';
  end if;
  if m.review_reason is null then raise exception 'This mark doesn''t need a review'; end if;
  if p_approve is null then raise exception 'Approve it or reject it'; end if;
  if not p_approve and coalesce(trim(p_reason), '') = '' then raise exception 'Say why it is rejected'; end if;
  perform private.hold_attendance(m.employee_id, m.work_date, m.work_date);
  update public.attendance_marks set review_status = case when p_approve then 'approved' else 'rejected' end,
    review_note = nullif(trim(p_reason), ''), reviewed_by = (select auth.uid()), reviewed_at = now() where id = m.id;
  perform private.compute_attendance(m.employee_id, m.work_date, m.work_date);
end $$;

-- Sets what a day counts as, over the marks. An empty status goes back to what the marks say.
create function public.correct_attendance_day(p_employee_id uuid, p_date date, p_status text, p_first_in timestamptz, p_last_out timestamptz, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  e        public.employees;
  v_payroll boolean;
  v_before jsonb;
begin
  e := private.employee_for_attendance(p_employee_id, p_date, '{supervisor}');
  perform private.check_attendance_date(p_date);
  if p_date > private.today_in_india() then raise exception 'That day hasn''t come yet'; end if;
  if p_date < e.date_of_joining or p_date > e.date_of_leaving then raise exception '% didn''t work here then', e.full_name; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give the reason'; end if;
  if (p_first_in is null) <> (p_last_out is null) or p_last_out <= p_first_in then raise exception 'Give both times, the "out" after the "in"'; end if;
  if (p_first_in at time zone 'Asia/Kolkata')::date not between p_date and p_date + 1 or p_last_out > p_first_in + interval '24 hours' then
    raise exception 'The times don''t belong to this day';
  end if;
  v_payroll := e.organisation_id in (select private.payroll_organisation_ids());
  if not v_payroll and (coalesce(p_status, '') in ('paid_leave', 'unpaid_leave')
       or (p_status = 'absent' and exists (
             select 1 from public.leave_requests l where l.employee_id = e.id and l.status = 'approved' and p_date between l.from_date and l.to_date))
       or exists (select 1 from public.attendance_corrections c where c.employee_id = e.id and c.work_date = p_date
                  and c.status in ('paid_leave', 'unpaid_leave'))) then
    raise exception 'Only the owner or payroll can decide leave' using errcode = '42501';
  end if;
  perform private.hold_attendance(e.id, p_date, p_date);
  select to_jsonb(a) into v_before from public.attendance_days a where a.employee_id = e.id and a.work_date = p_date;
  delete from public.attendance_corrections where employee_id = e.id and work_date = p_date;
  if p_status is not null then
    insert into public.attendance_corrections (organisation_id, employee_id, work_date, status, first_in, last_out, reason, corrected_by)
    values (e.organisation_id, e.id, p_date, p_status, p_first_in, p_last_out, trim(p_reason), (select auth.uid()));
  end if;
  perform private.compute_attendance(e.id, p_date, p_date);
  insert into public.attendance_day_changes (organisation_id, employee_id, work_date, before, after, reason, changed_by)
  values (e.organisation_id, e.id, p_date, v_before,
          (select to_jsonb(a) from public.attendance_days a where a.employee_id = e.id and a.work_date = p_date), trim(p_reason), (select auth.uid()));
end $$;

-- ---------------------------------------------------------------------------
-- Overtime: managers, payroll and the owner request it; payroll and the owner decide
-- ---------------------------------------------------------------------------
create function public.request_ot(p_employee_id uuid, p_date date, p_minutes integer, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  e    public.employees;
  v_id uuid;
begin
  e := private.employee_for_attendance(p_employee_id, p_date, '{manager}');
  perform private.check_attendance_date(p_date);
  if p_date > private.today_in_india() + 31 then raise exception 'Choose a date in the next month'; end if;
  if p_date < e.date_of_joining or p_date > e.date_of_leaving then raise exception '% doesn''t work here then', e.full_name; end if;
  if p_minutes is null or p_minutes not between 1 and 960 then raise exception 'Overtime is between 1 minute and 16 hours'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give the reason'; end if;
  if exists (select 1 from public.ot_requests o where o.employee_id = e.id and o.work_date = p_date and o.status in ('requested', 'approved')) then
    raise exception 'There is already an overtime request for % on %', e.full_name, to_char(p_date, 'DD Mon YYYY');
  end if;
  perform private.hold_attendance(e.id, p_date, p_date);
  insert into public.ot_requests (organisation_id, employee_id, outlet_id, work_date, minutes, reason, requested_by)
  values (e.organisation_id, e.id, private.work_outlet_on(e.id, p_date), p_date, p_minutes, trim(p_reason), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

-- The caller must run payroll there, and the request must not be their own.
create function private.assert_can_decide(p_organisation_id uuid, p_employee_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_organisation_id is null or p_organisation_id not in (select private.payroll_organisation_ids()) then
    raise exception 'Only the owner or payroll can decide this' using errcode = '42501';
  end if;
  perform 1 from public.employees x where x.id = p_employee_id for update;
  if exists (select 1 from public.employees x where x.id = p_employee_id and x.user_id = (select auth.uid())) then
    raise exception 'You can''t decide your own request' using errcode = '42501';
  end if;
end $$;

create function public.decide_ot(p_id uuid, p_approve boolean, p_minutes integer, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.ot_requests;
begin
  select * into o from public.ot_requests where id = p_id;
  perform private.assert_can_decide(o.organisation_id, o.employee_id);
  select * into o from public.ot_requests where id = p_id for update;
  if o.status = 'cancelled' then raise exception 'This request was cancelled'; end if;
  if p_approve is null then raise exception 'Approve it or reject it'; end if;
  if p_approve and coalesce(p_minutes, o.minutes) not between 1 and 960 then raise exception 'Overtime is between 1 minute and 16 hours'; end if;
  if p_approve and exists (select 1 from public.ot_requests x where x.employee_id = o.employee_id and x.work_date = o.work_date
                           and x.id <> o.id and x.status in ('requested', 'approved')) then
    raise exception 'There is a newer request for this day';
  end if;
  if p_approve or o.status = 'approved' then   -- refusing a waiting request changes no day
    perform private.hold_attendance(o.employee_id, o.work_date, o.work_date);
  end if;
  update public.ot_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_minutes = case when p_approve then coalesce(p_minutes, minutes) end, decision_note = nullif(trim(p_note), ''),
    decided_by = (select auth.uid()), decided_at = now() where id = p_id;
  perform private.compute_attendance(o.employee_id, o.work_date, o.work_date);
end $$;

create function public.cancel_ot(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.ot_requests;
begin
  select * into o from public.ot_requests where id = p_id for update;
  if not found or not (o.requested_by = (select auth.uid()) and o.outlet_id in (select private.role_outlet_ids('{manager}'))
                       or o.organisation_id in (select private.payroll_organisation_ids())) then
    raise exception 'You can cancel only your own requests' using errcode = '42501';
  end if;
  if o.status <> 'requested' then raise exception 'This request is already %', o.status; end if;
  update public.ot_requests set status = 'cancelled' where id = p_id;
end $$;

-- ---------------------------------------------------------------------------
-- Leave: employees request it for themselves; payroll and the owner decide, paid or unpaid
-- ---------------------------------------------------------------------------
create function private.add_leave(p_employee_id uuid, p_from date, p_to date, p_reason text, p_paid boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  e    public.employees;
  v_id uuid;
begin
  select * into e from public.employees where id = p_employee_id for update;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Give the first and last day'; end if;
  perform private.check_attendance_date(p_from);
  if p_to - p_from > 89 then raise exception 'Leave can be at most 90 days'; end if;
  if p_from < e.date_of_joining or p_to > e.date_of_leaving then raise exception 'The leave must be between joining and leaving'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give the reason'; end if;
  if exists (select 1 from public.leave_requests l where l.employee_id = e.id and l.status in ('requested', 'approved')
             and l.from_date <= p_to and l.to_date >= p_from) then
    raise exception 'There is already leave on some of these days';
  end if;
  perform private.hold_attendance(e.id, p_from, p_to);
  insert into public.leave_requests (organisation_id, employee_id, outlet_id, from_date, to_date, reason, requested_by, status, is_paid, decided_by, decided_at)
  values (e.organisation_id, e.id, private.home_outlet_on(e.id, p_from), p_from, p_to, trim(p_reason), (select auth.uid()),
          case when p_paid is null then 'requested' else 'approved' end, p_paid,
          case when p_paid is not null then (select auth.uid()) end, case when p_paid is not null then now() end)
  returning id into v_id;
  if p_paid is not null then perform private.compute_attendance(e.id, p_from, p_to); end if;
  return v_id;
end $$;

create function public.request_leave(p_from date, p_to date, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_employee uuid := (select private.my_employee_ids() limit 1);
begin
  if v_employee is null then raise exception 'Only employees can request leave' using errcode = '42501'; end if;
  return private.add_leave(v_employee, p_from, p_to, p_reason, null);
end $$;

-- For people without a login.
create function public.record_leave(p_employee_id uuid, p_from date, p_to date, p_paid boolean, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  perform private.assert_can_decide((select e.organisation_id from public.employees e where e.id = p_employee_id), p_employee_id);
  if p_paid is null then raise exception 'Choose paid or unpaid'; end if;
  return private.add_leave(p_employee_id, p_from, p_to, p_reason, p_paid);
end $$;

create function public.decide_leave(p_id uuid, p_approve boolean, p_paid boolean, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare l public.leave_requests;
begin
  select * into l from public.leave_requests where id = p_id;
  perform private.assert_can_decide(l.organisation_id, l.employee_id);
  select * into l from public.leave_requests where id = p_id for update;
  if l.status = 'cancelled' then raise exception 'This request was cancelled'; end if;
  if p_approve is null then raise exception 'Approve it or reject it'; end if;
  if p_approve and p_paid is null then raise exception 'Choose paid or unpaid'; end if;
  if p_approve and exists (select 1 from public.leave_requests x where x.employee_id = l.employee_id and x.id <> l.id
       and x.status in ('requested', 'approved') and x.from_date <= l.to_date and x.to_date >= l.from_date) then
    raise exception 'There is already leave on some of these days';
  end if;
  -- Refusing a waiting request changes no day. Approving one changes only the days still open.
  if l.status = 'approved' or (p_approve and not exists (
       select 1 from generate_series(l.from_date::timestamp, l.to_date::timestamp, interval '1 day') g where not private.attendance_frozen(l.employee_id, g::date))) then
    perform private.hold_attendance(l.employee_id, l.from_date, l.to_date);
  end if;
  update public.leave_requests set status = case when p_approve then 'approved' else 'rejected' end, is_paid = case when p_approve then p_paid end,
    decision_note = nullif(trim(p_note), ''), decided_by = (select auth.uid()), decided_at = now() where id = p_id;
  perform private.compute_attendance(l.employee_id, l.from_date, l.to_date);
end $$;

-- An employee takes back a request nobody has decided. The owner or payroll can also cancel approved leave.
create function public.cancel_leave(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  l         public.leave_requests;
  v_payroll boolean;
begin
  select * into l from public.leave_requests where id = p_id;
  v_payroll := l.organisation_id in (select private.payroll_organisation_ids());
  if v_payroll then
    perform private.assert_can_decide(l.organisation_id, l.employee_id);
  elsif l.employee_id is null or l.employee_id not in (select private.my_employee_ids()) then
    raise exception 'You can cancel only your own requests' using errcode = '42501';
  end if;
  perform 1 from public.employees x where x.id = l.employee_id for update;
  select * into l from public.leave_requests where id = p_id for update;
  if l.status <> 'requested' and not (v_payroll and l.status = 'approved') then
    raise exception 'This request is already %', l.status;
  end if;
  if l.status = 'approved' then perform private.hold_attendance(l.employee_id, l.from_date, l.to_date); end if;
  update public.leave_requests set status = 'cancelled' where id = p_id;
  perform private.compute_attendance(l.employee_id, l.from_date, l.to_date);
end $$;

-- ---------------------------------------------------------------------------
-- Into payroll
-- ---------------------------------------------------------------------------
-- start: made with the payslip · attendance: from the days · manual: typed in or uploaded, and kept
alter table public.payslip_worked_days add column source text not null default 'manual' check (source in ('start', 'attendance', 'manual'));
alter table public.payslip_worked_days alter column source set default 'start';

-- How many days of the month the person worked here, and how many of those without a shift.
create function private.shift_days(p_employee_id uuid, p_month date)
returns table (employed integer, without_shift integer)
language sql stable security definer set search_path = '' as $$
  select count(*)::integer, count(*) filter (where private.shift_on(e.id, g::date) is null)::integer
  from public.employees e
  cross join lateral generate_series(greatest(p_month, e.date_of_joining)::timestamp, least(private.month_end(p_month), e.date_of_leaving)::timestamp, interval '1 day') g
  where e.id = p_employee_id;
$$;

create function private.approved_ot_minutes(p_employee_id uuid, p_month date)
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce(sum(o.decided_minutes), 0)::integer from public.ot_requests o
  where o.employee_id = p_employee_id and o.status = 'approved' and o.work_date between p_month and private.month_end(p_month);
$$;

-- Unpaid days for a month. No row when the person had no shift in it. Coming in for a few hours never costs more than
-- staying at home: a short day on a day off that is paid anyway loses nothing.
create function private.attendance_month(p_employee_id uuid, p_month date, p_pay_basis text)
returns table (lop numeric)
language sql stable security definer set search_path = '' as $$
  select x.away + coalesce(sum(case
           when a.status in ('absent', 'unpaid_leave') then 1
           when a.status = 'half_day' and a.on_off_day and (p_pay_basis <> 'daily' or (st.daily_paid_holidays and exists (
             select 1 from public.holidays h where h.organisation_id = a.organisation_id and h.holiday_date = a.work_date
             and (h.outlet_id is null or h.outlet_id = a.outlet_id)))) then 0
           when a.status = 'half_day' then 0.5
           when p_pay_basis = 'daily' and a.status = 'weekly_off' then 1
           when p_pay_basis = 'daily' and a.status = 'holiday' and not st.daily_paid_holidays then 1
           else 0 end), 0)
  from public.employees e
  join public.organisation_settings st on st.organisation_id = e.organisation_id
  cross join lateral (select greatest(0, e.date_of_joining - p_month)
         + greatest(0, private.month_end(p_month) - coalesce(e.date_of_leaving, private.month_end(p_month))) as away) x
  left join public.attendance_days a on a.employee_id = e.id and a.work_date between p_month and private.month_end(p_month) and a.shift_id is not null
  where e.id = p_employee_id and exists (select 1 from private.shift_days(p_employee_id, p_month) d where d.employed > d.without_shift)
  group by x.away;
$$;

create function private.pull_attendance(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  p     record;
  v_lop numeric;
begin
  for p in select s.id, s.employee_id, s.period_month, c.pay_basis, o.ot_in_payroll,
             coalesce(o.attendance_from <= s.period_month, false) as uses_attendance
           from public.payslips s join public.employee_contracts c on c.id = s.contract_id
           join public.organisation_settings o on o.organisation_id = s.organisation_id
           where s.run_id = p_run_id order by s.employee_id loop
    v_lop := null;
    if p.uses_attendance then
      perform private.compute_attendance(p.employee_id, p.period_month, private.month_end(p.period_month));
      select m.lop into v_lop from private.attendance_month(p.employee_id, p.period_month, p.pay_basis) m;
    end if;
    if v_lop is not null then
      update public.payslip_worked_days w set source = 'attendance', days = v_lop
      where w.payslip_id = p.id and w.code = 'LOP' and w.source <> 'manual';
    else   -- no shift, or attendance was switched off again: back to what the payslip started with
      update public.payslip_worked_days w set source = 'start',
        days = (select greatest(0, e.date_of_joining - p.period_month)
          + greatest(0, private.month_end(p.period_month) - coalesce(e.date_of_leaving, private.month_end(p.period_month)))
          from public.employees e where e.id = p.employee_id)
      where w.payslip_id = p.id and w.code = 'LOP' and w.source = 'attendance';
    end if;
    -- overtime is approved for people without a shift too
    update public.payslip_worked_days w set source = case when p.uses_attendance and (p.ot_in_payroll or v_lop is not null) then 'attendance' else 'start' end,
      hours = case when p.uses_attendance and p.ot_in_payroll then round(private.approved_ot_minutes(p.employee_id, p.period_month) / 60.0, 2) else 0 end
    where w.payslip_id = p.id and w.code = 'OT_HOURS' and (w.source = 'attendance' or (w.source = 'start' and p.uses_attendance));
  end loop;
end $$;

alter function public.calculate_payroll_run(uuid) rename to calculate_run;
alter function public.calculate_run(uuid) set schema private;
create function public.calculate_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id for update;
  if v_run.status in ('draft', 'calculated') then
    perform private.assert_payroll_access(v_run.organisation_id);
    perform private.pull_attendance(p_run_id);
  end if;
  perform private.calculate_run(p_run_id);   -- checks access and status
end $$;

-- What is still waiting for the people in a payroll that take their days from attendance.
create function private.attendance_waiting(p_run_id uuid)
returns table (payslip_id uuid, kind text, n integer)
language sql stable security definer set search_path = '' as $$
  with slips as (
    select p.id, p.employee_id, p.period_month from public.payslips p
    where p.run_id = p_run_id and exists (select 1 from public.payslip_worked_days w where w.payslip_id = p.id and w.source = 'attendance'))
  select s.id, 'marks', count(*)::integer from slips s join public.attendance_marks m on m.employee_id = s.employee_id
    and m.review_status = 'needs_review' and m.work_date between s.period_month and private.month_end(s.period_month) group by s.id
  union all
  select s.id, 'overtime', count(*)::integer from slips s join public.ot_requests o on o.employee_id = s.employee_id
    and o.status = 'requested' and o.work_date between s.period_month and private.month_end(s.period_month) group by s.id
  union all
  select s.id, 'leave', count(*)::integer from slips s join public.leave_requests l on l.employee_id = s.employee_id
    and l.status = 'requested' and l.from_date <= private.month_end(s.period_month) and l.to_date >= s.period_month group by s.id;
$$;

alter function public.approve_payroll_run(uuid) rename to approve_run;
alter function public.approve_run(uuid) set schema private;
create function public.approve_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  v_end date;
  v_n   integer;
begin
  perform private.approve_run(p_run_id);     -- checks access; the payroll stays locked against changes until this ends
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not exists (select 1 from public.payslips p join public.payslip_worked_days w on w.payslip_id = p.id
                 where p.run_id = p_run_id and w.source = 'attendance') then return; end if;
  v_end := private.month_end(v_run.period_month);
  if private.today_in_india() <= v_end then
    raise exception '% isn''t over yet. This payroll uses attendance, so it can be approved from %.',
      to_char(v_end, 'FMMonth YYYY'), to_char(v_end + 1, 'DD Mon YYYY');
  end if;
  if (v_run.calculated_at at time zone 'Asia/Kolkata')::date <= v_end then
    raise exception 'Calculate the payroll again, now that the month is over';
  end if;
  select sum(w.n) into v_n from private.attendance_waiting(p_run_id) w;
  if v_n > 0 then
    raise exception 'Marks or requests still waiting for this month: %. Approve or reject them first.', v_n;
  end if;
end $$;

-- For the payroll page: what is waiting, who has no shift, days with no "out", and who has typed-in days.
create function public.payroll_attendance_notes(p_run_id uuid)
returns table (payslip_id uuid, kind text, n integer)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if not exists (select 1 from public.organisation_settings o where o.organisation_id = v_run.organisation_id
                 and o.attendance_from <= v_run.period_month) then return; end if;
  return query
  select w.payslip_id, w.kind, w.n from private.attendance_waiting(p_run_id) w
  union all
  select p.id, 'no_out', count(*)::integer from public.payslips p join public.attendance_days a on a.employee_id = p.employee_id and a.no_out
    and a.work_date between p.period_month and private.month_end(p.period_month) where p.run_id = p_run_id group by p.id
  union all
  select p.id, 'typed', 1 from public.payslips p join public.payslip_worked_days w on w.payslip_id = p.id and w.code = 'LOP' and w.source = 'manual'
    where p.run_id = p_run_id
  union all
  select p.id, 'part_shift', d.without_shift from public.payslips p cross join lateral private.shift_days(p.employee_id, p.period_month) d
    where p.run_id = p_run_id and d.without_shift between 1 and d.employed - 1
      and exists (select 1 from public.payslip_worked_days w where w.payslip_id = p.id and w.code = 'LOP' and w.source = 'attendance')
  union all
  select p.id, 'no_shift', 1 from public.payslips p join public.payslip_worked_days w on w.payslip_id = p.id and w.code = 'LOP' and w.source = 'start'
    where p.run_id = p_run_id;
end $$;

-- Drops typed-in days and hours; the next calculation takes them from attendance.
create function public.use_attendance(p_payslip_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_ps public.payslips;
begin
  select * into v_ps from public.payslips where id = p_payslip_id;
  if not found then raise exception 'Payslip not found'; end if;
  perform private.assert_payroll_access(v_ps.organisation_id);
  perform private.check_payroll_run_open(v_ps.run_id);
  if exists (select 1 from private.shift_days(v_ps.employee_id, v_ps.period_month) d where d.employed = d.without_shift) then
    raise exception 'This person has no shift this month, so their unpaid days are typed in';
  end if;
  update public.payslip_worked_days set source = 'attendance' where payslip_id = p_payslip_id and source = 'manual';
end $$;

-- Replaces the payroll window's version: a typed-in value that differs from attendance is kept as typed.
create or replace function public.save_payslip_entries(
  p_payslip_id uuid,
  p_lop_days   numeric,
  p_ot_hours   numeric,
  p_inputs     jsonb      -- {"INCENTIVE": 1500, "MEALS": 600}; 0 or null removes the amount
) returns void language plpgsql security definer set search_path = '' as $$
declare
  v_ps  public.payslips;
  k     text;
  val   jsonb;
  v_amt numeric;
begin
  select * into v_ps from public.payslips where id = p_payslip_id;
  if not found then raise exception 'Payslip not found'; end if;
  perform private.assert_payroll_access(v_ps.organisation_id);
  perform private.check_payroll_run_open(v_ps.run_id);
  if coalesce(p_lop_days, 0) < 0 or coalesce(p_lop_days, 0) > v_ps.month_days then
    raise exception 'Unpaid days must be between 0 and %', v_ps.month_days;
  end if;
  if coalesce(p_ot_hours, 0) < 0 then raise exception 'Overtime hours can''t be negative'; end if;

  insert into public.payslip_worked_days as w (payslip_id, organisation_id, code, days, hours, source) values
    (p_payslip_id, v_ps.organisation_id, 'LOP', coalesce(p_lop_days, 0), 0, 'manual'),
    (p_payslip_id, v_ps.organisation_id, 'OT_HOURS', 0, coalesce(p_ot_hours, 0), 'manual')
  on conflict (payslip_id, code) do update set days = excluded.days, hours = excluded.hours,
    source = case when (w.days, w.hours) = (excluded.days, excluded.hours) then w.source else 'manual' end;

  for k, val in select * from jsonb_each(coalesce(p_inputs, '{}'::jsonb)) loop
    v_amt := case when jsonb_typeof(val) = 'number' then (val #>> '{}')::numeric else null end;
    if v_amt is null or v_amt = 0 then
      delete from public.payslip_inputs where payslip_id = p_payslip_id and code = upper(k);
    else
      insert into public.payslip_inputs (payslip_id, organisation_id, code, amount)
      values (p_payslip_id, v_ps.organisation_id, upper(k), v_amt)
      on conflict (payslip_id, code) do update set amount = excluded.amount;
    end if;
  end loop;
end $$;

create or replace function public.import_attendance(p_run_id uuid, p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  m     record;
  v_lop numeric;
  v_ot  numeric;
  n     integer := 0;
begin
  for m in select * from private.run_payslip_map(p_run_id, p_rows) loop
    v_lop := coalesce(nullif(trim(m.row_data ->> 'lop_days'), '')::numeric, 0);
    v_ot  := coalesce(nullif(trim(m.row_data ->> 'ot_hours'), '')::numeric, 0);
    if v_lop < 0 or v_lop > m.month_days then
      raise exception '%: unpaid days must be between 0 and %', m.employee_no, m.month_days;
    end if;
    if v_ot < 0 then raise exception '%: overtime hours can''t be negative', m.employee_no; end if;
    insert into public.payslip_worked_days as w (payslip_id, organisation_id, code, days, hours, source) values
      (m.payslip_id, m.organisation_id, 'LOP', v_lop, 0, 'manual'),
      (m.payslip_id, m.organisation_id, 'OT_HOURS', 0, v_ot, 'manual')
    on conflict (payslip_id, code) do update set days = excluded.days, hours = excluded.hours, source = 'manual';
    n := n + 1;
  end loop;
  return n;
end $$;

-- Overtime to pay separately, or to check against the payslips.
create function public.overtime_report(p_organisation_id uuid, p_month date)
returns table (employee_id uuid, employee_no text, full_name text, outlet_id uuid, ot_minutes integer, extra_days integer, hourly_rate numeric, amount numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_from date := date_trunc('month', p_month::timestamp)::date;
  v_to   date := private.month_end(p_month);
begin
  perform private.assert_payroll_access(p_organisation_id);
  return query
  select e.id, e.employee_no, e.full_name, private.home_outlet_on(e.id, least(v_to, e.date_of_leaving)), t.ot, t.extra,
         round(r.rate, 2), round(r.rate * t.ot / 60, 2)
  from (select x.id, private.approved_ot_minutes(x.id, v_from) as ot,
               (select count(*)::integer from public.attendance_days a where a.employee_id = x.id and a.on_off_day and a.work_date between v_from and v_to) as extra
        from public.employees x where x.organisation_id = p_organisation_id) t
  join public.employees e on e.id = t.id and (t.ot > 0 or t.extra > 0)
  left join lateral (select c.id, c.structure_id from public.employee_contracts c
                     where c.employee_id = e.id and c.effective_from <= v_to and (c.effective_to is null or c.effective_to >= v_from)
                     order by c.effective_from desc limit 1) c on true
  left join lateral (
    select (select coalesce(sum(cc.amount), 0) from public.contract_components cc where cc.contract_id = c.id and cc.rule_code = any (s.base_codes))
           / s.unit_divisor * s.percent_value / 100 as rate
    from public.salary_rules s join public.structure_versions v on v.id = s.version_id and v.status = 'active'
    where v.structure_id = c.structure_id and s.amount_type = 'per_unit' and s.input_code = 'OT_HOURS' order by s.sequence limit 1) r on true
  order by e.employee_no;
end $$;

-- Replaces the transfers version: a payslip that uses attendance is shared out by the days worked at each outlet.
create or replace function public.labour_cost_by_outlet(p_organisation_id uuid, p_month date)
returns table (outlet_id uuid, payslips integer, gross numeric, employer_cost numeric, is_final boolean)
language sql stable set search_path = '' as $$
  with slips as (
    select p.id, p.employee_id, p.outlet_id, p.period_month, p.gross, p.employer_cost, r.status in ('approved', 'locked') as is_final,
           exists (select 1 from public.payslip_worked_days w where w.payslip_id = p.id and w.code = 'LOP' and w.source = 'attendance') as by_days
    from public.payslips p join public.payroll_runs r on r.id = p.run_id
    where p.organisation_id = p_organisation_id and p.period_month = date_trunc('month', p_month::timestamp)::date),
  worked as (
    select s.id, a.outlet_id, sum(case a.status when 'half_day' then 0.5 else 1 end) as days
    from slips s join public.attendance_days a on a.employee_id = s.employee_id and a.status in ('present', 'half_day')
      and a.work_date between s.period_month and (s.period_month + interval '1 month' - interval '1 day')::date
    where s.by_days group by s.id, a.outlet_id),
  parts as (
    select s.*, coalesce(w.outlet_id, s.outlet_id) as at_outlet, coalesce(w.days / sum(w.days) over (partition by s.id), 1) as share,
           row_number() over (partition by s.id order by w.days desc, w.outlet_id) as n
    from slips s left join worked w on w.id = s.id),
  money as (   -- the outlet with most days takes the rounding, so the parts add up to the payslip
    select x.at_outlet, x.id, x.is_final,
      case when x.n > 1 then round(x.gross * x.share, 2) else x.gross - coalesce(sum(round(x.gross * x.share, 2)) filter (where x.n > 1) over (partition by x.id), 0) end as gross,
      case when x.n > 1 then round(x.employer_cost * x.share, 2) else x.employer_cost - coalesce(sum(round(x.employer_cost * x.share, 2)) filter (where x.n > 1) over (partition by x.id), 0) end as employer_cost
    from parts x)
  select m.at_outlet, count(*)::integer, sum(m.gross), sum(m.employer_cost), bool_and(m.is_final) from money m group by m.at_outlet;
$$;

-- The notice someone agreed to said nothing about photos, so they read it again.
create function private.photos_switched_on()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.employees set attendance_consent_at = null where organisation_id = new.organisation_id and attendance_consent_at is not null;
  return new;
end $$;
create trigger photos_switched_on after update on public.organisation_settings for each row
  when (new.photo_required and not old.photo_required) execute function private.photos_switched_on();

-- Changing how attendance reaches pay makes payrolls that aren't approved out of date.
create function private.attendance_settings_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform private.mark_payrolls_stale(new.organisation_id, null, '2000-01-01');
  return new;
end $$;
create trigger attendance_settings_changed after update on public.organisation_settings for each row
  when ((old.attendance_from, old.daily_paid_holidays, old.ot_in_payroll) is distinct from (new.attendance_from, new.daily_paid_holidays, new.ot_in_payroll))
  execute function private.attendance_settings_changed();

-- ---------------------------------------------------------------------------
-- Row-level security and privileges: these tables are only read from the app
-- ---------------------------------------------------------------------------
alter table public.shifts                 enable row level security;
alter table public.employee_schedules     enable row level security;
alter table public.off_days               enable row level security;
alter table public.holidays               enable row level security;
alter table public.attendance_marks       enable row level security;
alter table public.attendance_corrections enable row level security;
alter table public.attendance_day_changes enable row level security;
alter table public.attendance_days        enable row level security;
alter table public.ot_requests            enable row level security;
alter table public.leave_requests         enable row level security;
revoke all on public.shifts, public.employee_schedules, public.off_days, public.holidays, public.attendance_marks, public.attendance_corrections,
  public.attendance_day_changes, public.attendance_days, public.ot_requests, public.leave_requests from anon, authenticated;
grant select on public.shifts, public.employee_schedules, public.off_days, public.holidays, public.attendance_marks, public.attendance_corrections,
  public.attendance_day_changes, public.attendance_days, public.ot_requests, public.leave_requests to authenticated;
grant update (attendance_from, photo_required, review_accuracy_m, daily_paid_holidays, ot_in_payroll) on public.organisation_settings to authenticated;
grant insert (latitude, longitude, radius_m), update (latitude, longitude, radius_m) on public.outlets to authenticated;

create policy shifts_select on public.shifts for select to authenticated using (organisation_id in (select private.my_organisation_ids()));
create policy holidays_select on public.holidays for select to authenticated using (organisation_id in (select private.my_organisation_ids()));
create policy employee_schedules_select on public.employee_schedules for select to authenticated
  using (employee_id in (select private.attendance_employee_ids()) or employee_id in (select private.my_employee_ids()));
create policy off_days_select on public.off_days for select to authenticated
  using (employee_id in (select private.attendance_employee_ids()) or employee_id in (select private.my_employee_ids()));
create policy attendance_marks_select on public.attendance_marks for select to authenticated
  using (outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or employee_id in (select private.my_employee_ids()));
create policy attendance_days_select on public.attendance_days for select to authenticated
  using (outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or employee_id in (select private.my_employee_ids()));
create policy attendance_corrections_select on public.attendance_corrections for select to authenticated
  using (employee_id in (select private.attendance_employee_ids()));
create policy attendance_day_changes_select on public.attendance_day_changes for select to authenticated
  using (employee_id in (select private.attendance_employee_ids()));
create policy ot_requests_select on public.ot_requests for select to authenticated
  using (outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or employee_id in (select private.my_employee_ids()));
create policy leave_requests_select on public.leave_requests for select to authenticated
  using (outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or employee_id in (select private.my_employee_ids()));

-- Photos are at <organisation_id>/<employee_id>/<yyyy-mm>/<name>.jpg. Nobody changes or deletes one from the app.
create policy attendance_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'attendance-photos' and exists (
    select 1 from public.employees e where e.id in (select private.my_employee_ids()) and e.attendance_consent_at is not null
      and storage.objects.name ~ ('^' || e.organisation_id::text || '/' || e.id::text || '/[0-9]{4}-[0-9]{2}/[0-9a-f-]{36}[.]jpg$')));
create policy attendance_photos_select on storage.objects for select to authenticated
  using (bucket_id = 'attendance-photos' and (
    (storage.foldername(name))[2] in (select i::text from private.my_employee_ids() i)
    or exists (select 1 from public.attendance_marks m where m.photo_path = storage.objects.name
               and m.outlet_id in (select private.role_outlet_ids('{supervisor}')))));

revoke execute on all functions in schema private from public, anon;
revoke execute on function
  private.mark_time(), private.distance_m(numeric, numeric, numeric, numeric), private.work_outlets_on(uuid, date), private.work_outlet_on(uuid, date),
  private.employee_for_attendance(uuid, date, text[]), private.check_attendance_date(date), private.attendance_frozen(uuid, date),
  private.lock_attendance(uuid, date, date), private.hold_attendance(uuid, date, date), private.compute_attendance(uuid, date, date),
  private.close_attendance_day(), private.attendance_moved(), private.attendance_dates_changed(), private.assert_outlet_planning(uuid, uuid),
  private.holiday_changed(uuid, date), private.check_holiday_date(uuid, date), private.mark_work_date(uuid, text, timestamptz),
  private.assert_can_decide(uuid, uuid), private.add_leave(uuid, date, date, text, boolean), private.attendance_month(uuid, date, text),
  private.pull_attendance(uuid), private.calculate_run(uuid), private.attendance_waiting(uuid), private.approve_run(uuid), private.attendance_settings_changed(),
  private.shift_on(uuid, date), private.shift_days(uuid, date), private.approved_ot_minutes(uuid, date), private.photos_switched_on()
from authenticated;
grant execute on function private.role_outlet_ids(text[]), private.attendance_employee_ids() to authenticated;

do $$ declare f text; begin
  foreach f in array array[
    'save_shift(uuid, uuid, uuid, text, time, time, integer, integer, integer, boolean)', 'set_schedule(uuid, uuid, date, integer)',
    'set_week_off(uuid, date, date)', 'save_holiday(uuid, uuid, date, text)', 'delete_holiday(uuid)', 'attendance_staff(uuid, date, date)',
    'give_attendance_consent()', 'mark_attendance(text, numeric, numeric, numeric, text)', 'supervisor_mark_attendance(uuid, text, timestamptz, text)',
    'review_mark(uuid, boolean, text)', 'correct_attendance_day(uuid, date, text, timestamptz, timestamptz, text)',
    'request_ot(uuid, date, integer, text)', 'decide_ot(uuid, boolean, integer, text)', 'cancel_ot(uuid)', 'request_leave(date, date, text)',
    'record_leave(uuid, date, date, boolean, text)', 'decide_leave(uuid, boolean, boolean, text)', 'cancel_leave(uuid)',
    'calculate_payroll_run(uuid)', 'approve_payroll_run(uuid)', 'payroll_attendance_notes(uuid)', 'use_attendance(uuid)', 'overtime_report(uuid, date)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
