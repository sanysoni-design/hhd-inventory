create or replace function public.hhd_overview_current_holders(p_site_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $function$
declare v_rows jsonb;
begin
  if not public.hhd_has_permission('inventory','view',p_site_code) then
    raise exception 'Forbidden: inventory overview access denied';
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.device_serial),'[]'::jsonb)
    into v_rows
  from (
    select
      p.device_serial,
      d.imei_number,
      p.site_code,
      p.stock_state,
      p.owner_department,
      p.physical_condition,
      p.functional_condition,
      p.current_holder_employee_id,
      p.current_holder_type,
      p.location_code,
      h.transaction_type as latest_hoto_type,
      h.to_holder_type,
      h.to_holder_employee_id,
      h.to_holder_name,
      h.offroll_worker_type,
      h.performed_at as last_hoto_at,
      case
        when h.transaction_type in ('handover','mid_shift_swap')
          and h.to_holder_type = 'offroll'
          and upper(coalesce(h.offroll_worker_type,'')) in ('GC','TL')
        then h.to_holder_name
        else null
      end as current_gc_tl_name,
      case
        when h.transaction_type in ('handover','mid_shift_swap')
          and h.to_holder_type = 'offroll'
          and upper(coalesce(h.offroll_worker_type,'')) in ('GC','TL')
        then h.to_holder_employee_id
        else null
      end as current_gc_tl_employee_id
    from public.device_stock_positions p
    left join public.devices d on d."Serial" = p.device_serial
    left join lateral (
      select t.transaction_type,t.to_holder_type,t.to_holder_employee_id,t.to_holder_name,
        t.offroll_worker_type,t.performed_at
      from public.hoto_transactions t
      where t.device_serial = p.device_serial and t.site_code = p.site_code
      order by t.performed_at desc
      limit 1
    ) h on true
    where p.site_code = p_site_code
  ) x;
  return v_rows;
end;
$function$;

grant execute on function public.hhd_overview_current_holders(text) to authenticated;
