begin;

-- Custodian verification is an attendance/physical-presence record only.
-- It must not create a device assignment or change the device's stock holder.
alter table public.hoto_transactions
  alter column primary_assignment_id drop not null;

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
  v_existing public.hhd_custody_events%rowtype;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',p_site_code) then
    raise exception 'Forbidden: Custodian verification is not permitted for this site';
  end if;
  select employee_id into v_employee_id from public.app_users
   where user_id=v_actor and account_status='active';
  if v_employee_id is null then raise exception 'Active application account must be linked to an employee ID'; end if;
  select * into v_session from public.hhd_custody_sessions
   where id=p_session_id and site_code=p_site_code and auth_user_id=v_actor and status='open'
   for update;
  if not found then raise exception 'Open shift verification session not found. Start or resume the selected shift'; end if;
  if upper(v_session.employee_id)<>upper(v_employee_id) then
    raise exception 'The verification session is not linked to your employee ID';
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

  select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
  if not found then raise exception 'No reconciled stock position exists for this HHD'; end if;
  if v_pos.site_code<>p_site_code then raise exception 'HHD is not registered at the selected site'; end if;
  if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
     or v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working'
     or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
    raise exception 'HHD is not eligible. It must be unheld, Good + Working and Available in Operations inventory';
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

  select * into v_existing from public.hhd_custody_events
   where session_id=v_session.id and device_serial=v_serial and event_type='custodian_collected'
   order by created_at desc limit 1;
  if found then
    return jsonb_build_object('serial',v_serial,'imei',v_imei,'employee_id',v_employee_id,
      'session_id',v_session.id,'shift_code',v_session.shift_code,'work_date',v_session.work_date,
      'status','already_verified','verification_event_id',v_existing.id);
  end if;

  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,
    physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,v_session.id,null,'custodian_collected',v_actor,
    null,v_employee_id,v_pos.last_reference_type,v_pos.last_reference_id,
    v_pos.physical_condition,v_pos.functional_condition,
    jsonb_build_object('shift_code',v_session.shift_code,'work_date',v_session.work_date,
      'imei',v_imei,'verification_only',true)
  );

  insert into public.device_movement_ledger(
    device_serial,imei_number,event_type,from_department,to_department,
    from_holder_type,from_holder_id,to_holder_type,to_holder_id,site_code,
    reference_type,reference_id,physical_condition,functional_condition,
    notes,performed_by,metadata
  ) values(
    v_serial,v_imei,'custodian_verified','operations','operations',
    'operations',p_site_code,'operations',p_site_code,p_site_code,
    'custody_verification',v_session.id::text,v_pos.physical_condition,v_pos.functional_condition,
    'Custodian verified physical HHD presence; no device assignment created',v_actor,
    jsonb_build_object('custody_session_id',v_session.id,'shift_code',v_session.shift_code,
      'work_date',v_session.work_date,'custodian_employee_id',v_employee_id)
  );
  insert into public.admin_audit_events(
    actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason
  ) values(
    v_actor,'custody.verify','hhd_custody_event',v_serial,p_site_code,
    jsonb_build_object('serial',v_serial,'imei',v_imei,'employee_id',v_employee_id,
      'session_id',v_session.id,'shift_code',v_session.shift_code,'work_date',v_session.work_date,
      'verification_only',true),
    'Custodian verified physical HHD presence'
  );

  return jsonb_build_object('serial',v_serial,'imei',v_imei,'employee_id',v_employee_id,
    'session_id',v_session.id,'shift_code',v_session.shift_code,'work_date',v_session.work_date,
    'status','verified','assignment_id',null);
end;
$function$;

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
  if not found then raise exception 'Verification session not found'; end if;
  if v_session.auth_user_id<>v_actor
     and not (public.hhd_has_permission('inventory','view',v_session.site_code)
              or public.hhd_has_permission('hoto','acknowledge',v_session.site_code)) then
    raise exception 'Forbidden: this verification session is outside your scope';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'assignment_id',null,'serial',d."Serial",'imei',d.imei_number,
      'make',d."Make",'model',d."Model",'assignment_status','verified',
      'assigned_at',first_event.created_at,'stock_state',p.stock_state,
      'current_holder_type',p.current_holder_type,
      'current_holder_employee_id',p.current_holder_employee_id,
      'physical_condition',p.physical_condition,'functional_condition',p.functional_condition,
      'verification_event_id',first_event.id,
      'hoto_status',case when p.current_holder_type='offroll' then 'with_gc_tl'
        when p.last_reference_type='hoto_takeover' then 'returned_to_operations'
        else 'verified_not_handed_over' end
    ) order by first_event.created_at desc),'[]'::jsonb)
    into v_rows
    from (
      select distinct on (device_serial) id,device_serial,created_at
      from public.hhd_custody_events
      where session_id=p_session_id and event_type='custodian_collected'
      order by device_serial,created_at desc
    ) first_event
    join public.devices d on d."Serial"=first_event.device_serial
    left join public.device_stock_positions p on p.device_serial=first_event.device_serial;
  return v_rows;
end;
$function$;

create or replace function public.hhd_custody_close_session(p_session_id uuid)
returns jsonb language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_session public.hhd_custody_sessions%rowtype;
  v_outstanding integer;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.hhd_custody_sessions
   where id=p_session_id and auth_user_id=v_actor for update;
  if not found then raise exception 'Verification session not found or not owned by this user'; end if;
  if v_session.status<>'open' then raise exception 'Verification session is already closed'; end if;
  if not public.hhd_has_permission('employee_collection','scan_assign',v_session.site_code) then
    raise exception 'Forbidden: Custodian session closure is not permitted';
  end if;
  select count(*) into v_outstanding
  from (
    select distinct device_serial
    from public.hhd_custody_events
    where session_id=p_session_id and event_type='custodian_collected'
  ) verified
  join public.device_stock_positions p on p.device_serial=verified.device_serial
  where p.current_holder_type='offroll' and p.stock_state='assigned';
  if v_outstanding>0 then
    raise exception 'Cannot close this shift yet. % HHD(s) are still with GC/TL; Asset Manager takeover into Operations is required',v_outstanding;
  end if;
  update public.hhd_custody_sessions set status='closed',closed_at=now()
   where id=p_session_id returning * into v_session;
  return jsonb_build_object('id',v_session.id,'status',v_session.status,'closed_at',v_session.closed_at);
end;
$function$;

create or replace function public.hhd_hoto_resolve_device(
  p_scan_value text,p_site_code text,p_action text
) returns jsonb
language plpgsql stable security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_serial text;
  v_matches integer;
  v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_holder_name text;
  v_worker_type text;
  v_last_hoto public.hoto_transactions%rowtype;
  v_permission text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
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
  select * into v_device from public.devices where "Serial"=v_serial;
  select * into v_pos from public.device_stock_positions where device_serial=v_serial;
  if not found then return jsonb_build_object('valid',false,'reason','No stock position exists for this HHD.'); end if;
  if v_pos.site_code<>p_site_code then return jsonb_build_object('valid',false,'reason','This HHD is not registered at the selected site.'); end if;
  select * into v_last_hoto from public.hoto_transactions
   where device_serial=v_serial and site_code=p_site_code
   order by performed_at desc limit 1;

  if v_pos.current_holder_type='offroll' then
    select coalesce(w.employee_name,v_last_hoto.to_holder_name,v_pos.current_holder_employee_id),
           coalesce(w.worker_type,v_last_hoto.offroll_worker_type)
      into v_holder_name,v_worker_type
      from (select 1) seed
      left join public.offroll_worker_master w
        on upper(w.employee_id)=upper(v_pos.current_holder_employee_id) and w.site_code=p_site_code;
  elsif v_pos.owner_department='operations' and v_pos.stock_state='available'
        and v_pos.current_holder_employee_id is null and v_pos.current_holder_type is null then
    v_holder_name:='Operations Inventory';
  elsif v_pos.owner_department='it' and v_pos.stock_state='available' then
    v_holder_name:='Site IT';
  else
    v_holder_name:=coalesce(v_pos.current_holder_employee_id,'Unknown');
  end if;

  if p_action='handover' then
    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be handed to a GC / TL.');
    end if;
    if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
       or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
      return jsonb_build_object('valid',false,'reason','HHD must be unheld, Good + Working and Available in Operations inventory.');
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
      'primary_employee_id',null),
    'current_holder',case when v_pos.current_holder_type is null then null else
      jsonb_build_object('holder_type',v_pos.current_holder_type,
        'employee_id',v_pos.current_holder_employee_id,
        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),
        'worker_type',v_worker_type) end
  );
end;
$function$;

create or replace function public.hhd_hoto_record_transfer(
  p_device_serial text,p_offroll_employee_id text,p_site_code text,p_shift_code text,
  p_shift_date date default current_date,p_transaction_type text default 'handover',
  p_notes text default null,p_physical_condition text default 'good',
  p_functional_condition text default 'working',p_manual_override boolean default false,
  p_manual_worker_name text default null,p_manual_worker_type text default null,
  p_override_reason text default null
) returns jsonb
language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_serial text;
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
  v_session_id uuid;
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

  select * into v_pos from public.device_stock_positions
   where device_serial=v_serial for update;
  if not found or v_pos.site_code<>p_site_code then raise exception 'Device is not registered at the selected site'; end if;

  if p_transaction_type='handover' then
    if v_pos.owner_department<>'operations' or v_pos.stock_state<>'available'
       or v_pos.current_holder_type is not null or v_pos.current_holder_employee_id is not null then
      raise exception 'Handover requires unheld Operations inventory';
    end if;
    select s.id into v_session_id
    from public.hhd_custody_events ce
    join public.hhd_custody_sessions s on s.id=ce.session_id
    where ce.device_serial=v_serial and ce.site_code=p_site_code
      and ce.event_type='custodian_collected'
      and s.work_date=coalesce(p_shift_date,current_date) and s.shift_code=p_shift_code
    order by ce.created_at desc limit 1;
    if v_session_id is null then
      raise exception 'Custodian verification is required for this HHD and selected shift before Asset Manager HOTO';
    end if;
  else
    if v_pos.owner_department<>'operations' or v_pos.stock_state<>'assigned'
       or v_pos.current_holder_type<>'offroll' then
      raise exception 'Mid-shift swap requires an HHD currently held by a GC / TL';
    end if;
    select s.id into v_session_id
    from public.hhd_custody_events ce
    join public.hhd_custody_sessions s on s.id=ce.session_id
    where ce.device_serial=v_serial and ce.site_code=p_site_code
      and ce.event_type='custodian_collected'
      and s.work_date=coalesce(p_shift_date,current_date) and s.shift_code=p_shift_code
    order by ce.created_at desc limit 1;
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

  if p_transaction_type='mid_shift_swap' and upper(coalesce(v_pos.current_holder_employee_id,''))=v_worker_id then
    raise exception 'This GC / TL is already the current holder';
  end if;

  v_from_type:=coalesce(v_pos.current_holder_type,'operations');
  v_from_id:=v_pos.current_holder_employee_id;
  if v_from_type='offroll' then
    select coalesce(w.employee_name,h.to_holder_name,v_from_id)
      into v_from_name
    from (select 1) seed
    left join public.offroll_worker_master w
      on upper(w.employee_id)=upper(v_from_id) and w.site_code=p_site_code
    left join lateral (
      select ht.to_holder_name from public.hoto_transactions ht
       where ht.site_code=p_site_code and ht.device_serial=v_serial
         and ht.to_holder_type='offroll' and upper(ht.to_holder_employee_id)=upper(v_from_id)
       order by ht.performed_at desc limit 1
    ) h on true;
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
    p_site_code,v_serial,null,coalesce(p_shift_date,current_date),p_shift_code,p_transaction_type,
    v_from_type,v_from_id,'offroll',v_worker_id,v_worker_type,
    p_physical_condition,p_functional_condition,nullif(trim(p_notes),''),v_actor,v_from_name,v_worker_name,
    v_validation_source,case when p_manual_override then trim(p_override_reason) end,
    case when p_manual_override then v_actor end,case when p_manual_override then now() end
  ) returning id into v_hoto_id;

  update public.device_stock_positions set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,
    physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,v_session_id,null,'handover_to_gc',v_actor,
    v_from_id,v_worker_id,'hoto',v_hoto_id::text,
    p_physical_condition,p_functional_condition,
    jsonb_build_object('worker_type',v_worker_type,'shift_code',p_shift_code,
      'shift_date',coalesce(p_shift_date,current_date),'transaction_type',p_transaction_type)
  );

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
      'validation_source',v_validation_source,'custodian_session_id',v_session_id),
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

create or replace function public.hhd_hoto_takeover_to_operations(
  p_device_serial text,p_site_code text,p_shift_code text,
  p_shift_date date default current_date,p_physical_condition text default 'good',
  p_functional_condition text default 'working',p_notes text default null
) returns jsonb
language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_actor uuid:=auth.uid();
  v_serial text;
  v_matches integer;
  v_device public.devices%rowtype;
  v_pos public.device_stock_positions%rowtype;
  v_from_id text;
  v_from_name text;
  v_worker_type text;
  v_hoto_id uuid;
  v_stock_state text;
  v_session_id uuid;
  v_assignment public.device_assignments%rowtype;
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
  select s.id into v_session_id
  from public.hhd_custody_events ce
  join public.hhd_custody_sessions s on s.id=ce.session_id
  where ce.device_serial=v_serial and ce.site_code=p_site_code
    and ce.event_type='custodian_collected'
    and s.work_date=coalesce(p_shift_date,current_date) and s.shift_code=p_shift_code
  order by ce.created_at desc limit 1;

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
    p_site_code,v_serial,null,coalesce(p_shift_date,current_date),p_shift_code,'takeover',
    'offroll',v_from_id,'operations',null,v_worker_type,p_physical_condition,p_functional_condition,
    nullif(trim(p_notes),''),v_actor,v_from_name,'Operations Inventory','system'
  ) returning id into v_hoto_id;

  -- Close only legacy virtual Custodian assignment rows, if present from the earlier release.
  update public.device_assignments
     set status='returned',returned_by=v_actor,returned_at=now(),
         return_physical_condition=p_physical_condition,
         return_functional_condition=p_functional_condition,
         return_notes=nullif(trim(p_notes),'')
   where device_serial=v_serial and status='active' and assignment_source='shift_custody';

  update public.device_stock_positions
     set last_reference_id=v_hoto_id::text where device_serial=v_serial;
  insert into public.hhd_custody_events(
    device_serial,site_code,session_id,assignment_id,event_type,actor_user_id,
    from_employee_id,to_employee_id,reference_type,reference_id,
    physical_condition,functional_condition,metadata
  ) values(
    v_serial,p_site_code,v_session_id,null,'asset_manager_takeover',v_actor,
    v_from_id,null,'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,
    jsonb_build_object('destination_department','operations','stock_state',v_stock_state,'shift_code',p_shift_code)
  );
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

-- Custodian is verification-only. Only Asset Manager/Admin may perform HOTO.
insert into public.role_permissions(role_code,permission_code,is_allowed,data_scope,updated_at)
values
  ('assigned_employee','hoto.create',false,'own',now()),
  ('assigned_employee','hoto.acknowledge',false,'own',now()),
  ('assigned_employee','hoto.swap',false,'own',now()),
  ('operations_spoc','hoto.create',true,'assigned_sites',now()),
  ('operations_spoc','hoto.acknowledge',true,'assigned_sites',now()),
  ('operations_spoc','hoto.swap',true,'assigned_sites',now()),
  ('admin','hoto.create',true,'all_sites',now()),
  ('admin','hoto.acknowledge',true,'all_sites',now()),
  ('admin','hoto.swap',true,'all_sites',now())
on conflict(role_code,permission_code) do update
set is_allowed=excluded.is_allowed,data_scope=excluded.data_scope,updated_at=now();

commit;
notify pgrst, 'reload schema';
