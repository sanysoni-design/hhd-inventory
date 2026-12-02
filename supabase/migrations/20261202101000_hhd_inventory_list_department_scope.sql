create or replace function public.hhd_inventory_list(p_site_code text,p_owner_department text)
returns jsonb language plpgsql stable security definer set search_path to 'public','auth','pg_temp'
as $$
declare v_rows jsonb; v_role_ok boolean;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_owner_department not in ('it','operations') then raise exception 'Invalid inventory department'; end if;
 if not public.hhd_has_permission('inventory','view',p_site_code) then raise exception 'Forbidden: inventory view is not permitted'; end if;
 if p_owner_department='it' then
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active and role_code in ('site_it','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_site_code)));
 else
   v_role_ok:=exists(select 1 from public.user_role_assignments where user_id=auth.uid() and is_active and role_code in ('operations_spoc','admin')
     and (valid_until is null or valid_until>now()) and (site_code='*' or lower(site_code)=lower(p_site_code)));
 end if;
 if not coalesce(v_role_ok,false) then raise exception 'Your role cannot view this department inventory'; end if;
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
end $$;
