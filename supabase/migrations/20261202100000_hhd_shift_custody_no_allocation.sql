begin;

alter table public.device_assignments
  alter column allocation_id drop not null,
  add column if not exists custody_session_id uuid,
  add column if not exists work_date date,
  add column if not exists shift_code text,
  add column if not exists assignment_source text not null default 'allocation';

create table if not exists public.hhd_custody_sessions (
  id uuid primary key default gen_random_uuid(),
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  work_date date not null,
  shift_code text not null check (shift_code in ('A','B','C')),
  auth_user_id uuid not null references auth.users(id) on delete restrict,
  employee_id text not null references public.onroll_employee_master(employee_id) on update cascade on delete restrict,
  status text not null default 'open' check (status in ('open','closed','cancelled')),
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  check ((status='open' and closed_at is null) or (status<>'open' and closed_at is not null))
);

alter table public.device_assignments
  add constraint device_assignments_custody_session_id_fkey
  foreign key (custody_session_id) references public.hhd_custody_sessions(id)
  on delete restrict;

alter table public.device_assignments
  add constraint device_assignments_shift_code_check
  check (shift_code is null or shift_code in ('A','B','C'));

alter table public.device_assignments
  add constraint device_assignments_assignment_source_check
  check (assignment_source in ('allocation','shift_custody'));

create unique index if not exists hhd_custody_one_session_per_user_shift
  on public.hhd_custody_sessions(site_code,work_date,shift_code,auth_user_id);

create index if not exists hhd_custody_sessions_site_date_idx
  on public.hhd_custody_sessions(site_code,work_date,shift_code);

create index if not exists device_assignments_custody_session_idx
  on public.device_assignments(custody_session_id)
  where custody_session_id is not null;
create unique index if not exists device_assignments_one_active_per_device
  on public.device_assignments(device_serial) where status='active';

create table if not exists public.hhd_custody_events (
  id bigint generated always as identity primary key,
  device_serial text not null references public.devices("Serial") on update cascade on delete restrict,
  site_code text not null references public.sites("Site") on update cascade on delete restrict,
  session_id uuid references public.hhd_custody_sessions(id) on delete restrict,
  assignment_id uuid references public.device_assignments(id) on delete restrict,
  event_type text not null check (event_type in ('custodian_collected','handover_to_gc','asset_manager_takeover')),
  actor_user_id uuid references auth.users(id) on delete set null,
  from_employee_id text,
  to_employee_id text,
  reference_type text,
  reference_id text,
  physical_condition text,
  functional_condition text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists hhd_custody_events_device_time_idx
  on public.hhd_custody_events(device_serial,created_at desc);
create index if not exists hhd_custody_events_session_idx
  on public.hhd_custody_events(session_id,created_at desc);

alter table public.hhd_custody_sessions enable row level security;
alter table public.hhd_custody_events enable row level security;
revoke all on public.hhd_custody_sessions from anon, authenticated;
revoke all on public.hhd_custody_events from anon, authenticated;

-- Shift session lifecycle.
create or replace function public.hhd_custody_open_session(
  p_site_code text,p_shift_code text,p_work_date date default current_date
) returns jsonb
language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_employee_id text;
  v_session public.hhd_custody_sessions%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_shift_code not in ('A','B','C') then raise exception 'Shift must be A, B or C'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code) then
    raise exception 'Forbidden: Custodian collection is not permitted for this site';
  end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=v_actor and account_status='active';
  if v_employee_id is null then raise exception 'Active application account must be linked to an employee ID'; end if;
  if not exists(
    select 1 from public.onroll_employee_master e
     where upper(e.employee_id)=upper(v_employee_id)
       and e.site_code=p_site_code and e.employment_status='active'
  ) then raise exception 'Custodian is not an active on-roll employee at this site'; end if;

  perform pg_advisory_xact_lock(hashtextextended(
    concat_ws('|',p_site_code,p_work_date::text,p_shift_code,v_actor::text),71031));
  select * into v_session from public.hhd_custody_sessions
   where site_code=p_site_code and work_date=p_work_date and shift_code=p_shift_code
     and auth_user_id=v_actor
   order by opened_at desc limit 1 for update;
  if found and v_session.status<>'open' then
    raise exception 'This Custodian shift session is already closed or cancelled for the selected work date';
  end if;
  if not found then
    insert into public.hhd_custody_sessions(site_code,work_date,shift_code,auth_user_id,employee_id)
    values(p_site_code,p_work_date,p_shift_code,v_actor,v_employee_id)
    returning * into v_session;
  end if;
  return jsonb_build_object(
    'id',v_session.id,'site_code',v_session.site_code,'work_date',v_session.work_date,
    'shift_code',v_session.shift_code,'employee_id',v_session.employee_id,
    'status',v_session.status,'opened_at',v_session.opened_at
  );
end;
$function$;

-- Collect an individual device against the Custodian's selected shift.
create or replace function public.hhd_custodian_collect_device(
  p_site_code text,p_session_id uuid,p_scan_value text
) returns jsonb
language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_employee_id text;
  v_session public.hhd_custody_sessions%rowtype;
  v_serial text;
  v_imei text;
  v_matches integer;
  v_pos public.device_stock_positions%rowtype;
  v_assignment_id uuid;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code) then
    raise exception 'Forbidden: Custodian collection is not permitted for this site';
  end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=v_actor and account_status='active';
  if v_employee_id is null then raise exception 'Active application account must be linked to an employee ID'; end if;
  select * into v_session from public.hhd_custody_sessions
   where id=p_session_id and site_code=p_site_code and auth_user_id=v_actor and status='open'
   for update;
  if not found then raise exception 'Open shift-custody session not found. Start or resume the selected shift'; end if;
  if upper(v_session.employee_id)<>upper(v_employee_id) then
    raise exception 'The custody session is not linked to your employee ID';
  end if;
  if nullif(trim(p_scan_value),'') is null then raise exception 'Scan an HHD Serial or IMEI'; end if;

  perform pg_advisory_xact_lock(hashtextextended(lower(trim(p_site_code))||'|'||lower(trim(p_scan_value)),71032));
  select d."Serial",d.imei_number into v_serial,v_imei
    from public.devices d where upper(d."Serial")=upper(trim(p_scan_value)) limit 1;
  if v_serial is null then
    select count(*) into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches=0 then raise exception 'HHD Serial / IMEI not found'; end if;
    if v_matches>1 then raise exception 'IMEI matches multiple devices. Scan the unique asset Serial'; end if;
    select d."Serial",d.imei_number into v_serial,v_imei
      from public.devices d where upper(d.imei_number)=upper(trim(p_scan_value)) limit 1;
  end if;

  select * into v_pos from public.device_stock_positions
   where device_serial=v_serial for update;
  if not found then raise exception 'No reconciled stock position exists for this HHD'; end if;
  if v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
     or v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working'
     or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
    raise exception 'HHD is not eligible. It must be unheld, Good + Working and Available in Operations inventory';
  end if;
  if exists(select 1 from public.device_assignments da where da.device_serial=v_serial and da.status='active') then
    raise exception 'HHD already has an active custody or assignment record';
  end if;
  if exists(
    select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
     where sl.device_serial=v_serial and sl.status<>'received'
       and sh.status in ('pending_approval','approved','dispatched','partially_received')
  ) then raise exception 'HHD is part of an open Stock Transfer Order'; end if;

  if v_pos.last_reference_type='sto' then
    if not exists(
      select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
       where sl.device_serial=v_serial and sl.status='received'
         and sl.received_department='operations' and sh.to_site_code=p_site_code
    ) then raise exception 'This HHD has not been received through an STO into Operations at this site'; end if;
  elsif v_pos.last_reference_type='hoto_takeover' then
    if not exists(
      select 1 from public.hoto_transactions ht
       where ht.id::text=v_pos.last_reference_id and ht.device_serial=v_serial
         and ht.site_code=p_site_code and ht.transaction_type='takeover'
         and ht.to_holder_type='operations'
    ) then raise exception 'Asset Manager takeover receipt could not be verified'; end if;
  else
    raise exception 'HHD is not eligible: it must be received through STO or returned by Asset Manager from the previous shift';
  end if;

  insert into public.device_assignments(
    allocation_id,device_serial,employee_id,site_code,status,assigned_by,
    custody_session_id,work_date,shift_code,assignment_source
  ) values(
    null,v_serial,v_employee_id,p_site_code,'active',v_actor,
    v_session.id,v_session.work_date,v_session.shift_code,'shift_custody'
  ) returning id into v_assignment_id;

  update public.device_stock_positions
     set stock_state='assigned',current_holder_employee_id=v_employee_id,current_holder_type='onroll',
         updated_by=v_actor,updated_at=now(),last_reference_type='custodian_collection',
         last_reference_id=v_assignment_id::text
   where device_serial=v_serial;

  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,
    physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,v_session.id,v_assignment_id,'custodian_collected',v_actor,
    null,v_employee_id,v_pos.last_reference_type,v_pos.last_reference_id,
    v_pos.physical_condition,v_pos.functional_condition,
    jsonb_build_object('shift_code',v_session.shift_code,'work_date',v_session.work_date,'imei',v_imei)
  );

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_collected','operations','operations',
    'operations',p_site_code,'onroll',v_employee_id,p_site_code,
    'device_assignment',v_assignment_id::text,v_pos.physical_condition,v_pos.functional_condition,
    'HHD collected into shift custody',v_actor,
    jsonb_build_object('custody_session_id',v_session.id,'shift_code',v_session.shift_code,'work_date',v_session.work_date)
  );
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'custody.collect','device_assignment',v_assignment_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_imei,'employee_id',v_employee_id,
      'session_id',v_session.id,'shift_code',v_session.shift_code,'work_date',v_session.work_date),
    'HHD collected into shift custody'
  );

  return jsonb_build_object('assignment_id',v_assignment_id,'serial',v_serial,'imei',v_imei,
    'employee_id',v_employee_id,'session_id',v_session.id,'shift_code',v_session.shift_code,
    'work_date',v_session.work_date,'status','custody_pending');
end;
$function$;

-- Close shift custody only after all HHDs have completed Asset Manager takeover.
create or replace function public.hhd_custody_close_session(p_session_id uuid)
returns jsonb language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare v_actor uuid:=auth.uid(); v_session public.hhd_custody_sessions%rowtype; v_outstanding integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.hhd_custody_sessions where id=p_session_id and auth_user_id=v_actor for update;
  if not found then raise exception 'Custody session not found or not owned by this user'; end if;
  if v_session.status<>'open' then raise exception 'Custody session is already closed'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',v_session.site_code) then raise exception 'Forbidden: Custodian session closure is not permitted'; end if;
  select count(*) into v_outstanding from public.device_assignments where custody_session_id=p_session_id and status='active';
  if v_outstanding>0 then raise exception 'Cannot close this shift yet. % HHD(s) still have active custody assignments; Asset Manager takeover must be completed first',v_outstanding; end if;
  update public.hhd_custody_sessions set status='closed',closed_at=now() where id=p_session_id returning * into v_session;
  return jsonb_build_object('id',v_session.id,'status',v_session.status,'closed_at',v_session.closed_at);
end;
$function$;

-- List the IMEIs scanned in a selected Custodian shift session.
create or replace function public.hhd_custody_list_session_devices(p_session_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_session public.hhd_custody_sessions%rowtype;
  v_rows jsonb;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.hhd_custody_sessions where id=p_session_id;
  if not found then raise exception 'Custody session not found'; end if;
  if v_session.auth_user_id<>v_actor
     and not (public.hhd_has_permission('inventory','view',v_session.site_code)
              or public.hhd_has_permission('hoto','acknowledge',v_session.site_code)) then
    raise exception 'Forbidden: this custody session is outside your scope';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'assignment_id',da.id,'serial',d."Serial",'imei',d.imei_number,
      'make',d."Make",'model',d."Model",'assignment_status',da.status,
      'assigned_at',da.assigned_at,'stock_state',p.stock_state,
      'current_holder_type',p.current_holder_type,
      'current_holder_employee_id',p.current_holder_employee_id,
      'physical_condition',p.physical_condition,'functional_condition',p.functional_condition
    ) order by da.assigned_at desc),'[]'::jsonb)
    into v_rows
    from public.device_assignments da
    join public.devices d on d."Serial"=da.device_serial
    left join public.device_stock_positions p on p.device_serial=da.device_serial
   where da.custody_session_id=p_session_id;
  return v_rows;
end;
$function$;

-- Mutually-exclusive inventory buckets for the custody dashboard.
create or replace function public.hhd_custody_inventory_summary(p_site_code text)
returns jsonb language plpgsql stable security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare v_with_gc integer; v_with_ops integer; v_custody_pending integer; v_ready integer; v_sto_ready integer; v_by_shift jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if not (public.hhd_has_permission('employee_collection','view',p_site_code)
    or public.hhd_has_permission('inventory','view',p_site_code)
    or public.hhd_has_permission('hoto','acknowledge',p_site_code)) then
    raise exception 'Forbidden: custody inventory is not permitted for this site';
  end if;

  with positions as (
    select p.*,ad.id as active_assignment_id,ad.shift_code as active_shift_code,latest.shift_code as latest_shift_code
    from public.device_stock_positions p
    left join public.device_assignments ad on ad.device_serial=p.device_serial and ad.status='active'
    left join lateral (select da.shift_code from public.device_assignments da where da.device_serial=p.device_serial order by da.assigned_at desc limit 1) latest on true
    where p.site_code=p_site_code and p.owner_department='operations'
  )
  select count(*) filter(where stock_state='assigned' and current_holder_type='offroll' and active_assignment_id is not null),
    count(*) filter(where not (
      (stock_state='assigned' and current_holder_type='offroll' and active_assignment_id is not null)
      or (stock_state='assigned' and current_holder_type='onroll' and active_assignment_id is not null)
      or (stock_state='available' and physical_condition='good' and functional_condition='working' and last_reference_type in ('sto','hoto_takeover') and active_assignment_id is null))),
    count(*) filter(where stock_state='assigned' and current_holder_type='onroll' and active_assignment_id is not null),
    count(*) filter(where stock_state='available' and physical_condition='good' and functional_condition='working' and last_reference_type in ('sto','hoto_takeover') and active_assignment_id is null),
    count(*) filter(where stock_state='available' and physical_condition='good' and functional_condition='working' and last_reference_type='sto' and active_assignment_id is null)
  into v_with_gc,v_with_ops,v_custody_pending,v_ready,v_sto_ready from positions;

  with shifts(shift_code) as (values ('A'),('B'),('C')),
  positions as (
    select p.*,ad.id as active_assignment_id,ad.shift_code as active_shift_code,latest.shift_code as latest_shift_code
    from public.device_stock_positions p
    left join public.device_assignments ad on ad.device_serial=p.device_serial and ad.status='active'
    left join lateral (select da.shift_code from public.device_assignments da where da.device_serial=p.device_serial order by da.assigned_at desc limit 1) latest on true
    where p.site_code=p_site_code and p.owner_department='operations'
  )
  select coalesce(jsonb_object_agg(sh.shift_code,jsonb_build_object(
    'with_gc',(select count(*) from positions p where p.stock_state='assigned' and p.current_holder_type='offroll' and p.active_assignment_id is not null and p.active_shift_code=sh.shift_code),
    'with_ops',(select count(*) from positions p where p.latest_shift_code=sh.shift_code
      and not ((p.stock_state='assigned' and p.current_holder_type in ('offroll','onroll') and p.active_assignment_id is not null)
        or (p.stock_state='available' and p.physical_condition='good' and p.functional_condition='working'
          and p.last_reference_type in ('sto','hoto_takeover') and p.active_assignment_id is null))),
    'custody_pending',(select count(*) from positions p where p.stock_state='assigned' and p.current_holder_type='onroll' and p.active_assignment_id is not null and p.active_shift_code=sh.shift_code),
    'ready_to_deploy',(select count(*) from positions p where p.stock_state='available' and p.physical_condition='good' and p.functional_condition='working'
      and p.last_reference_type='hoto_takeover' and p.active_assignment_id is null and p.latest_shift_code=sh.shift_code)
  )), '{}'::jsonb) into v_by_shift from shifts sh;

  return jsonb_build_object('with_gc',coalesce(v_with_gc,0),'with_ops',coalesce(v_with_ops,0),
    'custody_pending',coalesce(v_custody_pending,0),'ready_to_deploy',coalesce(v_ready,0),
    'sto_ready_pool',coalesce(v_sto_ready,0),'by_shift',coalesce(v_by_shift,'{}'::jsonb));
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_hoto_resolve_device(p_scan_value text, p_site_code text, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_serial text;
  v_actor_employee_id text;
  v_matches integer;
  v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_assignment public.device_assignments%rowtype;
  v_holder_name text;
  v_holder_type text;
  v_worker_type text;
  v_permission text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select employee_id into v_actor_employee_id from public.app_users where user_id=auth.uid() and account_status='active';
  if p_action not in ('handover','takeover','mid_shift_swap') then raise exception 'Unsupported HOTO action'; end if;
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
    select count(*) into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then
      return jsonb_build_object('valid',false,'reason',
        case when v_matches=0 then 'HHD barcode was not found in the device master.'
             else 'This IMEI matches more than one device. Use the unique HHD Serial.' end);
    end if;
    select d."Serial" into v_serial from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value)) limit 1;
  end if;
  select * into v_device from public.devices d where d."Serial"=v_serial;
  select * into v_pos from public.device_stock_positions p where p.device_serial=v_serial;
  if not found then return jsonb_build_object('valid',false,'reason','No stock position exists for this HHD.'); end if;
  if v_pos.site_code<>p_site_code then return jsonb_build_object('valid',false,'reason','This HHD is not registered at the selected site.'); end if;
  select * into v_assignment from public.device_assignments da
   where da.device_serial=v_serial and da.site_code=p_site_code and da.status='active'
   order by da.assigned_at desc limit 1;
  if not found then return jsonb_build_object('valid',false,'reason','This HHD has no active virtual custodian assignment.'); end if;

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
           and ht.to_holder_type='offroll'
           and upper(ht.to_holder_employee_id)=upper(v_pos.current_holder_employee_id)
         order by ht.performed_at desc limit 1
      ) h on true;
    v_holder_type:='offroll';
  elsif v_pos.current_holder_type='onroll' then
    select e.employee_name into v_holder_name from public.onroll_employee_master e
     where upper(e.employee_id)=upper(v_pos.current_holder_employee_id) limit 1;
    v_holder_type:='onroll';
  elsif v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_employee_id is null and v_pos.current_holder_type is null then
    v_holder_name:='Operations Inventory'; v_holder_type:='operations';
  elsif v_pos.owner_department='it' and v_pos.stock_state='available' then
    v_holder_name:='Site IT'; v_holder_type:='it';
  else
    v_holder_type:=coalesce(v_pos.current_holder_type,'unknown');
    v_holder_name:=v_pos.current_holder_employee_id;
  end if;

  if p_action='handover' then
    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be handed to a GC / TL.');
    end if;
    if v_pos.current_holder_type='offroll' then
      return jsonb_build_object(
        'valid',true,'requires_swap',true,
        'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
          'make',v_device."Make",'model',v_device."Model",
          'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
          'primary_employee_id',v_assignment.employee_id),
        'current_holder',jsonb_build_object('employee_id',v_pos.current_holder_employee_id,
          'employee_name',v_holder_name,'worker_type',v_worker_type)
      );
    end if;
    if not (
       (v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_type is null and v_pos.current_holder_employee_id is null)
       or
       (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
        and v_pos.current_holder_type='onroll'
        and upper(v_pos.current_holder_employee_id)=upper(v_assignment.employee_id)
        and v_assignment.custody_session_id is not null
        and upper(coalesce(v_actor_employee_id,''))=upper(v_assignment.employee_id))
    ) then
      return jsonb_build_object('valid',false,'reason','HHD must be available in Operations inventory or held by your active Custodian shift session.');
    end if;
  elsif p_action='takeover' then
    if v_pos.current_holder_type is distinct from 'offroll'
       or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
      return jsonb_build_object('valid',false,'reason','This HHD is not currently held by a GC / TL. A takeover may already be completed.');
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
  return jsonb_build_object(
    'valid',true,'requires_swap',false,
    'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
      'make',v_device."Make",'model',v_device."Model",
      'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
      'primary_employee_id',v_assignment.employee_id),
    'current_holder',case when v_holder_type is null then null else
      jsonb_build_object('holder_type',v_holder_type,'employee_id',v_pos.current_holder_employee_id,
        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),'worker_type',v_worker_type) end
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.hhd_hoto_record_transfer(p_device_serial text, p_offroll_employee_id text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_transaction_type text DEFAULT 'handover'::text, p_notes text DEFAULT NULL::text, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_manual_override boolean DEFAULT false, p_manual_worker_name text DEFAULT NULL::text, p_manual_worker_type text DEFAULT NULL::text, p_override_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_actor_employee_id text;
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
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select employee_id into v_actor_employee_id from public.app_users where user_id=v_actor and account_status='active';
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
  if not found then raise exception 'Device has no active virtual custodian assignment at this site'; end if;
  if v_assignment.custody_session_id is not null
     and (v_assignment.shift_code<>p_shift_code
       or v_assignment.work_date<>coalesce(p_shift_date,current_date)) then
    raise exception 'Selected HOTO shift/date does not match the Custodian collection session';
  end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'Device is not registered at the selected site'; end if;
  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Device is recorded as damaged or non-working. It cannot be issued to a GC / TL';
  end if;

  if p_transaction_type='handover' then
    if v_pos.current_holder_type='offroll' then raise exception 'Device is currently held by another GC / TL. Use Mid-shift Swap'; end if;
    if not (
       (v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_type is null and v_pos.current_holder_employee_id is null)
       or
       (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
        and v_pos.current_holder_type='onroll'
        and upper(v_pos.current_holder_employee_id)=upper(v_assignment.employee_id)
        and v_assignment.custody_session_id is not null
        and upper(coalesce(v_actor_employee_id,''))=upper(v_assignment.employee_id))
    ) then
      raise exception 'Handover requires available Operations stock or the logged-in Custodian''s active shift-custody assignment';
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

  if exists(
    select 1 from public.device_stock_positions p
     where p.site_code=p_site_code and p.stock_state='assigned'
       and p.current_holder_type='offroll'
       and upper(p.current_holder_employee_id)=v_worker_id and p.device_serial<>v_serial
  ) then raise exception 'This GC / TL is already holding another HHD. Complete takeover first'; end if;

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
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,offroll_worker_type,
    physical_condition,functional_condition,notes,performed_by,from_holder_name,to_holder_name,
    worker_validation_source,manual_override_reason,manual_override_by,manual_override_at
  ) values(
    p_site_code,v_serial,v_assignment.id,coalesce(p_shift_date,current_date),p_shift_code,p_transaction_type,
    v_from_type,v_from_id,'offroll',v_worker_id,v_worker_type,
    p_physical_condition,p_functional_condition,nullif(trim(p_notes),''),v_actor,v_from_name,v_worker_name,
    v_validation_source,case when p_manual_override then trim(p_override_reason) end,
    case when p_manual_override then v_actor end,case when p_manual_override then now() end
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  if v_assignment.custody_session_id is not null then
    insert into public.hhd_custody_events(
      device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
      from_employee_id,to_employee_id,reference_type,reference_id,
      physical_condition,functional_condition,metadata
    ) values(
      v_serial,p_site_code,v_assignment.custody_session_id,v_assignment.id,'handover_to_gc',v_actor,
      v_assignment.employee_id,v_worker_id,'hoto',v_hoto_id::text,
      p_physical_condition,p_functional_condition,
      jsonb_build_object('worker_type',v_worker_type,'shift_code',p_shift_code)
    );
  end if;

  insert into public.device_movement_ledger(
    device_serial,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,
    physical_condition,functional_condition,notes,performed_by
  ) values(
    v_serial,'hoto_'||p_transaction_type,'operations','operations',
    v_from_type,v_from_id,'offroll',v_worker_id,p_site_code,'hoto',v_hoto_id::text,
    p_physical_condition,p_functional_condition,p_notes,v_actor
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
$function$;

CREATE OR REPLACE FUNCTION public.hhd_hoto_takeover_to_operations(p_device_serial text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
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
  if v_assignment.custody_session_id is not null
     and (v_assignment.shift_code<>p_shift_code
       or v_assignment.work_date<>coalesce(p_shift_date,current_date)) then
    raise exception 'Selected Asset Manager takeover shift/date does not match the original Custodian session';
  end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.current_holder_type is distinct from 'offroll'
     or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
    raise exception 'This HHD is not currently held by a GC / TL. Takeover may already be completed';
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
    coalesce(p_notes,'HHD returned from GC/TL through HOTO takeover to Operations inventory'),true);
  update public.device_stock_positions
     set owner_department='operations',stock_state=v_stock_state,
         current_holder_employee_id=null,current_holder_type=null,
         physical_condition=p_physical_condition,functional_condition=p_functional_condition,
         updated_by=v_actor,updated_at=now(),last_reference_type='hoto_takeover',last_reference_id=null
   where device_serial=v_serial;
  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,
    offroll_worker_type,physical_condition,functional_condition,notes,performed_by,
    from_holder_name,to_holder_name,worker_validation_source
  ) values(
    p_site_code,v_serial,v_assignment.id,coalesce(p_shift_date,current_date),p_shift_code,'takeover',
    'offroll',v_from_id,'operations',null,v_worker_type,p_physical_condition,p_functional_condition,
    nullif(trim(p_notes),''),v_actor,v_from_name,'Operations Inventory','system'
  ) returning id into v_hoto_id;
  update public.device_stock_positions
     set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by
  ) values(
    v_serial,v_device.imei_number,'hoto_takeover','operations','operations',
    'offroll',v_from_id,'operations_inventory',null,p_site_code,
    'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,p_notes,v_actor
  );
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'hoto.takeover','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,'from_holder_id',v_from_id,
      'from_holder_name',v_from_name,'to_department','operations','to_holder_name','Operations Inventory',
      'stock_state',v_stock_state,'physical_condition',p_physical_condition,
      'functional_condition',p_functional_condition,'shift_code',p_shift_code),
    coalesce(nullif(trim(p_notes),''),'HHD received into Operations inventory after GC/TL shift end')
  );
  return jsonb_build_object('hoto_id',v_hoto_id,'serial',v_serial,'imei',v_device.imei_number,
    'site_code',p_site_code,'from_holder_id',v_from_id,'from_holder_name',v_from_name,
    'to_department','operations','to_holder_name','Operations Inventory',
    'stock_state',v_stock_state,'transaction_type','takeover','shift_code',p_shift_code);
end;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_hoto_resolve_device(p_scan_value text, p_site_code text, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_serial text;
  v_actor_employee_id text;
  v_matches integer;
  v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_assignment public.device_assignments%rowtype;
  v_holder_name text;
  v_holder_type text;
  v_worker_type text;
  v_permission text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select employee_id into v_actor_employee_id from public.app_users where user_id=auth.uid() and account_status='active';
  if p_action not in ('handover','takeover','mid_shift_swap') then raise exception 'Unsupported HOTO action'; end if;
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
    select count(*) into v_matches from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value));
    if v_matches<>1 then
      return jsonb_build_object('valid',false,'reason',
        case when v_matches=0 then 'HHD barcode was not found in the device master.'
             else 'This IMEI matches more than one device. Use the unique HHD Serial.' end);
    end if;
    select d."Serial" into v_serial from public.devices d
     where upper(coalesce(d.imei_number,''))=upper(trim(p_scan_value)) limit 1;
  end if;
  select * into v_device from public.devices d where d."Serial"=v_serial;
  select * into v_pos from public.device_stock_positions p where p.device_serial=v_serial;
  if not found then return jsonb_build_object('valid',false,'reason','No stock position exists for this HHD.'); end if;
  if v_pos.site_code<>p_site_code then return jsonb_build_object('valid',false,'reason','This HHD is not registered at the selected site.'); end if;
  select * into v_assignment from public.device_assignments da
   where da.device_serial=v_serial and da.site_code=p_site_code and da.status='active'
   order by da.assigned_at desc limit 1;
  if not found then return jsonb_build_object('valid',false,'reason','This HHD has no active virtual custodian assignment.'); end if;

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
           and ht.to_holder_type='offroll'
           and upper(ht.to_holder_employee_id)=upper(v_pos.current_holder_employee_id)
         order by ht.performed_at desc limit 1
      ) h on true;
    v_holder_type:='offroll';
  elsif v_pos.current_holder_type='onroll' then
    select e.employee_name into v_holder_name from public.onroll_employee_master e
     where upper(e.employee_id)=upper(v_pos.current_holder_employee_id) limit 1;
    v_holder_type:='onroll';
  elsif v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_employee_id is null and v_pos.current_holder_type is null then
    v_holder_name:='Operations Inventory'; v_holder_type:='operations';
  elsif v_pos.owner_department='it' and v_pos.stock_state='available' then
    v_holder_name:='Site IT'; v_holder_type:='it';
  else
    v_holder_type:=coalesce(v_pos.current_holder_type,'unknown');
    v_holder_name:=v_pos.current_holder_employee_id;
  end if;

  if p_action='handover' then
    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be handed to a GC / TL.');
    end if;
    if v_pos.current_holder_type='offroll' then
      return jsonb_build_object(
        'valid',true,'requires_swap',true,
        'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
          'make',v_device."Make",'model',v_device."Model",
          'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
          'primary_employee_id',v_assignment.employee_id),
        'current_holder',jsonb_build_object('employee_id',v_pos.current_holder_employee_id,
          'employee_name',v_holder_name,'worker_type',v_worker_type)
      );
    end if;
    if not (
       (v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_type is null and v_pos.current_holder_employee_id is null)
       or
       (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
        and v_pos.current_holder_type='onroll'
        and upper(v_pos.current_holder_employee_id)=upper(v_assignment.employee_id)
        and v_assignment.custody_session_id is not null
        and upper(coalesce(v_actor_employee_id,''))=upper(v_assignment.employee_id))
    ) then
      return jsonb_build_object('valid',false,'reason','HHD must be available in Operations inventory or held by your active Custodian shift session.');
    end if;
  elsif p_action='takeover' then
    if v_pos.current_holder_type is distinct from 'offroll'
       or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
      return jsonb_build_object('valid',false,'reason','This HHD is not currently held by a GC / TL. A takeover may already be completed.');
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
  return jsonb_build_object(
    'valid',true,'requires_swap',false,
    'device',jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,
      'make',v_device."Make",'model',v_device."Model",
      'physical_condition',v_pos.physical_condition,'functional_condition',v_pos.functional_condition,
      'primary_employee_id',v_assignment.employee_id),
    'current_holder',case when v_holder_type is null then null else
      jsonb_build_object('holder_type',v_holder_type,'employee_id',v_pos.current_holder_employee_id,
        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),'worker_type',v_worker_type) end
  );
end;
$function$


CREATE OR REPLACE FUNCTION public.hhd_hoto_record_transfer(p_device_serial text, p_offroll_employee_id text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_transaction_type text DEFAULT 'handover'::text, p_notes text DEFAULT NULL::text, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_manual_override boolean DEFAULT false, p_manual_worker_name text DEFAULT NULL::text, p_manual_worker_type text DEFAULT NULL::text, p_override_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_actor_employee_id text;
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
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select employee_id into v_actor_employee_id from public.app_users where user_id=v_actor and account_status='active';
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
  if not found then raise exception 'Device has no active virtual custodian assignment at this site'; end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'Device is not registered at the selected site'; end if;
  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Device is recorded as damaged or non-working. It cannot be issued to a GC / TL';
  end if;

  if p_transaction_type='handover' then
    if v_pos.current_holder_type='offroll' then raise exception 'Device is currently held by another GC / TL. Use Mid-shift Swap'; end if;
    if not (
       (v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_type is null and v_pos.current_holder_employee_id is null)
       or
       (v_pos.owner_department='operations' and v_pos.stock_state='assigned'
        and v_pos.current_holder_type='onroll'
        and upper(v_pos.current_holder_employee_id)=upper(v_assignment.employee_id)
        and v_assignment.custody_session_id is not null
        and upper(coalesce(v_actor_employee_id,''))=upper(v_assignment.employee_id))
    ) then
      raise exception 'Handover requires Operations stock or the logged-in Custodian''s active shift-custody assignment';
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

  if exists(
    select 1 from public.device_stock_positions p
     where p.site_code=p_site_code and p.stock_state='assigned'
       and p.current_holder_type='offroll'
       and upper(p.current_holder_employee_id)=v_worker_id and p.device_serial<>v_serial
  ) then raise exception 'This GC / TL is already holding another HHD. Complete takeover first'; end if;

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
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,offroll_worker_type,
    physical_condition,functional_condition,notes,performed_by,from_holder_name,to_holder_name,
    worker_validation_source,manual_override_reason,manual_override_by,manual_override_at
  ) values(
    p_site_code,v_serial,v_assignment.id,coalesce(p_shift_date,current_date),p_shift_code,p_transaction_type,
    v_from_type,v_from_id,'offroll',v_worker_id,v_worker_type,
    p_physical_condition,p_functional_condition,nullif(trim(p_notes),''),v_actor,v_from_name,v_worker_name,
    v_validation_source,case when p_manual_override then trim(p_override_reason) end,
    case when p_manual_override then v_actor end,case when p_manual_override then now() end
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  if v_assignment.custody_session_id is not null then
    insert into public.hhd_custody_events(
      device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
      from_employee_id,to_employee_id,reference_type,reference_id,
      physical_condition,functional_condition,metadata
    ) values(
      v_serial,p_site_code,v_assignment.custody_session_id,v_assignment.id,'handover_to_gc',v_actor,
      v_assignment.employee_id,v_worker_id,'hoto',v_hoto_id::text,
      p_physical_condition,p_functional_condition,
      jsonb_build_object('worker_type',v_worker_type,'shift_code',p_shift_code)
    );
  end if;

  insert into public.device_movement_ledger(
    device_serial,event_type,from_department,to_department,from_holder_type,from_holder_id,
    to_holder_type,to_holder_id,site_code,reference_type,reference_id,
    physical_condition,functional_condition,notes,performed_by
  ) values(
    v_serial,'hoto_'||p_transaction_type,'operations','operations',
    v_from_type,v_from_id,'offroll',v_worker_id,p_site_code,'hoto',v_hoto_id::text,
    p_physical_condition,p_functional_condition,p_notes,v_actor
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
$function$


CREATE OR REPLACE FUNCTION public.hhd_hoto_takeover_to_operations(p_device_serial text, p_site_code text, p_shift_code text, p_shift_date date DEFAULT CURRENT_DATE, p_physical_condition text DEFAULT 'good'::text, p_functional_condition text DEFAULT 'working'::text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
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
  if v_assignment.custody_session_id is not null
     and (v_assignment.shift_code<>p_shift_code
       or v_assignment.work_date<>coalesce(p_shift_date,current_date)) then
    raise exception 'Selected Asset Manager takeover shift/date does not match the original Custodian session';
  end if;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.current_holder_type is distinct from 'offroll'
     or v_pos.stock_state<>'assigned' or v_pos.owner_department<>'operations' then
    raise exception 'This HHD is not currently held by a GC / TL. Takeover may already be completed';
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
    coalesce(p_notes,'HHD returned from GC/TL through HOTO takeover to Operations inventory'),true);
  update public.device_stock_positions
     set owner_department='operations',stock_state=v_stock_state,
         current_holder_employee_id=null,current_holder_type=null,
         physical_condition=p_physical_condition,functional_condition=p_functional_condition,
         updated_by=v_actor,updated_at=now(),last_reference_type='hoto_takeover',last_reference_id=null
   where device_serial=v_serial;
  insert into public.hoto_transactions(
    site_code,device_serial,primary_assignment_id,shift_date,shift_code,transaction_type,
    from_holder_type,from_holder_employee_id,to_holder_type,to_holder_employee_id,
    offroll_worker_type,physical_condition,functional_condition,notes,performed_by,
    from_holder_name,to_holder_name,worker_validation_source
  ) values(
    p_site_code,v_serial,v_assignment.id,coalesce(p_shift_date,current_date),p_shift_code,'takeover',
    'offroll',v_from_id,'operations',null,v_worker_type,p_physical_condition,p_functional_condition,
    nullif(trim(p_notes),''),v_actor,v_from_name,'Operations Inventory','system'
  ) returning id into v_hoto_id;
  update public.device_assignments
     set status='returned',returned_by=v_actor,returned_at=now(),
         return_physical_condition=p_physical_condition,
         return_functional_condition=p_functional_condition,
         return_notes=nullif(trim(p_notes),'')
   where id=v_assignment.id and status='active';
  if not found then raise exception 'The active device assignment could not be closed; takeover was cancelled'; end if;
  update public.device_stock_positions
     set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  if v_assignment.custody_session_id is not null then
    insert into public.hhd_custody_events(
      device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
      from_employee_id,to_employee_id,reference_type,reference_id,
      physical_condition,functional_condition,metadata
    ) values(
      v_serial,p_site_code,v_assignment.custody_session_id,v_assignment.id,'asset_manager_takeover',v_actor,
      v_from_id,null,'hoto',v_hoto_id::text,
      p_physical_condition,p_functional_condition,
      jsonb_build_object('destination_department','operations','stock_state',v_stock_state,'shift_code',p_shift_code)
    );
  end if;
  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,notes,performed_by
  ) values(
    v_serial,v_device.imei_number,'hoto_takeover','operations','operations',
    'offroll',v_from_id,'operations_inventory',null,p_site_code,
    'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,p_notes,v_actor
  );
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'hoto.takeover','hoto_transaction',v_hoto_id::text,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_device.imei_number,'from_holder_id',v_from_id,
      'from_holder_name',v_from_name,'to_department','operations','to_holder_name','Operations Inventory',
      'stock_state',v_stock_state,'physical_condition',p_physical_condition,
      'functional_condition',p_functional_condition,'shift_code',p_shift_code),
    coalesce(nullif(trim(p_notes),''),'HHD received into Operations inventory after GC/TL shift end')
  );
  return jsonb_build_object('hoto_id',v_hoto_id,'serial',v_serial,'imei',v_device.imei_number,
    'site_code',p_site_code,'from_holder_id',v_from_id,'from_holder_name',v_from_name,
    'to_department','operations','to_holder_name','Operations Inventory',
    'stock_state',v_stock_state,'transaction_type','takeover','shift_code',p_shift_code);
end;
$function$;

-- The assigned_employee role is the Custodian role. Allow barcode collection
-- and Custodian-to-GC/TL handover without a quantity allocation.
insert into public.role_permissions(role_code,permission_code,is_allowed,data_scope)
select 'assigned_employee',ap.permission_code,true,'own'
from public.app_permissions ap
where ap.permission_code in ('employee_collection.scan_assign','hoto.create')
on conflict (role_code,permission_code) do update
set is_allowed=true,data_scope='own',updated_at=now();

-- Retire every Distribution permission. Historical allocations and audit
-- records remain intact, but no role may create or adjust new allocations.
update public.role_permissions rp
   set is_allowed=false,updated_at=now()
  from public.app_permissions ap
 where rp.permission_code=ap.permission_code
   and ap.module_code='distribution';

update public.app_roles
   set role_name='Site Lead'
 where role_code='site_lead' and role_name='Allocator';

revoke all on function public.hhd_custody_open_session(text,text,date) from public,anon;
revoke all on function public.hhd_custodian_collect_device(text,uuid,text) from public,anon;
revoke all on function public.hhd_custody_list_session_devices(uuid) from public,anon;
revoke all on function public.hhd_custody_inventory_summary(text) from public,anon;
revoke all on function public.hhd_custody_close_session(uuid) from public,anon;
grant execute on function public.hhd_custody_open_session(text,text,date) to authenticated;
grant execute on function public.hhd_custodian_collect_device(text,uuid,text) to authenticated;
grant execute on function public.hhd_custody_list_session_devices(uuid) to authenticated;
grant execute on function public.hhd_custody_inventory_summary(text) to authenticated;
grant execute on function public.hhd_custody_close_session(uuid) to authenticated;

commit;
