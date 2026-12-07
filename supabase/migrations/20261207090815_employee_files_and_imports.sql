-- Employee photo and ID card (files in private storage), and bulk imports of
-- attendance and advance recovery for a payroll run.

-- ---------------------------------------------------------------------------
-- Photo and ID card on the employee
-- ---------------------------------------------------------------------------
alter table public.employees
  add column photo_path   text,
  add column id_card_type text check (id_card_type in ('aadhaar', 'voter_id', 'driving_licence', 'passport', 'pan', 'other')),
  add column id_card_path text;

grant insert (photo_path, id_card_type, id_card_path), update (photo_path, id_card_type, id_card_path)
  on public.employees to authenticated;

-- Files live at <organisation_id>/<employee_id>/<file> in a private bucket.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('employee-files', 'employee-files', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do nothing;

create policy employee_files_select on storage.objects for select to authenticated
  using (bucket_id = 'employee-files'
         and (storage.foldername(name))[1] in (select o::text from private.payroll_organisation_ids() o));
create policy employee_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'employee-files'
              and (storage.foldername(name))[1] in (select o::text from private.payroll_organisation_ids() o));
create policy employee_files_update on storage.objects for update to authenticated
  using (bucket_id = 'employee-files'
         and (storage.foldername(name))[1] in (select o::text from private.payroll_organisation_ids() o))
  with check (bucket_id = 'employee-files'
              and (storage.foldername(name))[1] in (select o::text from private.payroll_organisation_ids() o));
create policy employee_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'employee-files'
         and (storage.foldername(name))[1] in (select o::text from private.payroll_organisation_ids() o));

-- ---------------------------------------------------------------------------
-- Imports: all rows are saved together, or none if any row is wrong.
-- ---------------------------------------------------------------------------
-- Finds the payslip in a run for each employee number; raises listing the ones not found.
create function private.run_payslip_map(p_run_id uuid, p_rows jsonb)
returns table (employee_no text, payslip_id uuid, organisation_id uuid, month_days integer, row_data jsonb)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_run     public.payroll_runs;
  v_missing text;
  v_dupes   text;
begin
  select * into v_run from public.payroll_runs where id = p_run_id;
  if not found then raise exception 'Payroll run not found'; end if;
  perform private.assert_payroll_access(v_run.organisation_id);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'The file has no rows to import';
  end if;

  select string_agg(n, ', ') into v_dupes from (
    select upper(trim(r ->> 'employee_no')) n from jsonb_array_elements(p_rows) r
    group by 1 having count(*) > 1) d;
  if v_dupes is not null then raise exception 'These employee numbers appear more than once: %', v_dupes; end if;

  select string_agg(upper(trim(r ->> 'employee_no')), ', ') into v_missing
  from jsonb_array_elements(p_rows) r
  where not exists (select 1 from public.payslips p join public.employees e on e.id = p.employee_id
                    where p.run_id = p_run_id and e.employee_no = upper(trim(r ->> 'employee_no')));
  if v_missing is not null then
    raise exception 'These employee numbers are not in this payroll run: %', v_missing;
  end if;

  return query
    select e.employee_no, p.id, p.organisation_id, p.month_days, r
    from jsonb_array_elements(p_rows) r
    join public.employees e on e.employee_no = upper(trim(r ->> 'employee_no')) and e.organisation_id = v_run.organisation_id
    join public.payslips p on p.employee_id = e.id and p.run_id = p_run_id;
end $$;

-- Rows: [{"employee_no": "E0001", "lop_days": 2, "ot_hours": 6}]
create function public.import_attendance(p_run_id uuid, p_rows jsonb)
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
    insert into public.payslip_worked_days (payslip_id, organisation_id, code, days, hours) values
      (m.payslip_id, m.organisation_id, 'LOP', v_lop, 0),
      (m.payslip_id, m.organisation_id, 'OT_HOURS', 0, v_ot)
    on conflict (payslip_id, code) do update set days = excluded.days, hours = excluded.hours;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Rows: [{"employee_no": "E0001", "amount": 1000, "note": "Advance of 5,000 on 2 Nov"}]; 0 removes it.
create function public.import_advances(p_run_id uuid, p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  m     record;
  v_amt numeric;
  n     integer := 0;
begin
  for m in select * from private.run_payslip_map(p_run_id, p_rows) loop
    v_amt := coalesce(nullif(trim(m.row_data ->> 'amount'), '')::numeric, 0);
    if v_amt < 0 then raise exception '%: advance amount can''t be negative', m.employee_no; end if;
    if v_amt = 0 then
      delete from public.payslip_inputs where payslip_id = m.payslip_id and code = 'ADVANCE';
    else
      insert into public.payslip_inputs (payslip_id, organisation_id, code, amount, note)
      values (m.payslip_id, m.organisation_id, 'ADVANCE', v_amt, nullif(trim(m.row_data ->> 'note'), ''))
      on conflict (payslip_id, code) do update set amount = excluded.amount, note = excluded.note;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

revoke execute on function private.run_payslip_map(uuid, jsonb) from public, anon, authenticated;
revoke execute on function public.import_attendance(uuid, jsonb), public.import_advances(uuid, jsonb) from public, anon;
grant execute on function public.import_attendance(uuid, jsonb), public.import_advances(uuid, jsonb) to authenticated;
