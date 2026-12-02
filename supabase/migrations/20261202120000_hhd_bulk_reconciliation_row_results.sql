begin;

create or replace function public.hhd_admin_reconcile_device_positions_with_results(
  p_rows jsonb,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_row jsonb;
  v_row_number integer;
  v_input text;
  v_serial text;
  v_site text;
  v_owner text;
  v_state text;
  v_physical text;
  v_functional text;
  v_match_count integer;
  v_duplicate_serials text[];
  v_result jsonb;
  v_error text;
  v_results jsonb := '[]'::jsonb;
  v_processed integer := 0;
  v_succeeded integer := 0;
  v_failed integer := 0;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'A non-empty rows array is required';
  end if;
  if jsonb_array_length(p_rows) > 1000 then
    raise exception 'Opening reconciliation batch is limited to 1,000 rows';
  end if;
  if trim(coalesce(p_reason,'')) = '' then
    raise exception 'Reconciliation reason is mandatory';
  end if;

  with inputs as (
    select value, ordinality
    from jsonb_array_elements(p_rows) with ordinality
  ), resolved as (
    select d."Serial" as serial
    from inputs i
    cross join lateral (
      select d."Serial"
      from public.devices d
      where upper(d."Serial") = upper(trim(coalesce(i.value->>'device_serial','')))
         or d.imei_number = trim(coalesce(i.value->>'device_serial',''))
      limit 2
    ) d
  )
  select coalesce(array_agg(serial), array[]::text[])
    into v_duplicate_serials
  from (
    select serial from resolved group by serial having count(*) > 1
  ) duplicates;

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_processed := v_processed + 1;
    v_row_number := coalesce(nullif(v_row->>'row_number','')::integer, v_processed);
    v_input := upper(trim(coalesce(v_row->>'device_serial','')));
    v_site := trim(coalesce(v_row->>'site_code',''));
    v_owner := lower(trim(coalesce(v_row->>'owner_department','')));
    v_state := lower(trim(coalesce(v_row->>'stock_state','')));
    v_physical := lower(trim(coalesce(v_row->>'physical_condition','')));
    v_functional := lower(trim(coalesce(v_row->>'functional_condition','')));
    v_serial := null;
    v_result := null;
    v_error := null;

    begin
      if v_input = '' then raise exception 'Serial / IMEI is required'; end if;
      select count(*), min(d."Serial")
        into v_match_count, v_serial
      from public.devices d
      where upper(d."Serial") = v_input or d.imei_number = v_input;
      if v_match_count = 0 then raise exception 'Device Serial / IMEI was not found in the device master'; end if;
      if v_match_count > 1 then raise exception 'IMEI resolves to multiple devices; use the unique asset Serial'; end if;
      if v_serial = any(v_duplicate_serials) then raise exception 'Duplicate device in this upload (Serial / IMEI resolves to the same HHD)'; end if;
      if v_site = '' then raise exception 'Site is required'; end if;
      if v_owner not in ('superstore','it','operations','in_transit','vendor') then raise exception 'Invalid owner department'; end if;
      if v_state not in ('available','in_transit','quarantined','maintenance','lost','retired') then raise exception 'Invalid stock state'; end if;
      if v_physical not in ('good','damaged','unknown') or v_functional not in ('working','not_working','unknown') then
        raise exception 'Invalid physical or functional condition';
      end if;

      v_result := public.hhd_admin_reconcile_device_position(
        v_serial, v_site, v_owner, v_state, v_physical, v_functional, trim(p_reason)
      );
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'row_number',v_row_number,'device_serial',v_input,'resolved_serial',v_serial,
        'site_code',v_site,'success',true,'result',v_result
      ));
      v_succeeded := v_succeeded + 1;
    exception when others then
      get stacked diagnostics v_error = message_text;
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'row_number',v_row_number,'device_serial',v_input,'resolved_serial',v_serial,
        'site_code',v_site,'success',false,'error',v_error
      ));
      v_failed := v_failed + 1;
    end;
  end loop;

  return jsonb_build_object(
    'processed_count',v_processed,
    'succeeded_count',v_succeeded,
    'failed_count',v_failed,
    'results',v_results,
    'reason',trim(p_reason)
  );
end;
$$;

revoke all on function public.hhd_admin_reconcile_device_positions_with_results(jsonb,text) from public, anon;
grant execute on function public.hhd_admin_reconcile_device_positions_with_results(jsonb,text) to authenticated;

commit;
notify pgrst, 'reload schema';
