-- Chits: groups run by the management, followed up by the front desk.
--
-- Every ticket pays the EMI every month for the whole term. Each month one ticket (or two, when cash in hand
-- allows) takes the chit. Dues, draws and payments belong to the ticket, so a ticket can change hands.
-- An EMI set to "salary" comes off the previous month's pay: December's payslip takes January's EMI. Nothing is
-- posted to the chit until that payroll is locked (private.settle_payroll_run).
--
-- Cash in hand, balances and overdue amounts are always worked out from payments and draws, never stored.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table public.chit_groups (
  id               uuid primary key default gen_random_uuid(),
  organisation_id  uuid not null references public.organisations(id) on delete cascade,
  name             text not null check (length(trim(name)) > 0),
  registration_no  text,
  chit_value       numeric(14,2) not null check (chit_value > 0),
  emi              numeric(14,2) not null check (emi > 0),
  months           integer not null check (months between 1 and 120),
  tickets          integer not null check (tickets between 1 and 500),
  commission_type  text not null default 'amount' check (commission_type in ('amount', 'percent')),
  commission_value numeric(14,2) not null default 0 check (commission_value >= 0),
  comparison_rate  numeric(9,4) not null default 2 check (comparison_rate >= 0),
  start_month      date not null check (extract(day from start_month) = 1),
  status           text not null default 'planned' check (status in ('planned', 'running', 'closed')),
  notes            text,
  created_at       timestamptz not null default now(),
  check (commission_type = 'amount' or commission_value <= 100),
  unique (organisation_id, name),
  unique (id, organisation_id)
);

create table public.chit_schedule (
  organisation_id uuid not null,
  group_id        uuid not null,
  month_no        integer not null check (month_no > 0),
  chit_amount     numeric(14,2) not null check (chit_amount > 0),
  primary key (group_id, month_no),
  foreign key (group_id, organisation_id) references public.chit_groups (id, organisation_id) on delete cascade
);

create table public.chit_tickets (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  group_id        uuid not null,
  ticket_no       integer not null check (ticket_no > 0),
  default_method  text not null default 'desk' check (default_method in ('salary', 'desk')),
  status          text not null default 'active' check (status in ('active', 'closed')),
  closed_note     text,
  foreign key (group_id, organisation_id) references public.chit_groups (id, organisation_id) on delete cascade,
  unique (group_id, ticket_no),
  unique (id, organisation_id)
);

-- Who holds the ticket over time. Someone who isn't an employee has a name and phone number here.
create table public.chit_ticket_holders (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  ticket_id       uuid not null,
  employee_id     uuid,
  name            text,
  phone           text,
  from_month_no   integer not null check (from_month_no > 0),
  to_month_no     integer,
  note            text,
  foreign key (ticket_id, organisation_id)   references public.chit_tickets (id, organisation_id) on delete cascade,
  foreign key (employee_id, organisation_id) references public.employees (id, organisation_id),
  check (to_month_no is null or to_month_no >= from_month_no),
  check (employee_id is not null or (length(trim(name)) > 0 and length(trim(phone)) > 0)),
  unique (ticket_id, from_month_no),
  unique (id, organisation_id)
);
create unique index chit_ticket_holders_one_current on public.chit_ticket_holders (ticket_id) where to_month_no is null;
create index chit_ticket_holders_employee_idx on public.chit_ticket_holders (employee_id) where employee_id is not null;

create table public.chit_dues (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  ticket_id       uuid not null,
  month_no        integer not null,
  due_month       date not null,
  amount          numeric(14,2) not null check (amount > 0),
  method          text not null check (method in ('salary', 'desk')),
  method_set_by   uuid,
  foreign key (ticket_id, organisation_id) references public.chit_tickets (id, organisation_id) on delete cascade,
  unique (ticket_id, month_no),
  unique (id, organisation_id)
);

-- Wrong entries are voided with a reason, never deleted.
create table public.chit_draws (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  group_id        uuid not null,
  month_no        integer not null check (month_no > 0),
  ticket_id       uuid not null,
  holder_id       uuid not null,
  chit_amount     numeric(14,2) not null,
  paid_on         date not null,
  paid_how        text not null check (paid_how in ('cash', 'bank', 'upi')),
  reference       text,
  recorded_by     uuid,
  recorded_at     timestamptz not null default now(),
  voided_at       timestamptz,
  voided_by       uuid,
  void_reason     text,
  foreign key (group_id, organisation_id)  references public.chit_groups (id, organisation_id) on delete cascade,
  foreign key (ticket_id, organisation_id) references public.chit_tickets (id, organisation_id) on delete cascade,
  foreign key (holder_id, organisation_id) references public.chit_ticket_holders (id, organisation_id)
);
create unique index chit_draws_once_per_ticket on public.chit_draws (ticket_id) where voided_at is null;
create index chit_draws_group_idx on public.chit_draws (group_id);

create table public.chit_payments (
  id              uuid primary key default gen_random_uuid(),
  organisation_id uuid not null,
  ticket_id       uuid not null,
  due_id          uuid not null,
  holder_id       uuid not null,
  paid_on         date not null,
  amount          numeric(14,2) not null check (amount > 0),
  method          text not null check (method in ('salary', 'cash', 'upi', 'bank')),
  payslip_id      uuid,
  receipt_no      text,
  received_by     uuid,
  note            text,
  created_at      timestamptz not null default now(),
  voided_at       timestamptz,
  voided_by       uuid,
  void_reason     text,
  foreign key (ticket_id, organisation_id)  references public.chit_tickets (id, organisation_id) on delete cascade,
  foreign key (due_id, organisation_id)     references public.chit_dues (id, organisation_id),
  foreign key (holder_id, organisation_id)  references public.chit_ticket_holders (id, organisation_id),
  foreign key (payslip_id, organisation_id) references public.payslips (id, organisation_id),
  check ((method = 'salary') = (payslip_id is not null)),
  unique (organisation_id, receipt_no)
);
create index chit_payments_due_idx on public.chit_payments (due_id);
create index chit_payments_ticket_idx on public.chit_payments (ticket_id);

-- ---------------------------------------------------------------------------
-- Private helpers
-- ---------------------------------------------------------------------------
create function private.chit_due_left(p_due_id uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select d.amount - coalesce((select sum(p.amount) from public.chit_payments p where p.due_id = d.id and p.voided_at is null), 0)
  from public.chit_dues d where d.id = p_due_id;
$$;

-- The group's month a date falls in: 1 for the start month, 0 or less before it.
create function private.chit_month_no(p_start date, p_on date)
returns integer language sql immutable set search_path = '' as $$
  select ((extract(year from p_on) - extract(year from p_start)) * 12 + extract(month from p_on) - extract(month from p_start))::integer + 1;
$$;

create function private.chit_holder_at(p_ticket_id uuid, p_month_no integer)
returns uuid language sql stable security definer set search_path = '' as $$
  select h.id from public.chit_ticket_holders h
  where h.ticket_id = p_ticket_id and h.from_month_no <= greatest(p_month_no, 1)
  order by h.from_month_no desc limit 1;
$$;

create function private.chit_commission(g public.chit_groups)
returns numeric language sql immutable set search_path = '' as $$
  select case g.commission_type when 'percent' then round(g.chit_value * g.commission_value / 100, 2) else g.commission_value end;
$$;

-- What is actually in hand in a month: everything received, less commission up to that month and every chit given.
create function private.chit_cash_in_hand(p_group_id uuid, p_month_no integer)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(p.amount) from public.chit_payments p join public.chit_tickets t on t.id = p.ticket_id
                   where t.group_id = g.id and p.voided_at is null), 0)
       - private.chit_commission(g) * least(greatest(p_month_no, 0), g.months)
       - coalesce((select sum(d.chit_amount) from public.chit_draws d where d.group_id = g.id and d.voided_at is null), 0)
  from public.chit_groups g where g.id = p_group_id;
$$;

-- An EMI's payslip month has been approved or locked for the person who holds the ticket.
create function private.chit_payroll_status(p_due_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select r.status
  from public.chit_dues d
  join public.chit_ticket_holders h on h.id = private.chit_holder_at(d.ticket_id, d.month_no)
  join public.payslips p on p.employee_id = h.employee_id and p.period_month = (d.due_month - interval '1 month')::date
  join public.payroll_runs r on r.id = p.run_id
  where d.id = p_due_id;
$$;

-- Payrolls that may take this ticket's EMIs need calculating again.
create function private.chit_ticket_changed(p_ticket_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare h record;
begin
  for h in select distinct x.organisation_id, x.employee_id from public.chit_ticket_holders x
           where x.ticket_id = p_ticket_id and x.employee_id is not null loop
    perform private.mark_payrolls_stale(h.organisation_id, h.employee_id, '2000-01-01');
  end loop;
end $$;

-- Loads a group or ticket for a change, checking access and status.
create function private.chit_group_for(p_group_id uuid, p_status text)
returns public.chit_groups language plpgsql security definer set search_path = '' as $$
declare g public.chit_groups;
begin
  select * into g from public.chit_groups where id = p_group_id for update;
  if not found then raise exception 'Chit group not found'; end if;
  perform private.assert_desk_access(g.organisation_id);
  if g.status <> p_status then
    raise exception '%', case p_status when 'planned' then 'This chit group has already started'
                                       else 'This chit group isn''t running' end;
  end if;
  return g;
end $$;

create function private.chit_group_for_ticket(p_ticket_id uuid, p_status text)
returns public.chit_groups language plpgsql security definer set search_path = '' as $$
declare v_group uuid;
begin
  select t.group_id into v_group from public.chit_tickets t where t.id = p_ticket_id;
  if v_group is null then raise exception 'Ticket not found'; end if;
  return private.chit_group_for(v_group, p_status);
end $$;

create function private.check_chit_holder(p_organisation_id uuid, p_employee_id uuid, p_name text, p_phone text)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if p_employee_id is not null then
    if not exists (select 1 from public.employees e
                   where e.id = p_employee_id and e.organisation_id = p_organisation_id and e.is_active) then
      raise exception 'Choose an employee who works here';
    end if;
  elsif coalesce(trim(p_name), '') = '' or coalesce(trim(p_phone), '') = '' then
    raise exception 'Someone who isn''t an employee needs a name and a phone number';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Setting up a group
-- ---------------------------------------------------------------------------
create function public.save_chit_group(
  p_id uuid, p_organisation_id uuid, p_name text, p_registration_no text, p_chit_value numeric, p_emi numeric,
  p_months integer, p_tickets integer, p_commission_type text, p_commission_value numeric, p_comparison_rate numeric,
  p_start_month date, p_notes text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id    uuid;
  g       public.chit_groups;
  v_start date := date_trunc('month', p_start_month::timestamp)::date;
begin
  perform private.assert_desk_access(p_organisation_id);
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the chit group a name'; end if;
  if p_id is not null then
    select * into g from public.chit_groups where id = p_id and organisation_id = p_organisation_id for update;
    if not found then raise exception 'Chit group not found'; end if;
    if g.status <> 'planned' then
      -- Once it runs, only the details that don't change any amount can be edited.
      update public.chit_groups set name = trim(p_name), registration_no = nullif(trim(p_registration_no), ''),
        comparison_rate = coalesce(p_comparison_rate, comparison_rate), notes = nullif(trim(p_notes), '') where id = p_id;
      return p_id;
    end if;
  end if;
  if v_start is null then raise exception 'Choose the month the chit starts'; end if;
  if p_id is null then
    insert into public.chit_groups (organisation_id, name, registration_no, chit_value, emi, months, tickets,
      commission_type, commission_value, comparison_rate, start_month, notes)
    values (p_organisation_id, trim(p_name), nullif(trim(p_registration_no), ''), p_chit_value, p_emi, p_months, p_tickets,
      p_commission_type, coalesce(p_commission_value, 0), coalesce(p_comparison_rate, 2), v_start, nullif(trim(p_notes), ''))
    returning id into v_id;
  else
    update public.chit_groups set name = trim(p_name), registration_no = nullif(trim(p_registration_no), ''),
      chit_value = p_chit_value, emi = p_emi, months = p_months, tickets = p_tickets, commission_type = p_commission_type,
      commission_value = coalesce(p_commission_value, 0), comparison_rate = coalesce(p_comparison_rate, 2),
      start_month = v_start, notes = nullif(trim(p_notes), '')
    where id = p_id returning id into v_id;
    delete from public.chit_schedule where group_id = p_id and month_no > p_months;
  end if;
  return v_id;
end $$;

create function public.delete_chit_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.chit_group_for(p_group_id, 'planned');
  delete from public.chit_groups where id = p_group_id;
end $$;

-- p_rows: the chit amount for each month in order, [155000, 158000, …]
create function public.set_chit_schedule(p_group_id uuid, p_rows jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare g public.chit_groups;
begin
  g := private.chit_group_for(p_group_id, 'planned');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) <> g.months then
    raise exception 'The schedule needs % amounts, one for each month', g.months;
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) x where jsonb_typeof(x) <> 'number') then
    raise exception 'Every month needs an amount';
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) x where (x #>> '{}')::numeric not between 1 and g.chit_value) then
    raise exception 'Each chit amount must be above 0 and at most the chit value';
  end if;
  delete from public.chit_schedule where group_id = p_group_id;
  insert into public.chit_schedule (organisation_id, group_id, month_no, chit_amount)
  select g.organisation_id, p_group_id, x.n, (x.v #>> '{}')::numeric
  from jsonb_array_elements(p_rows) with ordinality as x(v, n);
end $$;

create function public.add_chit_ticket(
  p_group_id uuid, p_ticket_no integer, p_employee_id uuid, p_name text, p_phone text, p_default_method text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  g    public.chit_groups;
  v_id uuid;
begin
  g := private.chit_group_for(p_group_id, 'planned');
  perform private.check_chit_holder(g.organisation_id, p_employee_id, p_name, p_phone);
  if p_ticket_no is null or p_ticket_no not between 1 and g.tickets then
    raise exception 'The ticket number must be from 1 to %', g.tickets;
  end if;
  if exists (select 1 from public.chit_tickets t where t.group_id = p_group_id and t.ticket_no = p_ticket_no) then
    raise exception 'Ticket % is already taken', p_ticket_no;
  end if;
  if p_employee_id is null and p_default_method = 'salary' then
    raise exception 'Only employees can pay from their salary';
  end if;
  insert into public.chit_tickets (organisation_id, group_id, ticket_no, default_method)
  values (g.organisation_id, p_group_id, p_ticket_no, coalesce(p_default_method, 'desk')) returning id into v_id;
  insert into public.chit_ticket_holders (organisation_id, ticket_id, employee_id, name, phone, from_month_no)
  values (g.organisation_id, v_id, p_employee_id,
          case when p_employee_id is null then trim(p_name) end, case when p_employee_id is null then trim(p_phone) end, 1);
  return v_id;
end $$;

create function public.remove_chit_ticket(p_ticket_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.chit_group_for_ticket(p_ticket_id, 'planned');
  delete from public.chit_tickets where id = p_ticket_id;
end $$;

create function public.start_chit_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  g   public.chit_groups;
  v_n integer;
begin
  g := private.chit_group_for(p_group_id, 'planned');
  select count(*) into v_n from public.chit_tickets where group_id = p_group_id;
  if v_n <> g.tickets then raise exception 'This group has % tickets, but % are filled', g.tickets, v_n; end if;
  select count(*) into v_n from public.chit_schedule where group_id = p_group_id;
  if v_n <> g.months then raise exception 'Fill in the chit amount for all % months first', g.months; end if;
  insert into public.chit_dues (organisation_id, ticket_id, month_no, due_month, amount, method)
  select g.organisation_id, t.id, n, (g.start_month + make_interval(months => n - 1))::date, g.emi,
         -- months already gone are paid at the desk, so the next payroll doesn't take them all at once
         case when g.start_month + make_interval(months => n - 1) < date_trunc('month', private.today_in_india()::timestamp)
              then 'desk' else t.default_method end
  from public.chit_tickets t cross join generate_series(1, g.months) n where t.group_id = p_group_id;
  update public.chit_groups set status = 'running' where id = p_group_id;
  perform private.chit_ticket_changed(t.id) from public.chit_tickets t where t.group_id = p_group_id;
end $$;

create function public.close_chit_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.chit_group_for(p_group_id, 'running');
  if exists (select 1 from public.chit_tickets t where t.group_id = p_group_id and t.status = 'active'
             and not exists (select 1 from public.chit_draws d where d.ticket_id = t.id and d.voided_at is null)) then
    raise exception 'Some tickets haven''t taken the chit yet';
  end if;
  if exists (select 1 from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id
             where t.group_id = p_group_id and private.chit_due_left(d.id) > 0) then
    raise exception 'Some EMIs are still unpaid';
  end if;
  update public.chit_groups set status = 'closed' where id = p_group_id;
end $$;

-- ---------------------------------------------------------------------------
-- Running a group
-- ---------------------------------------------------------------------------
create function public.record_chit_draw(
  p_group_id uuid, p_month_no integer, p_ticket_id uuid, p_paid_on date, p_paid_how text, p_reference text,
  p_allow_short boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  g        public.chit_groups;
  v_amount numeric;
  v_cash   numeric;
  v_id     uuid;
begin
  g := private.chit_group_for(p_group_id, 'running');
  if not exists (select 1 from public.chit_tickets t where t.id = p_ticket_id and t.group_id = p_group_id and t.status = 'active') then
    raise exception 'Choose an active ticket in this group';
  end if;
  if exists (select 1 from public.chit_draws d where d.ticket_id = p_ticket_id and d.voided_at is null) then
    raise exception 'This ticket has already taken the chit';
  end if;
  select s.chit_amount into v_amount from public.chit_schedule s where s.group_id = p_group_id and s.month_no = p_month_no;
  if v_amount is null then raise exception 'Choose a month from 1 to %', g.months; end if;
  if p_paid_on is null or p_paid_on > private.today_in_india() then raise exception 'Give the date it was paid, today or earlier'; end if;
  v_cash := private.chit_cash_in_hand(p_group_id, greatest(p_month_no, private.chit_month_no(g.start_month, private.today_in_india())));
  if v_cash < v_amount and not coalesce(p_allow_short, false) then
    raise exception 'Cash in hand is %, less than the chit amount of %', v_cash, v_amount using errcode = 'PC001';
  end if;
  insert into public.chit_draws (organisation_id, group_id, month_no, ticket_id, holder_id, chit_amount, paid_on, paid_how, reference, recorded_by)
  values (g.organisation_id, p_group_id, p_month_no, p_ticket_id, private.chit_holder_at(p_ticket_id, p_month_no), v_amount,
          p_paid_on, p_paid_how, nullif(trim(p_reference), ''), (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create function public.void_chit_draw(p_draw_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare d public.chit_draws;
begin
  select * into d from public.chit_draws where id = p_draw_id;
  if not found then raise exception 'Draw not found'; end if;
  perform private.chit_group_for(d.group_id, 'running');
  if d.voided_at is not null then raise exception 'This entry has already been cancelled'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give a reason'; end if;
  update public.chit_draws set voided_at = now(), voided_by = (select auth.uid()), void_reason = trim(p_reason) where id = p_draw_id;
end $$;

-- A payment at the desk. Returns the receipt number.
create function public.record_chit_payment(p_due_id uuid, p_amount numeric, p_method text, p_paid_on date, p_note text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  d         public.chit_dues;
  g         public.chit_groups;
  v_left    numeric;
  v_receipt text;
begin
  select * into d from public.chit_dues where id = p_due_id;
  if not found then raise exception 'EMI not found'; end if;
  g := private.chit_group_for_ticket(d.ticket_id, 'running');   -- also makes payments one at a time per group
  if p_method is null or p_method not in ('cash', 'upi', 'bank') then raise exception 'Choose cash, UPI or bank'; end if;
  if p_paid_on is null or p_paid_on > private.today_in_india() then raise exception 'Give the date it was paid, today or earlier'; end if;
  if private.in_approved_payroll(p_due_id) then
    raise exception 'This EMI is being taken from the salary in an approved payroll. Reopen that payroll first.';
  end if;
  v_left := private.chit_due_left(p_due_id);
  if v_left <= 0 then raise exception 'This EMI is already paid'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > v_left then
    raise exception 'Enter an amount up to %, what is left on this EMI', v_left;
  end if;
  v_receipt := 'CR-' || lpad(private.next_no(d.organisation_id, 'chit_receipt')::text, 5, '0');
  insert into public.chit_payments (organisation_id, ticket_id, due_id, holder_id, paid_on, amount, method, receipt_no, received_by, note)
  values (d.organisation_id, d.ticket_id, d.id,
          -- whoever holds the ticket now, or in the EMI's month if that is later
          private.chit_holder_at(d.ticket_id, greatest(d.month_no, private.chit_month_no(g.start_month, private.today_in_india()))),
          p_paid_on, p_amount, p_method, v_receipt, (select auth.uid()), nullif(trim(p_note), ''));
  perform private.chit_ticket_changed(d.ticket_id);
  return v_receipt;
end $$;

create function public.void_chit_payment(p_payment_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare p public.chit_payments;
begin
  select * into p from public.chit_payments where id = p_payment_id;
  if not found then raise exception 'Payment not found'; end if;
  perform private.chit_group_for_ticket(p.ticket_id, 'running');
  if p.method = 'salary' then raise exception 'This came off a salary in a locked payroll, so it can''t be cancelled'; end if;
  if p.voided_at is not null then raise exception 'This payment has already been cancelled'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Give a reason'; end if;
  update public.chit_payments set voided_at = now(), voided_by = (select auth.uid()), void_reason = trim(p_reason) where id = p_payment_id;
  perform private.chit_ticket_changed(p.ticket_id);
end $$;

-- Salary or desk for one month's EMI. After the month's payroll is locked, an EMI still unpaid can be changed
-- again: the next payroll takes it, or the member pays at the desk.
create function public.set_chit_method(p_due_id uuid, p_method text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  d public.chit_dues;
  h public.chit_ticket_holders;
begin
  select * into d from public.chit_dues where id = p_due_id;
  perform private.assert_desk_access(d.organisation_id);
  perform private.chit_group_for_ticket(d.ticket_id, 'running');
  select * into h from public.chit_ticket_holders where id = private.chit_holder_at(d.ticket_id, d.month_no);
  if p_method is null or p_method not in ('salary', 'desk') then raise exception 'Choose salary or desk'; end if;
  if p_method = 'salary' and h.employee_id is null then raise exception 'Only employees can pay from their salary'; end if;
  if exists (select 1 from public.chit_tickets t where t.id = d.ticket_id and t.status = 'closed') then raise exception 'This ticket is closed'; end if;
  if private.chit_due_left(p_due_id) <= 0 then raise exception 'This EMI is already paid'; end if;
  if private.chit_payroll_status(p_due_id) = 'approved' or private.in_approved_payroll(p_due_id) then
    raise exception 'The payroll this EMI belongs to is already approved';
  end if;
  update public.chit_dues set method = p_method, method_set_by = (select auth.uid()) where id = p_due_id;
  perform private.chit_ticket_changed(d.ticket_id);
end $$;

-- Someone new takes over the ticket from a month. What is unpaid stays with the ticket and is paid at the desk.
create function public.transfer_chit_ticket(
  p_ticket_id uuid, p_employee_id uuid, p_name text, p_phone text, p_from_month_no integer, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  g public.chit_groups;
  h public.chit_ticket_holders;
begin
  g := private.chit_group_for_ticket(p_ticket_id, 'running');
  if exists (select 1 from public.chit_tickets t where t.id = p_ticket_id and t.status = 'closed') then raise exception 'This ticket is closed'; end if;
  perform private.check_chit_holder(g.organisation_id, p_employee_id, p_name, p_phone);
  select * into h from public.chit_ticket_holders where ticket_id = p_ticket_id and to_month_no is null;
  if p_from_month_no is null or p_from_month_no <= h.from_month_no or p_from_month_no > g.months then
    raise exception 'The new holder must start from month % to %', h.from_month_no + 1, g.months;
  end if;
  if exists (select 1 from public.chit_dues d where d.ticket_id = p_ticket_id and private.in_approved_payroll(d.id)) then
    raise exception 'An EMI on this ticket is in an approved payroll. Lock or reopen that payroll first.';
  end if;
  perform private.chit_ticket_changed(p_ticket_id);
  update public.chit_ticket_holders set to_month_no = p_from_month_no - 1 where id = h.id;
  insert into public.chit_ticket_holders (organisation_id, ticket_id, employee_id, name, phone, from_month_no, note)
  values (g.organisation_id, p_ticket_id, p_employee_id, case when p_employee_id is null then trim(p_name) end,
          case when p_employee_id is null then trim(p_phone) end, p_from_month_no, nullif(trim(p_note), ''));
  update public.chit_tickets set default_method = 'desk' where id = p_ticket_id;
  update public.chit_dues d set method = 'desk', method_set_by = (select auth.uid())
  where d.ticket_id = p_ticket_id and d.method = 'salary' and private.chit_due_left(d.id) > 0;
end $$;

-- A ticket that hasn't taken the chit stops: its future EMIs are dropped. One that has taken it owes them all.
create function public.close_chit_ticket(p_ticket_id uuid, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.chit_group_for_ticket(p_ticket_id, 'running');
  if coalesce(trim(p_note), '') = '' then raise exception 'Say why the ticket is closed'; end if;
  if exists (select 1 from public.chit_tickets t where t.id = p_ticket_id and t.status = 'closed') then raise exception 'This ticket is closed'; end if;
  if exists (select 1 from public.chit_dues d where d.ticket_id = p_ticket_id and private.in_approved_payroll(d.id)) then
    raise exception 'An EMI on this ticket is in an approved payroll. Lock or reopen that payroll first.';
  end if;
  update public.chit_tickets set status = 'closed', closed_note = trim(p_note) where id = p_ticket_id;
  if not exists (select 1 from public.chit_draws d where d.ticket_id = p_ticket_id and d.voided_at is null) then
    delete from public.chit_dues d where d.ticket_id = p_ticket_id and d.due_month > private.today_in_india()
      and not exists (select 1 from public.chit_payments p where p.due_id = d.id);
  end if;
  update public.chit_dues d set method = 'desk' where d.ticket_id = p_ticket_id and d.method = 'salary' and private.chit_due_left(d.id) > 0;
  perform private.chit_ticket_changed(p_ticket_id);
end $$;

-- Brings in a group that is already running, once, from the front desk's sheet. All rows or none.
-- Rows: [{"ticket_no": 1, "employee_no": "E0004"} or {"ticket_no": 2, "name": "…", "phone": "…"},
--        plus "method", "chit_month" (the month number the ticket took the chit) and "paid" (instalments paid so far)]
create function public.import_chit_sheet(p_group_id uuid, p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  g        public.chit_groups;
  r        record;
  v_emp    uuid;
  v_ticket uuid;
  v_day    integer;
  v_today  date := private.today_in_india();
begin
  g := private.chit_group_for(p_group_id, 'planned');
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'The sheet has no rows'; end if;
  if exists (select 1 from public.chit_tickets where group_id = p_group_id) then
    raise exception 'Remove the tickets already added before bringing in the sheet';
  end if;
  select s.chit_desk_due_day into v_day from public.organisation_settings s where s.organisation_id = g.organisation_id;
  for r in select * from jsonb_to_recordset(p_rows)
           as x(ticket_no integer, employee_no text, name text, phone text, method text, chit_month integer, paid integer) loop
    v_emp := null;
    if coalesce(trim(r.employee_no), '') <> '' then
      select e.id into v_emp from public.employees e
      where e.organisation_id = g.organisation_id and e.employee_no = upper(trim(r.employee_no));
      if v_emp is null then raise exception 'Ticket %: employee % not found', r.ticket_no, r.employee_no; end if;
    end if;
    if coalesce(r.paid, 0) not between 0 and g.months then raise exception 'Ticket %: instalments paid must be 0 to %', r.ticket_no, g.months; end if;
    begin
      perform public.add_chit_ticket(p_group_id, r.ticket_no, v_emp, r.name, r.phone,
        coalesce(nullif(lower(trim(r.method)), ''), 'desk'));
    exception when raise_exception or check_violation then
      raise exception 'Ticket %: %', coalesce(r.ticket_no::text, '?'), sqlerrm;
    end;
  end loop;
  perform public.start_chit_group(p_group_id);

  for r in select * from jsonb_to_recordset(p_rows) as x(ticket_no integer, chit_month integer, paid integer) loop
    select t.id into v_ticket from public.chit_tickets t where t.group_id = p_group_id and t.ticket_no = r.ticket_no;
    insert into public.chit_payments (organisation_id, ticket_id, due_id, holder_id, paid_on, amount, method, received_by, note)
    select g.organisation_id, v_ticket, d.id, private.chit_holder_at(v_ticket, 1), least(d.due_month + v_day - 1, v_today),
           d.amount, 'cash', (select auth.uid()), 'Brought in from the sheet'
    from public.chit_dues d where d.ticket_id = v_ticket and d.month_no <= coalesce(r.paid, 0);
    if r.chit_month is not null then
      if r.chit_month not between 1 and least(g.months, private.chit_month_no(g.start_month, v_today)) then
        raise exception 'Ticket %: the chit month isn''t a month that has started', r.ticket_no;
      end if;
      insert into public.chit_draws (organisation_id, group_id, month_no, ticket_id, holder_id, chit_amount, paid_on, paid_how, reference, recorded_by)
      select g.organisation_id, p_group_id, s.month_no, v_ticket, private.chit_holder_at(v_ticket, 1), s.chit_amount,
             least((g.start_month + make_interval(months => s.month_no - 1))::date + v_day - 1, v_today), 'cash',
             'Brought in from the sheet', (select auth.uid())
      from public.chit_schedule s where s.group_id = p_group_id and s.month_no = r.chit_month;
    end if;
  end loop;
  return jsonb_array_length(p_rows);
end $$;

-- ---------------------------------------------------------------------------
-- Reports
-- ---------------------------------------------------------------------------
-- Checks access and returns the group (any status).
create function private.chit_group_read(p_group_id uuid)
returns public.chit_groups language plpgsql stable security definer set search_path = '' as $$
declare g public.chit_groups;
begin
  select * into g from public.chit_groups where id = p_group_id;
  if not found then raise exception 'Chit group not found'; end if;
  perform private.assert_desk_access(g.organisation_id);
  return g;
end $$;

-- Planned (everyone pays on time, two chits whenever cash in hand covers two) and actual, month by month.
create function public.chit_group_months(p_group_id uuid)
returns table (month_no integer, month date, chit_amount numeric,
               planned_collection numeric, commission numeric, planned_chits integer, planned_payout numeric, planned_cash numeric,
               actual_collection numeric, actual_commission numeric, actual_chits integer, actual_payout numeric, actual_cash numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  g       public.chit_groups;
  s       record;
  v_left  integer;
  v_now   integer;
begin
  g := private.chit_group_read(p_group_id);
  v_left := g.tickets;
  v_now  := case when g.status = 'planned' then 0 else private.chit_month_no(g.start_month, private.today_in_india()) end;
  planned_cash := 0; actual_cash := 0;
  commission := private.chit_commission(g);
  planned_collection := g.tickets * g.emi;
  for s in select x.month_no, x.chit_amount from public.chit_schedule x where x.group_id = p_group_id order by x.month_no loop
    month_no := s.month_no;
    month := (g.start_month + make_interval(months => s.month_no - 1))::date;
    chit_amount := s.chit_amount;
    planned_cash := planned_cash + planned_collection - commission;
    planned_chits := least(2, v_left, greatest(floor(planned_cash / s.chit_amount), 0)::integer);
    v_left := v_left - planned_chits;
    planned_payout := planned_chits * s.chit_amount;
    planned_cash := planned_cash - planned_payout;

    -- Money counts in the month it came in; paid early, in the EMI's own month; after the last month, in the last.
    select coalesce(sum(p.amount), 0) into actual_collection
    from public.chit_payments p join public.chit_dues d on d.id = p.due_id join public.chit_tickets t on t.id = p.ticket_id
    where t.group_id = p_group_id and p.voided_at is null
      and least(greatest(d.month_no, private.chit_month_no(g.start_month, p.paid_on)), g.months) = s.month_no;
    select count(*), coalesce(sum(d.chit_amount), 0) into actual_chits, actual_payout
    from public.chit_draws d where d.group_id = p_group_id and d.voided_at is null and d.month_no = s.month_no;
    actual_commission := case when s.month_no <= v_now then commission else 0 end;
    actual_cash := actual_cash + actual_collection - actual_commission - actual_payout;
    return next;
  end loop;
end $$;

-- The front desk's sheet for one month.
create function public.chit_follow_up(p_group_id uuid, p_month_no integer)
returns table (ticket_id uuid, ticket_no integer, ticket_status text, name text, employee_no text, phone text, due_id uuid, due_month date,
               chit_month date, instalments_paid integer, emi_due numeric, paid numeric, method text, overdue numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  g       public.chit_groups;
  v_day   integer;
  v_today date := private.today_in_india();
begin
  g := private.chit_group_read(p_group_id);
  select s.chit_desk_due_day into v_day from public.organisation_settings s where s.organisation_id = g.organisation_id;
  return query
  with left_on as (
    select d.*, d.amount - coalesce((select sum(p.amount) from public.chit_payments p where p.due_id = d.id and p.voided_at is null), 0) as unpaid
    from public.chit_dues d join public.chit_tickets t on t.id = d.ticket_id where t.group_id = p_group_id)
  select t.id, t.ticket_no, t.status, coalesce(e.full_name, h.name), e.employee_no, coalesce(h.phone, e.phone), d.id, d.due_month,
         (select (g.start_month + make_interval(months => w.month_no - 1))::date from public.chit_draws w where w.ticket_id = t.id and w.voided_at is null),
         (select count(*)::int from left_on x where x.ticket_id = t.id and x.unpaid <= 0),
         coalesce(d.amount, 0), coalesce(d.amount - d.unpaid, 0), d.method,
         coalesce((select sum(x.unpaid) from left_on x where x.ticket_id = t.id and x.unpaid > 0 and x.due_month + v_day - 1 < v_today), 0)
  from public.chit_tickets t
  join public.chit_ticket_holders h on h.id = private.chit_holder_at(t.id, p_month_no)
  left join public.employees e on e.id = h.employee_id
  left join left_on d on d.ticket_id = t.id and d.month_no = p_month_no
  where t.group_id = p_group_id
  order by t.ticket_no;
end $$;

create function public.chit_ticket_balances(p_group_id uuid)
returns table (ticket_id uuid, ticket_no integer, ticket_status text, name text, received numeric, total_payable numeric, paid_to_date numeric,
               payments_left integer, opening_balance numeric, paid_this_month numeric, closing_balance numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  g       public.chit_groups;
  v_month date := date_trunc('month', private.today_in_india()::timestamp)::date;
begin
  g := private.chit_group_read(p_group_id);
  return query
  select t.id, t.ticket_no, t.status, coalesce(e.full_name, h.name),
         (select w.chit_amount from public.chit_draws w where w.ticket_id = t.id and w.voided_at is null),
         due.total, pay.total, due.unpaid, due.total - pay.total + pay.this_month, pay.this_month, due.total - pay.total
  from public.chit_tickets t
  join public.chit_ticket_holders h on h.ticket_id = t.id and h.to_month_no is null
  left join public.employees e on e.id = h.employee_id
  cross join lateral (select coalesce(sum(d.amount), 0) as total, (count(*) filter (where private.chit_due_left(d.id) > 0))::int as unpaid
                      from public.chit_dues d where d.ticket_id = t.id) due
  cross join lateral (select coalesce(sum(p.amount), 0) as total, coalesce(sum(p.amount) filter (where p.paid_on >= v_month), 0) as this_month
                      from public.chit_payments p where p.ticket_id = t.id and p.voided_at is null) pay
  where t.group_id = p_group_id
  order by t.ticket_no;
end $$;

-- What taking the chit in each month is worth against the comparison interest rate.
create function public.chit_comparison(p_group_id uuid)
returns table (month_no integer, chit_amount numeric, interest numeric, total_interest numeric, total numeric, difference numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare g public.chit_groups;
begin
  g := private.chit_group_read(p_group_id);
  return query
  select x.month_no, x.chit_amount, x.i, x.i * (g.months - x.month_no), x.chit_amount + x.i * (g.months - x.month_no),
         x.chit_amount + x.i * (g.months - x.month_no) - g.months * g.emi
  from (select s.month_no, s.chit_amount, round(s.chit_amount * g.comparison_rate / 100, 2) as i
        from public.chit_schedule s where s.group_id = p_group_id) x
  order by x.month_no;
end $$;

-- ---------------------------------------------------------------------------
-- Payroll link
-- ---------------------------------------------------------------------------
do $$
declare v_name text;
begin
  -- Both checks were created unnamed or named on salary_rules; replace the ones that list the amount types.
  for v_name in select c.conname from pg_constraint c
                where c.conrelid = 'public.salary_rules'::regclass and c.contype = 'c'
                  and pg_get_constraintdef(c.oid) like '%per_unit%' loop
    execute format('alter table public.salary_rules drop constraint %I', v_name);
  end loop;
end $$;
alter table public.salary_rules
  add constraint salary_rules_amount_type_check
    check (amount_type in ('contract', 'fixed', 'percent', 'slab', 'input', 'per_unit', 'sum', 'chit')),
  add constraint salary_rules_amount check (case amount_type
    when 'contract' then true
    when 'fixed'    then fixed_amount is not null
    when 'percent'  then coalesce(cardinality(base_codes), 0) > 0 and percent_value is not null
    when 'slab'     then coalesce(cardinality(base_codes), 0) > 0 and slab_code is not null
    when 'input'    then input_code is not null
    when 'per_unit' then coalesce(cardinality(base_codes), 0) > 0 and percent_value is not null
                         and unit_divisor is not null and input_code is not null
    when 'sum'      then coalesce(cardinality(base_codes), 0) > 0
    when 'chit'     then category_code = 'DED' and sign = -1
  end);
-- At most one chit rule in a version.
create unique index salary_rules_one_chit on public.salary_rules (version_id) where amount_type = 'chit';


-- The EMIs a month's payslip takes: next month's, and earlier ones left unpaid, on tickets the employee holds then.
create function private.chit_salary_dues(p_employee_id uuid, p_month date)
returns table (due_id uuid, due_month date, label text, amount_left numeric)
language sql stable security definer set search_path = '' as $$
  select d.id, d.due_month, g.name || ' · ticket ' || t.ticket_no || ' · month ' || d.month_no || ' of ' || g.months,
         private.chit_due_left(d.id)
  from public.chit_ticket_holders h
  join public.chit_tickets t on t.id = h.ticket_id and t.status = 'active'
  join public.chit_groups g on g.id = t.group_id and g.status = 'running'
  join public.chit_dues d on d.ticket_id = t.id and d.method = 'salary'
    and d.due_month <= (p_month + interval '1 month')::date
  where h.employee_id = p_employee_id
    and h.id = private.chit_holder_at(t.id, least(private.chit_month_no(g.start_month, p_month) + 1, g.months))
    and private.chit_due_left(d.id) > 0
  order by d.due_month, g.name, t.ticket_no;
$$;

-- Replaces phase 2a's version: chit EMIs.
create or replace function private.deduction_items(p_payslip_id uuid, p_amount_type text, p_input_code text)
returns table (source text, ref_id uuid, label text, amount_due numeric)
language sql stable security definer set search_path = '' as $$
  with ps as (select p.id, p.employee_id, p.period_month from public.payslips p where p.id = p_payslip_id),
  items as (
    select 1 as grp, f.period_month as on_date, c.id::text as tie, 'carry_forward' as source, c.id as ref_id,
           'Carried from ' || to_char(f.period_month, 'FMMonth YYYY') as label, c.amount as amount_due
    from ps
    join public.deduction_carry_forwards c on c.employee_id = ps.employee_id and c.code = p_input_code
      and c.settled_payslip_id is null and c.to_month <= ps.period_month
    join public.payslips f on f.id = c.from_payslip_id
    union all
    select 2, ps.period_month, '', 'input', null::uuid, 'Entered for the month', i.amount
    from ps join public.payslip_inputs i on i.payslip_id = ps.id and i.code = p_input_code and i.amount <> 0
    union all
    select 3, b.bill_date, coalesce(b.bill_no, '') || b.id::text, 'parcel_bill', b.id,
           'Bill ' || coalesce(b.bill_no || ', ', '') || to_char(b.bill_date, 'DD Mon YYYY'), b.amount
    from ps join public.parcel_bills b on b.employee_id = ps.employee_id and b.payslip_id is null
      and b.bill_date <= private.month_end(ps.period_month)
    where p_amount_type = 'input' and p_input_code = 'PARCEL'
    union all
    select 4, c.due_month, c.label, 'chit', c.due_id, c.label, c.amount_left
    from ps cross join lateral private.chit_salary_dues(ps.employee_id, ps.period_month) c
    where p_amount_type = 'chit'
  )
  select i.source, i.ref_id, i.label, i.amount_due from items i
  where p_amount_type = 'chit' or i.source <> 'chit'
  order by i.grp, i.on_date, i.tie;
$$;

-- Replaces phase 2a's version: chit groups first (payments at the desk take the same lock).
create or replace function private.hold_deductions(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.chit_groups g
  where g.id in (select t.group_id from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
                 join public.chit_dues d on d.id = i.ref_id join public.chit_tickets t on t.id = d.ticket_id
                 where p.run_id = p_run_id and i.source = 'chit')
  order by g.id for update;
  perform 1 from public.parcel_bills b
  where b.id in (select i.ref_id from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
                 where p.run_id = p_run_id and i.source = 'parcel_bill')
  order by b.id for update;
end $$;

-- Replaces phase 2a's version: EMIs.
create or replace function private.deductions_gone(p_run_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
    where p.run_id = p_run_id and (
      (i.source = 'parcel_bill' and not exists (select 1 from public.parcel_bills b where b.id = i.ref_id and b.payslip_id is null))
      or (i.source = 'carry_forward' and not exists (
        select 1 from public.deduction_carry_forwards c where c.id = i.ref_id and c.settled_payslip_id is null))
      or (i.source = 'chit' and i.amount_taken > coalesce(private.chit_due_left(i.ref_id), 0))));
$$;

-- Replaces phase 2a's version: posts chit payments.
create or replace function private.settle_payroll_run(p_run_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_run public.payroll_runs;
  e     record;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;

  update public.parcel_bills b set payslip_id = i.payslip_id
  from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
  where p.run_id = p_run_id and i.source = 'parcel_bill' and b.id = i.ref_id;

  update public.deduction_carry_forwards c set settled_payslip_id = i.payslip_id
  from public.payslip_line_items i join public.payslips p on p.id = i.payslip_id
  where p.run_id = p_run_id and i.source = 'carry_forward' and c.id = i.ref_id;

  insert into public.deduction_carry_forwards (organisation_id, employee_id, code, amount, from_payslip_id, to_month)
  select p.organisation_id, p.employee_id, s.input_code, sum(i.amount_carried), p.id, (p.period_month + interval '1 month')::date
  from public.payslip_line_items i
  join public.payslips p on p.id = i.payslip_id
  join public.salary_rules s on s.version_id = p.version_id and s.code = i.rule_code
  where p.run_id = p_run_id and i.source <> 'chit'
  group by p.organisation_id, p.employee_id, s.input_code, p.id, p.period_month
  having sum(i.amount_carried) > 0;

  -- Amounts typed in while their deduction is switched off wait too.
  insert into public.deduction_carry_forwards (organisation_id, employee_id, code, amount, from_payslip_id, to_month)
  select p.organisation_id, p.employee_id, o.code, o.amount, p.id, (p.period_month + interval '1 month')::date
  from public.payslips p cross join lateral private.switched_off_amounts(p.id) o
  where p.run_id = p_run_id and o.amount > 0;

  -- EMIs taken from the salary become payments on the ticket.
  insert into public.chit_payments (organisation_id, ticket_id, due_id, holder_id, paid_on, amount, method, payslip_id, received_by)
  select p.organisation_id, d.ticket_id, d.id, private.chit_holder_at(d.ticket_id, d.month_no), private.today_in_india(),
         i.amount_taken, 'salary', p.id, (select auth.uid())
  from public.payslip_line_items i
  join public.payslips p on p.id = i.payslip_id
  join public.chit_dues d on d.id = i.ref_id
  where p.run_id = p_run_id and i.source = 'chit' and i.amount_taken > 0;

  -- Any other month still being worked on, earlier or later, may hold the same items.
  for e in select p.employee_id from public.payslips p where p.run_id = p_run_id loop
    perform private.mark_payrolls_stale(v_run.organisation_id, e.employee_id, '-infinity');
  end loop;
end $$;

-- Replaces phase 2a's version: EMIs with no rule to take them.
create or replace function public.payroll_run_warnings(p_run_id uuid)
returns table (payslip_id uuid, kind text, amount numeric)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare v_run public.payroll_runs;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  return query
  -- deductions that can't be cut are more than the limit on their own
  select p.id, 'over_limit'::text, p.total_deductions - p.deduction_limit
  from public.payslips p where p.run_id = p_run_id and p.total_deductions > p.deduction_limit
  union all
  select p.id, 'carried', sum(i.amount_carried)
  from public.payslips p join public.payslip_line_items i on i.payslip_id = p.id
  where p.run_id = p_run_id group by p.id having sum(i.amount_carried) > 0
  union all
  -- typed in, but the deduction is switched off
  select p.id, 'switched_off', sum(o.amount)
  from public.payslips p cross join lateral private.switched_off_amounts(p.id) o
  where p.run_id = p_run_id group by p.id having sum(o.amount) > 0
  union all
  -- bills waiting, but the salary structure has no rule to deduct them
  select p.id, 'no_parcel_rule', sum(b.amount)
  from public.payslips p
  join public.parcel_bills b on b.employee_id = p.employee_id and b.payslip_id is null
    and b.bill_date <= private.month_end(p.period_month)
  where p.run_id = p_run_id and v_run.status <> 'locked'
    and not exists (select 1 from public.salary_rules s
                    where s.version_id = p.version_id and s.amount_type = 'input' and s.input_code = 'PARCEL')
  group by p.id
  union all
  -- EMIs set to come off the salary, but the salary structure has no chit rule
  select p.id, 'no_chit_rule', sum(c.amount_left)
  from public.payslips p cross join lateral private.chit_salary_dues(p.employee_id, p.period_month) c
  where p.run_id = p_run_id and v_run.status <> 'locked'
    and not exists (select 1 from public.salary_rules s where s.version_id = p.version_id and s.amount_type = 'chit')
  group by p.id;
end $$;

-- Someone who leaves pays at the desk from then on. EMIs up to the month they leave stay as they are.
create function private.chit_employee_left()
returns trigger language plpgsql security definer set search_path = '' as $$
declare h record;
begin
  if not ((new.date_of_leaving is not null and new.date_of_leaving is distinct from old.date_of_leaving)
          or (old.is_active and not new.is_active)) then
    return new;
  end if;
  for h in select x.ticket_id from public.chit_ticket_holders x where x.employee_id = new.id and x.to_month_no is null loop
    update public.chit_tickets set default_method = 'desk' where id = h.ticket_id;
    update public.chit_dues d set method = 'desk'
    where d.ticket_id = h.ticket_id and d.method = 'salary' and private.chit_due_left(d.id) > 0
      and (new.date_of_leaving is null or d.due_month > new.date_of_leaving)
      and not private.in_approved_payroll(d.id);
    perform private.chit_ticket_changed(h.ticket_id);
  end loop;
  return new;
end $$;
create trigger chit_employee_left after update of is_active, date_of_leaving on public.employees
  for each row execute function private.chit_employee_left();

-- ---------------------------------------------------------------------------
-- Sample data: switches, the order of cutting and a chit rule in both sample structures
-- ---------------------------------------------------------------------------
create function private.sample_deduction_rules(p_version_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_org uuid;
begin
  select v.organisation_id into v_org from public.structure_versions v where v.id = p_version_id;
  update public.salary_rules set employee_switch = code,
    deduction_priority = case code when 'ADVANCE' then 20 when 'PARCEL' then 30 end
  where version_id = p_version_id and code in ('PT', 'ADVANCE', 'PARCEL');
  update public.salary_rules set wage_treatment = 'wages' where version_id = p_version_id and code = 'ARREARS';
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, sign, employee_switch, deduction_priority)
  values (v_org, p_version_id, 115, 'CHIT', 'Chit', 'DED', 'chit', -1, 'CHIT', 10);
  if not exists (select 1 from public.salary_rules where version_id = p_version_id and code = 'PARCEL') then
    insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type, input_code, sign, employee_switch, deduction_priority)
    values (v_org, p_version_id, 130, 'PARCEL', 'Parcel bill deductions', 'DED', 'input', 'PARCEL', -1, 'PARCEL', 30);
  end if;
end $$;

-- Creates a payroll run without looking at the date; public.create_payroll_run does that. Sample data builds past months.
create function private.build_payroll_run(p_organisation_id uuid, p_outlet_id uuid, p_period_month date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_month date := date_trunc('month', p_period_month)::date;
  v_id    uuid;
begin
  perform private.assert_payroll_access(p_organisation_id);
  if p_outlet_id is not null and not exists (
    select 1 from public.outlets o where o.id = p_outlet_id and o.organisation_id = p_organisation_id) then
    raise exception 'Outlet not found';
  end if;
  if exists (select 1 from public.payroll_runs r
             where r.organisation_id = p_organisation_id and r.period_month = v_month
               and r.outlet_id is not distinct from p_outlet_id) then
    raise exception 'A payroll for this month already exists';
  end if;

  insert into public.payroll_runs (organisation_id, outlet_id, period_month, run_no, created_by)
  values (p_organisation_id, p_outlet_id, v_month,
          'PAY-' || to_char(v_month, 'YYYY-MM') || '-' || lpad(private.next_no(p_organisation_id, 'payroll_run')::text, 3, '0'),
          (select auth.uid()))
  returning id into v_id;

  if private.add_run_payslips(v_id) = 0 then
    raise exception 'No one to pay for this month: no employee has a contract covering it';
  end if;
  perform public.calculate_payroll_run(v_id);
  return v_id;
end $$;

create or replace function public.load_sample_data(p_organisation_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_org      public.organisations;
  v_main     uuid;
  v_beach    uuid;
  v_pt       uuid;
  v_monthly  uuid;
  v_daily    uuid;
  v_ver      uuid;
  v_month1   date := (date_trunc('month', current_date) - interval '2 months')::date;  -- locked
  v_month2   date := (date_trunc('month', current_date) - interval '1 month')::date;   -- calculated
  v_run      uuid;
  v_emp      uuid;
  e          record;
begin
  perform private.assert_payroll_access(p_organisation_id);
  select * into v_org from public.organisations where id = p_organisation_id;
  if exists (select 1 from public.employees where organisation_id = p_organisation_id) then
    raise exception 'Sample data can only be loaded into an organisation with no employees';
  end if;

  -- Outlets
  insert into public.outlets (organisation_id, name, state_code) values (p_organisation_id, 'Main restaurant', v_org.state_code)
  on conflict (organisation_id, name) do nothing;
  insert into public.outlets (organisation_id, name, state_code) values (p_organisation_id, 'Beach road outlet', v_org.state_code)
  on conflict (organisation_id, name) do nothing;
  select id into v_main  from public.outlets where organisation_id = p_organisation_id and name = 'Main restaurant';
  select id into v_beach from public.outlets where organisation_id = p_organisation_id and name = 'Beach road outlet';

  -- Professional Tax: sample slabs only; replace them with your state's
  if not exists (select 1 from public.slab_tables where organisation_id = p_organisation_id and code = 'PT') then
    insert into public.slab_tables (organisation_id, code, name, state_code)
    values (p_organisation_id, 'PT', 'Professional tax (sample slabs: replace with your state''s)', v_org.state_code)
    returning id into v_pt;
    insert into public.slab_rows (organisation_id, slab_table_id, from_amount, amount) values
      (p_organisation_id, v_pt, 0, 0),
      (p_organisation_id, v_pt, 15000, 150),
      (p_organisation_id, v_pt, 20000, 200);
  end if;

  -- The sample structures deduct Professional tax, which a new organisation starts without.
  update public.organisation_settings set deductions_enabled = array_append(array_remove(deductions_enabled, 'PT'), 'PT')
  where organisation_id = p_organisation_id;

  -- Monthly staff
  v_monthly := public.create_salary_structure(p_organisation_id, 'Monthly staff', 'Kitchen and service staff paid by the month');
  select id into v_ver from public.structure_versions where structure_id = v_monthly and status = 'draft';
  delete from public.salary_rules where version_id = v_ver;
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type,
    base_codes, percent_value, slab_code, input_code, unit_divisor, prorate, sign) values
    (p_organisation_id, v_ver,  10, 'BASIC',     'Basic',                        'BASIC', 'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  20, 'DA',        'Dearness allowance',           'DA',    'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  30, 'HRA',       'House rent allowance',         'ALW',   'contract', null, null, null, null, null, true, 1),
    (p_organisation_id, v_ver,  40, 'OT',        'Overtime',                     'ALW',   'per_unit', '{BASIC,DA}', 200, null, 'OT_HOURS', 208, false, 1),
    (p_organisation_id, v_ver,  50, 'INCENTIVE', 'Incentive',                    'ALW',   'input', null, null, null, 'INCENTIVE', null, false, 1),
    (p_organisation_id, v_ver,  60, 'TIPS',      'Tips and service charge share','ALW',   'input', null, null, null, 'TIP_SHARE', null, false, 1),
    (p_organisation_id, v_ver,  70, 'ARREARS',   'Arrears',                      'ALW',   'input', null, null, null, 'ARREARS', null, false, 1),
    (p_organisation_id, v_ver, 100, 'GROSS',     'Gross pay',                    'GROSS', 'sum', '{BASIC,DA,ALW}', null, null, null, null, false, 1),
    (p_organisation_id, v_ver, 110, 'PT',        'Professional tax',             'DED',   'slab', '{GROSS}', null, 'PT', null, null, false, -1),
    (p_organisation_id, v_ver, 120, 'ADVANCE',   'Advance recovery',             'DED',   'input', null, null, null, 'ADVANCE', null, false, -1),
    (p_organisation_id, v_ver, 130, 'PARCEL',    'Parcel bill deductions',   'DED',   'input', null, null, null, 'PARCEL', null, false, -1),
    (p_organisation_id, v_ver, 200, 'NET',       'Net pay',                      'NET',   'sum', '{GROSS,DED}', null, null, null, null, false, 1);
  perform private.sample_deduction_rules(v_ver);
  perform public.activate_structure_version(v_ver, v_month1);

  -- Daily-wage staff
  v_daily := public.create_salary_structure(p_organisation_id, 'Daily-wage staff', 'Casual staff paid for the days they work');
  select id into v_ver from public.structure_versions where structure_id = v_daily and status = 'draft';
  delete from public.salary_rules where version_id = v_ver;
  insert into public.salary_rules (organisation_id, version_id, sequence, code, name, category_code, amount_type,
    base_codes, percent_value, input_code, unit_divisor, sign) values
    (p_organisation_id, v_ver,  10, 'BASIC',   'Daily wage',                    'BASIC', 'contract', null, null, null, null, 1),
    (p_organisation_id, v_ver,  40, 'OT',      'Overtime',                      'ALW',   'per_unit', '{BASIC}', 200, 'OT_HOURS', 8, 1),
    (p_organisation_id, v_ver,  60, 'TIPS',    'Tips and service charge share', 'ALW',   'input', null, null, 'TIP_SHARE', null, 1),
    (p_organisation_id, v_ver, 100, 'GROSS',   'Gross pay',                     'GROSS', 'sum', '{BASIC,ALW}', null, null, null, 1),
    (p_organisation_id, v_ver, 120, 'ADVANCE', 'Advance recovery',              'DED',   'input', null, null, 'ADVANCE', null, -1),
    (p_organisation_id, v_ver, 200, 'NET',     'Net pay',                       'NET',   'sum', '{GROSS,DED}', null, null, null, 1);
  perform private.sample_deduction_rules(v_ver);
  perform public.activate_structure_version(v_ver, v_month1);

  -- Staff (fictional names)
  for e in select * from (values
    ('Rajesh Kumar',   'Head chef',          'Kitchen',      'main',  date '2022-06-01', 'monthly', '{"BASIC":18000,"DA":4000,"HRA":6000}'::jsonb),
    ('Anitha Menon',   'Restaurant manager', 'Service',      'main',  date '2021-03-15', 'monthly', '{"BASIC":20000,"DA":4000,"HRA":8000}'::jsonb),
    ('Suresh Babu',    'Cook',               'Kitchen',      'main',  date '2023-08-01', 'monthly', '{"BASIC":11000,"DA":2500,"HRA":3500}'::jsonb),
    ('Fathima Rahman', 'Cashier',            'Service',      'main',  date '2024-01-10', 'monthly', '{"BASIC":9500,"DA":2000,"HRA":2500}'::jsonb),
    ('Arun Das',       'Steward',            'Service',      'main',  date '2024-11-01', 'monthly', '{"BASIC":8500,"DA":1500,"HRA":2000}'::jsonb),
    ('Manoj Paul',     'Dishwasher',         'Kitchen',      'main',  date '2025-05-01', 'daily',   '{"BASIC":650}'::jsonb),
    ('Deepa Nair',     'Cook',               'Kitchen',      'beach', date '2023-02-01', 'monthly', '{"BASIC":10500,"DA":2500,"HRA":3000}'::jsonb),
    ('Vinod Thomas',   'Captain',            'Service',      'beach', date '2022-09-01', 'monthly', '{"BASIC":12000,"DA":2500,"HRA":3500}'::jsonb),
    ('Lakshmi Pillai', 'Kitchen helper',     'Kitchen',      'beach', null,              'monthly', '{"BASIC":8000,"DA":1500,"HRA":1500}'::jsonb),
    ('Ravi Shankar',   'Cleaner',            'Housekeeping', 'beach', date '2025-08-01', 'daily',   '{"BASIC":550}'::jsonb)
  ) as t(full_name, designation, department, outlet, joined, basis, comps) loop
    insert into public.employees (organisation_id, outlet_id, full_name, designation, department, state_code,
      date_of_joining, phone, bank_account, ifsc)
    values (p_organisation_id, case e.outlet when 'main' then v_main else v_beach end, e.full_name, e.designation,
      e.department, v_org.state_code,
      coalesce(e.joined, v_month2 + 9),                     -- Lakshmi joins on the 10th of last month
      '98470' || lpad((floor(random() * 100000))::int::text, 5, '0'),
      '0001' || lpad((floor(random() * 100000000))::int::text, 8, '0'), 'SAMP0000001')
    returning id into v_emp;
    perform public.save_contract(v_emp, case e.basis when 'daily' then v_daily else v_monthly end,
      greatest(coalesce(e.joined, v_month2 + 9), v_month1), e.basis, e.comps);
  end loop;

  -- Two months ago: calculated, approved and locked
  v_run := private.build_payroll_run(p_organisation_id, null, v_month1);
  perform private.sample_month(v_run, 'Rajesh Kumar',   0, 10, '{"INCENTIVE":1500,"PARCEL":600}');
  perform private.sample_month(v_run, 'Suresh Babu',    1,  6, '{"PARCEL":600}');
  perform private.sample_month(v_run, 'Fathima Rahman', 0,  0, '{"TIP_SHARE":1200,"PARCEL":600}');
  perform private.sample_month(v_run, 'Arun Das',       2,  4, '{"TIP_SHARE":1800,"ADVANCE":1000,"PARCEL":600}');
  perform private.sample_month(v_run, 'Manoj Paul',     5,  0, '{}');
  perform private.sample_month(v_run, 'Vinod Thomas',   0,  8, '{"TIP_SHARE":2200}');
  perform private.sample_month(v_run, 'Ravi Shankar',   6,  0, '{"TIP_SHARE":500}');
  perform public.calculate_payroll_run(v_run);
  perform public.approve_payroll_run(v_run);
  perform public.lock_payroll_run(v_run);

  -- Last month: calculated, ready to review
  v_run := private.build_payroll_run(p_organisation_id, null, v_month2);
  perform private.sample_month(v_run, 'Rajesh Kumar',   0, 12, '{"INCENTIVE":2000,"PARCEL":600}');
  perform private.sample_month(v_run, 'Anitha Menon',   1,  0, '{"INCENTIVE":3000}');
  perform private.sample_month(v_run, 'Suresh Babu',    0,  8, '{"PARCEL":600}');
  perform private.sample_month(v_run, 'Fathima Rahman', 0,  0, '{"TIP_SHARE":1400,"PARCEL":600}');
  perform private.sample_month(v_run, 'Arun Das',       0,  6, '{"TIP_SHARE":2100,"ADVANCE":1000,"PARCEL":600}');
  perform private.sample_month(v_run, 'Manoj Paul',     4,  3, '{}');
  perform private.sample_month(v_run, 'Deepa Nair',     2,  0, '{"PARCEL":600}');
  perform private.sample_month(v_run, 'Vinod Thomas',   0, 10, '{"TIP_SHARE":2600,"ARREARS":500}');
  perform private.sample_month(v_run, 'Ravi Shankar',   5,  0, '{"TIP_SHARE":600,"ADVANCE":500}');
  perform public.calculate_payroll_run(v_run);
end $$;

-- ---------------------------------------------------------------------------
-- Row-level security and privileges: read only for the front desk and payroll; every change goes through a function.
-- Employees have no access.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['chit_groups', 'chit_schedule', 'chit_tickets', 'chit_ticket_holders', 'chit_dues', 'chit_draws', 'chit_payments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated
                    using (organisation_id in (select private.chit_organisation_ids()))', t || '_select', t);
  end loop;
end $$;

-- Functions: nothing for anon, and the private ones only for other functions.
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where (n.nspname = 'private' and p.proname in ('chit_due_left', 'chit_month_no', 'chit_holder_at', 'chit_commission',
                    'chit_cash_in_hand', 'chit_payroll_status', 'chit_ticket_changed', 'chit_group_for', 'chit_group_for_ticket',
                    'check_chit_holder', 'chit_group_read', 'chit_salary_dues', 'chit_employee_left', 'sample_deduction_rules',
                    'build_payroll_run'))
              or (n.nspname = 'public' and p.proname in ('save_chit_group', 'delete_chit_group', 'set_chit_schedule', 'add_chit_ticket',
                    'remove_chit_ticket', 'start_chit_group', 'close_chit_group', 'record_chit_draw', 'void_chit_draw',
                    'record_chit_payment', 'void_chit_payment', 'set_chit_method', 'transfer_chit_ticket', 'close_chit_ticket',
                    'import_chit_sheet', 'chit_group_months', 'chit_follow_up', 'chit_ticket_balances', 'chit_comparison')) loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    if f.nspname = 'public' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
