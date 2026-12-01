-- HHD Tracking: process/shift templates, Custodian self-collection and multi-device HOTO
begin;

create table if not exists public.process_master (
  id uuid primary key default gen_random_uuid(),
  site_code text not null,
  process_name text not null,
  approved_hhd_quantity integer not null check (approved_hhd_quantity >= 1),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists process_master_site_name_uq
  on public.process_master(site_code, lower(trim(process_name)));

create table if not exists public.shift_master (
  id uuid primary key default gen_random_uuid(),
  site_code text not null,
  shift_code text not null check (shift_code in ('A','B','C')),
  shift_name text not null,
  start_time time,
  end_time time,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(site_code,shift_code)
);
insert into public.shift_master(site_code,shift_code,shift_name)
select s."Site",v.shift_code,'Shift '||v.shift_code
from public.sites s
cross join (values('A'),('B'),('C')) v(shift_code)
on conflict(site_code,shift_code) do nothing;

create table if not exists public.process_shift_templates (
  id uuid primary key default gen_random_uuid(),
  site_code text not null,
  process_id uuid not null references public.process_master(id) on delete restrict,
  shift_code text not null check (shift_code in ('A','B','C')),
  effective_from date not null default current_date,
  effective_to date,
  working_days smallint[] not null default array[0,1,2,3,4,5,6]::smallint[],
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (effective_to is null or effective_to >= effective_from)
);
create unique index if not exists process_shift_template_effective_uq
  on public.process_shift_templates(site_code,process_id,shift_code,effective_from);

create table if not exists public.process_shift_template_custodians (
  id uuid primary key default gen_random_uuid(),
  template_id uuid not null references public.process_shift_templates(id) on delete cascade,
  employee_id text not null,
  authorized_quantity integer not null check (authorized_quantity >= 1),
  created_at timestamptz not null default now(),
  unique(template_id,employee_id)
);

create table if not exists public.process_shift_runs (
  id uuid primary key default gen_random_uuid(),
  template_id uuid not null references public.process_shift_templates(id) on delete restrict,
  site_code text not null,
  process_id uuid not null references public.process_master(id) on delete restrict,
  process_name text not null,
  shift_code text not null check (shift_code in ('A','B','C')),
  work_date date not null,
  process_cap integer not null check (process_cap >= 1),
  status text not null default 'open' check (status in ('open','closed','cancelled')),
  generated_by uuid references auth.users(id) on delete set null,
  generated_at timestamptz not null default now(),
  unique(template_id,work_date)
);
create index if not exists process_shift_runs_site_date_idx
  on public.process_shift_runs(site_code,work_date,shift_code,process_name);

alter table public.allocation_entitlements
  add column if not exists process_shift_run_id uuid references public.process_shift_runs(id) on delete restrict,
  add column if not exists work_date date,
  add column if not exists shift_code text;
alter table public.allocation_entitlements
  drop constraint if exists allocation_entitlements_shift_code_check;
alter table public.allocation_entitlements
  add constraint allocation_entitlements_shift_code_check
  check (shift_code is null or shift_code in ('A','B','C'));
drop index if exists public.allocation_one_active_employee_process_uq;
create unique index if not exists allocation_one_active_employee_process_shift_uq
  on public.allocation_entitlements(
    site_code,employee_id,lower(process),coalesce(shift_code,''),coalesce(work_date,date '1900-01-01')
  ) where status='active';

create table if not exists public.hoto_batches (
  id uuid primary key default gen_random_uuid(),
  site_code text not null,
  process_name text not null,
  shift_code text not null check (shift_code in ('A','B','C')),
  shift_date date not null,
  batch_type text not null check (batch_type in ('handover','takeover','mid_shift_swap')),
  worker_id text not null,
  worker_name text not null,
  worker_type text not null check (worker_type in ('GC','TL')),
  worker_validation_source text not null default 'hr_master',
  manual_override_reason text,
  status text not null default 'open' check (status in ('open','completed','cancelled')),
  performed_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
create index if not exists hoto_batches_site_date_idx on public.hoto_batches(site_code,shift_date,shift_code,created_at desc);

alter table public.hoto_transactions
  add column if not exists batch_id uuid references public.hoto_batches(id) on delete set null,
  add column if not exists process_shift_run_id uuid references public.process_shift_runs(id) on delete set null,
  add column if not exists process_name text,
  add column if not exists custodian_employee_id text;

alter table public.process_master enable row level security;
alter table public.shift_master enable row level security;
alter table public.process_shift_templates enable row level security;
alter table public.process_shift_template_custodians enable row level security;
alter table public.process_shift_runs enable row level security;
alter table public.hoto_batches enable row level security;
revoke all on public.process_master,public.shift_master,public.process_shift_templates,
  public.process_shift_template_custodians,public.process_shift_runs,public.hoto_batches
  from public,anon,authenticated;

-- A Custodian is allowed to physically collect HHDs only against their own authenticated Employee ID.
update public.role_permissions
   set is_allowed=true,data_scope='own',updated_at=now()
 where role_code='assigned_employee' and permission_code='employee_collection.scan_assign';
-- Asset Manager no longer maps Custodian assignments; only the Custodian's own account can collect.
update public.role_permissions
   set is_allowed=false,updated_at=now()
 where role_code='operations_spoc' and permission_code='distribution.assign_device';

-- Return only on-roll people who actually have the Custodian role at this site.
create or replace function public.hhd_list_allocatable_employees(p_site_code text)
returns jsonb language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare v_scope text; v_employee text; v_rows jsonb;
begin
  v_scope:=public.hhd_permission_scope('distribution','view',p_site_code);
  if v_scope is null then raise exception 'Forbidden: distribution employee lookup permission required'; end if;
  select employee_id into v_employee from public.app_users
   where user_id=auth.uid() and account_status='active';
  select coalesce(jsonb_agg(jsonb_build_object(
    'employee_id',e.employee_id,'employee_name',e.employee_name,
    'designation',e.designation,'process',e.process,'site_code',e.site_code
  ) order by e.employee_name),'[]'::jsonb)
  into v_rows
  from public.onroll_employee_master e
  join public.app_users u on u.user_id=e.linked_user_id and u.account_status='active'
  where e.site_code=p_site_code and e.employment_status='active'
    and exists(
      select 1 from public.user_role_assignments ura
       where ura.user_id=u.user_id and ura.role_code='assigned_employee'
         and ura.site_code=p_site_code and ura.is_active and ura.valid_from<=now()
         and (ura.valid_until is null or ura.valid_until>now())
    )
    and (v_scope<>'own' or e.employee_id=v_employee);
  return v_rows;
end; $$;


-- Obsolete Asset Manager virtual mapping is disabled. Asset Manager performs only HOTO.
revoke all on function public.hhd_scan_assign_device(text,uuid,text) from public,anon,authenticated;

create or replace function public.hhd_list_custodian_device_assignments(p_site_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_scope text;
  v_employee_id text;
  v_rows jsonb;
begin
  v_scope:=coalesce(
    public.hhd_permission_scope('distribution','view',p_site_code),
    public.hhd_permission_scope('employee_collection','view',p_site_code)
  );
  if v_scope is null then raise exception 'Forbidden: Custodian assignment list access denied'; end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=auth.uid() and account_status='active';
  select coalesce(jsonb_agg(to_jsonb(x) order by x.assigned_at desc),'[]'::jsonb)
    into v_rows
    from (
      select da.id as assignment_id,da.device_serial,d.imei_number,d."Make" as make,d."Model" as model,
             da.employee_id,e.employee_name,e.designation,ae.process,ae.shift_code,ae.work_date,
             ae.process_shift_run_id,ae.authorized_quantity,
             da.assigned_at,da.assigned_by,da.status as assignment_status,
             p.owner_department,p.stock_state,p.physical_condition,p.functional_condition,
             p.current_holder_type,p.current_holder_employee_id,
             case when p.current_holder_type='offroll' then coalesce(w.employee_name,ht.to_holder_name,p.current_holder_employee_id)
                  when p.current_holder_type='it' then 'IT Department'
                  when p.current_holder_type='onroll' then coalesce(holder.employee_name,p.current_holder_employee_id)
                  when p.owner_department='operations' and p.current_holder_employee_id is null then 'Operations Inventory'
                  else p.current_holder_employee_id end as current_holder_name
        from public.device_assignments da
        join public.devices d on d."Serial"=da.device_serial
        join public.device_stock_positions p on p.device_serial=da.device_serial
        join public.onroll_employee_master e on e.employee_id=da.employee_id
        join public.allocation_entitlements ae on ae.id=da.allocation_id
        left join public.onroll_employee_master holder on holder.employee_id=p.current_holder_employee_id
        left join public.offroll_worker_master w
          on upper(w.employee_id)=upper(p.current_holder_employee_id) and w.site_code=p.site_code
        left join lateral (
          select h.to_holder_name from public.hoto_transactions h
           where h.device_serial=da.device_serial and h.to_holder_type='offroll'
             and upper(h.to_holder_employee_id)=upper(p.current_holder_employee_id)
           order by h.performed_at desc limit 1
        ) ht on true
       where da.site_code=p_site_code and da.status='active'
         and (v_scope<>'own' or da.employee_id=v_employee_id)
    ) x;
  return v_rows;
end;
$$;

create or replace function public.hhd_list_process_master(p_site_code text)
returns jsonb language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare v_rows jsonb;
begin
  if not (public.hhd_has_permission('distribution','view',p_site_code)
       or public.hhd_has_permission('employee_collection','view',p_site_code)) then
    raise exception 'Forbidden: process list access denied';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'site_code',p.site_code,'process_name',p.process_name,
    'approved_hhd_quantity',p.approved_hhd_quantity,'is_active',p.is_active,
    'updated_at',p.updated_at
  ) order by p.process_name),'[]'::jsonb)
  into v_rows from public.process_master p
  where p.site_code=p_site_code and p.is_active;
  return v_rows;
end; $$;

create or replace function public.hhd_upsert_process_master(
  p_site_code text,p_process_name text,p_approved_hhd_quantity integer,p_is_active boolean default true,
  p_process_id uuid default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare v_actor uuid:=auth.uid(); v_process public.process_master%rowtype; v_old integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_site_code is null or trim(p_process_name)='' or p_approved_hhd_quantity<1 then
    raise exception 'Site, process name and a positive HHD quantity are required';
  end if;
  if not (public.hhd_has_permission('distribution','create',p_site_code)
       or public.hhd_has_permission('distribution','update',p_site_code)) then
    raise exception 'Forbidden: Allocator process management access denied';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(lower(p_site_code),71024));
  if p_process_id is not null then
    select * into v_process from public.process_master
     where id=p_process_id and site_code=p_site_code for update;
  else
    select * into v_process from public.process_master
     where site_code=p_site_code and lower(trim(process_name))=lower(trim(p_process_name)) for update;
  end if;
  if found then
    if not public.hhd_has_permission('distribution','update',p_site_code) then
      raise exception 'Forbidden: process update permission required';
    end if;
    v_old:=v_process.approved_hhd_quantity;
    if exists(
      select 1 from public.process_shift_templates t
      join public.process_shift_template_custodians c on c.template_id=t.id
      where t.process_id=v_process.id and t.is_active
        and (t.effective_to is null or t.effective_to>=current_date)
      group by t.id having sum(c.authorized_quantity)>p_approved_hhd_quantity
    ) or exists(
      select 1 from public.process_shift_runs r
      join public.allocation_entitlements a on a.process_shift_run_id=r.id and a.status='active'
      where r.process_id=v_process.id and r.status='open' and r.work_date>=current_date
      group by r.id having sum(a.authorized_quantity)>p_approved_hhd_quantity
    ) then
      raise exception 'Process HHD ceiling cannot be lower than any active shift allocation';
    end if;
    update public.process_master set process_name=trim(p_process_name),
      approved_hhd_quantity=p_approved_hhd_quantity,is_active=coalesce(p_is_active,true),
      updated_by=v_actor,updated_at=now()
    where id=v_process.id returning * into v_process;
    update public.process_shift_runs set process_cap=p_approved_hhd_quantity
      where process_id=v_process.id and status='open' and work_date>=current_date;
  else
    if not public.hhd_has_permission('distribution','create',p_site_code) then
      raise exception 'Forbidden: process creation permission required';
    end if;
    insert into public.process_master(site_code,process_name,approved_hhd_quantity,is_active,created_by,updated_by)
    values(p_site_code,trim(p_process_name),p_approved_hhd_quantity,coalesce(p_is_active,true),v_actor,v_actor)
    returning * into v_process;
    v_old:=null;
  end if;
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,
    before_data,after_data,reason)
  values(v_actor,'distribution.process_master_upsert','process_master',v_process.id::text,p_site_code,
    case when v_old is null then null else jsonb_build_object('approved_hhd_quantity',v_old) end,
    jsonb_build_object('process_name',v_process.process_name,'approved_hhd_quantity',v_process.approved_hhd_quantity,
      'is_active',v_process.is_active),'Allocator process configuration');
  return to_jsonb(v_process);
end; $$;

create or replace function public.hhd_save_process_shift_template(
  p_site_code text,p_process_id uuid,p_shift_code text,p_effective_from date,
  p_effective_to date,p_working_days smallint[],p_custodians jsonb,p_template_id uuid default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_template public.process_shift_templates%rowtype;
  v_process public.process_master%rowtype; v_total integer; v_row record; v_rows jsonb;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('distribution','create',p_site_code)
     and not public.hhd_has_permission('distribution','update',p_site_code) then
    raise exception 'Forbidden: Allocator template access denied';
  end if;
  if p_shift_code not in ('A','B','C') or p_effective_from is null
     or (p_effective_to is not null and p_effective_to<p_effective_from)
     or jsonb_typeof(p_custodians)<>'array' or jsonb_array_length(p_custodians)=0 then
    raise exception 'Select a shift, effective date and at least one Custodian allocation';
  end if;
  select * into v_process from public.process_master
   where id=p_process_id and site_code=p_site_code and is_active for update;
  if not found then raise exception 'Select an active process'; end if;
  if exists(
    select 1 from public.process_shift_templates t
    where t.site_code=p_site_code and t.process_id=p_process_id
      and t.shift_code=p_shift_code and t.is_active
      and (p_template_id is null or t.id<>p_template_id)
      and t.effective_from<=coalesce(p_effective_to,'infinity'::date)
      and coalesce(t.effective_to,'infinity'::date)>=p_effective_from
  ) then raise exception 'An active recurring template already overlaps this process and shift date range'; end if;
  select coalesce(sum((x.value->>'authorized_quantity')::integer),0)::integer into v_total
    from jsonb_array_elements(p_custodians) x(value);
  if v_total<1 or v_total>v_process.approved_hhd_quantity then
    raise exception 'Total Custodian quantity for this shift must not exceed the process ceiling of %',v_process.approved_hhd_quantity;
  end if;
  if exists(
    select 1 from jsonb_array_elements(p_custodians) x(value)
    left join public.onroll_employee_master e
      on e.employee_id=x.value->>'employee_id' and e.site_code=p_site_code and e.employment_status='active'
    left join public.app_users u on u.user_id=e.linked_user_id and u.account_status='active'
    left join public.user_role_assignments ura on ura.user_id=u.user_id
      and ura.role_code='assigned_employee' and ura.site_code=p_site_code and ura.is_active
      and ura.valid_from<=now() and (ura.valid_until is null or ura.valid_until>now())
    where e.employee_id is null or u.user_id is null or ura.id is null
       or coalesce((x.value->>'authorized_quantity')::integer,0)<1
  ) then raise exception 'Every Custodian must be an active on-roll employee with an active application login and positive quantity'; end if;
  if p_template_id is not null then
    select * into v_template from public.process_shift_templates
     where id=p_template_id and site_code=p_site_code for update;
    if not found then raise exception 'Shift template not found'; end if;
    update public.process_shift_templates set process_id=p_process_id,shift_code=p_shift_code,
      effective_from=p_effective_from,effective_to=p_effective_to,
      working_days=coalesce(p_working_days,array[0,1,2,3,4,5,6]::smallint[]),
      is_active=true,updated_by=v_actor,updated_at=now()
    where id=p_template_id returning * into v_template;
  else
    insert into public.process_shift_templates(site_code,process_id,shift_code,effective_from,
      effective_to,working_days,is_active,created_by,updated_by)
    values(p_site_code,p_process_id,p_shift_code,p_effective_from,p_effective_to,
      coalesce(p_working_days,array[0,1,2,3,4,5,6]::smallint[]),true,v_actor,v_actor)
    on conflict(site_code,process_id,shift_code,effective_from)
    do update set effective_to=excluded.effective_to,working_days=excluded.working_days,
      is_active=true,updated_by=v_actor,updated_at=now()
    returning * into v_template;
  end if;
  delete from public.process_shift_template_custodians where template_id=v_template.id;
  insert into public.process_shift_template_custodians(template_id,employee_id,authorized_quantity)
  select v_template.id,x.value->>'employee_id',(x.value->>'authorized_quantity')::integer
    from jsonb_array_elements(p_custodians) x(value);
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'distribution.process_shift_template_saved','process_shift_template',v_template.id::text,p_site_code,
    jsonb_build_object('process',v_process.process_name,'shift',p_shift_code,'effective_from',p_effective_from,
      'effective_to',p_effective_to,'total_quantity',v_total,'custodians',p_custodians),
    'Recurring process-shift template updated; existing generated runs remain unchanged');
  select coalesce(jsonb_agg(jsonb_build_object('employee_id',c.employee_id,'employee_name',e.employee_name,
    'authorized_quantity',c.authorized_quantity) order by e.employee_name),'[]'::jsonb)
  into v_rows from public.process_shift_template_custodians c
  join public.onroll_employee_master e on e.employee_id=c.employee_id
  where c.template_id=v_template.id;
  return jsonb_build_object('template_id',v_template.id,'process_id',v_process.id,
    'process_name',v_process.process_name,'shift_code',v_template.shift_code,
    'effective_from',v_template.effective_from,'effective_to',v_template.effective_to,
    'working_days',v_template.working_days,'total_quantity',v_total,'custodians',v_rows);
end; $$;

create or replace function public.hhd_list_process_shift_templates(p_site_code text)
returns jsonb language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare v_rows jsonb;
begin
  if not public.hhd_has_permission('distribution','view',p_site_code) then
    raise exception 'Forbidden: shift template access denied';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'process_id',p.id,'process_name',p.process_name,'approved_hhd_quantity',p.approved_hhd_quantity,
    'shift_code',t.shift_code,'effective_from',t.effective_from,'effective_to',t.effective_to,
    'working_days',t.working_days,'is_active',t.is_active,
    'custodians',coalesce((select jsonb_agg(jsonb_build_object(
      'employee_id',c.employee_id,'employee_name',e.employee_name,'authorized_quantity',c.authorized_quantity
    ) order by e.employee_name) from public.process_shift_template_custodians c
      join public.onroll_employee_master e on e.employee_id=c.employee_id where c.template_id=t.id),'[]'::jsonb)
  ) order by p.process_name,t.shift_code),'[]'::jsonb)
  into v_rows
  from public.process_shift_templates t join public.process_master p on p.id=t.process_id
  where t.site_code=p_site_code and t.is_active;
  return v_rows;
end; $$;

create or replace function public.hhd_generate_process_shift_runs(p_site_code text,p_work_date date)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); t record; v_run_id uuid; v_created integer:=0; v_alloc integer:=0;
  v_cap integer; v_total integer; v_dow smallint; v_inserted integer; v_is_new_run boolean;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('distribution','view',p_site_code) then
    raise exception 'Forbidden: only Allocator, Asset Manager or Admin can generate daily shift runs';
  end if;
  if p_work_date is null then raise exception 'Work date is required'; end if;
  v_dow:=extract(dow from p_work_date)::smallint;
  perform pg_advisory_xact_lock(hashtextextended(lower(p_site_code||p_work_date::text),71025));
  for t in
    select st.id as template_id,st.process_id,st.shift_code,st.working_days,
           pm.process_name,pm.approved_hhd_quantity
    from public.process_shift_templates st
    join public.process_master pm on pm.id=st.process_id
    where st.site_code=p_site_code and st.is_active and pm.is_active
      and st.effective_from<=p_work_date and (st.effective_to is null or st.effective_to>=p_work_date)
      and v_dow=any(st.working_days)
    order by pm.process_name,st.shift_code
  loop
    select coalesce(sum(authorized_quantity),0)::integer into v_total
      from public.process_shift_template_custodians where template_id=t.template_id;
    if v_total>t.approved_hhd_quantity then
      raise exception 'Template % exceeds process ceiling %',t.process_name,t.approved_hhd_quantity;
    end if;
    insert into public.process_shift_runs(template_id,site_code,process_id,process_name,shift_code,
      work_date,process_cap,generated_by)
    values(t.template_id,p_site_code,t.process_id,t.process_name,t.shift_code,p_work_date,
      t.approved_hhd_quantity,v_actor)
    on conflict(template_id,work_date) do nothing
    returning id into v_run_id;
    v_is_new_run := v_run_id is not null;
    if v_is_new_run then
      v_created:=v_created+1;
    else
      select id into v_run_id from public.process_shift_runs
       where template_id=t.template_id and work_date=p_work_date for update;
    end if;
    if exists(select 1 from public.process_shift_runs where id=v_run_id and process_cap<>t.approved_hhd_quantity) then
      -- Existing daily runs retain their original process-cap snapshot.
      null;
    end if;
    if v_is_new_run then
      insert into public.allocation_entitlements(
        site_code,employee_id,process,designation_snapshot,authorized_quantity,status,
        reason,created_by,updated_by,process_shift_run_id,work_date,shift_code
      )
      select p_site_code,c.employee_id,t.process_name,e.designation,c.authorized_quantity,'active',
        'Generated from recurring process-shift template',v_actor,v_actor,v_run_id,p_work_date,t.shift_code
      from public.process_shift_template_custodians c
      join public.onroll_employee_master e on e.employee_id=c.employee_id
        and e.site_code=p_site_code and e.employment_status='active'
      where c.template_id=t.template_id
        and exists(select 1 from public.user_role_assignments ura
          where ura.user_id=e.linked_user_id and ura.role_code='assigned_employee'
            and ura.site_code=p_site_code and ura.is_active and ura.valid_from<=now()
            and (ura.valid_until is null or ura.valid_until>now()));
      get diagnostics v_inserted = row_count;
      v_alloc := v_alloc + v_inserted;
      insert into public.allocation_events(allocation_id,event_type,old_quantity,new_quantity,
        collected_quantity_at_event,reason,performed_by,metadata)
      select a.id,'shift_template_generated',null,a.authorized_quantity,0,
        'Daily shift allocation generated from template',v_actor,
        jsonb_build_object('process_shift_run_id',v_run_id,'work_date',p_work_date,'shift_code',t.shift_code)
      from public.allocation_entitlements a
      where a.process_shift_run_id=v_run_id and a.created_by=v_actor
        and not exists(select 1 from public.allocation_events ev
          where ev.allocation_id=a.id and ev.event_type='shift_template_generated');
    end if;
  end loop;
  return jsonb_build_object('work_date',p_work_date,'runs_created',v_created,'allocations_added',v_alloc);
end; $$;

create or replace function public.hhd_list_process_shift_allocations(p_site_code text,p_work_date date)
returns jsonb language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare v_rows jsonb; v_scope text; v_employee_id text;
begin
  v_scope:=coalesce(public.hhd_permission_scope('distribution','view',p_site_code),
                    public.hhd_permission_scope('employee_collection','view',p_site_code));
  if v_scope is null then raise exception 'Forbidden: process shift allocation access denied'; end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=auth.uid() and account_status='active';
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'allocation_id',a.id,'process_shift_run_id',a.process_shift_run_id,
    'site_code',a.site_code,'employee_id',a.employee_id,'employee_name',e.employee_name,
    'designation',e.designation,'process',a.process,'shift_code',a.shift_code,'work_date',a.work_date,
    'authorized_quantity',a.authorized_quantity,
    'collected_quantity',coalesce(c.collected,0),
    'pending_quantity',greatest(a.authorized_quantity-coalesce(c.collected,0),0),
    'status',a.status,'version',a.version,'process_cap',r.process_cap,
    'is_over_cap',false
  ) order by a.process,a.shift_code,e.employee_name),'[]'::jsonb)
  into v_rows
  from public.allocation_entitlements a
  join public.onroll_employee_master e on e.employee_id=a.employee_id
  join public.process_shift_runs r on r.id=a.process_shift_run_id
  left join lateral (
    select count(*)::integer as collected from public.device_assignments da
    where da.allocation_id=a.id and da.status='active'
  ) c on true
  where a.site_code=p_site_code and a.work_date=p_work_date and a.status='active'
    and (v_scope<>'own' or a.employee_id=v_employee_id);
  return v_rows;
end; $$;

create or replace function public.hhd_update_process_shift_allocation(
  p_allocation_id uuid,p_authorized_quantity integer,p_reason text
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_alloc public.allocation_entitlements%rowtype;
  v_run public.process_shift_runs%rowtype; v_old integer; v_collected integer; v_other integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_alloc from public.allocation_entitlements
   where id=p_allocation_id and status='active' for update;
  if not found then raise exception 'Active shift allocation not found'; end if;
  if not public.hhd_has_permission('distribution','update',v_alloc.site_code) then
    raise exception 'Forbidden: Allocator quantity update denied';
  end if;
  if p_authorized_quantity<1 or nullif(trim(p_reason),'') is null then
    raise exception 'Enter a positive quantity and reason';
  end if;
  select * into v_run from public.process_shift_runs where id=v_alloc.process_shift_run_id for update;
  if not found then raise exception 'Shift run not found'; end if;
  select count(*)::integer into v_collected from public.device_assignments
   where allocation_id=v_alloc.id and status='active';
  if p_authorized_quantity<v_collected then
    raise exception 'Cannot reduce below % HHDs already collected',v_collected;
  end if;
  select coalesce(sum(authorized_quantity),0)::integer into v_other
    from public.allocation_entitlements
   where process_shift_run_id=v_run.id and status='active' and id<>v_alloc.id;
  if v_other+p_authorized_quantity>v_run.process_cap then
    raise exception 'Total Custodian quantity for this process and shift cannot exceed the approved process quantity of %',v_run.process_cap;
  end if;
  v_old:=v_alloc.authorized_quantity;
  update public.allocation_entitlements set authorized_quantity=p_authorized_quantity,
    reason=trim(p_reason),updated_by=v_actor,updated_at=now(),version=version+1
   where id=v_alloc.id returning * into v_alloc;
  insert into public.allocation_events(allocation_id,event_type,old_quantity,new_quantity,
    collected_quantity_at_event,reason,performed_by,metadata)
  values(v_alloc.id,case when p_authorized_quantity>v_old then 'quantity_increased' else 'quantity_reduced' end,
    v_old,p_authorized_quantity,v_collected,trim(p_reason),v_actor,
    jsonb_build_object('process_shift_run_id',v_run.id,'shift_code',v_run.shift_code,'work_date',v_run.work_date));
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,
    before_data,after_data,reason)
  values(v_actor,'distribution.shift_quantity_changed','allocation',v_alloc.id::text,v_alloc.site_code,
    jsonb_build_object('authorized_quantity',v_old),
    jsonb_build_object('authorized_quantity',p_authorized_quantity,'collected_quantity',v_collected),
    trim(p_reason));
  return jsonb_build_object('allocation_id',v_alloc.id,'previous_quantity',v_old,
    'authorized_quantity',p_authorized_quantity,'collected_quantity',v_collected,
    'pending_quantity',greatest(p_authorized_quantity-v_collected,0),'process_cap',v_run.process_cap);
end; $$;

create or replace function public.hhd_custodian_collect_device(
  p_site_code text,p_allocation_id uuid,p_work_date date,p_scan_value text
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_employee_id text; v_alloc public.allocation_entitlements%rowtype;
  v_position public.device_stock_positions%rowtype; v_serial text; v_imei text;
  v_matches integer; v_assignment uuid; v_collected integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code) then
    raise exception 'Forbidden: Custodian self-collection is not permitted';
  end if;
  select e.employee_id into v_employee_id
  from public.app_users u join public.onroll_employee_master e
    on e.employee_id=u.employee_id and e.linked_user_id=u.user_id
  where u.user_id=v_actor and u.account_status='active' and e.employment_status='active'
    and e.site_code=p_site_code;
  if v_employee_id is null then raise exception 'Your active login is not linked to a Custodian at this site'; end if;
  if nullif(trim(p_scan_value),'') is null then raise exception 'Scan HHD Serial or IMEI'; end if;
  perform pg_advisory_xact_lock(hashtextextended(lower(p_site_code||p_work_date::text),71025));
  select * into v_alloc from public.allocation_entitlements
   where id=p_allocation_id and site_code=p_site_code and employee_id=v_employee_id
     and work_date=p_work_date and status='active' for update;
  if not found then raise exception 'No active shift allocation exists for this Custodian and date'; end if;
  select count(*)::integer into v_collected from public.device_assignments
   where allocation_id=v_alloc.id and status='active';
  if v_collected>=v_alloc.authorized_quantity then
    raise exception 'Authorized HHD quantity already collected. Ask the Allocator to increase this shift allocation';
  end if;
  select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
   where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*)::integer into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches=0 then raise exception 'HHD IMEI / Serial not found'; end if;
    if v_matches>1 then raise exception 'IMEI is duplicated. Scan the unique asset Serial'; end if;
    select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
     where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;
  select * into v_position from public.device_stock_positions
   where device_serial=v_serial for update;
  if not found then raise exception 'HHD has no reconciled stock position'; end if;
  if v_position.site_code<>p_site_code or v_position.owner_department<>'operations'
     or v_position.stock_state<>'available' or v_position.physical_condition<>'good'
     or v_position.functional_condition<>'working' or v_position.current_holder_type is not null
     or v_position.current_holder_employee_id is not null then
    raise exception 'HHD must be Good + Working, Available and unheld in Operations stock';
  end if;
  if exists(select 1 from public.device_assignments where device_serial=v_serial and status='active') then
    raise exception 'HHD already has an active Custodian assignment';
  end if;
  if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
    where sl.device_serial=v_serial and sh.status in ('pending_approval','approved','dispatched','partially_received')) then
    raise exception 'HHD is reserved in an open Stock Transfer Order';
  end if;
  insert into public.device_assignments(allocation_id,device_serial,employee_id,site_code,status,assigned_by)
  values(v_alloc.id,v_serial,v_employee_id,p_site_code,'active',v_actor)
  returning id into v_assignment;
  update public.device_stock_positions set stock_state='assigned',
    current_holder_employee_id=v_employee_id,current_holder_type='onroll',
    updated_by=v_actor,updated_at=now(),last_reference_type='custodian_collection',
    last_reference_id=v_assignment::text
  where device_serial=v_serial;
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_device_collected','operations','operations',
    'operations_inventory',null,'onroll_custodian',v_employee_id,p_site_code,
    'device_assignment',v_assignment::text,v_position.physical_condition,v_position.functional_condition,
    'Custodian physically collected the HHD using their own authenticated account.',
    v_actor,jsonb_build_object('allocation_id',v_alloc.id,'process',v_alloc.process,
      'shift_code',v_alloc.shift_code,'work_date',v_alloc.work_date,'process_shift_run_id',v_alloc.process_shift_run_id)
  );
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'employee_collection.self_scan','device_assignment',v_assignment::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_imei,'employee_id',v_employee_id,
      'allocation_id',v_alloc.id,'process',v_alloc.process,'shift_code',v_alloc.shift_code,'work_date',v_alloc.work_date),
    'Custodian physically collected HHD against their own process-shift authorization');
  return jsonb_build_object('assignment_id',v_assignment,'serial',v_serial,'imei',v_imei,
    'employee_id',v_employee_id,'allocation_id',v_alloc.id,'process',v_alloc.process,
    'shift_code',v_alloc.shift_code,'work_date',v_alloc.work_date,
    'collected_quantity',v_collected+1,'authorized_quantity',v_alloc.authorized_quantity,
    'pending_quantity',greatest(v_alloc.authorized_quantity-v_collected-1,0));
end; $$;

create or replace function public.hhd_list_hoto_processes(p_site_code text,p_work_date date,p_shift_code text)
returns jsonb language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare v_rows jsonb;
begin
  if not public.hhd_has_permission('hoto','view',p_site_code)
     and not public.hhd_has_permission('hoto','create',p_site_code)
     and not public.hhd_has_permission('hoto','acknowledge',p_site_code) then
    raise exception 'Forbidden: HOTO process list denied';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('process_name',x.process_name) order by x.process_name),'[]'::jsonb)
  into v_rows
  from (select distinct a.process as process_name
    from public.allocation_entitlements a
    where a.site_code=p_site_code and a.work_date=p_work_date and a.shift_code=p_shift_code
      and a.status='active' and exists(
        select 1 from public.device_assignments da
         where da.allocation_id=a.id and da.status='active'
      )
  ) x;
  return v_rows;
end; $$;

create or replace function public.hhd_hoto_validate_worker(
  p_employee_id text,p_site_code text,p_action text default 'handover'
) returns jsonb
language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare
  v_worker public.offroll_worker_master%rowtype;
  v_permission text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_action not in ('handover','takeover','mid_shift_swap') then
    raise exception 'Unsupported HOTO worker validation action';
  end if;
  v_permission:=case when p_action='takeover' then 'acknowledge'
                     when p_action='mid_shift_swap' then 'swap' else 'create' end;
  if not public.hhd_has_permission('hoto',v_permission,p_site_code) then
    raise exception 'Forbidden: HOTO worker validation is not permitted for this site';
  end if;
  if nullif(trim(p_employee_id),'') is null then
    return jsonb_build_object('valid',false,'available',false,'reason','Enter or scan a GC / TL ID.');
  end if;
  select * into v_worker
  from public.offroll_worker_master w
  where upper(w.employee_id)=upper(trim(p_employee_id))
    and w.site_code=p_site_code and w.employment_status='active'
  order by w.last_synced_at desc limit 1;
  if not found then
    return jsonb_build_object('valid',false,'available',false,
      'reason','GC / TL ID is not active in the HR master for this site.');
  end if;
  if v_worker.last_synced_at is null or v_worker.last_synced_at<now()-interval '26 hours' then
    return jsonb_build_object('valid',false,'available',false,
      'reason','HR worker master is stale. Synchronize HR data before HOTO.');
  end if;
  -- Multiple HHDs per GC/TL are allowed; each HHD remains independently guarded by its physical holder.
  return jsonb_build_object('valid',true,'available',true,
    'worker',jsonb_build_object('employee_id',v_worker.employee_id,
      'employee_name',v_worker.employee_name,'worker_type',v_worker.worker_type,
      'site_code',v_worker.site_code,'process',v_worker.process));
end; $$;

create or replace function public.hhd_hoto_resolve_device(
  p_scan_value text,p_site_code text,p_action text
) returns jsonb
language plpgsql stable security definer
set search_path=public,auth,pg_temp as $$
declare
  v_serial text; v_matches integer;
  v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_assignment public.device_assignments%rowtype;
  v_holder_name text; v_holder_type text; v_worker_type text;
  v_permission text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_action not in ('handover','takeover','mid_shift_swap') then
    raise exception 'Unsupported HOTO action';
  end if;
  v_permission:=case when p_action='takeover' then 'acknowledge'
                     when p_action='mid_shift_swap' then 'swap' else 'create' end;
  if not public.hhd_has_permission('hoto',v_permission,p_site_code) then
    raise exception 'Forbidden: HOTO action is not permitted for this site';
  end if;
  if nullif(trim(p_scan_value),'') is null then
    return jsonb_build_object('valid',false,'reason','Scan or enter the HHD IMEI / barcode.');
  end if;
  select d."Serial" into v_serial from public.devices d
   where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*)::integer into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then
      return jsonb_build_object('valid',false,'reason',
        case when v_matches=0 then 'HHD barcode was not found in the device master.'
             else 'This IMEI matches more than one device. Scan the unique HHD Serial.' end);
    end if;
    select d."Serial" into v_serial from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value)) limit 1;
  end if;
  select * into v_device from public.devices d where d."Serial"=v_serial;
  select * into v_pos from public.device_stock_positions p where p.device_serial=v_serial;
  if not found then return jsonb_build_object('valid',false,'reason','HHD has no reconciled stock position.'); end if;
  if v_pos.site_code<>p_site_code then
    return jsonb_build_object('valid',false,'reason','HHD is not registered at the selected site.');
  end if;
  select * into v_assignment from public.device_assignments da
   where da.device_serial=v_serial and da.site_code=p_site_code and da.status='active'
   order by da.assigned_at desc limit 1;
  if not found then
    return jsonb_build_object('valid',false,'reason','HHD has no active Custodian collection / accountability record.');
  end if;
  if v_pos.current_holder_type='offroll' then
    select coalesce(w.employee_name,h.to_holder_name,v_pos.current_holder_employee_id),
           coalesce(w.worker_type,h.offroll_worker_type)
      into v_holder_name,v_worker_type
      from (select 1) seed
      left join public.offroll_worker_master w
        on upper(w.employee_id)=upper(v_pos.current_holder_employee_id) and w.site_code=p_site_code
      left join lateral (
        select ht.to_holder_name,ht.offroll_worker_type from public.hoto_transactions ht
        where ht.site_code=p_site_code and ht.device_serial=v_serial
          and ht.to_holder_type='offroll' and upper(ht.to_holder_employee_id)=upper(v_pos.current_holder_employee_id)
        order by ht.performed_at desc limit 1
      ) h on true;
    v_holder_type:='offroll';
  elsif v_pos.current_holder_type='onroll' then
    select e.employee_name into v_holder_name from public.onroll_employee_master e
     where upper(e.employee_id)=upper(v_pos.current_holder_employee_id) limit 1;
    v_holder_type:='onroll';
  elsif v_pos.owner_department='it' and v_pos.stock_state='available' then
    v_holder_name:='IT Department'; v_holder_type:='it';
  else
    v_holder_type:=coalesce(v_pos.current_holder_type,'unknown');
    v_holder_name:=v_pos.current_holder_employee_id;
  end if;

  if p_action='handover' then
    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be handed to a GC / TL. Return it to IT for inspection.');
    end if;
    if v_pos.current_holder_type='offroll' then
      return jsonb_build_object('valid',true,'requires_swap',true,
        'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
          'make',v_device."Make",'model',v_device."Model",
          'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
          'primary_employee_id',v_assignment.employee_id),
        'current_holder',jsonb_build_object('employee_id',v_pos.current_holder_employee_id,
          'employee_name',v_holder_name,'worker_type',v_worker_type));
    end if;
    if not (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
       and v_pos.current_holder_type='onroll'
       and v_pos.current_holder_employee_id=v_assignment.employee_id) then
      return jsonb_build_object('valid',false,
        'reason','HHD must first be collected by its linked Custodian using their own login before HOTO.');
    end if;
  elsif p_action='takeover' then
    if v_pos.current_holder_type is distinct from 'offroll'
       or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
      return jsonb_build_object('valid',false,
        'reason','This HHD is not currently held by a GC / TL. A takeover may already have been completed.');
    end if;
  elsif p_action='mid_shift_swap' then
    if v_pos.current_holder_type is distinct from 'offroll'
       or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
      return jsonb_build_object('valid',false,'reason','Mid-shift swap requires an HHD currently held by a GC / TL.');
    end if;
    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be transferred to another GC / TL.');
    end if;
  end if;
  return jsonb_build_object('valid',true,'requires_swap',false,
    'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
      'make',v_device."Make",'model',v_device."Model",
      'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
      'primary_employee_id',v_assignment.employee_id),
    'current_holder',case when v_holder_type is null then null else
      jsonb_build_object('holder_type',v_holder_type,'employee_id',v_pos.current_holder_employee_id,
        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),'worker_type',v_worker_type) end);
end; $$;

create or replace function public.hhd_create_hoto_batch(
  p_site_code text,p_process_name text,p_shift_code text,p_shift_date date,
  p_worker_id text,p_batch_type text,p_manual_override boolean default false,
  p_manual_worker_name text default null,p_manual_worker_type text default null,
  p_override_reason text default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_worker public.offroll_worker_master%rowtype;
  v_permission text; v_batch public.hoto_batches%rowtype;
  v_worker_name text; v_worker_type text; v_validation_source text:='hr_master';
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_batch_type not in ('handover','takeover','mid_shift_swap') then raise exception 'Invalid HOTO batch type'; end if;
  v_permission:=case when p_batch_type='takeover' then 'acknowledge'
                     when p_batch_type='mid_shift_swap' then 'swap' else 'create' end;
  if not public.hhd_has_permission('hoto',v_permission,p_site_code) then
    raise exception 'Forbidden: HOTO batch action denied';
  end if;
  if p_manual_override then
    if nullif(trim(p_manual_worker_name),'') is null
       or p_manual_worker_type not in ('GC','TL')
       or nullif(trim(p_override_reason),'') is null then
      raise exception 'Manual override requires worker name, worker type and reason';
    end if;
    select * into v_worker from public.offroll_worker_master
     where upper(employee_id)=upper(trim(p_worker_id)) and site_code=p_site_code and employment_status='active'
     order by last_synced_at desc limit 1;
    if found and v_worker.last_synced_at is not null and v_worker.last_synced_at>=now()-interval '26 hours' then
      raise exception 'Worker exists in active HR master. Use normal HR validation instead of override';
    end if;
    v_worker_name:=trim(p_manual_worker_name);
    v_worker_type:=p_manual_worker_type;
    v_validation_source:='manual_override';
  else
    select * into v_worker from public.offroll_worker_master
     where upper(employee_id)=upper(trim(p_worker_id)) and site_code=p_site_code
       and employment_status='active'
     order by last_synced_at desc limit 1;
    if not found or v_worker.last_synced_at is null or v_worker.last_synced_at<now()-interval '26 hours' then
      raise exception 'GC/TL must be active in the recent HR master sync';
    end if;
    v_worker_name:=v_worker.employee_name;
    v_worker_type:=v_worker.worker_type;
  end if;
  if not exists(select 1 from public.allocation_entitlements a
    where a.site_code=p_site_code and lower(a.process)=lower(trim(p_process_name))
      and a.shift_code=p_shift_code and a.work_date=p_shift_date and a.status='active') then
    raise exception 'No active Custodian allocation exists for this process and shift';
  end if;
  insert into public.hoto_batches(site_code,process_name,shift_code,shift_date,batch_type,
    worker_id,worker_name,worker_type,worker_validation_source,manual_override_reason,performed_by)
  values(p_site_code,trim(p_process_name),p_shift_code,p_shift_date,p_batch_type,
    upper(trim(p_worker_id)),v_worker_name,v_worker_type,v_validation_source,
    case when p_manual_override then trim(p_override_reason) end,v_actor)
  returning * into v_batch;
  return jsonb_build_object('batch_id',v_batch.id,'worker_id',v_batch.worker_id,
    'worker_name',v_batch.worker_name,'worker_type',v_batch.worker_type,
    'worker_validation_source',v_batch.worker_validation_source,'process_name',v_batch.process_name,
    'shift_code',v_batch.shift_code,'shift_date',v_batch.shift_date,'batch_type',v_batch.batch_type);
end; $$;

-- Batch-aware HOTO transfer: multiple HHDs per GC/TL are allowed; device-level uniqueness remains.
create or replace function public.hhd_hoto_record_transfer_batch(
  p_device_serial text,p_offroll_employee_id text,p_site_code text,p_shift_code text,
  p_shift_date date default current_date,p_transaction_type text default 'handover',
  p_notes text default null,p_physical_condition text default 'good',
  p_functional_condition text default 'working',p_manual_override boolean default false,
  p_manual_worker_name text default null,p_manual_worker_type text default null,
  p_override_reason text default null,p_batch_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_actor uuid:=auth.uid();
  v_serial text;
  v_assignment public.device_assignments%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_worker public.offroll_worker_master%rowtype;
  v_worker_id text;
  v_worker_name text;
  v_worker_type text;
  v_validation_source text:='hr_master';
  v_permission text;
  v_from_type text;
  v_from_id text;
  v_from_name text;
  v_hoto_id uuid;
  v_matches integer;
  v_batch public.hoto_batches%rowtype;
  v_alloc public.allocation_entitlements%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_transaction_type not in ('handover','mid_shift_swap') then raise exception 'Only handover or mid-shift swap can issue an HHD'; end if;
  if p_shift_code not in ('A','B','C') then raise exception 'Shift must be A, B or C'; end if;
  if p_physical_condition<>'good' or p_functional_condition<>'working' then
    raise exception 'Only Good + Working HHDs can be handed to a TL/GC';
  end if;
  v_permission:=case when p_transaction_type='mid_shift_swap' then 'swap' else 'create' end;
  if not public.hhd_has_permission('hoto',v_permission,p_site_code) then
    raise exception 'Forbidden: HOTO action requires Asset Manager or Admin scope';
  end if;
  v_worker_id:=upper(trim(coalesce(p_offroll_employee_id,'')));
  if v_worker_id='' then raise exception 'Scan or enter the TL/GC Employee ID'; end if;

  select d."Serial" into v_serial from public.devices d
   where upper(d."Serial")=upper(trim(p_device_serial)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial));
    if v_matches<>1 then raise exception 'IMEI does not resolve to exactly one device. Use unique asset Serial'; end if;
    select d."Serial" into v_serial from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial)) limit 1;
  end if;
  select * into v_assignment from public.device_assignments
   where device_serial=v_serial and site_code=p_site_code and status='active'
   order by assigned_at desc limit 1 for update;
  if not found then raise exception 'Device has no active Custodian collection at this site'; end if;
  select * into v_alloc from public.allocation_entitlements where id=v_assignment.allocation_id for update;
  if not found or v_alloc.work_date is distinct from coalesce(p_shift_date,current_date)
     or v_alloc.shift_code is distinct from p_shift_code then
    raise exception 'HHD is not collected against the selected date and shift';
  end if;
  if p_batch_id is null then raise exception 'Create a HOTO batch before scanning HHDs'; end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'Device is not registered at the selected site'; end if;
  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Device is recorded as damaged or non-working. It cannot be issued to a GC / TL';
  end if;

  if p_transaction_type='handover' then
    if v_pos.current_holder_type='offroll' then raise exception 'Device is currently held by another GC / TL. Use Mid-shift Swap'; end if;
    if not (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
       and v_pos.current_holder_type='onroll'
       and v_pos.current_holder_employee_id=v_assignment.employee_id) then
      raise exception 'Handover requires the HHD to be physically collected by its linked Custodian';
    end if;
  else
    if v_pos.owner_department<>'operations' or v_pos.stock_state<>'assigned'
       or v_pos.current_holder_type<>'offroll' then
      raise exception 'Mid-shift swap requires a device currently held by a GC / TL';
    end if;
  end if;

  if p_manual_override then
    if nullif(trim(p_manual_worker_name),'') is null or p_manual_worker_type not in ('GC','TL')
       or nullif(trim(p_override_reason),'') is null then
      raise exception 'Manual override requires worker name, worker type and reason';
    end if;
    select * into v_worker from public.offroll_worker_master
     where upper(employee_id)=v_worker_id and site_code=p_site_code and employment_status='active'
     order by last_synced_at desc limit 1;
    if found and v_worker.last_synced_at is not null and v_worker.last_synced_at>=now()-interval '26 hours' then
      raise exception 'This GC / TL exists in the active HR master. Revalidate the master instead of overriding';
    end if;
    v_worker_name:=trim(p_manual_worker_name);
    v_worker_type:=p_manual_worker_type;
    v_validation_source:='manual_override';
  else
    select * into v_worker from public.offroll_worker_master
     where upper(employee_id)=v_worker_id and site_code=p_site_code and employment_status='active'
     order by last_synced_at desc limit 1;
    if not found then raise exception 'TL/GC Employee ID is not active in the HR master for this site'; end if;
    if v_worker.last_synced_at is null or v_worker.last_synced_at<now()-interval '26 hours' then
      raise exception 'HR worker master is stale. Run HR Sheet synchronization or complete a documented manual override';
    end if;
    v_worker_name:=v_worker.employee_name;
    v_worker_type:=v_worker.worker_type;
  end if;

  select * into v_batch from public.hoto_batches
   where id=p_batch_id and site_code=p_site_code for update;
  if not found or v_batch.performed_by<>v_actor or v_batch.status<>'open'
     or v_batch.worker_id<>v_worker_id
     or v_batch.worker_type is distinct from v_worker_type
     or (p_manual_override is distinct from (v_batch.worker_validation_source='manual_override'))
     or (p_manual_override and v_batch.manual_override_reason is distinct from trim(p_override_reason))
     or v_batch.shift_code<>p_shift_code
     or v_batch.shift_date<>coalesce(p_shift_date,current_date)
     or lower(v_batch.process_name)<>lower(v_alloc.process)
     or v_batch.batch_type<>p_transaction_type then
    raise exception 'HOTO batch does not match this worker, process, shift or allocation';
  end if;

  v_from_type:=coalesce(v_pos.current_holder_type,
    case when v_pos.owner_department='operations' then 'operations' else null end);
  v_from_id:=v_pos.current_holder_employee_id;
  if v_from_type is null then raise exception 'Current HHD physical custody is not recorded'; end if;
  if p_transaction_type='mid_shift_swap' and v_from_type<>'offroll' then
    raise exception 'Mid-shift swap requires a current GC / TL holder';
  end if;
  if p_transaction_type='mid_shift_swap' and upper(coalesce(v_from_id,''))=v_worker_id then
    raise exception 'This GC / TL is already the current holder';
  end if;
  if v_from_type='offroll' then
    select coalesce(w.employee_name,h.to_holder_name,v_from_id) into v_from_name
      from (select 1) seed
      left join public.offroll_worker_master w
        on upper(w.employee_id)=upper(v_from_id) and w.site_code=p_site_code
      left join lateral (
        select ht.to_holder_name from public.hoto_transactions ht
         where ht.site_code=p_site_code and ht.device_serial=v_serial
           and ht.to_holder_type='offroll' and upper(ht.to_holder_employee_id)=upper(v_from_id)
         order by ht.performed_at desc limit 1
      ) h on true;
  elsif v_from_type='onroll' then
    select e.employee_name into v_from_name from public.onroll_employee_master e
     where upper(e.employee_id)=upper(v_from_id) limit 1;
  else
    v_from_name:='Operations Inventory';
  end if;

  update public.device_stock_positions
     set owner_department='operations',stock_state='assigned',
         current_holder_employee_id=v_worker_id,current_holder_type='offroll',
         physical_condition=p_physical_condition,functional_condition=p_functional_condition,
         updated_by=v_actor,updated_at=now(),last_reference_type='hoto',last_reference_id=null
   where device_serial=v_serial;

  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,batch_id,process_shift_run_id,process_name,custodian_employee_id,
    shift_date,shift_code,transaction_type,from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,offroll_worker_type,
    physical_condition,functional_condition,notes,performed_by,from_holder_name,to_holder_name,
    worker_validation_source,manual_override_reason,manual_override_by,manual_override_at
  ) values(
    p_site_code,v_serial,v_assignment.id,p_batch_id,v_alloc.process_shift_run_id,v_alloc.process,v_assignment.employee_id,
    coalesce(p_shift_date,current_date),p_shift_code,p_transaction_type,
    v_from_type,v_from_id,'offroll',v_worker_id,v_worker_type,
    p_physical_condition,p_functional_condition,nullif(trim(p_notes),''),v_actor,v_from_name,v_worker_name,
    v_validation_source,case when p_manual_override then trim(p_override_reason) end,
    case when p_manual_override then v_actor end,case when p_manual_override then now() end
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;

  insert into public.device_movement_ledger(
    device_serial,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,
    physical_condition,functional_condition,notes,performed_by,metadata
  ) values(
    v_serial,'hoto_'||p_transaction_type,'operations','operations',
    v_from_type,v_from_id,'offroll',v_worker_id,p_site_code,'hoto',v_hoto_id::text,
    p_physical_condition,p_functional_condition,p_notes,v_actor,
    jsonb_build_object('hoto_id',v_hoto_id,'batch_id',p_batch_id,
      'process_shift_run_id',v_alloc.process_shift_run_id,'process',v_alloc.process,
      'shift_code',p_shift_code,'work_date',coalesce(p_shift_date,current_date),
      'allocation_id',v_assignment.allocation_id,'custodian_employee_id',v_assignment.employee_id,
      'gc_tl_employee_id',v_worker_id,'gc_tl_name',v_worker_name,'gc_tl_type',v_worker_type,
      'worker_validation_source',v_validation_source)
  );

  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'hoto.'||p_transaction_type,'hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'from_holder_type',v_from_type,'from_holder_id',v_from_id,
      'from_holder_name',v_from_name,'to_holder_type','offroll','to_holder_id',v_worker_id,
      'to_holder_name',v_worker_name,'worker_type',v_worker_type,'shift_code',p_shift_code,
      'validation_source',v_validation_source),
    coalesce(nullif(trim(p_notes),''),case when p_manual_override then trim(p_override_reason) else 'Shift HOTO recorded' end)
  );
  if p_manual_override then
    insert into public.admin_audit_events(
      actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
    ) values(
      v_actor,'hoto.manual_override','hoto_transaction',v_hoto_id::text,p_site_code,
      jsonb_build_object('worker_id',v_worker_id,'worker_name',v_worker_name,
        'worker_type',v_worker_type,'validation_source','manual_override','shift_code',p_shift_code),
      trim(p_override_reason)
    );
  end if;
  return jsonb_build_object('hoto_id',v_hoto_id,'serial',v_serial,'site_code',p_site_code,
    'from_holder_type',v_from_type,'from_holder_id',v_from_id,'from_holder_name',v_from_name,
    'to_holder_type','offroll','to_holder_id',v_worker_id,'to_holder_name',v_worker_name,
    'worker_name',v_worker_name,'worker_type',v_worker_type,'shift_code',p_shift_code,
    'transaction_type',p_transaction_type,'worker_validation_source',v_validation_source);
end;
$$;

-- Shift-end takeover closes the Custodian assignment and returns the device into IT stock.
create or replace function public.hhd_hoto_takeover_to_it_batch(
  p_device_serial text,p_site_code text,p_shift_code text,p_shift_date date default current_date,
  p_physical_condition text default 'good',p_functional_condition text default 'working',
  p_notes text default null,p_expected_holder_employee_id text default null,p_batch_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_actor uuid:=auth.uid();
  v_serial text;
  v_matches integer;
  v_device public.devices%rowtype;
  v_assignment public.device_assignments%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_from_id text;
  v_from_name text;
  v_worker_type text;
  v_hoto_id uuid;
  v_stock_state text;
  v_batch public.hoto_batches%rowtype;
  v_alloc public.allocation_entitlements%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_shift_code not in ('A','B','C') then raise exception 'Shift must be A, B or C'; end if;
  if p_physical_condition not in ('good','damaged')
     or p_functional_condition not in ('working','not_working') then
    raise exception 'Select a valid physical and functional condition';
  end if;
  if not public.hhd_has_permission('hoto','acknowledge',p_site_code) then
    raise exception 'Forbidden: HOTO takeover requires Asset Manager or Admin permission';
  end if;
  select d."Serial" into v_serial from public.devices d
   where upper(d."Serial")=upper(trim(p_device_serial)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial));
    if v_matches<>1 then raise exception 'IMEI does not resolve to exactly one device'; end if;
    select d."Serial" into v_serial from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial)) limit 1;
  end if;
  select * into v_device from public.devices where "Serial"=v_serial;
  select * into v_assignment from public.device_assignments
   where device_serial=v_serial and site_code=p_site_code and status='active'
   order by assigned_at desc limit 1 for update;
  if not found then raise exception 'No active virtual custodian assignment exists'; end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.current_holder_type is distinct from 'offroll'
     or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations'
     or upper(coalesce(v_pos.current_holder_employee_id,''))<>upper(trim(coalesce(p_expected_holder_employee_id,''))) then
    raise exception 'This HHD is not currently held by the selected GC / TL';
  end if;
  if p_batch_id is null then raise exception 'Create a takeover batch before scanning HHDs'; end if;
  select * into v_batch from public.hoto_batches where id=p_batch_id and site_code=p_site_code for update;
  if not found or v_batch.performed_by<>v_actor or v_batch.status<>'open'
      or v_batch.batch_type<>'takeover'
     or v_batch.worker_id<>upper(trim(p_expected_holder_employee_id))
     or v_batch.shift_code<>p_shift_code
     or v_batch.shift_date<>coalesce(p_shift_date,current_date) then
    raise exception 'Takeover batch does not match the current holder or shift';
  end if;
  select * into v_alloc from public.allocation_entitlements where id=v_assignment.allocation_id for update;
  if not found or v_alloc.shift_code is distinct from p_shift_code
     or v_alloc.work_date is distinct from coalesce(p_shift_date,current_date)
     or lower(v_alloc.process)<>lower(v_batch.process_name) then
    raise exception 'HHD is not linked to the selected process and shift allocation';
  end if;
  v_from_id:=v_pos.current_holder_employee_id;
  select coalesce(w.employee_name,h.to_holder_name,v_from_id),
         coalesce(w.worker_type,h.offroll_worker_type)
    into v_from_name,v_worker_type
    from (select 1) seed
    left join public.offroll_worker_master w
      on upper(w.employee_id)=upper(v_from_id) and w.site_code=p_site_code
    left join lateral (
      select ht.to_holder_name,ht.offroll_worker_type from public.hoto_transactions ht
       where ht.site_code=p_site_code and ht.device_serial=v_serial
         and ht.to_holder_type='offroll' and upper(ht.to_holder_employee_id)=upper(v_from_id)
       order by ht.performed_at desc limit 1
    ) h on true;
  v_stock_state:=case when p_physical_condition='good' and p_functional_condition='working'
                      then 'available' else 'quarantined' end;
  perform set_config('app.hhd_condition_notes',
    coalesce(p_notes,'HHD returned from GC/TL through HOTO takeover to IT'),true);
  update public.device_stock_positions
     set owner_department='it',stock_state=v_stock_state,
         current_holder_employee_id=null,current_holder_type=null,
         physical_condition=p_physical_condition,functional_condition=p_functional_condition,
         updated_by=v_actor,updated_at=now(),last_reference_type='hoto_takeover',last_reference_id=null
   where device_serial=v_serial;
  insert into public.hoto_transactions(
     site_code,device_serial,primary_assignment_id,batch_id,process_shift_run_id,process_name,custodian_employee_id,
     shift_date,shift_code,transaction_type,from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,
     offroll_worker_type,physical_condition,functional_condition,notes,performed_by,
     from_holder_name,to_holder_name,worker_validation_source,manual_override_reason,manual_override_by,manual_override_at
   ) values(
     p_site_code,v_serial,v_assignment.id,p_batch_id,v_alloc.process_shift_run_id,v_alloc.process,v_assignment.employee_id,
     coalesce(p_shift_date,current_date),p_shift_code,'takeover',
     'offroll',v_from_id,'it',null,v_worker_type,p_physical_condition,p_functional_condition,
     nullif(trim(p_notes),''),v_actor,v_from_name,'IT Department',v_batch.worker_validation_source,
     v_batch.manual_override_reason,
     case when v_batch.worker_validation_source='manual_override' then v_batch.performed_by end,
     case when v_batch.worker_validation_source='manual_override' then v_batch.created_at end
   ) returning id into v_hoto_id;
  update public.device_stock_positions
     set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  update public.device_assignments
     set status='returned',returned_by=v_actor,returned_at=now(),
         return_physical_condition=p_physical_condition,
         return_functional_condition=p_functional_condition,
         return_notes=nullif(trim(p_notes),'')
   where id=v_assignment.id and status='active';
  insert into public.device_movement_ledger(
     device_serial,imei_number,event_type,from_department,to_department,
     from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
     reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
   ) values(
     v_serial,v_device.imei_number,'hoto_takeover','operations','it',
     'offroll',v_from_id,'it',null,p_site_code,
     'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,p_notes,v_actor,
     jsonb_build_object('batch_id',p_batch_id,'process',v_alloc.process,'shift_code',p_shift_code,
       'work_date',coalesce(p_shift_date,current_date),'custodian_employee_id',v_assignment.employee_id)
   );
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'hoto.takeover','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,'from_holder_id',v_from_id,
      'from_holder_name',v_from_name,'to_department','it','to_holder_name','IT Department',
      'stock_state',v_stock_state,'physical_condition',p_physical_condition,
      'functional_condition',p_functional_condition,'shift_code',p_shift_code),
    coalesce(nullif(trim(p_notes),''),'HHD received into IT custody after GC/TL shift end')
  );
  return jsonb_build_object('hoto_id',v_hoto_id,'serial',v_serial,'imei',v_device.imei_number,
    'site_code',p_site_code,'from_holder_id',v_from_id,'from_holder_name',v_from_name,
    'to_department','it','to_holder_name','IT Department',
    'stock_state',v_stock_state,'transaction_type','takeover','shift_code',p_shift_code);
end;
$$;


create or replace function public.hhd_add_process_shift_custodian(
  p_process_shift_run_id uuid,p_employee_id text,p_authorized_quantity integer,p_reason text
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_run public.process_shift_runs%rowtype;
  v_employee public.onroll_employee_master%rowtype; v_total integer;
  v_allocation public.allocation_entitlements%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_run from public.process_shift_runs
   where id=p_process_shift_run_id and status='open' for update;
  if not found then raise exception 'Open process-shift run not found'; end if;
  if not public.hhd_has_permission('distribution','create',v_run.site_code) then
    raise exception 'Forbidden: adding a Custodian to a shift requires Allocator permission';
  end if;
  if p_authorized_quantity<1 or nullif(trim(p_reason),'') is null then
    raise exception 'Enter a positive HHD quantity and reason';
  end if;
  select * into v_employee from public.onroll_employee_master
   where upper(employee_id)=upper(trim(p_employee_id))
     and site_code=v_run.site_code and employment_status='active' for update;
  if not found or v_employee.linked_user_id is null
     or not exists(select 1 from public.app_users u where u.user_id=v_employee.linked_user_id and u.account_status='active')
     or not exists(select 1 from public.user_role_assignments ura
       where ura.user_id=v_employee.linked_user_id and ura.role_code='assigned_employee'
         and ura.site_code=v_run.site_code and ura.is_active and ura.valid_from<=now()
         and (ura.valid_until is null or ura.valid_until>now())) then
    raise exception 'Selected employee must have an active Custodian account at this site';
  end if;
  if exists(select 1 from public.allocation_entitlements a
    where a.process_shift_run_id=v_run.id and a.employee_id=v_employee.employee_id and a.status='active') then
    raise exception 'This Custodian already has an active allocation in this process and shift';
  end if;
  select coalesce(sum(authorized_quantity),0)::integer into v_total
    from public.allocation_entitlements
   where process_shift_run_id=v_run.id and status='active';
  if v_total+p_authorized_quantity>v_run.process_cap then
    raise exception 'Adding this Custodian would exceed the process HHD ceiling of % for this shift',v_run.process_cap;
  end if;
  insert into public.allocation_entitlements(
    site_code,employee_id,process,designation_snapshot,authorized_quantity,status,reason,
    created_by,updated_by,process_shift_run_id,work_date,shift_code
  ) values(
    v_run.site_code,v_employee.employee_id,v_run.process_name,v_employee.designation,
    p_authorized_quantity,'active',trim(p_reason),v_actor,v_actor,v_run.id,v_run.work_date,v_run.shift_code
  ) returning * into v_allocation;
  insert into public.allocation_events(allocation_id,event_type,old_quantity,new_quantity,
    collected_quantity_at_event,reason,performed_by,metadata)
  values(v_allocation.id,'custodian_added_to_shift',null,p_authorized_quantity,0,
    trim(p_reason),v_actor,jsonb_build_object('process_shift_run_id',v_run.id,'work_date',v_run.work_date,
      'shift_code',v_run.shift_code,'employee_id',v_employee.employee_id));
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'distribution.shift_custodian_added','allocation',v_allocation.id::text,v_run.site_code,
    jsonb_build_object('employee_id',v_employee.employee_id,'process',v_run.process_name,
      'shift_code',v_run.shift_code,'work_date',v_run.work_date,'authorized_quantity',p_authorized_quantity),
    trim(p_reason));
  return jsonb_build_object('allocation_id',v_allocation.id,'employee_id',v_employee.employee_id,
    'process',v_run.process_name,'shift_code',v_run.shift_code,'work_date',v_run.work_date,
    'authorized_quantity',p_authorized_quantity,'process_cap',v_run.process_cap);
end; $$;

create or replace function public.hhd_reassign_process_shift_custodian(
  p_allocation_id uuid,p_new_employee_id text,p_authorized_quantity integer,p_reason text
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_alloc public.allocation_entitlements%rowtype;
  v_run public.process_shift_runs%rowtype; v_employee public.onroll_employee_master%rowtype;
  v_old_employee text; v_old_quantity integer; v_collected integer; v_other integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_alloc from public.allocation_entitlements
   where id=p_allocation_id and status='active' for update;
  if not found then raise exception 'Active daily allocation not found'; end if;
  if not public.hhd_has_permission('distribution','update',v_alloc.site_code) then
    raise exception 'Forbidden: changing a Custodian requires Allocator permission';
  end if;
  if p_authorized_quantity<1 or nullif(trim(p_reason),'') is null then
    raise exception 'Enter a positive HHD quantity and reason';
  end if;
  select * into v_run from public.process_shift_runs where id=v_alloc.process_shift_run_id for update;
  if not found or v_run.status<>'open' then raise exception 'Daily shift run is not open'; end if;
  select count(*)::integer into v_collected from public.device_assignments
   where allocation_id=v_alloc.id and status='active';
  if v_collected>0 then
    raise exception 'This Custodian already has % active HHD(s). Complete physical takeover before changing accountability',v_collected;
  end if;
  select * into v_employee from public.onroll_employee_master
   where upper(employee_id)=upper(trim(p_new_employee_id))
     and site_code=v_alloc.site_code and employment_status='active' for update;
  if not found or v_employee.linked_user_id is null
     or not exists(select 1 from public.app_users u where u.user_id=v_employee.linked_user_id and u.account_status='active')
     or not exists(select 1 from public.user_role_assignments ura
       where ura.user_id=v_employee.linked_user_id and ura.role_code='assigned_employee'
         and ura.site_code=v_alloc.site_code and ura.is_active and ura.valid_from<=now()
         and (ura.valid_until is null or ura.valid_until>now())) then
    raise exception 'New employee must have an active Custodian account at this site';
  end if;
  if exists(select 1 from public.allocation_entitlements a
    where a.process_shift_run_id=v_run.id and a.employee_id=v_employee.employee_id
      and a.status='active' and a.id<>v_alloc.id) then
    raise exception 'This Custodian already has an active allocation in this process and shift';
  end if;
  select coalesce(sum(authorized_quantity),0)::integer into v_other
    from public.allocation_entitlements where process_shift_run_id=v_run.id
      and status='active' and id<>v_alloc.id;
  if v_other+p_authorized_quantity>v_run.process_cap then
    raise exception 'Reassignment would exceed the process HHD ceiling of % for this shift',v_run.process_cap;
  end if;
  v_old_employee:=v_alloc.employee_id;
  v_old_quantity:=v_alloc.authorized_quantity;
  update public.allocation_entitlements set employee_id=v_employee.employee_id,
    designation_snapshot=v_employee.designation,authorized_quantity=p_authorized_quantity,
    reason=trim(p_reason),updated_by=v_actor,updated_at=now(),version=version+1
   where id=v_alloc.id returning * into v_alloc;
  insert into public.allocation_events(allocation_id,event_type,old_quantity,new_quantity,
    collected_quantity_at_event,reason,performed_by,metadata)
  values(v_alloc.id,'custodian_reassigned',v_old_quantity,p_authorized_quantity,0,trim(p_reason),v_actor,
    jsonb_build_object('process_shift_run_id',v_run.id,'work_date',v_run.work_date,
      'shift_code',v_run.shift_code,'old_employee_id',v_old_employee,'new_employee_id',v_employee.employee_id));
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,
    before_data,after_data,reason)
  values(v_actor,'distribution.shift_custodian_reassigned','allocation',v_alloc.id::text,v_alloc.site_code,
    jsonb_build_object('employee_id',v_old_employee,'authorized_quantity',v_old_quantity),
    jsonb_build_object('employee_id',v_employee.employee_id,'authorized_quantity',p_authorized_quantity),
    trim(p_reason));
  return jsonb_build_object('allocation_id',v_alloc.id,'old_employee_id',v_old_employee,
    'employee_id',v_alloc.employee_id,'authorized_quantity',v_alloc.authorized_quantity,
    'process_cap',v_run.process_cap);
end; $$;

create or replace function public.hhd_cancel_process_shift_custodian(
  p_allocation_id uuid,p_reason text
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare v_actor uuid:=auth.uid(); v_alloc public.allocation_entitlements%rowtype; v_count integer; v_run_count integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_alloc from public.allocation_entitlements
   where id=p_allocation_id and status='active' for update;
  if not found then raise exception 'Active daily allocation not found'; end if;
  if not public.hhd_has_permission('distribution','update',v_alloc.site_code) then
    raise exception 'Forbidden: cancelling a Custodian allocation requires Allocator permission';
  end if;
  if nullif(trim(p_reason),'') is null then raise exception 'Cancellation reason is required'; end if;
  select count(*)::integer into v_count from public.device_assignments
   where allocation_id=v_alloc.id and status='active';
  if v_count>0 then raise exception 'Cannot remove this Custodian while % HHD(s) remain actively collected',v_count; end if;
  select count(*)::integer into v_run_count from public.allocation_entitlements
   where process_shift_run_id=v_alloc.process_shift_run_id and status='active';
  if v_run_count<=1 then raise exception 'At least one Custodian must remain on the daily shift roster. Reassign the final Custodian instead of removing the last allocation.'; end if;
  update public.allocation_entitlements set status='cancelled',reason=trim(p_reason),
    updated_by=v_actor,updated_at=now(),version=version+1 where id=v_alloc.id;
  insert into public.allocation_events(allocation_id,event_type,old_quantity,new_quantity,
    collected_quantity_at_event,reason,performed_by,metadata)
  values(v_alloc.id,'custodian_removed_from_shift',v_alloc.authorized_quantity,0,0,trim(p_reason),v_actor,
    jsonb_build_object('work_date',v_alloc.work_date,'shift_code',v_alloc.shift_code,'process',v_alloc.process));
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,reason)
  values(v_actor,'distribution.shift_custodian_removed','allocation',v_alloc.id::text,v_alloc.site_code,trim(p_reason));
  return jsonb_build_object('allocation_id',v_alloc.id,'status','cancelled');
end; $$;


create or replace function public.hhd_complete_hoto_batch(p_batch_id uuid)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare v_actor uuid:=auth.uid(); v_batch public.hoto_batches%rowtype; v_count integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_batch from public.hoto_batches
   where id=p_batch_id and performed_by=v_actor and status='open' for update;
  if not found then raise exception 'Open HOTO batch not found for this operator'; end if;
  select count(*)::integer into v_count from public.hoto_transactions where batch_id=p_batch_id;
  update public.hoto_batches set status='completed',completed_at=now()
   where id=p_batch_id returning * into v_batch;
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'hoto.batch_completed','hoto_batch',p_batch_id::text,v_batch.site_code,
    jsonb_build_object('process',v_batch.process_name,'shift_code',v_batch.shift_code,
      'shift_date',v_batch.shift_date,'worker_id',v_batch.worker_id,'device_count',v_count),
    'Operator completed the HOTO batch');
  return jsonb_build_object('batch_id',p_batch_id,'status','completed','device_count',v_count);
end; $$;

revoke all on function public.hhd_add_process_shift_custodian(uuid,text,integer,text) from public,anon;
revoke all on function public.hhd_reassign_process_shift_custodian(uuid,text,integer,text) from public,anon;
revoke all on function public.hhd_cancel_process_shift_custodian(uuid,text) from public,anon;
grant execute on function public.hhd_add_process_shift_custodian(uuid,text,integer,text) to authenticated;
grant execute on function public.hhd_reassign_process_shift_custodian(uuid,text,integer,text) to authenticated;
grant execute on function public.hhd_cancel_process_shift_custodian(uuid,text) to authenticated;

revoke all on function public.hhd_complete_hoto_batch(uuid) from public,anon;
grant execute on function public.hhd_complete_hoto_batch(uuid) to authenticated;


create or replace function public.hhd_sto_create_it_to_operations(
  p_site_code text,p_scans text[],p_notes text default null
) returns jsonb
language plpgsql security definer
set search_path=public,auth,pg_temp as $$
declare
  v_actor uuid:=auth.uid(); v_sto_id uuid; v_sto_number text;
  v_scan text; v_serial text; v_imei text; v_matches integer;
  v_position public.device_stock_positions%rowtype; v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('sto','create',p_site_code)
     or not public.hhd_has_permission('sto','dispatch',p_site_code) then
    raise exception 'Forbidden: Asset Manager or Admin STO create and dispatch permission is required';
  end if;
  if not exists(select 1 from public.sites where "Site"=p_site_code) then
    raise exception 'Unknown site';
  end if;
  if coalesce(array_length(p_scans,1),0)=0 or array_length(p_scans,1)>100 then
    raise exception 'Scan between 1 and 100 IT-held devices before release';
  end if;
  if exists(select 1 from unnest(p_scans) x group by upper(trim(x)) having count(*)>1) then
    raise exception 'Duplicate HHD scans are not allowed in one IT release STO';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(lower(trim(p_site_code)),71023));
  v_sto_number:='STO-'||to_char(now(),'YYYYMMDD')||'-'||
    upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
  insert into public.sto_headers(
    sto_number,from_site_code,to_site_code,from_department,to_department,status,
    approval_required,notes,created_by
  ) values(
    v_sto_number,p_site_code,p_site_code,'it','operations','approved',
    false,nullif(trim(p_notes),''),v_actor
  ) returning id into v_sto_id;

  foreach v_scan in array p_scans loop
    if nullif(trim(v_scan),'') is null then raise exception 'Blank device scan is not allowed'; end if;
    v_serial:=null; v_imei:=null;
    select d."Serial",d.imei_number into v_serial,v_imei
      from public.devices d where upper(d."Serial")=upper(trim(v_scan)) limit 1;
    if v_serial is null then
      select count(*)::integer into v_matches from public.devices d
       where upper(coalesce(d.imei_number,''))=upper(trim(v_scan));
      if v_matches=0 then raise exception 'Device Serial / IMEI not found: %',v_scan; end if;
      if v_matches>1 then raise exception 'IMEI is duplicated. Scan the unique Serial: %',v_scan; end if;
      select d."Serial",d.imei_number into v_serial,v_imei
       from public.devices d where upper(d.imei_number)=upper(trim(v_scan)) limit 1;
    end if;
    if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
      where sl.device_serial=v_serial and sh.status in ('pending_approval','approved','dispatched','partially_received')) then
      raise exception 'Device % is already included in an open STO',v_serial;
    end if;
    select * into v_position from public.device_stock_positions p
     where p.device_serial=v_serial for update;
    if not found or v_position.site_code<>p_site_code
       or v_position.owner_department<>'it' or v_position.stock_state<>'available'
       or v_position.physical_condition<>'good' or v_position.functional_condition<>'working'
       or v_position.current_holder_employee_id is not null or v_position.current_holder_type is not null then
      raise exception 'Device % must be Good + Working, unheld and Available in IT stock',v_serial;
    end if;
    if exists(select 1 from public.device_assignments da where da.device_serial=v_serial and da.status='active') then
      raise exception 'Device % still has an active Custodian assignment. Complete HOTO takeover first.',v_serial;
    end if;
    insert into public.sto_lines(sto_id,device_serial,imei_number,status)
    values(v_sto_id,v_serial,v_imei,'approved');
    v_count:=v_count+1;
  end loop;
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'sto.it_to_operations_created','sto',v_sto_id::text,p_site_code,
    jsonb_build_object('sto_number',v_sto_number,'from_department','it','to_department','operations',
      'device_count',v_count,'same_site_release',true),
    coalesce(nullif(trim(p_notes),''),'IT stock released back to Operations for a future shift'));
  return jsonb_build_object('sto_id',v_sto_id,'sto_number',v_sto_number,'status','approved',
    'approval_required',false,'from_site_code',p_site_code,'to_site_code',p_site_code,
    'from_department','it','to_department','operations','device_count',v_count);
end; $$;

create or replace function public.hhd_sto_dispatch(
  p_sto_id uuid,p_notes text default null
) returns jsonb
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_actor uuid:=auth.uid();
  v_header public.sto_headers%rowtype;
  v_line public.sto_lines%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_assignment public.device_assignments%rowtype;
  v_assignment_count integer;
  v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_header from public.sto_headers where id=p_sto_id for update;
  if not found then raise exception 'STO not found'; end if;
  if not public.hhd_has_permission('sto','dispatch',v_header.from_site_code) then
    raise exception 'Forbidden: only Asset Manager or Admin can physically dispatch an STO';
  end if;
  if v_header.status<>'approved' then
    raise exception 'STO must be approved before dispatch. Current status: %',v_header.status;
  end if;

  for v_line in select * from public.sto_lines where sto_id=p_sto_id for update loop
    select * into v_pos from public.device_stock_positions
     where device_serial=v_line.device_serial for update;
    if not found or v_pos.site_code<>v_header.from_site_code
       or v_pos.owner_department<>v_header.from_department or v_pos.stock_state<>'available'
       or v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working'
       or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
      raise exception 'Device % is no longer available in the STO source department. Dispatch cancelled.',v_line.device_serial;
    end if;
    select count(*)::integer into v_assignment_count from public.device_assignments
     where device_serial=v_line.device_serial and status='active';
    if v_assignment_count>1 then raise exception 'Device % has multiple active virtual custodian links. Reconcile before dispatch.',v_line.device_serial; end if;
    if v_assignment_count=1 then
      select * into v_assignment from public.device_assignments
       where device_serial=v_line.device_serial and status='active'
       order by assigned_at desc limit 1 for update;
      update public.device_assignments
         set status='returned',returned_by=v_actor,returned_at=now(),
             return_physical_condition=v_pos.physical_condition,
             return_functional_condition=v_pos.functional_condition,
             return_notes=coalesce(nullif(trim(p_notes),''),'Virtual responsibility ended by approved STO '||v_header.sto_number)
       where id=v_assignment.id;
    end if;

    update public.device_stock_positions
       set owner_department='in_transit',stock_state='in_transit',
           current_holder_employee_id=null,current_holder_type=null,
           location_code=v_header.to_site_code,
           last_reference_type='sto',last_reference_id=p_sto_id::text,
           updated_by=v_actor,updated_at=now()
     where device_serial=v_line.device_serial;
    insert into public.device_movement_ledger(
      device_serial,imei_number,event_type,from_department,to_department,
      from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
      reference_type,reference_id,physical_condition,functional_condition,
      notes,performed_by,metadata
    ) values(
      v_line.device_serial,v_line.imei_number,'sto_dispatched',v_header.from_department,'in_transit',
      case when v_assignment.id is not null then 'virtual_custodian'
           when v_header.from_department='it' then 'it'
           else 'operations_inventory' end,
      case when v_assignment.id is not null then v_assignment.employee_id
           when v_header.from_department='it' then null
           else v_header.from_site_code end,
      'in_transit',v_header.sto_number,v_header.from_site_code,'sto',p_sto_id::text,
      v_pos.physical_condition,v_pos.functional_condition,
      coalesce(nullif(trim(p_notes),''),v_header.notes),v_actor,
      jsonb_build_object('sto_number',v_header.sto_number,'destination_site',v_header.to_site_code,
        'destination_department',v_header.to_department,'custodian_assignment_closed',v_assignment.id)
    );
    update public.sto_lines set status='dispatched' where id=v_line.id;
    v_count:=v_count+1;
    v_assignment.id:=null;
    v_assignment.employee_id:=null;
  end loop;

  update public.sto_headers
     set status='dispatched',dispatched_by=v_actor,dispatched_at=now(),updated_at=now()
   where id=p_sto_id;
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'sto.dispatched','sto',p_sto_id::text,v_header.from_site_code,
    jsonb_build_object('sto_number',v_header.sto_number,'device_count',v_count,
      'to_site',v_header.to_site_code,'to_department',v_header.to_department,
      'approved_by',v_header.approved_by,'approved_role',v_header.approval_role_code),
    coalesce(nullif(trim(p_notes),''),'Approved STO physically dispatched by Asset Manager')
  );
  return jsonb_build_object('sto_id',p_sto_id,'sto_number',v_header.sto_number,
    'status','dispatched','device_count',v_count);
end;
$$;

revoke all on function public.hhd_sto_create_it_to_operations(text,text[],text) from public,anon;
grant execute on function public.hhd_sto_create_it_to_operations(text,text[],text) to authenticated;

revoke all on function public.hhd_list_process_master(text) from public,anon;
revoke all on function public.hhd_upsert_process_master(text,text,integer,boolean,uuid) from public,anon;
revoke all on function public.hhd_save_process_shift_template(text,uuid,text,date,date,smallint[],jsonb,uuid) from public,anon;
revoke all on function public.hhd_list_process_shift_templates(text) from public,anon;
revoke all on function public.hhd_generate_process_shift_runs(text,date) from public,anon;
revoke all on function public.hhd_list_process_shift_allocations(text,date) from public,anon;
revoke all on function public.hhd_update_process_shift_allocation(uuid,integer,text) from public,anon;
revoke all on function public.hhd_custodian_collect_device(text,uuid,date,text) from public,anon;
revoke all on function public.hhd_list_hoto_processes(text,date,text) from public,anon;
revoke all on function public.hhd_create_hoto_batch(text,text,text,date,text,text,boolean,text,text,text) from public,anon;
revoke all on function public.hhd_hoto_validate_worker(text,text,text) from public,anon;
revoke all on function public.hhd_hoto_resolve_device(text,text,text) from public,anon;
revoke all on function public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text) from public,anon,authenticated;
revoke all on function public.hhd_hoto_takeover_to_it(text,text,text,date,text,text,text) from public,anon,authenticated;
revoke all on function public.hhd_hoto_record_transfer_batch(text,text,text,text,date,text,text,text,text,boolean,text,text,text,uuid) from public,anon;
revoke all on function public.hhd_hoto_takeover_to_operations(text,text,text,date,text,text,text) from public,anon,authenticated;

grant execute on function public.hhd_list_process_master(text) to authenticated;
grant execute on function public.hhd_upsert_process_master(text,text,integer,boolean,uuid) to authenticated;
grant execute on function public.hhd_save_process_shift_template(text,uuid,text,date,date,smallint[],jsonb,uuid) to authenticated;
grant execute on function public.hhd_list_process_shift_templates(text) to authenticated;
grant execute on function public.hhd_generate_process_shift_runs(text,date) to authenticated;
grant execute on function public.hhd_list_process_shift_allocations(text,date) to authenticated;
grant execute on function public.hhd_update_process_shift_allocation(uuid,integer,text) to authenticated;
grant execute on function public.hhd_custodian_collect_device(text,uuid,date,text) to authenticated;
grant execute on function public.hhd_list_hoto_processes(text,date,text) to authenticated;
grant execute on function public.hhd_create_hoto_batch(text,text,text,date,text,text,boolean,text,text,text) to authenticated;
grant execute on function public.hhd_hoto_validate_worker(text,text,text) to authenticated;
grant execute on function public.hhd_hoto_resolve_device(text,text,text) to authenticated;
grant execute on function public.hhd_hoto_record_transfer_batch(text,text,text,text,date,text,text,text,text,boolean,text,text,text,uuid) to authenticated;
grant execute on function public.hhd_hoto_takeover_to_it_batch(text,text,text,date,text,text,text,text,uuid) to authenticated;

commit;
