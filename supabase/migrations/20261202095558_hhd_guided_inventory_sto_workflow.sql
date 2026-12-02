-- Guided HHD inventory and STO workflow. Final idempotent schema/functions are consolidated here.
create table if not exists public.hhd_product_master (
 id uuid primary key default gen_random_uuid(), product_name text not null, product_type text not null,
 product_category text not null, model text not null, brand text not null,
 brand_cost numeric(14,2) not null check (brand_cost>=0), is_active boolean not null default true,
 created_by uuid references auth.users(id) on delete set null, created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create unique index if not exists hhd_product_master_identity_uq on public.hhd_product_master(lower(product_type),lower(brand),lower(model));
create unique index if not exists hhd_product_master_name_uq on public.hhd_product_master(lower(product_name));
alter table public.hhd_product_master enable row level security;
alter table public.devices add column if not exists product_id uuid references public.hhd_product_master(id) on delete set null;
alter table public.sto_lines add column if not exists dispatch_physical_condition text;
alter table public.sto_lines add column if not exists receipt_physical_condition text;
alter table public.sto_lines drop constraint if exists sto_lines_dispatch_physical_condition_check;
alter table public.sto_lines add constraint sto_lines_dispatch_physical_condition_check check(dispatch_physical_condition is null or dispatch_physical_condition in ('good','fair','damaged'));
alter table public.sto_lines drop constraint if exists sto_lines_receipt_physical_condition_check;
alter table public.sto_lines add constraint sto_lines_receipt_physical_condition_check check(receipt_physical_condition is null or receipt_physical_condition in ('good','fair','damaged'));
alter table public.device_stock_positions drop constraint if exists device_stock_positions_physical_condition_check;
alter table public.device_stock_positions add constraint device_stock_positions_physical_condition_check check(physical_condition in ('good','fair','damaged','unknown'));

insert into public.app_permissions(permission_code,module_code,module_name,action_code,action_name,description,sort_order,is_active)
values
 ('inventory.add','inventory','Inventory','add','Add inventory','Register devices into an authorised department inventory.',31,true),
 ('inventory.manage_products','inventory','Inventory','manage_products','Manage product master','Create and maintain the shared device product master.',32,true),
 ('sto.request','sto','Stock Transfer Orders','request','Request IT device','Create a device request for Site IT at the same site.',53,true)
on conflict(permission_code) do update set module_code=excluded.module_code,module_name=excluded.module_name,action_code=excluded.action_code,
 action_name=excluded.action_name,description=excluded.description,is_active=true;

insert into public.role_permissions(role_code,permission_code,is_allowed,data_scope)
select r.role_code,p.permission_code,
 case when r.role_code='admin' then true
  when r.role_code in ('site_it','operations_spoc') and p.permission_code in ('inventory.add','inventory.manage_products','sto.create','sto.dispatch','sto.receive','sto.view') then true
  when r.role_code='assigned_employee' and p.permission_code in ('sto.request','sto.receive','sto.view') then true else false end,
 'assigned_sites'
from public.app_roles r cross join public.app_permissions p
where p.permission_code in ('inventory.add','inventory.manage_products','sto.request','sto.create','sto.dispatch','sto.receive','sto.view')
on conflict(role_code,permission_code) do update set is_allowed=excluded.is_allowed,data_scope=excluded.data_scope,updated_at=now();

create table if not exists public.hhd_device_requests (
 id uuid primary key default gen_random_uuid(), request_number text not null unique,
 site_code text not null references public.sites("Site") on update cascade on delete restrict,
 quantity integer not null check(quantity between 1 and 100), reason text not null,
 status text not null default 'open' check(status in ('open','in_progress','fulfilled','cancelled')),
 requested_by uuid not null references auth.users(id), requested_at timestamptz not null default now(),
 processed_by uuid references auth.users(id), processed_at timestamptz, processing_notes text
);
alter table public.hhd_device_requests enable row level security;
create index if not exists hhd_device_requests_site_status_requested_idx on public.hhd_device_requests(site_code,status,requested_at desc);
create index if not exists sto_headers_from_site_created_idx on public.sto_headers(from_site_code,created_at desc);
create index if not exists sto_headers_to_site_created_idx on public.sto_headers(to_site_code,created_at desc);
create index if not exists sto_lines_device_status_idx on public.sto_lines(device_serial,status);
create index if not exists device_stock_positions_site_owner_state_idx on public.device_stock_positions(site_code,owner_department,stock_state);

CREATE OR REPLACE FUNCTION public.hhd_custodian_create_device_request(p_site_code text, p_quantity integer, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_id uuid; v_no text;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.user_role_assignments ura where ura.user_id=auth.uid() and ura.role_code='assigned_employee'
   and ura.is_active and (ura.valid_until is null or ura.valid_until>now())
   and (ura.site_code='*' or lower(ura.site_code)=lower(p_site_code))) then
   raise exception 'Only a Custodian assigned to this site may request IT devices';
 end if;
 if not public.hhd_has_permission('sto','request',p_site_code) then raise exception 'Custodian device request permission is not enabled'; end if;
 if p_quantity not between 1 and 100 or nullif(trim(p_reason),'') is null then raise exception 'Enter a valid quantity and request reason'; end if;
 v_no:='ITR-'||to_char(now(),'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
 insert into public.hhd_device_requests(request_number,site_code,quantity,reason,requested_by)
 values(v_no,p_site_code,p_quantity,trim(p_reason),auth.uid()) returning id into v_id;
 insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
 values(auth.uid(),'sto.device_request_created','device_request',v_id::text,p_site_code,
   jsonb_build_object('request_number',v_no,'quantity',p_quantity),'Custodian IT device request');
 return jsonb_build_object('id',v_id,'request_number',v_no,'status','open');
end $function$


CREATE OR REPLACE FUNCTION public.hhd_device_request_list(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb; v_is_site_it boolean; v_is_custodian boolean;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 v_is_site_it:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active
   and role_code in ('site_it','admin') and (valid_until is null or valid_until>now())
   and (site_code='*' or lower(site_code)=lower(p_site_code)));
 v_is_custodian:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active
   and role_code='assigned_employee' and (valid_until is null or valid_until>now())
   and (site_code='*' or lower(site_code)=lower(p_site_code)));
 if not (v_is_site_it or v_is_custodian) then raise exception 'Only Site IT and the requesting Custodian may view device requests'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.requested_at desc),'[]'::jsonb) into v_rows
 from (select r.id,r.request_number,r.site_code,r.quantity,r.reason,r.status,r.requested_at,r.processed_at,r.processing_notes,
   r.requested_by,u.full_name as requester_name
   from public.hhd_device_requests r left join public.app_users u on u.user_id=r.requested_by
   where r.site_code=p_site_code and (v_is_site_it or r.requested_by=auth.uid())) x;
 return v_rows;
end $function$


CREATE OR REPLACE FUNCTION public.hhd_device_request_update(p_request_id uuid, p_status text, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_row public.hhd_device_requests%rowtype; v_allowed boolean;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select * into v_row from public.hhd_device_requests where id=p_request_id for update;
 if not found then raise exception 'Device request not found'; end if;
 v_allowed:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active
   and role_code in ('site_it','admin') and (valid_until is null or valid_until>now())
   and (site_code='*' or lower(site_code)=lower(v_row.site_code)));
 if not v_allowed then raise exception 'Only Site IT can process device requests for this site'; end if;
 if p_status not in ('in_progress','fulfilled','cancelled') then raise exception 'Invalid request status'; end if;
 update public.hhd_device_requests set status=p_status,processed_by=auth.uid(),processed_at=now(),
   processing_notes=nullif(trim(p_notes),'') where id=p_request_id;
 insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
 values(auth.uid(),'sto.device_request_updated','device_request',p_request_id::text,v_row.site_code,
   jsonb_build_object('status',p_status,'notes',p_notes),'Site IT updated device request');
 return jsonb_build_object('id',p_request_id,'status',p_status);
end $function$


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
   values(v_serial,v_product_row.brand,v_product_row.model,case when v_condition='damaged' then 'Not-Working' else 'Working' end,
     p_site_code,now(),v_imei,v_product);
   insert into public.device_stock_positions(device_serial,site_code,owner_department,stock_state,physical_condition,functional_condition,
     current_holder_employee_id,current_holder_type,location_code,last_reference_type,last_reference_id,updated_by,updated_at,verification_status)
   values(v_serial,p_site_code,p_owner_department,case when v_condition='damaged' then 'quarantined' else 'available' end,
     v_condition,'working',null,null,p_site_code,'inventory_add',null,auth.uid(),now(),'pending');
   insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
   values(auth.uid(),'inventory.device_added','device',v_serial,p_site_code,
     jsonb_build_object('imei',v_imei,'product_id',v_product,'owner_department',p_owner_department,'physical_condition',v_condition),'Device added to inventory');
   v_result:=v_result||jsonb_build_array(jsonb_build_object('serial',v_serial,'imei',v_imei,'product_id',v_product)); v_count:=v_count+1;
 end loop;
 return jsonb_build_object('added_count',v_count,'devices',v_result);
end $function$


CREATE OR REPLACE FUNCTION public.hhd_inventory_list(p_site_code text, p_owner_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_owner_department not in ('it','operations') then raise exception 'Invalid inventory department'; end if;
 if not public.hhd_has_permission('inventory','view',p_site_code) then raise exception 'Forbidden: inventory view is not permitted'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.serial),'[]'::jsonb) into v_rows
 from (
  select d."Serial" serial,d.imei_number imei,d."Make" make,d."Model" model,d."Status" device_status,
    dsp.site_code,dsp.owner_department,dsp.stock_state,dsp.physical_condition,dsp.functional_condition,
    pm.id product_id,pm.product_name,pm.product_type,pm.product_category,pm.brand,pm.brand_cost
  from public.device_stock_positions dsp join public.devices d on d."Serial"=dsp.device_serial
  left join public.hhd_product_master pm on pm.id=d.product_id
  where dsp.site_code=p_site_code and dsp.owner_department=p_owner_department
 ) x;
 return v_rows;
end $function$


CREATE OR REPLACE FUNCTION public.hhd_inventory_product_create(p_site_code text, p_product_name text, p_product_type text, p_product_category text, p_model text, p_brand text, p_brand_cost numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if not public.hhd_has_permission('inventory','manage_products',p_site_code) then
   raise exception 'Forbidden: product master management is not permitted';
 end if;
 if nullif(trim(p_product_name),'') is null or nullif(trim(p_product_type),'') is null
    or nullif(trim(p_product_category),'') is null or nullif(trim(p_model),'') is null
    or nullif(trim(p_brand),'') is null or p_brand_cost is null or p_brand_cost<0 then
   raise exception 'Complete all product master fields with a non-negative cost';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(lower(trim(p_product_name)),71041));
 if exists(select 1 from public.hhd_product_master
           where lower(product_name)=lower(trim(p_product_name))
              or (lower(product_type)=lower(trim(p_product_type))
                  and lower(brand)=lower(trim(p_brand)) and lower(model)=lower(trim(p_model)))) then
   raise exception 'Duplicate product: product name or type + brand + model already exists';
 end if;
 insert into public.hhd_product_master(product_name,product_type,product_category,model,brand,brand_cost,created_by)
 values(trim(p_product_name),trim(p_product_type),trim(p_product_category),trim(p_model),trim(p_brand),p_brand_cost,auth.uid())
 returning id into v_id;
 insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
 values(auth.uid(),'inventory.product_created','product',v_id::text,p_site_code,
  jsonb_build_object('product_name',trim(p_product_name),'product_type',trim(p_product_type),
   'category',trim(p_product_category),'model',trim(p_model),'brand',trim(p_brand),'brand_cost',p_brand_cost),
  'Product master created');
 return (select to_jsonb(p) from public.hhd_product_master p where p.id=v_id);
end $function$


CREATE OR REPLACE FUNCTION public.hhd_inventory_product_list(p_site_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if not (public.hhd_has_permission('inventory','view',p_site_code)
      or public.hhd_has_permission('inventory','manage_products',p_site_code)) then
   raise exception 'Forbidden: product master access denied';
 end if;
 select coalesce(jsonb_agg(to_jsonb(p) order by p.product_name),'[]'::jsonb) into v_rows
 from (select id,product_name,product_type,product_category,model,brand,brand_cost,is_active,created_at
       from public.hhd_product_master where is_active) p;
 return v_rows;
end $function$


CREATE OR REPLACE FUNCTION public.hhd_sto_create_transfer(p_from_site_code text, p_to_site_code text, p_from_department text, p_to_department text, p_devices jsonb, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_actor uuid:=auth.uid(); v_item jsonb; v_scan text; v_serial text; v_imei text; v_condition text;
 v_pos public.device_stock_positions%rowtype; v_sto_id uuid; v_sto_number text; v_count integer:=0; v_matches integer;
 v_seen text[]:='{}'; v_role_ok boolean;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if p_from_department not in ('it','operations') or p_to_department not in ('it','operations') then raise exception 'Only Site IT and Operations stock transfers are supported'; end if;
 if not exists(select 1 from public.sites where "Site"=p_from_site_code) or not exists(select 1 from public.sites where "Site"=p_to_site_code) then raise exception 'Unknown source or destination site'; end if;
 if p_from_department='it' and p_to_department='it' and p_from_site_code=p_to_site_code then raise exception 'Site IT to Site IT transfers must go to another site'; end if;
 if p_from_department='it' and p_to_department='operations' and p_from_site_code<>p_to_site_code then raise exception 'Site IT can transfer to Operations only within the same site'; end if;
 if p_from_department='operations' and p_to_department='it' and p_from_site_code<>p_to_site_code then raise exception 'Operations to Site IT transfers are restricted to the same site'; end if;
 if p_from_department='operations' and p_to_department='operations' then raise exception 'Operations-to-Operations STO is not enabled'; end if;
 if not (public.hhd_has_permission('sto','create',p_from_site_code) and public.hhd_has_permission('sto','dispatch',p_from_site_code)) then raise exception 'Source inventory STO create/dispatch permission is required'; end if;
 if p_from_department='it' then
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=v_actor and is_active and role_code in ('site_it','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_from_site_code)));
 else
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=v_actor and is_active and role_code in ('operations_spoc','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_from_site_code)));
 end if;
 if not coalesce(v_role_ok,false) then raise exception 'Your role cannot dispatch from this source department'; end if;
 if jsonb_typeof(p_devices)<>'array' or jsonb_array_length(p_devices)<1 or jsonb_array_length(p_devices)>100 then raise exception 'Submit between 1 and 100 devices per STO'; end if;
 perform pg_advisory_xact_lock(hashtextextended(lower(p_from_site_code)||'|'||p_from_department,71043));
 v_sto_number:='STO-'||to_char(now(),'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
 insert into public.sto_headers(sto_number,from_site_code,to_site_code,from_department,to_department,status,approval_required,notes,created_by,dispatched_by,dispatched_at)
 values(v_sto_number,p_from_site_code,p_to_site_code,p_from_department,p_to_department,'dispatched',false,nullif(trim(p_notes),''),v_actor,v_actor,now()) returning id into v_sto_id;
 for v_item in select value from jsonb_array_elements(p_devices) loop
   v_scan:=coalesce(nullif(trim(v_item->>'scan_value'),''),nullif(trim(v_item->>'serial'),''),nullif(trim(v_item->>'imei'),''));
   v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));
   if v_scan is null or v_condition not in ('good','fair','damaged') then raise exception 'Every device requires an IMEI/serial and dispatch physical condition'; end if;
   v_serial:=null;v_imei:=null;v_matches:=0;
   select d."Serial",d.imei_number into v_serial,v_imei from public.devices d where lower(d."Serial")=lower(v_scan) limit 1;
   if v_serial is null then
     select count(*) into v_matches from public.devices d where lower(coalesce(d.imei_number,''))=lower(v_scan);
     if v_matches=0 then raise exception 'Device Serial / IMEI not found: %',v_scan; end if;
     if v_matches>1 then raise exception 'IMEI is not unique: %',v_scan; end if;
     select d."Serial",d.imei_number into v_serial,v_imei from public.devices d where lower(d.imei_number)=lower(v_scan) limit 1;
   end if;
   if v_serial=any(v_seen) then raise exception 'Duplicate device in STO batch: %',v_serial; end if; v_seen:=array_append(v_seen,v_serial);
   select * into v_pos from public.device_stock_positions where device_serial=v_serial for update;
   if not found or v_pos.site_code<>p_from_site_code or v_pos.owner_department<>p_from_department
      or v_pos.stock_state not in ('available','quarantined','maintenance') or v_pos.current_holder_employee_id is not null or v_pos.current_holder_type is not null then
     raise exception 'Device % is not available in selected source inventory',v_serial;
   end if;
   if exists(select 1 from public.sto_lines sl join public.sto_headers sh on sh.id=sl.sto_id
      where sl.device_serial=v_serial and sh.status in ('pending_approval','approved','dispatched','partially_received') and sl.status<>'received') then raise exception 'Device % is already in an open STO',v_serial; end if;
   if exists(select 1 from public.device_assignments da where da.device_serial=v_serial and da.status='active') then raise exception 'Device % has an active custodian assignment',v_serial; end if;
   if p_from_department='operations' and p_to_department='it' and v_pos.stock_state not in ('quarantined','maintenance') then raise exception 'Operations to Site IT transfer is restricted to repair/quarantine stock'; end if;
   insert into public.sto_lines(sto_id,device_serial,imei_number,status,dispatch_physical_condition) values(v_sto_id,v_serial,v_imei,'dispatched',v_condition);
   update public.device_stock_positions set owner_department='in_transit',stock_state='in_transit',physical_condition=v_condition,
     location_code=p_to_site_code,last_reference_type='sto',last_reference_id=v_sto_id::text,updated_by=v_actor,updated_at=now() where device_serial=v_serial;
   insert into public.device_movement_ledger(device_serial,imei_number,event_type,from_department,to_department,site_code,reference_type,reference_id,
     physical_condition,functional_condition,notes,performed_by,metadata)
   values(v_serial,v_imei,'sto_dispatched',p_from_department,'in_transit',p_from_site_code,'sto',v_sto_id::text,v_condition,
     v_pos.functional_condition,p_notes,v_actor,jsonb_build_object('sto_number',v_sto_number,'destination_site',p_to_site_code,'destination_department',p_to_department));
   v_count:=v_count+1;
 end loop;
 insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,after_data,reason)
 values(v_actor,'sto.dispatched','sto',v_sto_id::text,p_from_site_code,
   jsonb_build_object('sto_number',v_sto_number,'from_department',p_from_department,'to_department',p_to_department,'to_site',p_to_site_code,'device_count',v_count),
   'STO created and dispatched without approval');
 return jsonb_build_object('sto_id',v_sto_id,'sto_number',v_sto_number,'status','dispatched','device_count',v_count);
end $function$


CREATE OR REPLACE FUNCTION public.hhd_sto_list_v2(p_site_code text, p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'pg_temp'
AS $function$
declare v_rows jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if not (public.hhd_has_permission('sto','view',p_site_code) or public.hhd_has_permission('sto','create',p_site_code)
      or public.hhd_has_permission('sto','receive',p_site_code) or public.hhd_has_permission('sto','dispatch',p_site_code)) then
   raise exception 'Forbidden: STO access denied';
 end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v_rows
 from (
  select sh.id,sh.sto_number,sh.from_site_code,sh.to_site_code,sh.from_department,sh.to_department,sh.status,
    sh.approval_required,sh.created_by,sh.created_at,sh.dispatched_at,sh.received_at,sh.notes,
    (select count(*)::integer from public.sto_lines sl where sl.sto_id=sh.id) device_count,
    (select count(*)::integer from public.sto_lines sl where sl.sto_id=sh.id and sl.status='received') received_count,
    (select coalesce(jsonb_agg(jsonb_build_object('id',sl.id,'device_serial',sl.device_serial,'imei_number',sl.imei_number,
      'status',sl.status,'dispatch_physical_condition',sl.dispatch_physical_condition,
      'receipt_physical_condition',sl.receipt_physical_condition,'received_at',sl.received_at) order by sl.created_at),'[]'::jsonb)
      from public.sto_lines sl where sl.sto_id=sh.id) lines
  from public.sto_headers sh where sh.from_site_code=p_site_code or sh.to_site_code=p_site_code
  order by sh.created_at desc limit greatest(1,least(coalesce(p_limit,100),250))
 ) x;
 return v_rows;
end $function$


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
     "Status"=case when v_condition='damaged' then 'Not-Working' else 'Working' end where "Serial"=v_serial;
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


revoke all on public.hhd_product_master from anon,authenticated;
revoke all on public.hhd_device_requests from anon,authenticated;
revoke execute on function public.hhd_inventory_product_list(text) from public,anon;
revoke execute on function public.hhd_inventory_product_create(text,text,text,text,text,text,numeric) from public,anon;
revoke execute on function public.hhd_inventory_add_devices(text,text,jsonb) from public,anon;
revoke execute on function public.hhd_sto_create_transfer(text,text,text,text,jsonb,text) from public,anon;
revoke execute on function public.hhd_sto_receive_devices(uuid,jsonb,text) from public,anon;
revoke execute on function public.hhd_inventory_list(text,text) from public,anon;
revoke execute on function public.hhd_sto_list_v2(text,integer) from public,anon;
revoke execute on function public.hhd_custodian_create_device_request(text,integer,text) from public,anon;
revoke execute on function public.hhd_device_request_list(text) from public,anon;
revoke execute on function public.hhd_device_request_update(uuid,text,text) from public,anon;
grant execute on function public.hhd_inventory_product_list(text) to authenticated;
grant execute on function public.hhd_inventory_product_create(text,text,text,text,text,text,numeric) to authenticated;
grant execute on function public.hhd_inventory_add_devices(text,text,jsonb) to authenticated;
grant execute on function public.hhd_sto_create_transfer(text,text,text,text,jsonb,text) to authenticated;
grant execute on function public.hhd_sto_receive_devices(uuid,jsonb,text) to authenticated;
grant execute on function public.hhd_inventory_list(text,text) to authenticated;
grant execute on function public.hhd_sto_list_v2(text,integer) to authenticated;
grant execute on function public.hhd_custodian_create_device_request(text,integer,text) to authenticated;
grant execute on function public.hhd_device_request_list(text) to authenticated;
grant execute on function public.hhd_device_request_update(uuid,text,text) to authenticated;
