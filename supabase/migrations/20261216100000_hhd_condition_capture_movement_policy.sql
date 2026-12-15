-- HHD condition capture and movement policy
-- Conditions are descriptive audit data, not movement/deployment eligibility rules.
begin;

do $migration$
declare
  v_def text;
  v_sig regprocedure;
begin
  -- Inventory creation captures both dimensions and always starts in available stock.
  v_sig := 'public.hhd_inventory_add_devices(text,text,jsonb)'::regprocedure;
  select pg_get_functiondef(v_sig) into v_def;
  v_def := replace(v_def,
    'v_product_row public.hhd_product_master%rowtype; v_count integer:=0;',
    'v_product_row public.hhd_product_master%rowtype; v_functional text; v_count integer:=0;');
  v_def := replace(v_def,
    $old$v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));$old$,
    $new$v_condition:=lower(trim(coalesce(v_item->>'physical_condition',''))); v_functional:=lower(trim(coalesce(v_item->>'functional_condition','')));$new$);
  v_def := replace(v_def,
    $old$if v_condition not in ('good','fair','damaged') then raise exception 'Physical condition must be Good, Fair or Damaged'; end if;$old$,
    $new$if v_condition not in ('good','damaged') then raise exception 'Physical condition must be Good or Bad'; end if; if v_functional not in ('working','not_working') then raise exception 'Functional condition must be Working or Non Working'; end if;$new$);
  v_def := replace(v_def, $old$case when v_condition='damaged' then 'quarantined' else 'available' end$old$, $new
  v_def := replace(v_def, $old$v_condition,'unknown',null,null$old$, $new$v_condition,v_functional,null,null$new$);
  if position('v_functional' in v_def)=0 then raise exception 'Inventory add function could not be upgraded safely'; end if;
  execute v_def;

  -- STO receipt does not request or overwrite condition; it preserves the recorded condition.
  v_sig := 'public.hhd_sto_receive_devices(uuid,jsonb,text)'::regprocedure;
  select pg_get_functiondef(v_sig) into v_def;
  v_def := replace(v_def,
    $old$v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));$old$,
    $new$v_condition:=null;$new$);
  v_def := replace(v_def,
    $old$if v_scan is null or v_condition not in ('good','fair','damaged') then raise exception 'Each received device requires an IMEI/serial and physical condition'; end if;$old$,
    $new$if v_scan is null then raise exception 'Each received device requires an IMEI or serial'; end if;$new$);
  v_def := replace(v_def, $old$v_state:=case when v_condition='damaged' then 'quarantined' else 'available' end;$old$, $new$v_state:='available';$new$);
  v_def := replace(v_def, $old$physical_condition=v_condition,location_code=v_header.to_site_code$old$, $new$location_code=v_header.to_site_code$new$);
  v_def := replace(v_def, $old$v_condition,v_pos.functional_condition,p_notes,v_actor,$old$, $new$v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor,$new$);
  v_def := replace(v_def, $old$receipt_physical_condition=v_condition$old$, $new$receipt_physical_condition=v_pos.physical_condition$new$);
  execute v_def;

  -- Remove hard-coded condition eligibility checks and automatic quarantine transitions
  -- from all HOTO and custody RPCs. Structural validation and authorization remain intact.
  for v_sig in
    select p.oid::regprocedure
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f'
      and p.proname in (
        'hhd_hoto_resolve_device','hhd_hoto_record_transfer',
        'hhd_hoto_takeover_to_operations','hhd_custodian_mid_shift_swap',
        'hhd_custodian_verify_device','hhd_record_hoto_transfer',
        'hhd_return_hoto_to_primary','hhd_sto_create_transfer','hhd_sto_create_request',
        'hhd_sto_dispatch','hhd_sto_receive_device','hhd_sto_receive_devices','hhd_sto_approve',
        'hhd_custodian_mark_ready_to_deploy','hhd_custody_inventory_summary','hhd_list_shift_custody_inventory'
      )
  loop
    select pg_get_functiondef(v_sig) into v_def;
    v_def := regexp_replace(v_def,
      'if\s+v_pos\.physical_condition\s*<>\s*''good''\s+or\s+v_pos\.functional_condition\s*<>\s*''working''\s+then\s+(raise exception[^;]*;|return jsonb_build_object\([^;]*;)[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s*<>\s*''good''\s+or\s+p_functional_condition\s*<>\s*''working''\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s+not in\s*\([^)]*\)\s+or\s+p_functional_condition\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');
    v_def := replace(v_def, 'v_pos.stock_state<>''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := replace(v_def, 'v_pos.stock_state <> ''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := regexp_replace(v_def,
      'if\s+v_pos\.physical_condition\s*=\s*''unknown''\s+or\s+v_pos\.functional_condition\s*=\s*''unknown''\s+then\s+update\s+public\.device_stock_positions\s+set\s+physical_condition\s*=\s*''good'',\s*functional_condition\s*=\s*''working''[^;]*;[^;]*;\s*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'v_stock_state\s*:=\s*case\s+when\s+v_pos\.physical_condition\s*=\s*''good''\s+and\s+v_pos\.functional_condition\s*=\s*''working''\s+then\s*''available''\s+else\s*''quarantined''\s+end;',
      'v_stock_state := ''available'';', 'gi');
    v_def := regexp_replace(v_def,
      'v_stock_state\s*:=\s*case\s+when\s+p_physical_condition\s*=\s*''good''\s+and\s+p_functional_condition\s*=\s*''working''\s+then\s*''available''\s+else\s*''quarantined''\s+end;',
      'v_stock_state := ''available'';', 'gi');
    v_def := replace(v_def, 'or v_pos.physical_condition<>''good'' or v_pos.functional_condition<>''working''', '');
    v_def := replace(v_def, 'and p.physical_condition=''good'' and p.functional_condition=''working''', '');
    v_def := replace(v_def, 'or v_pos.physical_condition <> ''good'' or v_pos.functional_condition <> ''working''', '');
    v_def := replace(v_def, 'v_pos.stock_state<>''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := replace(v_def, 'v_pos.stock_state <> ''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := regexp_replace(v_def,
      'if\s+not\s*\(\s*\(\s*v_pos\.stock_state\s*=\s*''available''.*?raise exception[^;]*;\s*end if;',
      '', 'gin');
    v_def := regexp_replace(v_def, 'if\s+p_from_department\s*=\s*''operations''\s+and\s+p_to_department\s*=\s*''it''\s+and\s+v_pos\.stock_state\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;\s*end if;', '', 'gi');
    v_def := regexp_replace(v_def, 'if\s+v_pos\.owner_department\s*=\s*''operations''\s+and\s+v_pos\.stock_state\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;\s*end if;', '', 'gi');
    v_def := regexp_replace(v_def,
      'v_state\s*:=\s*case\s+when\s+v_condition\s*=\s*''damaged''\s+then\s*''quarantined''\s+else\s*''available''\s+end;',
      'v_state := ''available'';', 'gi');
    execute v_def;
  end loop;
end
$migration$;

commit;
available'$new$);
  v_def := replace(v_def, $old$values(v_serial,v_product_row.brand,v_product_row.model,'Working',$old$, $new$values(v_serial,v_product_row.brand,v_product_row.model,case when v_functional='working' then 'Working' else 'Not Working' end,$new$);
  v_def := replace(v_def, $old$v_condition,'unknown',null,null$old$, $new$v_condition,v_functional,null,null$new$);
  if position('v_functional' in v_def)=0 then raise exception 'Inventory add function could not be upgraded safely'; end if;
  execute v_def;

  -- STO receipt does not request or overwrite condition; it preserves the recorded condition.
  v_sig := 'public.hhd_sto_receive_devices(uuid,jsonb,text)'::regprocedure;
  select pg_get_functiondef(v_sig) into v_def;
  v_def := replace(v_def,
    $old$v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));$old$,
    $new$v_condition:=null;$new$);
  v_def := replace(v_def,
    $old$if v_scan is null or v_condition not in ('good','fair','damaged') then raise exception 'Each received device requires an IMEI/serial and physical condition'; end if;$old$,
    $new$if v_scan is null then raise exception 'Each received device requires an IMEI or serial'; end if;$new$);
  v_def := replace(v_def, $old$v_state:=case when v_condition='damaged' then 'quarantined' else 'available' end;$old$, $new$v_state:='available';$new$);
  v_def := replace(v_def, $old$physical_condition=v_condition,location_code=v_header.to_site_code$old$, $new$location_code=v_header.to_site_code$new$);
  v_def := replace(v_def, $old$v_condition,v_pos.functional_condition,p_notes,v_actor,$old$, $new$v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor,$new$);
  v_def := replace(v_def, $old$receipt_physical_condition=v_condition$old$, $new$receipt_physical_condition=v_pos.physical_condition$new$);
  execute v_def;

  -- Remove hard-coded condition eligibility checks and automatic quarantine transitions
  -- from all HOTO and custody RPCs. Structural validation and authorization remain intact.
  for v_sig in
    select p.oid::regprocedure
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f'
      and p.proname in (
        'hhd_hoto_resolve_device','hhd_hoto_record_transfer',
        'hhd_hoto_takeover_to_operations','hhd_custodian_mid_shift_swap',
        'hhd_custodian_verify_device','hhd_record_hoto_transfer',
        'hhd_return_hoto_to_primary','hhd_sto_create_transfer','hhd_sto_create_request',
        'hhd_sto_dispatch','hhd_sto_receive_device','hhd_sto_receive_devices','hhd_sto_approve',
        'hhd_custodian_mark_ready_to_deploy','hhd_custody_inventory_summary','hhd_list_shift_custody_inventory'
      )
  loop
    select pg_get_functiondef(v_sig) into v_def;
    v_def := regexp_replace(v_def,
      'if\s+v_pos\.physical_condition\s*<>\s*''good''\s+or\s+v_pos\.functional_condition\s*<>\s*''working''\s+then\s+(raise exception[^;]*;|return jsonb_build_object\([^;]*;)[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s*<>\s*''good''\s+or\s+p_functional_condition\s*<>\s*''working''\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s+not in\s*\([^)]*\)\s+or\s+p_functional_condition\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');
    v_def := replace(v_def, 'v_pos.stock_state<>''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := replace(v_def, 'v_pos.stock_state <> ''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := regexp_replace(v_def,
      'if\s+v_pos\.physical_condition\s*=\s*''unknown''\s+or\s+v_pos\.functional_condition\s*=\s*''unknown''\s+then\s+update\s+public\.device_stock_positions\s+set\s+physical_condition\s*=\s*''good'',\s*functional_condition\s*=\s*''working''[^;]*;[^;]*;\s*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'v_stock_state\s*:=\s*case\s+when\s+p_physical_condition\s*=\s*''good''\s+and\s+p_functional_condition\s*=\s*''working''\s+then\s*''available''\s+else\s*''quarantined''\s+end;',
      'v_stock_state := ''available'';', 'gi');
    v_def := replace(v_def, 'or v_pos.physical_condition<>''good'' or v_pos.functional_condition<>''working''', '');
    v_def := replace(v_def, 'and p.physical_condition=''good'' and p.functional_condition=''working''', '');
    v_def := replace(v_def, 'or v_pos.physical_condition <> ''good'' or v_pos.functional_condition <> ''working''', '');
    v_def := replace(v_def, 'v_pos.stock_state<>''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := replace(v_def, 'v_pos.stock_state <> ''available''', 'v_pos.stock_state not in (''available'',''quarantined'',''maintenance'')');
    v_def := regexp_replace(v_def,
      'if\s+not\s*\(\s*\(\s*v_pos\.stock_state\s*=\s*''available''.*?raise exception[^;]*;\s*end if;',
      '', 'gin');
    v_def := regexp_replace(v_def, 'if\s+p_from_department\s*=\s*''operations''\s+and\s+p_to_department\s*=\s*''it''\s+and\s+v_pos\.stock_state\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;\s*end if;', '', 'gi');
    v_def := regexp_replace(v_def, 'if\s+v_pos\.owner_department\s*=\s*''operations''\s+and\s+v_pos\.stock_state\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;\s*end if;', '', 'gi');
    v_def := regexp_replace(v_def,
      'v_state\s*:=\s*case\s+when\s+v_condition\s*=\s*''damaged''\s+then\s*''quarantined''\s+else\s*''available''\s+end;',
      'v_state := ''available'';', 'gi');
    execute v_def;
  end loop;
end
$migration$;

commit;
