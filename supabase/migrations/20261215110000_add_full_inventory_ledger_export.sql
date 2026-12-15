create or replace function public.hhd_export_inventory_ledger(p_site_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_scope text;
  v_rows jsonb;
begin
  v_scope := coalesce(
    public.hhd_permission_scope('inventory','view',p_site_code),
    public.hhd_permission_scope('admin_audit','view',p_site_code)
  );
  if v_scope is null then
    raise exception 'Forbidden: device movement history access denied';
  end if;

  with ledger_rows as (
    select
      'movement'::text as record_type,
      l.id as ledger_id,
      l.performed_at,
      l.site_code,
      l.device_serial,
      l.imei_number,
      l.event_type,
      l.from_department,
      l.to_department,
      l.from_holder_type,
      l.from_holder_id,
      l.to_holder_type,
      l.to_holder_id,
      p.owner_department as current_owner_department,
      p.stock_state as current_stock_status,
      p.verification_status,
      p.current_holder_type,
      p.current_holder_employee_id,
      l.physical_condition,
      l.functional_condition,
      p.physical_condition as current_physical_condition,
      p.functional_condition as current_functional_condition,
      da.status as assignment_status,
      sh.status as sto_status,
      l.reference_type,
      l.reference_id,
      l.notes,
      l.metadata,
      l.performed_by,
      actor.full_name as performed_by_name,
      p.updated_at as current_position_updated_at
    from public.device_movement_ledger l
    left join public.device_stock_positions p on p.device_serial=l.device_serial
    left join public.device_assignments da on da.device_serial=l.device_serial and da.status='active'
    left join public.sto_headers sh on l.reference_type='sto' and sh.id::text=l.reference_id
    left join public.app_users actor on actor.user_id=l.performed_by
    where l.site_code=p_site_code
      and (v_scope <> 'own' or l.performed_by=auth.uid())
  ),
  snapshot_rows as (
    select
      'current_status_snapshot'::text as record_type,
      null::bigint as ledger_id,
      p.updated_at as performed_at,
      p.site_code,
      p.device_serial,
      d.imei_number,
      'current_status_snapshot'::text as event_type,
      null::text as from_department,
      null::text as to_department,
      null::text as from_holder_type,
      null::text as from_holder_id,
      null::text as to_holder_type,
      null::text as to_holder_id,
      p.owner_department as current_owner_department,
      p.stock_state as current_stock_status,
      p.verification_status,
      p.current_holder_type,
      p.current_holder_employee_id,
      null::text as physical_condition,
      null::text as functional_condition,
      p.physical_condition as current_physical_condition,
      p.functional_condition as current_functional_condition,
      da.status as assignment_status,
      null::text as sto_status,
      p.last_reference_type as reference_type,
      p.last_reference_id as reference_id,
      null::text as notes,
      jsonb_build_object('snapshot_reason','Device has no movement-ledger event') as metadata,
      p.updated_by as performed_by,
      actor.full_name as performed_by_name,
      p.updated_at as current_position_updated_at
    from public.device_stock_positions p
    left join public.devices d on d."Serial"=p.device_serial
    left join public.device_assignments da on da.device_serial=p.device_serial and da.status='active'
    left join public.app_users actor on actor.user_id=p.updated_by
    where p.site_code=p_site_code
      and (v_scope <> 'own' or p.updated_by=auth.uid())
      and not exists(select 1 from public.device_movement_ledger l where l.device_serial=p.device_serial and l.site_code=p.site_code)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by x.performed_at desc nulls last, x.device_serial),'[]'::jsonb)
    into v_rows
    from (
      select * from ledger_rows
      union all
      select * from snapshot_rows
    ) x;

  return v_rows;
end
$function$;
