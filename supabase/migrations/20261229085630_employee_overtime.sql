-- Employees ask for their own overtime (Pixie's rule, 29 Dec 2026). It takes the same two steps as leave: a manager or
-- supervisor of the outlet they work at that day, then payroll or the owner. Overtime asked for by a manager, supervisor
-- or payroll for someone else needs only the second step, as before.

alter table public.ot_requests
  add column outlet_step      text not null default 'not_needed' check (outlet_step in ('waiting', 'approved', 'refused', 'not_needed')),
  add column outlet_step_by   uuid,
  add column outlet_step_at   timestamptz,
  add column outlet_step_note text;

-- The checks and the row are the same whoever asks. The caller has locked the employee.
create function private.add_ot(e public.employees, p_date date, p_minutes integer, p_reason text, p_outlet_step text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform private.check_attendance_date(p_date);
  if p_date > private.today_in_india() + 31 then raise exception 'Choose a date in the next month'; end if;
  if p_date < e.date_of_joining or p_date > e.date_of_leaving then raise exception '% doesn''t work here then', e.full_name; end if;
  if p_minutes is null or p_minutes not between 1 and 960 then raise exception 'Overtime is between 1 minute and 16 hours'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give the reason'; end if;
  if exists (select 1 from public.ot_requests o where o.employee_id = e.id and o.work_date = p_date and o.status in ('requested', 'approved')) then
    raise exception 'There is already an overtime request for % on %', e.full_name, to_char(p_date, 'DD Mon YYYY');
  end if;
  perform private.hold_attendance(e.id, p_date, p_date);
  insert into public.ot_requests (organisation_id, employee_id, outlet_id, work_date, minutes, reason, requested_by, outlet_step)
  values (e.organisation_id, e.id, private.work_outlet_on(e.id, p_date), p_date, p_minutes, trim(p_reason), (select auth.uid()), p_outlet_step)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.request_ot(p_employee_id uuid, p_date date, p_minutes integer, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  e := private.employee_for_attendance(p_employee_id, p_date, '{supervisor,manager}');
  -- Payroll can't ask for what the outlet refused or hasn't answered; the outlet's own people can.
  if (select auth.uid()) not in (select private.leave_approvers(e.id, private.work_outlet_on(e.id, p_date)))
     and exists (select 1 from public.ot_requests o where o.employee_id = e.id and o.work_date = p_date
                 and o.status = 'rejected' and o.outlet_step in ('refused', 'waiting')
                 -- unless the outlet agreed when they asked again
                 and not exists (select 1 from public.ot_requests x where x.employee_id = o.employee_id and x.work_date = o.work_date
                                 and x.outlet_step = 'approved' and x.requested_at > o.requested_at)) then
    raise exception 'The outlet hasn''t agreed to overtime on this day. They can ask again.';
  end if;
  return private.add_ot(e, p_date, p_minutes, p_reason, 'not_needed');
end $$;

create function public.request_my_ot(p_date date, p_minutes integer, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e public.employees;
begin
  select * into e from public.employees x where x.id = (select private.my_employee_ids() limit 1) for update;
  if e.id is null then raise exception 'Only employees can request their own overtime' using errcode = '42501'; end if;
  return private.add_ot(e, p_date, p_minutes, p_reason, 'waiting');
end $$;

-- The first step. private.leave_approvers says who can take it, as for leave. A refusal ends the request, so it is
-- also the decision (decided_at is what the reminder to the employee goes by).
create function public.review_ot(p_id uuid, p_approve boolean, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.ot_requests;
begin
  select * into o from public.ot_requests where id = p_id;
  if o.id is null or (select auth.uid()) is null
     or (select auth.uid()) not in (select private.leave_approvers(o.employee_id, o.outlet_id)) then
    raise exception 'Only a manager or supervisor of their outlet can answer this' using errcode = '42501';
  end if;
  perform 1 from public.employees x where x.id = o.employee_id for update;
  select * into o from public.ot_requests where id = p_id for update;
  -- The person may have moved while this waited for the lock.
  if (select auth.uid()) not in (select private.leave_approvers(o.employee_id, o.outlet_id)) then
    raise exception 'Only a manager or supervisor of their outlet can answer this' using errcode = '42501';
  end if;
  if o.status <> 'requested' then raise exception 'This request is already %', o.status; end if;
  if o.outlet_step = 'not_needed' then raise exception 'This request doesn''t need the outlet''s answer'; end if;
  if o.outlet_step <> 'waiting' then raise exception 'The outlet has already approved this'; end if;
  if p_approve is null then raise exception 'Approve it or refuse it'; end if;
  update public.ot_requests set outlet_step = case when p_approve then 'approved' else 'refused' end,
    status = case when p_approve then status else 'rejected' end,
    decided_by = case when p_approve then null else (select auth.uid()) end, decided_at = case when p_approve then null else now() end,
    outlet_step_by = (select auth.uid()), outlet_step_at = now(), outlet_step_note = nullif(trim(p_note), '') where id = p_id;
end $$;

-- Whom each waiting request waits for, among the requests the caller can see.
create function public.ot_waiting(p_organisation_id uuid)
returns table (id uuid, waits_for text, can_review boolean)
language sql stable security definer set search_path = '' as $$
  select o.id, case when o.outlet_step = 'waiting' and a.n > 0 then 'outlet' else 'payroll' end, o.outlet_step = 'waiting' and a.mine
  from public.ot_requests o
  cross join lateral (select count(*) as n, coalesce(bool_or(u = (select auth.uid())), false) as mine
                      from private.leave_approvers(o.employee_id, o.outlet_id) u) a
  where o.organisation_id = p_organisation_id and o.status = 'requested'
    and (o.outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or o.employee_id in (select private.my_employee_ids()));
$$;

create or replace function public.decide_ot(p_id uuid, p_approve boolean, p_minutes integer, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  o        public.ot_requests;
  v_needed boolean;   -- the outlet still has to answer, and the caller can't do that
begin
  select * into o from public.ot_requests where id = p_id;
  perform private.assert_can_decide(o.organisation_id, o.employee_id);
  select * into o from public.ot_requests where id = p_id for update;
  if o.status = 'cancelled' then raise exception 'This request was cancelled'; end if;
  if p_approve is null then raise exception 'Approve it or reject it'; end if;
  if p_approve and coalesce(p_minutes, o.minutes) not between 1 and 960 then raise exception 'Overtime is between 1 minute and 16 hours'; end if;
  v_needed := o.status <> 'approved' and o.outlet_step = 'waiting'
    and exists (select 1 from private.leave_approvers(o.employee_id, o.outlet_id))
    and (select auth.uid()) not in (select private.leave_approvers(o.employee_id, o.outlet_id));
  if p_approve and v_needed then raise exception 'The outlet''s manager or supervisor has to approve this first'; end if;
  if p_approve and o.outlet_step = 'refused' then raise exception 'The outlet didn''t approve this. They can ask again.'; end if;
  if p_approve and exists (select 1 from public.ot_requests x where x.employee_id = o.employee_id and x.work_date = o.work_date
                           and x.id <> o.id and x.status in ('requested', 'approved')) then
    raise exception 'There is a newer request for this day';
  end if;
  if p_approve or o.status = 'approved' then   -- refusing a waiting request changes no day
    perform private.hold_attendance(o.employee_id, o.work_date, o.work_date);
  end if;
  update public.ot_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_minutes = case when p_approve then coalesce(p_minutes, minutes) end, decision_note = nullif(trim(p_note), ''),
    decided_by = (select auth.uid()), decided_at = now(),
    outlet_step = case when o.outlet_step = 'waiting' and not v_needed then 'not_needed' else o.outlet_step end where id = p_id;
  perform private.compute_attendance(o.employee_id, o.work_date, o.work_date);
end $$;

-- An employee can take back what they asked for themselves, not what their manager asked for. While the outlet still has
-- to answer, payroll refuses instead of cancelling: cancelling would let them ask again without the outlet.
create or replace function public.cancel_ot(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.ot_requests;
begin
  select * into o from public.ot_requests where id = p_id for update;
  if not found or not (o.requested_by = (select auth.uid())
                         and (o.outlet_id in (select private.role_outlet_ids('{supervisor,manager}')) or o.employee_id in (select private.my_employee_ids()))
                       or o.organisation_id in (select private.payroll_organisation_ids())) then
    raise exception 'You can cancel only your own requests' using errcode = '42501';
  end if;
  if o.status <> 'requested' then raise exception 'This request is already %', o.status; end if;
  if o.outlet_step = 'waiting' and o.requested_by is distinct from (select auth.uid())
     and exists (select 1 from private.leave_approvers(o.employee_id, o.outlet_id))
     and (select auth.uid()) not in (select private.leave_approvers(o.employee_id, o.outlet_id)) then
    raise exception 'The outlet hasn''t answered this yet. Choose Don''t approve instead.';
  end if;
  update public.ot_requests set status = 'cancelled' where id = p_id;
end $$;

-- A waiting request goes with the person: leave to the home outlet on its first day, overtime to where they work that day.
create or replace function private.leave_moved()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_employee uuid := case when tg_op = 'DELETE' then old.employee_id else new.employee_id end;
begin
  update public.leave_requests l set outlet_id = private.home_outlet_on(l.employee_id, l.from_date)
  where l.employee_id = v_employee and l.status = 'requested' and l.outlet_step = 'waiting'
    and l.outlet_id is distinct from private.home_outlet_on(l.employee_id, l.from_date);
  update public.ot_requests o set outlet_id = private.work_outlet_on(o.employee_id, o.work_date)
  where o.employee_id = v_employee and o.status = 'requested' and o.outlet_step = 'waiting'
    and o.outlet_id is distinct from private.work_outlet_on(o.employee_id, o.work_date);
  return null;
end $$;

revoke execute on function private.add_ot(public.employees, date, integer, text, text) from public, anon, authenticated;
revoke execute on function public.request_my_ot(date, integer, text), public.review_ot(uuid, boolean, text), public.ot_waiting(uuid) from public, anon;
grant execute on function public.request_my_ot(date, integer, text), public.review_ot(uuid, boolean, text), public.ot_waiting(uuid) to authenticated;
