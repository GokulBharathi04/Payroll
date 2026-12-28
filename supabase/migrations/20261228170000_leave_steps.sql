-- Leave in two steps: the outlet's manager or supervisor first, then payroll or the owner, who say paid or unpaid.
-- Supervisors can request overtime for their outlets, as managers do.

-- A request stays 'requested' through the first step. 'waiting' means something only while it is requested: whether
-- the outlet still has to answer is worked out each time (private.leave_approvers), so nothing waits for someone who left.
alter table public.leave_requests
  add column outlet_step      text not null default 'waiting' check (outlet_step in ('waiting', 'approved', 'refused', 'not_needed')),
  add column outlet_step_by   uuid,
  add column outlet_step_at   timestamptz,
  add column outlet_step_note text;
update public.leave_requests set outlet_step = 'not_needed' where status <> 'requested';

-- Who can take the first step: managers and supervisors who have the outlet. Nobody, when the leave is for a manager or
-- supervisor. People whose employee record is no longer active don't count.
create function private.leave_approvers(p_employee_id uuid, p_outlet_id uuid)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select distinct m.user_id
  from public.employees e
  join public.member_outlets mo on mo.organisation_id = e.organisation_id and mo.outlet_id = p_outlet_id
  join public.organisation_members m on m.organisation_id = mo.organisation_id and m.user_id = mo.user_id and m.role in ('manager', 'supervisor')
  where e.id = p_employee_id
    and not exists (select 1 from public.organisation_members own
                    where own.organisation_id = e.organisation_id and own.user_id = e.user_id and own.role in ('manager', 'supervisor'))
    and not exists (select 1 from public.employees x
                    where x.organisation_id = e.organisation_id and x.user_id = m.user_id and not x.is_active);
$$;

create function public.review_leave(p_id uuid, p_approve boolean, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare l public.leave_requests;
begin
  select * into l from public.leave_requests where id = p_id;
  if l.id is null or (select auth.uid()) is null
     or (select auth.uid()) not in (select private.leave_approvers(l.employee_id, l.outlet_id)) then
    raise exception 'Only a manager or supervisor of their outlet can answer this' using errcode = '42501';
  end if;
  perform 1 from public.employees x where x.id = l.employee_id for update;
  select * into l from public.leave_requests where id = p_id for update;
  if l.status <> 'requested' then raise exception 'This request is already %', l.status; end if;
  if l.outlet_step <> 'waiting' then raise exception 'The outlet has already approved this'; end if;
  if p_approve is null then raise exception 'Approve it or refuse it'; end if;
  update public.leave_requests set outlet_step = case when p_approve then 'approved' else 'refused' end,
    status = case when p_approve then status else 'rejected' end,
    outlet_step_by = (select auth.uid()), outlet_step_at = now(), outlet_step_note = nullif(trim(p_note), '') where id = p_id;
end $$;

-- Whom each waiting request waits for, among the requests the caller can see.
create function public.leave_waiting(p_organisation_id uuid)
returns table (id uuid, waits_for text, can_review boolean)
language sql stable security definer set search_path = '' as $$
  select l.id, case when l.outlet_step = 'waiting' and a.n > 0 then 'outlet' else 'payroll' end, l.outlet_step = 'waiting' and a.mine
  from public.leave_requests l
  cross join lateral (select count(*) as n, coalesce(bool_or(u = (select auth.uid())), false) as mine
                      from private.leave_approvers(l.employee_id, l.outlet_id) u) a
  where l.organisation_id = p_organisation_id and l.status = 'requested'
    and (l.outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or l.employee_id in (select private.my_employee_ids()));
$$;

-- A waiting request goes with the person: the outlet that answers is their home outlet on the first day of the leave.
create function private.leave_moved()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_employee uuid := case when tg_op = 'DELETE' then old.employee_id else new.employee_id end;
begin
  update public.leave_requests l set outlet_id = private.home_outlet_on(l.employee_id, l.from_date)
  where l.employee_id = v_employee and l.status = 'requested' and l.outlet_step = 'waiting'
    and l.outlet_id is distinct from private.home_outlet_on(l.employee_id, l.from_date);
  return null;
end $$;
create trigger leave_moved after insert or update or delete on public.employee_assignments
  for each row execute function private.leave_moved();

-- As before, but not for days the outlet refused, or that payroll refused before the outlet had answered.
create or replace function public.record_leave(p_employee_id uuid, p_from date, p_to date, p_paid boolean, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  perform private.assert_can_decide((select e.organisation_id from public.employees e where e.id = p_employee_id), p_employee_id);
  if p_paid is null then raise exception 'Choose paid or unpaid'; end if;
  if exists (select 1 from public.leave_requests l where l.employee_id = p_employee_id and l.status = 'rejected'
             and l.outlet_step in ('refused', 'waiting') and l.from_date <= p_to and l.to_date >= p_from
             -- unless the outlet agreed when they asked again
             and not exists (select 1 from public.leave_requests x where x.employee_id = l.employee_id and x.outlet_step = 'approved'
                             and x.requested_at > l.requested_at and x.from_date <= p_from and x.to_date >= p_to)) then
    raise exception 'The outlet hasn''t agreed to leave on these days. They can ask again.';
  end if;
  return private.add_leave(p_employee_id, p_from, p_to, p_reason, p_paid);
end $$;

-- As before, but approving needs the first step while someone at the outlet can take it.
create or replace function public.decide_leave(p_id uuid, p_approve boolean, p_paid boolean, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  l        public.leave_requests;
  v_needed boolean;   -- the outlet still has to answer, and the caller can't do that
begin
  select * into l from public.leave_requests where id = p_id;
  perform private.assert_can_decide(l.organisation_id, l.employee_id);
  select * into l from public.leave_requests where id = p_id for update;
  if l.status = 'cancelled' then raise exception 'This request was cancelled'; end if;
  if p_approve is null then raise exception 'Approve it or reject it'; end if;
  if p_approve and p_paid is null then raise exception 'Choose paid or unpaid'; end if;
  v_needed := l.status <> 'approved' and l.outlet_step = 'waiting'
    and exists (select 1 from private.leave_approvers(l.employee_id, l.outlet_id))
    and (select auth.uid()) not in (select private.leave_approvers(l.employee_id, l.outlet_id));
  if p_approve and v_needed then raise exception 'The outlet''s manager or supervisor has to approve this first'; end if;
  if p_approve and l.outlet_step = 'refused' then raise exception 'The outlet didn''t approve this. They can ask again.'; end if;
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
    decision_note = nullif(trim(p_note), ''), decided_by = (select auth.uid()), decided_at = now(),
    outlet_step = case when l.outlet_step = 'waiting' and not v_needed then 'not_needed' else l.outlet_step end where id = p_id;
  perform private.compute_attendance(l.employee_id, l.from_date, l.to_date);
end $$;

-- As before, for supervisors too.
create or replace function public.request_ot(p_employee_id uuid, p_date date, p_minutes integer, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  e    public.employees;
  v_id uuid;
begin
  e := private.employee_for_attendance(p_employee_id, p_date, '{supervisor,manager}');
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

create or replace function public.cancel_ot(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.ot_requests;
begin
  select * into o from public.ot_requests where id = p_id for update;
  if not found or not (o.requested_by = (select auth.uid()) and o.outlet_id in (select private.role_outlet_ids('{supervisor,manager}'))
                       or o.organisation_id in (select private.payroll_organisation_ids())) then
    raise exception 'You can cancel only your own requests' using errcode = '42501';
  end if;
  if o.status <> 'requested' then raise exception 'This request is already %', o.status; end if;
  update public.ot_requests set status = 'cancelled' where id = p_id;
end $$;

revoke execute on function private.leave_approvers(uuid, uuid), private.leave_moved() from public, anon, authenticated;
revoke execute on function public.review_leave(uuid, boolean, text), public.leave_waiting(uuid) from public, anon;
grant execute on function public.review_leave(uuid, boolean, text), public.leave_waiting(uuid) to authenticated;
