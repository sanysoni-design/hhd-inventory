CREATE OR REPLACE FUNCTION public.hhd_inventory_add_devices(p_site_code text, p_owner_department text, p_devices jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_item jsonb; v_serial text; v_imei text; v_product uuid; v_condition text;
 v_product_row public.hhd_product_master%rowtype; v_count integer:=0; v_result jsonb:='[]'::jsonb; v_role_ok boolean;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_owner_department not in ('it','operations') then raise exception 'Invalid inventory owner'; end if;
 if not public.hhd_has_permission('inventory','add',p_site_code) then raise exception 'Forbidden: inventory addition is not permitted'; end if;
 if p_owner_department='it' then
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active and role_code in ('site_it','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_site_code)));
 else
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active and role_code in ('operations_spoc','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_site_code)));
 end if;
 if not coalesce(v_role_ok,false) then raise exception 'Your role cannot add devices to this department inventory'; end if;
 if jsonb_typeof(p_devices)<>'array' or jsonb_array_length(p_devices)<1 or jsonb_array_length(p_devices)>100 then raise exception 'Submit between 1 and 100 devices per batch'; end if;
 if not exists(select 1 from public.sites where "Site"=p_site_code) then raise exception 'Unknown site'; end if;
 perform pg_advisory_xact_lock(hashtextextended(lower(p_site_code)||'|'||p_owner_department,71042));
 for v_item in select value from jsonb_array_elements(p_devices) loop
   v_serial:=nullif(trim(v_item->>'serial'),''); v_imei:=nullif(trim(v_item->>'imei'),'');
   v_product:=(v_item->>'product_id')::uuid; v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));
   if v_serial is null and v_imei is null then raise exception 'Each device needs an IMEI or serial number'; end if;
   if v_condition not in ('good','fair','damaged') then raise exception 'Physical condition must be Good, Fair or Damaged'; end if;
   select * into v_product_row from public.hhd_product_master where id=v_product and is_active;
   if not found then raise exception 'Select an active product master record for every device'; end if;
   if v_serial is null then v_serial:='HHD-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)); end if;
   if exists(select 1 from public.devices where lower("Serial")=lower(v_serial)
      or (v_imei is not null and lower(coalesce(imei_number,''))=lower(v_imei))) then
     raise exception 'Duplicate Serial or IMEI: %',v_serial;
   end if;
   insert into public.devices("Serial","Make","Model","Status","Location","LastUpdated",imei_number,product_id)
   values(v_serial,v_product_row.brand,v_product_row.model,'Working',
     p_site_code,now(),v_imei,v_product);
   insert into public.device_stock_positions(device_serial,site_code,owner_department,stock_state,physical_condition,functional_condition,
     current_holder_employee_id,current_holder_type,location_code,last_reference_type,last_reference_id,updated_by,updated_at,verification_status)
   values(v_serial,p_site_code,p_owner_department,case when v_condition='damaged' then 'quarantined' else 'available' end,
     v_condition,'unknown',null,null,p_site_code,'inventory_add',null,auth.uid(),now(),'pending');
   insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
   values(auth.uid(),'inventory.device_added','device',v_serial,p_site_code,
     jsonb_build_object('imei',v_imei,'product_id',v_product,'owner_department',p_owner_department,'physical_condition',v_condition),'Device added to inventory');
   v_result:=v_result||jsonb_build_array(jsonb_build_object('serial',v_serial,'imei',v_imei,'product_id',v_product)); v_count:=v_count+1;
 end loop;
 return jsonb_build_object('added_count',v_count,'devices',v_result);
end $function$
;

CREATE OR REPLACE FUNCTION public.hhd_sto_receive_devices(p_sto_id uuid, p_devices jsonb, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare
 v_actor uuid:=auth.uid(); v_header public.sto_headers%rowtype; v_item jsonb;
 v_scan text; v_serial text; v_line public.sto_lines%rowtype; v_pos public.device_stock_positions%rowtype;
 v_condition text; v_state text; v_remaining integer; v_count integer:=0; v_seen text[]:='{}';
 v_role_ok boolean;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 select * into v_header from public.sto_headers where id=p_sto_id for update;
 if not found then raise exception 'STO not found'; end if;
 if not public.hhd_has_permission('sto','receive',v_header.to_site_code) then raise exception 'Forbidden: destination site receipt permission required'; end if;
 if v_header.status not in ('dispatched','partially_received') then raise exception 'STO is not open for receipt'; end if;
 if v_header.to_department='it' then
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=v_actor and is_active and role_code in ('site_it','admin')
      and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(v_header.to_site_code)));
 elsif v_header.to_department='operations' then
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=v_actor and is_active and role_code in ('operations_spoc','assigned_employee','admin')
      and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(v_header.to_site_code)));
 else v_role_ok:=false; end if;
 if not coalesce(v_role_ok,false) then raise exception 'Your role cannot receive this department inventory at the destination site'; end if;
 if jsonb_typeof(p_devices)<>'array' or jsonb_array_length(p_devices)<1 or jsonb_array_length(p_devices)>100 then raise exception 'Select between 1 and 100 devices to receive'; end if;
 for v_item in select value from jsonb_array_elements(p_devices) loop
   v_scan:=coalesce(nullif(trim(v_item->>'scan_value'),''),nullif(trim(v_item->>'serial'),''),nullif(trim(v_item->>'imei'),''));
   v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));
   if v_scan is null or v_condition not in ('good','fair','damaged') then raise exception 'Each received device requires an IMEI/serial and physical condition'; end if;
   v_serial:=null;
   select d."Serial" into v_serial from public.devices d where lower(d."Serial")=lower(v_scan) limit 1;
   if v_serial is null then select d."Serial" into v_serial from public.devices d where lower(coalesce(d.imei_number,''))=lower(v_scan) limit 1; end if;
   if v_serial is null then raise exception 'Device not found: %',v_scan; end if;
   if v_serial=any(v_seen) then raise exception 'Duplicate device in receipt batch: %',v_serial; end if;
   v_seen:=array_append(v_seen,v_serial);
   select * into v_line from public.sto_lines where sto_id=p_sto_id and device_serial=v_serial for update;
   if not found or v_line.status<>'dispatched' then raise exception 'Device % is not pending receipt on this STO',v_serial; end if;
   select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
   if not found or v_pos.owner_department<>'in_transit' or v_pos.stock_state<>'in_transit' or v_pos.site_code<>v_header.from_site_code then
     raise exception 'Device % is not in transit from the source site',v_serial;
   end if;
   v_state:=case when v_condition='damaged' then 'quarantined' else 'available' end;
   update public.device_stock_positions set site_code=v_header.to_site_code,owner_department=v_header.to_department,stock_state=v_state,
     physical_condition=v_condition,location_code=v_header.to_site_code,current_holder_employee_id=null,current_holder_type=null,
     last_reference_type='sto',last_reference_id=v_header.id::text,updated_by=v_actor,updated_at=now(),
     verification_status=case when v_header.to_department='operations' then 'pending' else verification_status end,
     verification_cycle=case when v_header.to_department='operations' then verification_cycle+1 else verification_cycle end,
     last_verification_id=case when v_header.to_department='operations' then null else last_verification_id end
   where device_serial=v_serial;
   update public.sto_lines set status='received',received_department=v_header.to_department,received_by=v_actor,received_at=now(),
     received_notes=nullif(trim(p_notes),''),receipt_physical_condition=v_condition where id=v_line.id;
   update public.devices set "Location"=v_header.to_site_code,"LastUpdated"=now(),
     "Status"='Working' where "Serial"=v_serial;
   insert into public.device_movement_ledger(device_serial,imei_number,event_type,from_department,to_department,site_code,
     reference_type,reference_id,physical_condition,functional_condition,notes,performed_by,metadata)
   values(v_serial,v_line.imei_number,'sto_received','in_transit',v_header.to_department,v_header.to_site_code,'sto',v_header.id::text,
     v_condition,v_pos.functional_condition,p_notes,v_actor,
     jsonb_build_object('sto_number',v_header.sto_number,'source_site',v_header.from_site_code,'destination_site',v_header.to_site_code,
       'dispatch_condition',v_line.dispatch_physical_condition,'receipt_condition',v_condition,
       'condition_mismatch',v_line.dispatch_physical_condition is distinct from v_condition));
   insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
   values(v_actor,'sto.device_received','sto_line',v_line.id::text,v_header.to_site_code,
     jsonb_build_object('sto_id',v_header.id,'sto_number',v_header.sto_number,'serial',v_serial,
       'dispatch_condition',v_line.dispatch_physical_condition,'receipt_condition',v_condition,'stock_state',v_state),
     coalesce(nullif(trim(p_notes),''),'Device received; no approval required'));
   v_count:=v_count+1;
 end loop;
 select count(*) into v_remaining from public.sto_lines where sto_id=p_sto_id and status<>'received';
 update public.sto_headers set status=case when v_remaining=0 then 'received' else 'partially_received' end,
   received_at=case when v_remaining=0 then now() else received_at end,updated_at=now() where id=p_sto_id;
 return jsonb_build_object('sto_id',p_sto_id,'sto_number',v_header.sto_number,'received_count',v_count,'remaining_devices',v_remaining,
   'status',case when v_remaining=0 then 'received' else 'partially_received' end);
end $function$
;
