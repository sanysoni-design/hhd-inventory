-- Include Valinor ID in the read-only TL/GC HR master response.
-- Employee ID remains the canonical HOTO and custody identifier.
create or replace function public.hhd_list_offroll_workers(p_site_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $function$
declare
  v_rows jsonb;
begin
  if not public.hhd_has_permission('offroll_workers','view',p_site_code)
     and not public.hhd_has_permission('hoto','view',p_site_code) then
    raise exception 'Forbidden: TL/GC HR master access denied';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'employee_id', w.employee_id,
        'valinor_id', w.valinor_id,
        'worker_type', w.worker_type,
        'employee_name', w.employee_name,
        'site_code', w.site_code,
        'process', w.process,
        'employment_status', w.employment_status,
        'last_synced_at', w.last_synced_at
      )
      order by w.employee_name
    ),
    '[]'::jsonb
  )
  into v_rows
  from public.offroll_worker_master w
  where w.site_code = p_site_code;

  return v_rows;
end;
$function$;
