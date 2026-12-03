do $migration$
declare
  v_def text;
  v_old text := $old$  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
    raise exception 'Damaged or non-working HHD cannot be marked Ready to Deploy. Use Operations Damage Inventory.';
  end if;$old$;
  v_new text := $new$  if v_pos.physical_condition not in ('good','unknown') or v_pos.functional_condition not in ('working','unknown') then
    raise exception 'Damaged or non-working HHD cannot be marked Ready to Deploy. Use Operations Damage Inventory.';
  end if;
  -- Custodian has explicitly confirmed Good + Working for this physical verification.
  -- Resolve unknown condition values from the physical check; never overwrite a known bad condition.
  if v_pos.physical_condition='unknown' or v_pos.functional_condition='unknown' then
    update public.device_stock_positions
    set physical_condition='good', functional_condition='working', updated_by=v_actor, updated_at=now()
    where device_serial=v_serial;
    v_pos.physical_condition:='good';
    v_pos.functional_condition:='working';
  end if;$new$;
begin
  select pg_get_functiondef('public.hhd_custodian_verify_device(text,text,text,text)'::regprocedure) into v_def;
  if position(v_old in v_def)=0 then
    raise exception 'Expected condition-validation block not found; migration aborted.';
  end if;
  execute replace(v_def,v_old,v_new);
end;
$migration$;
