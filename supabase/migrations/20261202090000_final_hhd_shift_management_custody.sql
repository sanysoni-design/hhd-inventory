-- Final HHD Shift Management & Custody Model
-- Consolidated, repeat-safe source record for the production schema and RPCs.
-- Defaults are A 08:00-17:00, B 14:00-23:00, C 23:00-08:00 (Asia/Kolkata).
-- No stock backfill is repeated here; initial Operations availability was seeded once.
begin;

create table if not exists public.site_shift_schedules (
  id uuid primary key default gen_random_uuid(),
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  version integer not null check (version > 0),
  effective_from timestamptz not null,
  shifts jsonb not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(site_code, version),
  unique(site_code, effective_from)
);

create table if not exists public.hhd_shift_instances (
  id uuid primary key default gen_random_uuid(),
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  schedule_id uuid not null references public.site_shift_schedules(id) on delete restrict,
  schedule_version integer not null,
  shift_code text not null check (shift_code in ('A','B','C')),
  business_date date not null,
  shift_start_at timestamptz not null,
  shift_end_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique(site_code, schedule_id, shift_code, business_date),
  check (shift_end_at > shift_start_at)
);

create table if not exists public.hhd_device_verifications (
  id uuid primary key default gen_random_uuid(),
  device_serial text not null references public.devices("Serial") on update cascade on delete restrict,
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  cycle_number integer not null check (cycle_number > 0),
  verification_shift_code text not null check (verification_shift_code in ('A','B','C')),
  verification_business_date date not null,
  schedule_id uuid not null references public.site_shift_schedules(id) on delete restrict,
  shift_instance_id uuid not null references public.hhd_shift_instances(id) on delete restrict,
  shift_start_at timestamptz not null,
  shift_end_at timestamptz not null,
  verified_by uuid not null references auth.users(id) on delete restrict,
  verified_at timestamptz not null default now(),
  source_reference_type text,
  source_reference_id text,
  notes text,
  metadata jsonb not null default '{}'::jsonb,
  unique(device_serial, cycle_number)
);

create table if not exists public.hhd_damage_reports (
  id uuid primary key default gen_random_uuid(),
  device_serial text not null references public.devices("Serial") on update cascade on delete restrict,
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  cycle_number integer not null,
  previous_stock_state text,
  previous_holder_type text,
  previous_holder_employee_id text,
  previous_deployment_shift_code text,
  previous_deployment_business_date date,
  physical_condition text not null check (physical_condition in ('good','damaged','unknown')),
  functional_condition text not null check (functional_condition in ('working','not_working','unknown')),
  damage_category text,
  notes text,
  reported_by uuid not null references auth.users(id) on delete restrict,
  reported_at timestamptz not null default now(),
  repair_status text not null default 'open'
    check (repair_status in ('open','sto_created','in_transit','with_site_it','repaired','returned_to_operations','closed')),
  outgoing_sto_id uuid references public.sto_headers(id) on delete set null,
  return_sto_id uuid references public.sto_headers(id) on delete set null,
  repaired_at timestamptz,
  closed_at timestamptz,
  metadata jsonb not null default '{}'::jsonb
);

alter table public.device_stock_positions
  add column if not exists verification_cycle integer not null default 1,
  add column if not exists verification_status text not null default 'pending',
  add column if not exists last_verification_id uuid,
  add column if not exists previous_deployment_shift_code text,
  add column if not exists previous_deployment_business_date date,
  add column if not exists previous_deployment_schedule_version integer,
  add column if not exists damage_report_id uuid;

alter table public.device_stock_positions
  drop constraint if exists device_stock_positions_verification_status_check,
  drop constraint if exists device_stock_positions_last_verification_fkey,
  drop constraint if exists device_stock_positions_damage_report_fkey;
alter table public.device_stock_positions
  add constraint device_stock_positions_verification_status_check
    check (verification_status in ('pending','verified')),
  add constraint device_stock_positions_last_verification_fkey
    foreign key (last_verification_id) references public.hhd_device_verifications(id) on delete set null,
  add constraint device_stock_positions_damage_report_fkey
    foreign key (damage_report_id) references public.hhd_damage_reports(id) on delete set null;

alter table public.device_assignments
  drop constraint if exists device_assignments_assignment_source_check,
  drop constraint if exists device_assignments_employee_id_fkey,
  drop constraint if exists device_assignments_shift_schedule_id_fkey,
  drop constraint if exists device_assignments_verification_id_fkey;
alter table public.device_assignments
  add constraint device_assignments_assignment_source_check
    check (assignment_source in ('allocation','shift_custody','hoto')),
  add column if not exists shift_business_date date,
  add column if not exists shift_start_at timestamptz,
  add column if not exists shift_end_at timestamptz,
  add column if not exists shift_schedule_id uuid,
  add column if not exists shift_schedule_version integer,
  add column if not exists verification_id uuid;
alter table public.device_assignments
  add constraint device_assignments_shift_schedule_id_fkey
    foreign key (shift_schedule_id) references public.site_shift_schedules(id) on delete restrict,
  add constraint device_assignments_verification_id_fkey
    foreign key (verification_id) references public.hhd_device_verifications(id) on delete restrict;

alter table public.hoto_transactions
  drop constraint if exists hoto_transactions_shift_schedule_id_fkey,
  drop constraint if exists hoto_transactions_verification_id_fkey;
alter table public.hoto_transactions
  add column if not exists shift_business_date date,
  add column if not exists shift_start_at timestamptz,
  add column if not exists shift_end_at timestamptz,
  add column if not exists shift_schedule_id uuid,
  add column if not exists shift_schedule_version integer,
  add column if not exists verification_id uuid;
alter table public.hoto_transactions
  add constraint hoto_transactions_shift_schedule_id_fkey
    foreign key (shift_schedule_id) references public.site_shift_schedules(id) on delete restrict,
  add constraint hoto_transactions_verification_id_fkey
    foreign key (verification_id) references public.hhd_device_verifications(id) on delete restrict;

alter table public.hhd_custody_events
  drop constraint if exists hhd_custody_events_event_type_check;
alter table public.hhd_custody_events
  add constraint hhd_custody_events_event_type_check
  check (event_type in (
    'custodian_collected','handover_to_gc','asset_manager_takeover',
    'custodian_mid_shift_swap','custodian_damage_report','sto_repair_dispatch','sto_repair_return'
  ));

create index if not exists hhd_device_verifications_device_cycle_idx
  on public.hhd_device_verifications(device_serial,cycle_number desc,verified_at desc);
create index if not exists hhd_shift_schedules_site_effective_idx
  on public.site_shift_schedules(site_code,effective_from desc);
create index if not exists hhd_shift_instances_site_date_idx
  on public.hhd_shift_instances(site_code,business_date,shift_code);
create index if not exists hhd_damage_reports_site_status_idx
  on public.hhd_damage_reports(site_code,repair_status,reported_at desc);
create unique index if not exists device_assignment_one_active_hoto_per_worker_uq
  on public.device_assignments(employee_id)
  where status='active' and assignment_source='hoto';

insert into public.site_shift_schedules(site_code,version,effective_from,shifts,created_by)
select s."Site",1,'2000-01-01 00:00:00+05:30'::timestamptz,
  '[{"code":"A","start":"08:00","end":"17:00"},{"code":"B","start":"14:00","end":"23:00"},{"code":"C","start":"23:00","end":"08:00"}]'::jsonb,
  null
from public.sites s
where not exists(select 1 from public.site_shift_schedules x where x.site_code=s."Site" and x.version=1);

insert into public.app_permissions(permission_code,module_code,module_name,action_code,action_name,description,sort_order,is_active)
values
 ('shift_management.view','shift_management','Site Shift Management','view','View shift schedule','View effective site shift schedules and active shift windows',45,true),
 ('shift_management.manage','shift_management','Site Shift Management','manage','Manage shift schedules','Create effective-dated site shift schedule versions',46,true),
 ('inventory.repair','inventory','Inventory','repair','Mark repaired','Record Site IT repair completion and release an HHD for STO return',75,true)
on conflict(permission_code) do update set
 module_code=excluded.module_code,module_name=excluded.module_name,
 action_code=excluded.action_code,action_name=excluded.action_name,
 description=excluded.description,is_active=true;

insert into public.role_permissions(role_code,permission_code,is_allowed,data_scope)
select r.role_code,p.permission_code,
  case
    when p.permission_code='shift_management.view' then true
    when p.permission_code='shift_management.manage' then r.role_code='admin'
    when p.permission_code='inventory.repair' then r.role_code in ('admin','site_it')
    else false
  end,
  case when r.role_code='admin' then 'all_sites' else 'assigned_sites' end
from public.app_roles r cross join public.app_permissions p
where p.permission_code in ('shift_management.view','shift_management.manage','inventory.repair')
on conflict(role_code,permission_code) do update set
 is_allowed=excluded.is_allowed,data_scope=excluded.data_scope,updated_at=now();

update public.role_permissions set is_allowed=true,updated_at=now()
where role_code='assigned_employee' and permission_code='hoto.swap';
update public.role_permissions set is_allowed=false,updated_at=now()
where role_code in ('operations_spoc','site_it') and permission_code='hoto.swap';

alter table public.site_shift_schedules enable row level security;
alter table public.hhd_shift_instances enable row level security;
alter table public.hhd_device_verifications enable row level security;
alter table public.hhd_damage_reports enable row level security;
revoke all on public.site_shift_schedules,public.hhd_shift_instances,
  public.hhd_device_verifications,public.hhd_damage_reports from anon,authenticated;

CREATE OR REPLACE FUNCTION public.hhd_admin_list_site_shift_schedules(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
  if auth.uid() is null or not public.hhd_has_permission('shift_management','manage',p_site_code) then
    raise exception 'Forbidden: only Admin can manage site shift schedules';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',id,'version',version,'effective_from',effective_from,'shifts',shifts,
    'created_by',created_by,'created_at',created_at
  ) order by effective_from desc,version desc),'[]'::jsonb)
  into v_rows from public.site_shift_schedules where site_code=p_site_code;
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_admin_save_site_shift_schedule(p_site_code text, p_effective_from timestamp with time zone, p_shifts jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_version integer;
  v_overlap_minutes integer;
  v_gap_minutes integer;
  v_id uuid;
  v_unique integer;
begin
  if v_actor is null or not public.hhd_has_permission('shift_management','manage',p_site_code) then
    raise exception 'Forbidden: only Admin can manage site shift schedules';
  end if;
  if not exists(select 1 from public.sites where "Site"=p_site_code) then
    raise exception 'Unknown site %',p_site_code;
  end if;
  if jsonb_typeof(p_shifts)<>'array' or jsonb_array_length(p_shifts)<>3 then
    raise exception 'Provide exactly three shifts: A, B and C';
  end if;
  if exists(
    select 1 from jsonb_array_elements(p_shifts) x
    where x->>'code' not in ('A','B','C')
       or coalesce(x->>'start','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
       or coalesce(x->>'end','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
       or x->>'start'=x->>'end'
  ) then raise exception 'Each shift requires valid 24-hour start/end values and a non-zero duration'; end if;
  select count(distinct x->>'code') into v_unique from jsonb_array_elements(p_shifts) x;
  if v_unique<>3 then raise exception 'Shift A, B and C must each appear exactly once'; end if;
  if p_effective_from is null then raise exception 'Effective-from date/time is required'; end if;

  select coalesce(max(version),0)+1 into v_version
  from public.site_shift_schedules where site_code=p_site_code;
  insert into public.site_shift_schedules(site_code,version,effective_from,shifts,created_by)
  values(p_site_code,v_version,p_effective_from,p_shifts,v_actor) returning id into v_id;

  with minute_grid as (
    select m,
      (select count(*) from jsonb_array_elements(p_shifts) s
       where case when (s->>'start')::time < (s->>'end')::time
         then (m>=extract(hour from (s->>'start')::time)*60+extract(minute from (s->>'start')::time)
           and m<extract(hour from (s->>'end')::time)*60+extract(minute from (s->>'end')::time))
         else (m>=extract(hour from (s->>'start')::time)*60+extract(minute from (s->>'start')::time)
           or m<extract(hour from (s->>'end')::time)*60+extract(minute from (s->>'end')::time))
       end) as active_count
    from generate_series(0,1439) m
  )
  select count(*) filter(where active_count>1),count(*) filter(where active_count=0)
  into v_overlap_minutes,v_gap_minutes from minute_grid;

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'shift.schedule_created','site_shift_schedule',v_id::text,p_site_code,
    jsonb_build_object('version',v_version,'effective_from',p_effective_from,'shifts',p_shifts,
      'overlap_minutes',v_overlap_minutes,'gap_minutes',v_gap_minutes),
    'Admin created a new effective-dated site shift schedule version');

  return jsonb_build_object('id',v_id,'site_code',p_site_code,'version',v_version,
    'effective_from',p_effective_from,'shifts',p_shifts,
    'overlap_minutes',v_overlap_minutes,'gap_minutes',v_gap_minutes);
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_custodian_mid_shift_swap(p_site_code text, p_scan_value text, p_to_employee_id text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_custodian_id text; v_serial text; v_imei text; v_matches integer;
  v_pos public.device_stock_positions%rowtype; v_old_assignment public.device_assignments%rowtype;
  v_new_worker public.offroll_worker_master%rowtype; v_old_hoto public.hoto_transactions%rowtype;
  v_new_assignment_id uuid; v_hoto_id uuid; v_now timestamptz:=clock_timestamp(); v_old_name text;
  v_shift text; v_business_date date; v_start timestamptz; v_end timestamptz;
  v_schedule_id uuid; v_schedule_version integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code)
     or not public.hhd_has_permission('hoto','swap',p_site_code) then
    raise exception 'Forbidden: mid-shift swap is Custodian-only';
  end if;
  if not exists(select 1 from public.user_role_assignments ura
    where ura.user_id=v_actor and ura.role_code='assigned_employee' and ura.is_active
      and (ura.valid_until is null or ura.valid_until>v_now)
      and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(p_site_code)))) then
    raise exception 'Only an assigned Custodian can perform a mid-shift swap';
  end if;
  select employee_id into v_custodian_id from public.app_users
    where user_id=v_actor and account_status='active';
  if v_custodian_id is null or not exists(select 1 from public.onroll_employee_master e
    where upper(e.employee_id)=upper(v_custodian_id) and e.site_code=p_site_code and e.employment_status='active') then
    raise exception 'Custodian is not active in the on-roll employee master for this site';
  end if;

  select d."Serial",d.imei_number into v_serial,v_imei
  from public.devices d where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then raise exception 'HHD IMEI does not resolve to one unique device'; end if;
    select d."Serial",d.imei_number into v_serial,v_imei
    from public.devices d where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  perform pg_advisory_xact_lock(hashtextextended('hhd-worker|'||lower(trim(p_to_employee_id))||'|'||lower(p_site_code),71042));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code or v_pos.owner_department<>'operations'
     or v_pos.stock_state<>'assigned' or v_pos.current_holder_type<>'offroll'
     or v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Swap requires a Good + Working HHD currently deployed to a GC/TL at this site';
  end if;

  select * into v_old_assignment from public.device_assignments
  where device_serial=v_serial and status='active' and assignment_source='hoto'
  order by assigned_at desc limit 1 for update;
  select * into v_old_hoto from public.hoto_transactions
  where device_serial=v_serial and site_code=p_site_code
    and transaction_type in ('handover','mid_shift_swap') and to_holder_type='offroll'
  order by performed_at desc limit 1;
  if v_old_hoto.id is null then raise exception 'No active deployment HOTO history exists for this HHD'; end if;

  if nullif(trim(p_to_employee_id),'') is null then raise exception 'Scan receiving GC/TL ID'; end if;
  if upper(trim(p_to_employee_id))=upper(v_pos.current_holder_employee_id) then
    raise exception 'Receiving GC/TL is already the current holder';
  end if;
  select * into v_new_worker from public.offroll_worker_master
  where upper(employee_id)=upper(trim(p_to_employee_id))
    and site_code=p_site_code and employment_status='active'
  order by last_synced_at desc limit 1;
  if not found then raise exception 'Receiving GC/TL is not active in HR master for this site'; end if;
  if v_new_worker.last_synced_at is null or v_new_worker.last_synced_at<v_now-interval '26 hours' then
    raise exception 'HR worker master is stale. Run HR synchronization before swap.';
  end if;
  if exists(select 1 from public.device_stock_positions p
    where p.site_code=p_site_code and p.stock_state='assigned' and p.current_holder_type='offroll'
      and upper(p.current_holder_employee_id)=upper(v_new_worker.employee_id) and p.device_serial<>v_serial)
    or exists(select 1 from public.device_assignments da
      where upper(da.employee_id)=upper(v_new_worker.employee_id)
        and da.status='active' and da.device_serial<>v_serial) then
    raise exception 'Receiving GC/TL already holds another HHD';
  end if;

  v_shift:=coalesce(v_old_assignment.shift_code,v_old_hoto.shift_code);
  v_business_date:=coalesce(v_old_assignment.shift_business_date,v_old_assignment.work_date,
    v_old_hoto.shift_business_date,v_old_hoto.shift_date);
  v_start:=v_old_assignment.shift_start_at; v_end:=v_old_assignment.shift_end_at;
  v_schedule_id:=v_old_assignment.shift_schedule_id; v_schedule_version:=v_old_assignment.shift_schedule_version;
  if v_shift is null or v_business_date is null then
    raise exception 'The existing deployment shift history is incomplete. Reconcile before swapping.';
  end if;

  select coalesce(w.employee_name,v_old_hoto.to_holder_name,v_pos.current_holder_employee_id)
  into v_old_name
  from (select 1) seed
  left join public.offroll_worker_master w
    on upper(w.employee_id)=upper(v_pos.current_holder_employee_id) and w.site_code=p_site_code;

  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=v_now,
      return_physical_condition='good',return_functional_condition='working',
      return_notes=coalesce(nullif(trim(p_notes),''),'Custodian mid-shift swap')
  where device_serial=v_serial and status='active';

  insert into public.device_assignments(
    allocation_id,device_serial,employee_id,site_code,status,assigned_by,assigned_at,
    custody_session_id,work_date,shift_code,assignment_source,
    shift_business_date,shift_start_at,shift_end_at,shift_schedule_id,shift_schedule_version,verification_id
  ) values(
    null,v_serial,v_new_worker.employee_id,p_site_code,'active',v_actor,v_now,null,
    v_business_date,v_shift,'hoto',v_business_date,v_start,v_end,v_schedule_id,v_schedule_version,
    v_pos.last_verification_id
  ) returning id into v_new_assignment_id;

  update public.device_stock_positions
  set current_holder_employee_id=v_new_worker.employee_id,current_holder_type='offroll',
      owner_department='operations',stock_state='assigned',last_reference_type='hoto',
      updated_by=v_actor,updated_at=v_now,last_reference_id=null
  where device_serial=v_serial;

  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,offroll_worker_type,
    physical_condition,functional_condition,notes,performed_by,from_holder_name,to_holder_name,
    worker_validation_source,shift_business_date,shift_start_at,shift_end_at,shift_schedule_id,
    shift_schedule_version,verification_id
  ) values(
    p_site_code,v_serial,v_new_assignment_id,v_business_date,v_shift,'mid_shift_swap',
    'offroll',v_pos.current_holder_employee_id,'offroll',v_new_worker.employee_id,
    v_new_worker.worker_type,'good','working',nullif(trim(p_notes),''),v_actor,
    v_old_name,v_new_worker.employee_name,'hr_master',v_business_date,v_start,v_end,
    v_schedule_id,v_schedule_version,v_pos.last_verification_id
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,null,v_new_assignment_id,'custodian_mid_shift_swap',v_actor,
    v_pos.current_holder_employee_id,v_new_worker.employee_id,'hoto',v_hoto_id::text,'good','working',
    jsonb_build_object('deployment_shift_code',v_shift,'business_date',v_business_date,
      'schedule_version',v_schedule_version,'shift_inherited',true,'verification_cycle',v_pos.verification_cycle)
  );
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_mid_shift_swap','operations','operations','offroll',v_pos.current_holder_employee_id,
    'offroll',v_new_worker.employee_id,p_site_code,'hoto',v_hoto_id::text,'good','working',p_notes,v_actor,
    jsonb_build_object('from_holder_name',v_old_name,'to_holder_name',v_new_worker.employee_name,
      'shift_code',v_shift,'shift_inherited',true)
  );
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  values(v_actor,'hoto.custodian_mid_shift_swap','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('holder_employee_id',v_pos.current_holder_employee_id,'shift_code',v_shift),
    jsonb_build_object('holder_employee_id',v_new_worker.employee_id,'assignment_id',v_new_assignment_id,
      'shift_code',v_shift,'shift_inherited',true),
    coalesce(nullif(trim(p_notes),''),'Custodian completed a mid-shift GC/TL swap'));

  return jsonb_build_object('serial',v_serial,'imei',v_imei,'hoto_id',v_hoto_id,
    'assignment_id',v_new_assignment_id,'from_employee_id',v_pos.current_holder_employee_id,
    'to_employee_id',v_new_worker.employee_id,'to_employee_name',v_new_worker.employee_name,
    'shift_code',v_shift,'shift_business_date',v_business_date,'status','swapped');
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_custodian_report_damage(p_site_code text, p_scan_value text, p_physical_condition text, p_functional_condition text, p_damage_category text DEFAULT NULL::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_serial text; v_imei text; v_matches integer;
  v_pos public.device_stock_positions%rowtype; v_assignment public.device_assignments%rowtype;
  v_last_hoto public.hoto_transactions%rowtype; v_report_id uuid; v_now timestamptz:=clock_timestamp();
  v_previous_shift text; v_previous_date date;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not (
    public.hhd_has_permission('employee_collection','scan_assign',p_site_code)
    and exists(select 1 from public.user_role_assignments ura
      where ura.user_id=v_actor and ura.role_code='assigned_employee' and ura.is_active
        and (ura.valid_until is null or ura.valid_until>v_now)
        and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(p_site_code))))
    or public.hhd_has_permission('inventory','reconcile',p_site_code)
  ) then
    raise exception 'Forbidden: damage reporting requires Custodian or Admin scope';
  end if;
  if p_physical_condition not in ('good','damaged','unknown')
     or p_functional_condition not in ('working','not_working','unknown') then
    raise exception 'Select valid physical and functional condition';
  end if;
  if p_physical_condition='good' and p_functional_condition='working' then
    raise exception 'Select damaged or non-working condition before moving an HHD to Damage Inventory';
  end if;

  select d."Serial",d.imei_number into v_serial,v_imei
  from public.devices d where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then raise exception 'HHD IMEI does not resolve to one unique device'; end if;
    select d."Serial",d.imei_number into v_serial,v_imei
    from public.devices d where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code or v_pos.owner_department<>'operations'
     or v_pos.stock_state in ('in_transit','lost','retired') then
    raise exception 'Only an HHD physically under Operations custody at the selected site can be quarantined';
  end if;

  select * into v_assignment from public.device_assignments
  where device_serial=v_serial and status='active' and assignment_source='hoto'
  order by assigned_at desc limit 1 for update;
  select * into v_last_hoto from public.hoto_transactions
  where device_serial=v_serial and site_code=p_site_code and transaction_type in ('handover','mid_shift_swap')
  order by performed_at desc limit 1;
  v_previous_shift:=coalesce(v_assignment.shift_code,v_last_hoto.shift_code,v_pos.previous_deployment_shift_code);
  v_previous_date:=coalesce(v_assignment.shift_business_date,v_assignment.work_date,
    v_last_hoto.shift_business_date,v_last_hoto.shift_date,v_pos.previous_deployment_business_date);

  insert into public.hhd_damage_reports(
    device_serial,site_code,cycle_number,previous_stock_state,previous_holder_type,
    previous_holder_employee_id,previous_deployment_shift_code,previous_deployment_business_date,
    physical_condition,functional_condition,damage_category,notes,reported_by,reported_at,metadata
  ) values(
    v_serial,p_site_code,v_pos.verification_cycle,v_pos.stock_state,v_pos.current_holder_type,
    v_pos.current_holder_employee_id,v_previous_shift,v_previous_date,
    p_physical_condition,p_functional_condition,nullif(trim(p_damage_category),''),nullif(trim(p_notes),''),
    v_actor,v_now,jsonb_build_object('previous_verification_id',v_pos.last_verification_id)
  ) returning id into v_report_id;

  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=v_now,
      return_physical_condition=case when p_physical_condition='unknown' then null else p_physical_condition end,
      return_functional_condition=case when p_functional_condition='unknown' then null else p_functional_condition end,
      return_notes=coalesce(nullif(trim(p_notes),''),'Closed by Custodian damage quarantine')
  where device_serial=v_serial and status='active';

  update public.device_stock_positions
  set owner_department='operations',stock_state='quarantined',
      current_holder_employee_id=null,current_holder_type=null,
      physical_condition=p_physical_condition,functional_condition=p_functional_condition,
      verification_status='pending',verification_cycle=verification_cycle+1,last_verification_id=null,
      previous_deployment_shift_code=v_previous_shift,previous_deployment_business_date=v_previous_date,
      damage_report_id=v_report_id,last_reference_type='damage_report',last_reference_id=v_report_id::text,
      updated_by=v_actor,updated_at=v_now
  where device_serial=v_serial;

  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,null,v_assignment.id,'custodian_damage_report',v_actor,
    v_pos.current_holder_employee_id,null,'damage_report',v_report_id::text,
    p_physical_condition,p_functional_condition,
    jsonb_build_object('previous_stock_state',v_pos.stock_state,'previous_holder_type',v_pos.current_holder_type,
      'previous_holder_employee_id',v_pos.current_holder_employee_id,
      'previous_deployment_shift_code',v_previous_shift,'previous_deployment_business_date',v_previous_date,
      'damage_category',p_damage_category,'verification_invalidated',true)
  );

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_damage_quarantine','operations','operations',
    coalesce(v_pos.current_holder_type,'operations_inventory'),v_pos.current_holder_employee_id,
    'operations_quarantine',p_site_code,p_site_code,'damage_report',v_report_id::text,
    p_physical_condition,p_functional_condition,p_notes,v_actor,
    jsonb_build_object('previous_shift',v_previous_shift,'damage_report_id',v_report_id,'closed_assignment_id',v_assignment.id)
  );

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  values(v_actor,'inventory.damage_quarantine','hhd_damage_report',v_report_id::text,p_site_code,
    jsonb_build_object('stock_state',v_pos.stock_state,'holder_type',v_pos.current_holder_type,
      'holder_employee_id',v_pos.current_holder_employee_id,'shift_code',v_previous_shift),
    jsonb_build_object('stock_state','quarantined','physical_condition',p_physical_condition,
      'functional_condition',p_functional_condition,'damage_report_id',v_report_id),
    coalesce(nullif(trim(p_notes),''),'HHD physically scanned and moved to Operations Damage Inventory'));

  return jsonb_build_object('damage_report_id',v_report_id,'serial',v_serial,'imei',v_imei,
    'status','damage_inventory','stock_state','quarantined',
    'previous_holder_employee_id',v_pos.current_holder_employee_id,
    'previous_deployment_shift_code',v_previous_shift,'repair_status','open');
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_custodian_verify_device(p_site_code text, p_scan_value text, p_shift_code text DEFAULT NULL::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_employee_id text; v_serial text; v_imei text; v_matches integer;
  v_pos public.device_stock_positions%rowtype; v_window record; v_shift_code text;
  v_active jsonb; v_active_count integer; v_instance_id uuid; v_verification_id uuid;
  v_existing public.hhd_device_verifications%rowtype; v_event_id bigint;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code) then
    raise exception 'Forbidden: Custodian physical verification is not permitted for this site';
  end if;
  if not exists(select 1 from public.user_role_assignments ura
    where ura.user_id=v_actor and ura.role_code='assigned_employee' and ura.is_active
      and (ura.valid_until is null or ura.valid_until>now())
      and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(p_site_code)))) then
    raise exception 'Only an assigned Custodian can perform physical verification';
  end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=v_actor and account_status='active';
  if v_employee_id is null then raise exception 'Active Custodian account must be linked to an employee ID'; end if;
  if not exists(select 1 from public.onroll_employee_master e
    where upper(e.employee_id)=upper(v_employee_id) and e.site_code=p_site_code and e.employment_status='active') then
    raise exception 'Custodian is not an active on-roll employee at this site';
  end if;
  if nullif(trim(p_scan_value),'') is null then raise exception 'Scan HHD IMEI / Serial'; end if;

  select d."Serial",d.imei_number into v_serial,v_imei
  from public.devices d
  where upper(d."Serial")=upper(trim(p_scan_value))
     or upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value))
  order by case when upper(d."Serial")=upper(trim(p_scan_value)) then 0 else 1 end
  limit 1;
  if v_serial is null then raise exception 'HHD Serial / IMEI was not found'; end if;

  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
     or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
    raise exception 'HHD must be physically in unheld Operations inventory. Current stock state: %',v_pos.stock_state;
  end if;
  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Damaged or non-working HHD cannot be marked Ready to Deploy. Use Operations Damage Inventory.';
  end if;
  if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
    where sl.device_serial=v_serial and sl.status<>'received'
      and sh.status in ('pending_approval','approved','dispatched','partially_received')) then
    raise exception 'HHD is part of an open Stock Transfer Order';
  end if;
  -- Close legacy Allocator / virtual Custodian assignment rows for unheld Operations stock.
  -- The rows remain in history as returned; no Custodian assignment is created in the new model.
  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=clock_timestamp(),
      return_physical_condition='good',return_functional_condition='working',
      return_notes='Legacy virtual assignment retired during Operations physical verification'
  where device_serial=v_serial and status='active'
    and assignment_source in ('shift_custody','allocation');

  if exists(select 1 from public.device_assignments da where da.device_serial=v_serial and da.status='active') then
    raise exception 'An active GC/TL deployment exists; verify only after Asset Manager takeover to Operations';
  end if;

  if v_pos.verification_status='verified' and v_pos.last_verification_id is not null then
    select * into v_existing from public.hhd_device_verifications
    where id=v_pos.last_verification_id and device_serial=v_serial and cycle_number=v_pos.verification_cycle;
    if found then
      return jsonb_build_object('serial',v_serial,'imei',v_imei,'status','already_verified',
        'display_status','Ready to Deploy','verification_id',v_existing.id,
        'verification_shift_code',v_existing.verification_shift_code,
        'verification_business_date',v_existing.verification_business_date,
        'cycle_number',v_existing.cycle_number,'assignment_id',null);
    end if;
  end if;

  v_active:=public.hhd_get_active_shifts(p_site_code)->'active_shifts';
  v_active_count:=jsonb_array_length(coalesce(v_active,'[]'::jsonb));
  if v_active_count=0 then raise exception 'No shift is currently active at this site according to the server clock'; end if;
  if v_active_count=1 then
    v_shift_code:=v_active->0->>'code';
    if nullif(trim(p_shift_code),'') is not null and upper(trim(p_shift_code))<>v_shift_code then
      raise exception 'Only Shift % is active now. Refresh the shift window and try again.',v_shift_code;
    end if;
  else
    -- For an Asset Manager return, inherit the previous deployment shift when it is
    -- still active. For a new STO receipt (no previous shift), the Custodian must choose.
    if coalesce(v_pos.previous_deployment_shift_code,'')<>'' and exists(
      select 1 from jsonb_array_elements(v_active) x
      where x->>'code'=v_pos.previous_deployment_shift_code
    ) then
      v_shift_code:=v_pos.previous_deployment_shift_code;
    else
      v_shift_code:=upper(trim(coalesce(p_shift_code,'')));
      if v_shift_code='' then raise exception 'Multiple shifts are active. Select the verification context shift.'; end if;
    end if;
    if not exists(select 1 from jsonb_array_elements(v_active) x where x->>'code'=v_shift_code) then
      raise exception 'Selected verification shift is not currently active at this site';
    end if;
  end if;

  select * into v_window from public.hhd_shift_window(p_site_code,v_shift_code,clock_timestamp());
  if not v_window.is_active then raise exception 'Selected verification shift is no longer active'; end if;
  insert into public.hhd_shift_instances(site_code,schedule_id,schedule_version,shift_code,business_date,shift_start_at,shift_end_at)
  values(p_site_code,v_window.schedule_id,v_window.schedule_version,v_shift_code,v_window.business_date,
    v_window.shift_start_at,v_window.shift_end_at)
  on conflict(site_code,schedule_id,shift_code,business_date)
  do update set shift_start_at=excluded.shift_start_at,shift_end_at=excluded.shift_end_at
  returning id into v_instance_id;

  insert into public.hhd_device_verifications(
    device_serial,site_code,cycle_number,verification_shift_code,verification_business_date,
    schedule_id,shift_instance_id,shift_start_at,shift_end_at,verified_by,
    source_reference_type,source_reference_id,notes,metadata
  ) values(
    v_serial,p_site_code,v_pos.verification_cycle,v_shift_code,v_window.business_date,
    v_window.schedule_id,v_instance_id,v_window.shift_start_at,v_window.shift_end_at,
    v_actor,v_pos.last_reference_type,v_pos.last_reference_id,nullif(trim(p_notes),''),
    jsonb_build_object('imei',v_imei,'verification_only',true,
      'previous_deployment_shift',v_pos.previous_deployment_shift_code)
  ) returning id into v_verification_id;

  update public.device_stock_positions set verification_status='verified',
    last_verification_id=v_verification_id,updated_by=v_actor,updated_at=now()
  where device_serial=v_serial;

  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,
    physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,null,null,'custodian_collected',v_actor,null,v_employee_id,
    'verification',v_verification_id::text,v_pos.physical_condition,v_pos.functional_condition,
    jsonb_build_object('verification_only',true,'cycle_number',v_pos.verification_cycle,
      'verification_shift_code',v_shift_code,'verification_business_date',v_window.business_date,
      'schedule_version',v_window.schedule_version,'shift_start_at',v_window.shift_start_at,
      'shift_end_at',v_window.shift_end_at)
  ) returning id into v_event_id;

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_verified','operations','operations',
    'operations',p_site_code,'operations',p_site_code,p_site_code,
    'verification',v_verification_id::text,v_pos.physical_condition,v_pos.functional_condition,
    coalesce(nullif(trim(p_notes),''),'Custodian physically verified HHD; no holder assignment created'),
    v_actor,jsonb_build_object('verification_event_id',v_event_id,'cycle_number',v_pos.verification_cycle,
      'verification_shift_code',v_shift_code,'verification_business_date',v_window.business_date)
  );

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'custody.verify','hhd_device_verification',v_verification_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_imei,'cycle_number',v_pos.verification_cycle,
      'verification_shift_code',v_shift_code,'verification_business_date',v_window.business_date,
      'assignment_created',false),
    coalesce(nullif(trim(p_notes),''),'Custodian verified physical HHD presence'));

  return jsonb_build_object('serial',v_serial,'imei',v_imei,'status','verified',
    'display_status','Ready to Deploy','verification_id',v_verification_id,
    'verification_shift_code',v_shift_code,'verification_business_date',v_window.business_date,
    'cycle_number',v_pos.verification_cycle,'assignment_id',null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_custody_inventory_summary(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_with_gc integer;
  v_pending integer;
  v_ready integer;
  v_damage integer;
  v_with_site_it integer;
  v_transit_it integer;
  v_by_shift jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not (
    public.hhd_has_permission('employee_collection','view',p_site_code)
    or public.hhd_has_permission('inventory','view',p_site_code)
    or public.hhd_has_permission('hoto','view',p_site_code)
    or public.hhd_has_permission('shift_management','view',p_site_code)
  ) then raise exception 'Forbidden: custody inventory is not permitted for this site'; end if;

  select
    count(*) filter(where p.owner_department='operations' and p.stock_state='assigned' and p.current_holder_type='offroll'),
    count(*) filter(where p.owner_department='operations' and p.stock_state='available' and p.verification_status='pending'),
    count(*) filter(where p.owner_department='operations' and p.stock_state='available' and p.verification_status='verified'
      and p.physical_condition='good' and p.functional_condition='working'),
    count(*) filter(where p.owner_department='operations' and p.stock_state in ('quarantined','maintenance')),
    count(*) filter(where p.owner_department='it'),
    count(*) filter(where p.owner_department='in_transit' and exists(
      select 1 from public.sto_headers sh where sh.id::text=p.last_reference_id and sh.to_department='it'))
  into v_with_gc,v_pending,v_ready,v_damage,v_with_site_it,v_transit_it
  from public.device_stock_positions p where p.site_code=p_site_code;

  with shifts(code) as (values('A'),('B'),('C'))
  select coalesce(
    jsonb_object_agg(s.code,jsonb_build_object(
      'with_gc',(
        select count(*)
        from public.device_stock_positions p
        left join lateral (
          select da.shift_code from public.device_assignments da
          where da.device_serial=p.device_serial and da.status='active' and da.assignment_source='hoto'
          order by da.assigned_at desc limit 1
        ) a on true
        left join lateral (
          select ht.shift_code from public.hoto_transactions ht
          where ht.device_serial=p.device_serial and ht.site_code=p_site_code
            and ht.transaction_type in ('handover','mid_shift_swap')
          order by ht.performed_at desc limit 1
        ) h on true
        where p.site_code=p_site_code and p.owner_department='operations'
          and p.stock_state='assigned' and p.current_holder_type='offroll'
          and coalesce(a.shift_code,h.shift_code)=s.code
      ),
      'previously_deployed',(
        select count(*) from public.device_stock_positions p
        where p.site_code=p_site_code and p.owner_department='operations'
          and p.stock_state in ('available','quarantined','maintenance')
          and p.previous_deployment_shift_code=s.code
      )
    )),
    '{}'::jsonb
  ) into v_by_shift from shifts s;

  return jsonb_build_object(
    'with_gc',coalesce(v_with_gc,0),
    'verification_pending',coalesce(v_pending,0),
    'ready_to_deploy',coalesce(v_ready,0),
    'damage_inventory',coalesce(v_damage,0),
    'with_site_it',coalesce(v_with_site_it,0),
    'in_transit_to_site_it',coalesce(v_transit_it,0),
    'with_ops',coalesce(v_pending,0)+coalesce(v_ready,0)+coalesce(v_damage,0),
    'custody_pending',0,
    'sto_ready_pool',coalesce(v_pending,0),
    'ready_to_deploy_pool',coalesce(v_ready,0),
    'by_shift',coalesce(v_by_shift,'{}'::jsonb)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_get_active_shifts(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_now timestamptz:=clock_timestamp();
  v_schedule public.site_shift_schedules%rowtype;
  v_shift jsonb;
  v_window record;
  v_active jsonb:='[]'::jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not (
    public.hhd_has_permission('hoto','create',p_site_code)
    or public.hhd_has_permission('hoto','view',p_site_code)
    or public.hhd_has_permission('employee_collection','scan_assign',p_site_code)
    or public.hhd_has_permission('shift_management','view',p_site_code)
  ) then raise exception 'Forbidden: shift visibility is not permitted for this site'; end if;

  select * into v_schedule
  from public.site_shift_schedules s
  where s.site_code=p_site_code and s.effective_from<=v_now
  order by s.effective_from desc,s.version desc limit 1;
  if not found then raise exception 'No effective shift schedule exists for site %',p_site_code; end if;

  for v_shift in select x from jsonb_array_elements(v_schedule.shifts) x loop
    select * into v_window from public.hhd_shift_window(p_site_code,v_shift->>'code',v_now);
    if v_window.is_active then
      v_active:=v_active||jsonb_build_array(jsonb_build_object(
        'code',v_shift->>'code','start',v_shift->>'start','end',v_shift->>'end',
        'business_date',v_window.business_date,
        'shift_start_at',v_window.shift_start_at,
        'shift_end_at',v_window.shift_end_at,
        'schedule_id',v_window.schedule_id,
        'schedule_version',v_window.schedule_version
      ));
    end if;
  end loop;

  return jsonb_build_object(
    'site_code',p_site_code,
    'timezone','Asia/Kolkata',
    'server_time',v_now,
    'local_time',to_char(v_now at time zone 'Asia/Kolkata','YYYY-MM-DD HH24:MI:SS'),
    'schedule_id',v_schedule.id,
    'schedule_version',v_schedule.version,
    'active_shifts',v_active
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_hoto_record_transfer(p_device_serial text, p_offroll_employee_id text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_transaction_type text DEFAULT 'handover'::text, p_notes text DEFAULT NULL::text, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_manual_override boolean DEFAULT false, p_manual_worker_name text DEFAULT NULL::text, p_manual_worker_type text DEFAULT NULL::text, p_override_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_serial text; v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype; v_worker public.offroll_worker_master%rowtype;
  v_worker_id text:=upper(trim(coalesce(p_offroll_employee_id,'')));
  v_worker_name text; v_worker_type text; v_validation_source text:='hr_master';
  v_assignment_id uuid; v_hoto_id uuid; v_verification public.hhd_device_verifications%rowtype;
  v_window record; v_instance_id uuid; v_shift text:=upper(trim(coalesce(p_shift_code,'')));
  v_now timestamptz:=clock_timestamp(); v_manual_reason text; v_matches integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_transaction_type<>'handover' then
    raise exception 'Only Asset Manager initial HOTO is permitted here. Mid-shift swap is Custodian-only.';
  end if;
  if not public.hhd_has_permission('hoto','create',p_site_code) then
    raise exception 'Forbidden: initial deployment requires Asset Manager or Admin permission';
  end if;
  if p_physical_condition<>'good' or p_functional_condition<>'working' then
    raise exception 'Only Good + Working HHDs can be handed to a GC/TL';
  end if;
  if v_worker_id='' then raise exception 'Scan or enter the GC/TL Employee ID'; end if;

  select d.* into v_device from public.devices d
  where upper(d."Serial")=upper(trim(p_device_serial)) limit 1;
  if not found then
    select count(*) into v_matches from public.devices d
    where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial));
    if v_matches<>1 then raise exception 'IMEI does not resolve to exactly one HHD. Use unique asset Serial'; end if;
    select d.* into v_device from public.devices d
    where upper(d.imei_number)=upper(trim(p_device_serial)) limit 1;
  end if;
  v_serial:=v_device."Serial";

  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  perform pg_advisory_xact_lock(hashtextextended('hhd-worker|'||lower(v_worker_id)||'|'||lower(p_site_code),71042));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
     or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
    raise exception 'HOTO requires unheld Operations inventory. Current status: %',v_pos.stock_state;
  end if;
  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then raise exception 'Damaged or non-working HHD cannot be deployed'; end if;
  if v_pos.verification_status<>'verified' or v_pos.last_verification_id is null then
    raise exception 'Custodian physical verification is required before HOTO';
  end if;
  select * into v_verification from public.hhd_device_verifications
  where id=v_pos.last_verification_id and device_serial=v_serial and cycle_number=v_pos.verification_cycle;
  if not found then raise exception 'Current HHD operating cycle has no valid Custodian verification'; end if;
  if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
    where sl.device_serial=v_serial and sl.status<>'received'
      and sh.status in ('pending_approval','approved','dispatched','partially_received')) then
    raise exception 'HHD is part of an open STO and cannot be deployed';
  end if;
  -- Retire legacy Allocator and virtual Custodian links for a verified Operations stock item.
  -- These rows remain in the table as returned history and are not reused for the HOTO holder.
  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=v_now,
      return_physical_condition='good',return_functional_condition='working',
      return_notes='Legacy non-GC/TL assignment closed as verified HHD entered Asset Manager HOTO'
  where device_serial=v_serial and status='active'
    and assignment_source in ('shift_custody','allocation');

  if exists(select 1 from public.device_assignments da where da.device_serial=v_serial and da.status='active') then
    raise exception 'An active assignment already exists for this HHD. Resolve it before deployment.';
  end if;

  if v_shift not in ('A','B','C') then raise exception 'Select an active deployment shift'; end if;
  select * into v_window from public.hhd_shift_window(p_site_code,v_shift,v_now);
  if not v_window.is_active then raise exception 'Selected deployment shift is not active now according to the server clock'; end if;
  insert into public.hhd_shift_instances(site_code,schedule_id,schedule_version,shift_code,business_date,shift_start_at,shift_end_at)
  values(p_site_code,v_window.schedule_id,v_window.schedule_version,v_shift,v_window.business_date,
    v_window.shift_start_at,v_window.shift_end_at)
  on conflict(site_code,schedule_id,shift_code,business_date)
  do update set shift_start_at=excluded.shift_start_at,shift_end_at=excluded.shift_end_at
  returning id into v_instance_id;

  if p_manual_override then
    if nullif(trim(p_manual_worker_name),'') is null or p_manual_worker_type not in ('GC','TL')
       or nullif(trim(p_override_reason),'') is null then
      raise exception 'Manual override requires worker name, worker type and reason';
    end if;
    select * into v_worker from public.offroll_worker_master
    where upper(employee_id)=v_worker_id and site_code=p_site_code and employment_status='active'
    order by last_synced_at desc limit 1;
    if found and v_worker.last_synced_at>=v_now-interval '26 hours' then
      raise exception 'This GC/TL exists in the active HR master. Revalidate the master instead of overriding';
    end if;
    v_worker_name:=trim(p_manual_worker_name); v_worker_type:=p_manual_worker_type;
    v_validation_source:='manual_override'; v_manual_reason:=trim(p_override_reason);
  else
    select * into v_worker from public.offroll_worker_master
    where upper(employee_id)=v_worker_id and site_code=p_site_code and employment_status='active'
    order by last_synced_at desc limit 1;
    if not found then raise exception 'GC/TL Employee ID is not active in the HR master for this site'; end if;
    if v_worker.last_synced_at is null or v_worker.last_synced_at<v_now-interval '26 hours' then
      raise exception 'HR worker master is stale. Run HR synchronization or complete a documented manual override';
    end if;
    v_worker_name:=v_worker.employee_name; v_worker_type:=v_worker.worker_type;
  end if;

  if exists(select 1 from public.device_stock_positions p where p.site_code=p_site_code
    and p.stock_state='assigned' and p.current_holder_type='offroll'
    and upper(p.current_holder_employee_id)=v_worker_id and p.device_serial<>v_serial)
    or exists(select 1 from public.device_assignments da
      where da.employee_id=v_worker_id and da.status='active' and da.device_serial<>v_serial) then
    raise exception 'This GC/TL already holds another HHD';
  end if;

  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=v_now,
      return_physical_condition='good',return_functional_condition='working',
      return_notes='Legacy virtual Custodian row closed as HHD entered Asset Manager HOTO'
  where device_serial=v_serial and status='active' and assignment_source='shift_custody';

  insert into public.device_assignments(
    allocation_id,device_serial,employee_id,site_code,status,assigned_by,assigned_at,
    custody_session_id,work_date,shift_code,assignment_source,
    shift_business_date,shift_start_at,shift_end_at,shift_schedule_id,shift_schedule_version,verification_id
  ) values(
    null,v_serial,v_worker_id,p_site_code,'active',v_actor,v_now,null,
    v_window.business_date,v_shift,'hoto',v_window.business_date,v_window.shift_start_at,
    v_window.shift_end_at,v_window.schedule_id,v_window.schedule_version,v_verification.id
  ) returning id into v_assignment_id;

  update public.device_stock_positions
  set owner_department='operations',stock_state='assigned',
      current_holder_employee_id=v_worker_id,current_holder_type='offroll',
      updated_by=v_actor,updated_at=v_now,last_reference_type='hoto',last_reference_id=null,
      previous_deployment_shift_code=null,previous_deployment_business_date=null,
      previous_deployment_schedule_version=null
  where device_serial=v_serial;

  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,
    offroll_worker_type,physical_condition,functional_condition,notes,performed_by,
    from_holder_name,to_holder_name,worker_validation_source,manual_override_reason,
    manual_override_by,manual_override_at,shift_business_date,shift_start_at,shift_end_at,
    shift_schedule_id,shift_schedule_version,verification_id
  ) values(
    p_site_code,v_serial,v_assignment_id,v_window.business_date,v_shift,'handover',
    'operations',null,'offroll',v_worker_id,v_worker_type,'good','working',
    nullif(trim(p_notes),''),v_actor,'Operations Inventory',v_worker_name,v_validation_source,
    v_manual_reason,case when p_manual_override then v_actor end,
    case when p_manual_override then v_now end,v_window.business_date,v_window.shift_start_at,
    v_window.shift_end_at,v_window.schedule_id,v_window.schedule_version,v_verification.id
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,physical_condition,functional_condition,metadata
  ) values(v_serial,p_site_code,null,v_assignment_id,'handover_to_gc',v_actor,null,v_worker_id,
    'hoto',v_hoto_id::text,'good','working',
    jsonb_build_object('worker_type',v_worker_type,'deployment_shift_code',v_shift,
      'business_date',v_window.business_date,'schedule_version',v_window.schedule_version,'verification_id',v_verification.id));

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
  ) values(v_serial,v_device.imei_number,'hoto_handover','operations','operations',
    'operations_inventory',p_site_code,'offroll',v_worker_id,p_site_code,'hoto',v_hoto_id::text,
    'good','working',p_notes,v_actor,jsonb_build_object('assignment_id',v_assignment_id,
      'shift_code',v_shift,'business_date',v_window.business_date,'schedule_version',v_window.schedule_version));

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  values(v_actor,'hoto.handover','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('stock_state','available','verification_status','verified'),
    jsonb_build_object('serial',v_serial,'worker_id',v_worker_id,'worker_name',v_worker_name,
      'worker_type',v_worker_type,'deployment_shift_code',v_shift,'business_date',v_window.business_date,
      'schedule_version',v_window.schedule_version,'assignment_id',v_assignment_id,
      'verification_id',v_verification.id,'worker_validation_source',v_validation_source),
    coalesce(nullif(trim(p_notes),''),coalesce(v_manual_reason,'Asset Manager deployed verified HHD')));
  if p_manual_override then
    insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
    values(v_actor,'hoto.manual_override','hoto_transaction',v_hoto_id::text,p_site_code,
      jsonb_build_object('worker_id',v_worker_id,'worker_name',v_worker_name,'worker_type',v_worker_type),v_manual_reason);
  end if;

  return jsonb_build_object('hoto_id',v_hoto_id,'assignment_id',v_assignment_id,'serial',v_serial,
    'site_code',p_site_code,'to_holder_id',v_worker_id,'to_holder_name',v_worker_name,'worker_type',v_worker_type,
    'shift_code',v_shift,'shift_date',v_window.business_date,'shift_start_at',v_window.shift_start_at,
    'shift_end_at',v_window.shift_end_at,'schedule_version',v_window.schedule_version,
    'transaction_type','handover','verification_id',v_verification.id,'performed_at',v_now);
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_hoto_takeover_to_operations(p_device_serial text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_serial text; v_matches integer; v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype; v_from_id text; v_from_name text; v_worker_type text;
  v_hoto_id uuid; v_assignment_id uuid; v_previous_shift text; v_previous_business_date date;
  v_previous_start timestamptz; v_previous_end timestamptz; v_previous_schedule_id uuid;
  v_previous_schedule_version integer; v_stock_state text; v_now timestamptz:=clock_timestamp();
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('hoto','acknowledge',p_site_code) then
    raise exception 'Forbidden: HOTO takeover requires Asset Manager or Admin permission';
  end if;
  if p_physical_condition not in ('good','damaged')
     or p_functional_condition not in ('working','not_working') then
    raise exception 'Select valid physical and functional condition';
  end if;

  select d.* into v_device from public.devices d where upper(d."Serial")=upper(trim(p_device_serial)) limit 1;
  if not found then
    select count(*) into v_matches from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(p_device_serial));
    if v_matches<>1 then raise exception 'IMEI does not resolve to exactly one HHD'; end if;
    select d.* into v_device from public.devices d where upper(d.imei_number)=upper(trim(p_device_serial)) limit 1;
  end if;
  v_serial:=v_device."Serial";
  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.owner_department<>'operations' or v_pos.stock_state<>'assigned'
     or v_pos.current_holder_type is distinct from 'offroll'
     or nullif(trim(v_pos.current_holder_employee_id),'') is null then
    raise exception 'This HHD is not currently assigned to a GC/TL. Takeover may already be complete.';
  end if;

  v_from_id:=v_pos.current_holder_employee_id;
  select coalesce(w.employee_name,h.to_holder_name,v_from_id),coalesce(w.worker_type,h.offroll_worker_type)
  into v_from_name,v_worker_type
  from (select 1) seed
  left join public.offroll_worker_master w on upper(w.employee_id)=upper(v_from_id) and w.site_code=p_site_code
  left join lateral(
    select ht.to_holder_name,ht.offroll_worker_type from public.hoto_transactions ht
    where ht.site_code=p_site_code and ht.device_serial=v_serial and ht.to_holder_type='offroll'
      and upper(ht.to_holder_employee_id)=upper(v_from_id)
    order by ht.performed_at desc limit 1
  ) h on true;

  select da.id,da.shift_code,coalesce(da.shift_business_date,da.work_date),
      da.shift_start_at,da.shift_end_at,da.shift_schedule_id,da.shift_schedule_version
  into v_assignment_id,v_previous_shift,v_previous_business_date,
       v_previous_start,v_previous_end,v_previous_schedule_id,v_previous_schedule_version
  from public.device_assignments da
  where da.device_serial=v_serial and da.status='active' and da.assignment_source='hoto'
  order by da.assigned_at desc limit 1 for update;

  if v_previous_shift is null then
    select ht.shift_code,coalesce(ht.shift_business_date,ht.shift_date),ht.shift_start_at,ht.shift_end_at,
      ht.shift_schedule_id,ht.shift_schedule_version
    into v_previous_shift,v_previous_business_date,v_previous_start,v_previous_end,
      v_previous_schedule_id,v_previous_schedule_version
    from public.hoto_transactions ht
    where ht.device_serial=v_serial and ht.site_code=p_site_code
      and ht.transaction_type in ('handover','mid_shift_swap') and ht.to_holder_type='offroll'
    order by ht.performed_at desc limit 1;
  end if;
  v_previous_shift:=coalesce(v_previous_shift,p_shift_code,'A');
  v_previous_business_date:=coalesce(v_previous_business_date,current_date);
  v_stock_state:=case when p_physical_condition='good' and p_functional_condition='working'
    then 'available' else 'quarantined' end;

  update public.device_assignments
  set status='returned',returned_by=v_actor,returned_at=v_now,
      return_physical_condition=p_physical_condition,return_functional_condition=p_functional_condition,
      return_notes=coalesce(nullif(trim(p_notes),''),'Closed by Asset Manager shift-end takeover')
  where device_serial=v_serial and status='active';

  update public.device_stock_positions
  set owner_department='operations',stock_state=v_stock_state,
      current_holder_employee_id=null,current_holder_type=null,
      physical_condition=p_physical_condition,functional_condition=p_functional_condition,
      verification_status='pending',verification_cycle=verification_cycle+1,last_verification_id=null,
      previous_deployment_shift_code=v_previous_shift,previous_deployment_business_date=v_previous_business_date,
      previous_deployment_schedule_version=v_previous_schedule_version,
      updated_by=v_actor,updated_at=v_now,last_reference_type='hoto_takeover',last_reference_id=null
  where device_serial=v_serial;

  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,
    offroll_worker_type,physical_condition,functional_condition,notes,performed_by,
    from_holder_name,to_holder_name,worker_validation_source,
    shift_business_date,shift_start_at,shift_end_at,shift_schedule_id,shift_schedule_version
  ) values(
    p_site_code,v_serial,v_assignment_id,v_previous_business_date,v_previous_shift,'takeover',
    'offroll',v_from_id,'operations',null,v_worker_type,p_physical_condition,p_functional_condition,
    nullif(trim(p_notes),''),v_actor,v_from_name,'Operations Inventory','system',
    v_previous_business_date,v_previous_start,v_previous_end,v_previous_schedule_id,v_previous_schedule_version
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,from_employee_id,to_employee_id,
    reference_type,reference_id,physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,null,v_assignment_id,'asset_manager_takeover',v_actor,v_from_id,null,
    'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,
    jsonb_build_object('destination_department','operations','stock_state',v_stock_state,
      'previous_deployment_shift_code',v_previous_shift,'previous_deployment_business_date',v_previous_business_date,
      'verification_required',true)
  );

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_device.imei_number,'hoto_takeover','operations','operations','offroll',v_from_id,
    'operations_inventory',p_site_code,p_site_code,'hoto',v_hoto_id::text,p_physical_condition,
    p_functional_condition,p_notes,v_actor,jsonb_build_object('previous_deployment_shift_code',v_previous_shift,
      'previous_deployment_business_date',v_previous_business_date,'new_verification_cycle',true)
  );

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  values(v_actor,'hoto.takeover','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('holder_employee_id',v_from_id,'deployment_shift_code',v_previous_shift),
    jsonb_build_object('serial',v_serial,'to_department','operations','stock_state',v_stock_state,
      'verification_status','pending','previous_deployment_shift_code',v_previous_shift,
      'previous_deployment_business_date',v_previous_business_date),
    coalesce(nullif(trim(p_notes),''),'Asset Manager returned HHD directly to Operations inventory'));

  return jsonb_build_object('hoto_id',v_hoto_id,'serial',v_serial,'imei',v_device.imei_number,
    'site_code',p_site_code,'from_holder_id',v_from_id,'from_holder_name',v_from_name,
    'to_department','operations','stock_state',v_stock_state,'previous_deployment_shift_code',v_previous_shift,
    'previous_deployment_business_date',v_previous_business_date,'verification_status','pending',
    'transaction_type','takeover','performed_at',v_now);
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_list_custody_events(p_site_code text, p_limit integer DEFAULT 200)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not (
    public.hhd_has_permission('employee_collection','view',p_site_code)
    or public.hhd_has_permission('inventory','view',p_site_code)
    or public.hhd_has_permission('hoto','view',p_site_code)
    or public.hhd_has_permission('admin_audit','view',p_site_code)
  ) then raise exception 'Forbidden: custody history is not permitted for this site'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',e.id,
    'serial',e.device_serial,
    'event_type',e.event_type,
    'actor_user_id',e.actor_user_id,
    'from_employee_id',e.from_employee_id,
    'to_employee_id',e.to_employee_id,
    'reference_type',e.reference_type,
    'reference_id',e.reference_id,
    'physical_condition',e.physical_condition,
    'functional_condition',e.functional_condition,
    'metadata',e.metadata,
    'created_at',e.created_at
  ) order by e.created_at desc),'[]'::jsonb)
  into v_rows
  from (
    select * from public.hhd_custody_events
    where site_code=p_site_code
    order by created_at desc
    limit greatest(1,least(coalesce(p_limit,200),1000))
  ) e;
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_list_shift_custody_inventory(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not (
    public.hhd_has_permission('employee_collection','view',p_site_code)
    or public.hhd_has_permission('inventory','view',p_site_code)
    or public.hhd_has_permission('hoto','view',p_site_code)
    or public.hhd_has_permission('shift_management','view',p_site_code)
  ) then raise exception 'Forbidden: custody inventory is not permitted for this site'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'serial',d."Serial",
    'imei',d.imei_number,
    'make',d."Make",
    'model',d."Model",
    'stock_state',p.stock_state,
    'owner_department',p.owner_department,
    'physical_condition',p.physical_condition,
    'functional_condition',p.functional_condition,
    'verification_status',p.verification_status,
    'verification_cycle',p.verification_cycle,
    'verification_shift_code',v.verification_shift_code,
    'verification_business_date',v.verification_business_date,
    'verified_at',v.verified_at,
    'holder_employee_id',p.current_holder_employee_id,
    'holder_type',p.current_holder_type,
    'holder_name',coalesce(w.employee_name,h.to_holder_name,p.current_holder_employee_id),
    'deployment_shift_code',coalesce(da.shift_code,h.shift_code),
    'deployment_business_date',coalesce(da.shift_business_date,da.work_date,h.shift_business_date,h.shift_date),
    'previous_deployment_shift_code',p.previous_deployment_shift_code,
    'previous_deployment_business_date',p.previous_deployment_business_date,
    'last_reference_type',p.last_reference_type,
    'last_reference_id',p.last_reference_id,
    'damage_report_id',p.damage_report_id,
    'repair_status',dr.repair_status,
    'outgoing_sto_id',dr.outgoing_sto_id,
    'return_sto_id',dr.return_sto_id,
    'status',case
      when p.owner_department='in_transit' then 'in_transit_site_it'
      when p.owner_department='it' then 'with_site_it'
      when p.owner_department='operations' and p.stock_state='assigned' and p.current_holder_type='offroll' then 'with_gc'
      when p.owner_department='operations' and p.stock_state in ('quarantined','maintenance') then 'damage_inventory'
      when p.owner_department='operations' and p.stock_state='available' and p.verification_status='verified' then 'verified_ready'
      when p.owner_department='operations' and p.stock_state='available' then 'ops_pending'
      else p.stock_state end
  ) order by d."Serial"),'[]'::jsonb)
  into v_rows
  from public.device_stock_positions p
  join public.devices d on d."Serial"=p.device_serial
  left join lateral (
    select x.* from public.device_assignments x
    where x.device_serial=p.device_serial and x.status='active' and x.assignment_source='hoto'
    order by x.assigned_at desc limit 1
  ) da on true
  left join lateral (
    select x.* from public.hoto_transactions x
    where x.device_serial=p.device_serial and x.site_code=p_site_code
      and x.transaction_type in ('handover','mid_shift_swap')
    order by x.performed_at desc limit 1
  ) h on true
  left join lateral (
    select x.employee_name from public.offroll_worker_master x
    where upper(x.employee_id)=upper(p.current_holder_employee_id) and x.site_code=p_site_code
    order by x.last_synced_at desc limit 1
  ) w on true
  left join public.hhd_device_verifications v on v.id=p.last_verification_id
  left join public.hhd_damage_reports dr on dr.id=p.damage_report_id
  where p.site_code=p_site_code and p.owner_department in ('operations','it','in_transit');
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_shift_window(p_site_code text, p_shift_code text, p_reference_at timestamp with time zone DEFAULT clock_timestamp())
 RETURNS TABLE(schedule_id uuid, schedule_version integer, business_date date, shift_start_at timestamp with time zone, shift_end_at timestamp with time zone, is_active boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_schedule public.site_shift_schedules%rowtype;
  v_shift jsonb;
  v_local timestamp;
  v_local_date date;
  v_local_time time;
  v_start time;
  v_end time;
  v_start_date date;
  v_end_date date;
begin
  select * into v_schedule
  from public.site_shift_schedules s
  where s.site_code=p_site_code and s.effective_from<=p_reference_at
  order by s.effective_from desc,s.version desc
  limit 1;
  if not found then raise exception 'No effective shift schedule exists for site %',p_site_code; end if;

  select x into v_shift
  from jsonb_array_elements(v_schedule.shifts) x
  where x->>'code'=p_shift_code
  limit 1;
  if v_shift is null then raise exception 'Shift % is not configured for site %',p_shift_code,p_site_code; end if;

  v_start:=(v_shift->>'start')::time;
  v_end:=(v_shift->>'end')::time;
  v_local:=p_reference_at at time zone 'Asia/Kolkata';
  v_local_date:=v_local::date;
  v_local_time:=v_local::time;
  v_start_date:=v_local_date;
  v_end_date:=v_local_date;

  if v_start<v_end then
    is_active:=v_local_time>=v_start and v_local_time<v_end;
  elsif v_start>v_end then
    if v_local_time>=v_start then
      v_end_date:=v_local_date+1;
      is_active:=true;
    elsif v_local_time<v_end then
      v_start_date:=v_local_date-1;
      is_active:=true;
    else
      is_active:=false;
    end if;
  else
    raise exception 'Shift % cannot have identical start and end times',p_shift_code;
  end if;

  schedule_id:=v_schedule.id;
  schedule_version:=v_schedule.version;
  business_date:=v_start_date;
  shift_start_at:=make_timestamptz(
    extract(year from v_start_date)::integer,
    extract(month from v_start_date)::integer,
    extract(day from v_start_date)::integer,
    extract(hour from v_start)::integer,
    extract(minute from v_start)::integer,
    0,'Asia/Kolkata'
  );
  shift_end_at:=make_timestamptz(
    extract(year from v_end_date)::integer,
    extract(month from v_end_date)::integer,
    extract(day from v_end_date)::integer,
    extract(hour from v_end)::integer,
    extract(minute from v_end)::integer,
    0,'Asia/Kolkata'
  );
  return next;
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_site_it_create_repair_return(p_site_code text, p_scans text[], p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid(); v_sto_id uuid; v_sto_number text; v_scan text;
  v_serial text; v_imei text; v_matches integer; v_pos public.device_stock_positions%rowtype;
  v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('inventory','repair',p_site_code)
     or not public.hhd_has_permission('sto','receive',p_site_code) then
    raise exception 'Only authorized Site IT can dispatch repaired devices to Operations';
  end if;
  if coalesce(array_length(p_scans,1),0)=0 or array_length(p_scans,1)>100 then
    raise exception 'Scan between 1 and 100 repaired devices';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(lower(trim(p_site_code)),71023));
  v_sto_number:='STO-'||to_char(now(),'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
  insert into public.sto_headers(
    sto_number,from_site_code,to_site_code,from_department,to_department,
    status,approval_required,approved_by,approved_at,approval_role_code,
    notes,created_by,dispatched_by,dispatched_at
  ) values(
    v_sto_number,p_site_code,p_site_code,'it','operations',
    'dispatched',false,v_actor,now(),'site_it',
    coalesce(nullif(trim(p_notes),''),'Site IT repaired HHD return to Operations'),
    v_actor,v_actor,now()
  ) returning id into v_sto_id;

  foreach v_scan in array p_scans loop
    if nullif(trim(v_scan),'') is null then raise exception 'Blank HHD scan is not allowed'; end if;
    v_serial:=null; v_imei:=null;
    select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
    where upper(d."Serial")=upper(trim(v_scan)) limit 1;
    if v_serial is null then
      select count(*) into v_matches from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(v_scan));
      if v_matches<>1 then raise exception 'Device Serial / IMEI not found or duplicated: %',v_scan; end if;
      select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
      where upper(d.imei_number)=upper(trim(v_scan)) limit 1;
    end if;
    select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
    if not found or v_pos.site_code<>p_site_code or v_pos.owner_department<>'it'
       or v_pos.stock_state<>'available' or v_pos.physical_condition<>'good'
       or v_pos.functional_condition<>'working' or v_pos.current_holder_employee_id is not null
       or v_pos.current_holder_type is not null then
      raise exception 'Device % must be marked Good + Working and available in Site IT before return',v_serial;
    end if;
    if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
      where sl.device_serial=v_serial and sh.status in ('pending_approval','approved','dispatched','partially_received')) then
      raise exception 'Device % is already in an open STO',v_serial;
    end if;

    insert into public.sto_lines(sto_id,device_serial,imei_number,status)
    values(v_sto_id,v_serial,v_imei,'dispatched');
    update public.device_stock_positions set owner_department='in_transit',stock_state='in_transit',
      location_code=p_site_code,last_reference_type='sto',last_reference_id=v_sto_id::text,
      updated_by=v_actor,updated_at=now()
    where device_serial=v_serial;
    update public.hhd_damage_reports set repair_status='in_transit',return_sto_id=v_sto_id
    where device_serial=v_serial and repair_status not in ('closed','returned_to_operations');
    insert into public.device_movement_ledger(
      device_serial,imei_number,event_type,from_department,to_department,
      from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
      reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
    ) values(v_serial,v_imei,'site_it_repair_return_dispatched','it','in_transit',
      'site_it',p_site_code,'in_transit',v_sto_number,p_site_code,'sto',v_sto_id::text,
      'good','working',p_notes,v_actor,jsonb_build_object('sto_number',v_sto_number,
        'destination_department','operations','custodian_verification_required_on_receipt',true));
    insert into public.hhd_custody_events(
      device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
      reference_type,reference_id,physical_condition,functional_condition,metadata
    ) values(v_serial,p_site_code,null,null,'sto_repair_return',v_actor,'sto',v_sto_id::text,
      'good','working',jsonb_build_object('sto_number',v_sto_number,'destination_department','operations'));
    v_count:=v_count+1;
  end loop;

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
  values(v_actor,'sto.site_it_repair_return_dispatched','sto',v_sto_id::text,p_site_code,
    jsonb_build_object('sto_number',v_sto_number,'device_count',v_count,'from_department','it',
      'to_department','operations','status','dispatched'),
    coalesce(nullif(trim(p_notes),''),'Site IT dispatched repaired HHDs to Operations'));
  return jsonb_build_object('sto_id',v_sto_id,'sto_number',v_sto_number,'status','dispatched',
    'device_count',v_count,'from_department','it','to_department','operations');
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_site_it_mark_repaired(p_site_code text, p_scan_value text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_actor uuid:=auth.uid(); v_serial text; v_imei text; v_matches integer; v_pos public.device_stock_positions%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('inventory','repair',p_site_code) then
    raise exception 'Only Site IT or Admin can mark an HHD repaired';
  end if;
  select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
  where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then raise exception 'IMEI does not resolve to one unique HHD'; end if;
    select d."Serial",d.imei_number into v_serial,v_imei from public.devices d
    where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('hhd-device|'||lower(v_serial),71041));
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code or v_pos.owner_department<>'it'
     or v_pos.stock_state not in ('quarantined','maintenance','available')
     or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
    raise exception 'HHD is not unheld in Site IT repair inventory at this site';
  end if;
  update public.device_stock_positions set stock_state='available',physical_condition='good',
    functional_condition='working',verification_status='pending',last_verification_id=null,
    last_reference_type='site_it_repair',last_reference_id=null,updated_by=v_actor,updated_at=now()
  where device_serial=v_serial;
  update public.hhd_damage_reports set repair_status='repaired',repaired_at=now()
  where device_serial=v_serial and repair_status not in ('closed','returned_to_operations');
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata
  ) values(v_serial,v_imei,'site_it_repaired','it','it',p_site_code,'repair',v_serial,
    'good','working',p_notes,v_actor,jsonb_build_object('release_for_sto_return',true,
      'custodian_verification_required_after_operations_receipt',true));
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,
    before_data,after_data,reason)
  values(v_actor,'site_it.repair_completed','device',v_serial,p_site_code,
    jsonb_build_object('physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
      'stock_state',v_pos.stock_state),
    jsonb_build_object('physical_condition','good','functional_condition','working',
      'stock_state','available','owner_department','it'),
    coalesce(nullif(trim(p_notes),''),'Site IT marked HHD repaired and ready for STO return'));
  return jsonb_build_object('serial',v_serial,'imei',v_imei,'status','repaired',
    'owner_department','it','next_step','Create IT-to-Operations repair return STO');
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_sto_create_request(p_from_site_code text, p_to_site_code text, p_to_department text, p_scans text[], p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_sto_id uuid;
  v_sto_number text;
  v_scan text;
  v_serial text;
  v_imei text;
  v_matches integer;
  v_pos public.device_stock_positions%rowtype;
  v_status text;
  v_approval_required boolean;
  v_count integer:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_to_department not in ('it','operations','superstore') then
    raise exception 'Select a valid receiving department';
  end if;
  if not exists(select 1 from public.sites where "Site"=p_from_site_code)
     or not exists(select 1 from public.sites where "Site"=p_to_site_code) then
    raise exception 'Unknown source or destination site';
  end if;
  if p_from_site_code=p_to_site_code and p_to_department<>'it' then
    raise exception 'Same-site STO is supported only for transfer from Operations to Site IT';
  end if;
  if not public.hhd_has_permission('sto','create',p_from_site_code) then
    raise exception 'Forbidden: only Asset Manager or Admin can create an STO request';
  end if;
  if coalesce(array_length(p_scans,1),0)=0 or array_length(p_scans,1)>100 then
    raise exception 'Scan between 1 and 100 devices before creating an STO';
  end if;

  v_approval_required:=p_to_department='it';
  v_status:=case when v_approval_required then 'pending_approval' else 'approved' end;
  perform pg_advisory_xact_lock(hashtextextended(lower(trim(p_from_site_code)),71023));
  v_sto_number:='STO-'||to_char(now(),'YYYYMMDD')||'-'||
    upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));

  insert into public.sto_headers(
    sto_number,from_site_code,to_site_code,from_department,to_department,
    status,approval_required,notes,created_by,dispatched_at
  ) values(
    v_sto_number,p_from_site_code,p_to_site_code,'operations',p_to_department,
    v_status,v_approval_required,nullif(trim(p_notes),''),v_actor,null
  ) returning id into v_sto_id;

  foreach v_scan in array p_scans loop
    if nullif(trim(v_scan),'') is null then raise exception 'Blank device scan is not allowed'; end if;
    v_serial:=null; v_imei:=null;
    select d."Serial",d.imei_number into v_serial,v_imei
      from public.devices d where upper(d."Serial")=upper(trim(v_scan)) limit 1;
    if v_serial is null then
      select count(*) into v_matches from public.devices d
       where upper(coalesce(d.imei_number,''))=upper(trim(v_scan));
      if v_matches=0 then raise exception 'Device Serial / IMEI not found: %',v_scan; end if;
      if v_matches>1 then raise exception 'IMEI is not unique: %. Resolve the duplicate device records first.',v_scan; end if;
      select d."Serial",d.imei_number into v_serial,v_imei
        from public.devices d where upper(d.imei_number)=upper(trim(v_scan)) limit 1;
    end if;

    if exists(
      select 1 from public.sto_lines sl
      join public.sto_headers sh on sh.id=sl.sto_id
      where sl.device_serial=v_serial
        and sh.status in ('pending_approval','approved','dispatched','partially_received')
    ) then raise exception 'Device % is already in an open STO',v_serial; end if;

    select * into v_pos from public.device_stock_positions
     where device_serial=v_serial for update;
    if not found or v_pos.site_code<>p_from_site_code
       or v_pos.owner_department<>'operations'
       or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null
       or not (
         (v_pos.stock_state='available' and v_pos.physical_condition='good' and v_pos.functional_condition='working')
         or (p_to_department='it' and v_pos.stock_state in ('quarantined','maintenance')
             and (v_pos.damage_report_id is not null or v_pos.physical_condition='damaged'
                  or v_pos.functional_condition='not_working'))
       ) then
      raise exception 'Device % must be unheld Operations stock. Site IT repair transfer accepts quarantined/damaged HHDs only.',v_serial;
    end if;
    if (select count(*) from public.device_assignments da
         where da.device_serial=v_serial and da.status='active')>1 then
      raise exception 'Device % has more than one active virtual custodian assignment. Reconcile before STO.',v_serial;
    end if;

    insert into public.sto_lines(sto_id,device_serial,imei_number,status)
    values(v_sto_id,v_serial,v_imei,v_status);
    v_count:=v_count+1;
  end loop;

  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'sto.request_created','sto',v_sto_id::text,p_from_site_code,
    jsonb_build_object('sto_number',v_sto_number,'from_site',p_from_site_code,
      'to_site',p_to_site_code,'from_department','operations','to_department',p_to_department,
      'device_count',v_count,'approval_required',v_approval_required),
    coalesce(nullif(trim(p_notes),''),'STO request created; physical dispatch not yet performed')
  );
  return jsonb_build_object(
    'sto_id',v_sto_id,'sto_number',v_sto_number,'status',v_status,
    'approval_required',v_approval_required,'from_site_code',p_from_site_code,
    'to_site_code',p_to_site_code,'from_department','operations',
    'to_department',p_to_department,'device_count',v_count
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_sto_dispatch(p_sto_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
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
       or v_pos.owner_department<>'operations'
       or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null
       or not (
         (v_pos.stock_state='available' and v_pos.physical_condition='good' and v_pos.functional_condition='working')
         or (v_header.to_department='it' and v_pos.stock_state in ('quarantined','maintenance')
             and (v_pos.damage_report_id is not null or v_pos.physical_condition='damaged'
                  or v_pos.functional_condition='not_working'))
       ) then
      raise exception 'Device % is no longer eligible for this Operations STO. Dispatch cancelled.',v_line.device_serial;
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

    if v_header.to_department='it' then
      update public.hhd_damage_reports
      set repair_status='in_transit',outgoing_sto_id=p_sto_id
      where device_serial=v_line.device_serial
        and repair_status not in ('closed','returned_to_operations');

      insert into public.hhd_custody_events(
        device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
        from_employee_id,to_employee_id,reference_type,reference_id,
        physical_condition,functional_condition,metadata
      ) values(
        v_line.device_serial,v_header.from_site_code,null,null,'sto_repair_dispatch',v_actor,
        null,null,'sto',p_sto_id::text,v_pos.physical_condition,v_pos.functional_condition,
        jsonb_build_object('sto_number',v_header.sto_number,'destination_department','it',
          'damage_report_id',v_pos.damage_report_id)
      );
    end if;

    insert into public.device_movement_ledger(
      device_serial,imei_number,event_type,from_department,to_department,
      from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
      reference_type,reference_id,physical_condition,functional_condition,
      notes,performed_by,metadata
    ) values(
      v_line.device_serial,v_line.imei_number,'sto_dispatched','operations','in_transit',
      case when v_assignment.id is not null then 'virtual_custodian' else 'operations_inventory' end,
      case when v_assignment.id is not null then v_assignment.employee_id else v_header.from_site_code end,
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
$function$;

CREATE OR REPLACE FUNCTION public.hhd_sto_receive_device(p_sto_id uuid, p_scan_value text, p_destination_department text DEFAULT 'operations'::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_header public.sto_headers%rowtype;
  v_line public.sto_lines%rowtype;
  v_serial text;
  v_pos public.device_stock_positions%rowtype;
  v_remaining integer;
  v_stock_state text;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_header from public.sto_headers where id=p_sto_id for update;
  if not found then raise exception 'STO not found'; end if;
  if not public.hhd_has_permission('sto','receive',v_header.to_site_code) then
    raise exception 'Forbidden: destination-site STO receiving permission required';
  end if;
  if p_destination_department is distinct from v_header.to_department then
    raise exception 'Receiving department is fixed by the approved STO as %. It cannot be changed at receipt.',v_header.to_department;
  end if;
  if v_header.status not in ('dispatched','partially_received') then
    raise exception 'STO is not open for receipt';
  end if;

  select d."Serial" into v_serial from public.devices d
   where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    if (select count(*) from public.devices d where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value)))<>1 then
      raise exception 'IMEI does not resolve to exactly one device';
    end if;
    select d."Serial" into v_serial from public.devices d
     where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;
  select * into v_line from public.sto_lines
   where sto_id=p_sto_id and device_serial=v_serial for update;
  if not found then raise exception 'Scanned device is not listed in this STO'; end if;
  if v_line.status='received' then raise exception 'Device has already been received'; end if;
  if v_line.status<>'dispatched' then raise exception 'Device line has not been dispatched'; end if;
  select * into v_pos from public.device_stock_positions
   where device_serial=v_serial for update;
  if not found or v_pos.owner_department<>'in_transit' or v_pos.stock_state<>'in_transit' then
    raise exception 'Device is not currently in transit';
  end if;
  v_stock_state:=case when v_pos.physical_condition='good' and v_pos.functional_condition='working'
                      then 'available' else 'quarantined' end;
  update public.device_stock_positions
     set site_code=v_header.to_site_code,owner_department=v_header.to_department,
         stock_state=v_stock_state,current_holder_employee_id=null,current_holder_type=null,
         location_code=v_header.to_site_code,last_reference_type='sto',
         last_reference_id=v_header.id::text,updated_by=v_actor,updated_at=now(),
         verification_status=case when v_header.to_department='operations' then 'pending' else verification_status end,
         verification_cycle=case when v_header.to_department='operations' then verification_cycle+1 else verification_cycle end,
         last_verification_id=case when v_header.to_department='operations' then null else last_verification_id end
   where device_serial=v_serial;

  if v_header.to_department='it' then
    update public.hhd_damage_reports
    set repair_status='with_site_it',outgoing_sto_id=v_header.id
    where device_serial=v_serial and repair_status not in ('closed','returned_to_operations');
  elsif v_header.to_department='operations' then
    update public.hhd_damage_reports
    set repair_status='returned_to_operations',return_sto_id=v_header.id
    where device_serial=v_serial and repair_status not in ('closed','returned_to_operations');
  end if;
  update public.sto_lines
     set status='received',received_department=v_header.to_department,
         received_by=v_actor,received_at=now(),received_notes=nullif(trim(p_notes),'')
   where id=v_line.id;
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    site_code,reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_line.imei_number,'sto_received','in_transit',v_header.to_department,
    v_header.to_site_code,'sto',v_header.id::text,
    v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor,
    jsonb_build_object('sto_number',v_header.sto_number,'source_site',v_header.from_site_code,
      'destination_site',v_header.to_site_code,'receiving_department',v_header.to_department,
      'received_stock_state',v_stock_state)
  );
  select count(*) into v_remaining from public.sto_lines
   where sto_id=p_sto_id and status<>'received';
  update public.sto_headers
     set status=case when v_remaining=0 then 'received' else 'partially_received' end,
         received_at=case when v_remaining=0 then now() else received_at end,updated_at=now()
   where id=p_sto_id;
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'sto.receive_device','sto_line',v_line.id::text,v_header.to_site_code,
    jsonb_build_object('sto_id',v_header.id,'sto_number',v_header.sto_number,
      'device_serial',v_serial,'imei_number',v_line.imei_number,
      'receiving_department',v_header.to_department,'stock_state',v_stock_state),
    coalesce(nullif(trim(p_notes),''),'Device received against approved STO')
  );
  return jsonb_build_object('sto_id',v_header.id,'sto_number',v_header.sto_number,
    'device_serial',v_serial,'imei_number',v_line.imei_number,
    'status',case when v_remaining=0 then 'received' else 'partially_received' end,
    'remaining_devices',v_remaining,'to_department',v_header.to_department);
end;
$function$;


grant execute on function public.hhd_shift_window(text,text,timestamptz) to authenticated;
grant execute on function public.hhd_get_active_shifts(text) to authenticated;
grant execute on function public.hhd_admin_list_site_shift_schedules(text) to authenticated;
grant execute on function public.hhd_admin_save_site_shift_schedule(text,timestamptz,jsonb) to authenticated;
grant execute on function public.hhd_custodian_verify_device(text,text,text,text) to authenticated;
grant execute on function public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text) to authenticated;
grant execute on function public.hhd_hoto_takeover_to_operations(text,text,text,date,text,text,text) to authenticated;
grant execute on function public.hhd_custodian_mid_shift_swap(text,text,text,text) to authenticated;
grant execute on function public.hhd_custodian_report_damage(text,text,text,text,text,text) to authenticated;
grant execute on function public.hhd_site_it_mark_repaired(text,text,text) to authenticated;
grant execute on function public.hhd_site_it_create_repair_return(text,text[],text) to authenticated;
grant execute on function public.hhd_custody_inventory_summary(text) to authenticated;
grant execute on function public.hhd_list_shift_custody_inventory(text) to authenticated;
grant execute on function public.hhd_list_custody_events(text,integer) to authenticated;
grant execute on function public.hhd_sto_create_request(text,text,text,text[],text) to authenticated;
grant execute on function public.hhd_sto_dispatch(uuid,text) to authenticated;
grant execute on function public.hhd_sto_receive_device(uuid,text,text,text) to authenticated;

commit;
