-- HHD condition capture and movement policy
-- Conditions are descriptive audit data. They do not decide whether an HHD can move,
-- be deployed, be received, or be collected. Quarantine remains an explicit damage action.
begin;

do $migration$
declare
  v_def text;
  v_sig regprocedure;
  v_old text;
  v_new text;
begin
  -- Inventory creation: require both condition dimensions, persist both, and never
  -- infer quarantine from condition. "bad" is stored in the existing "damaged" enum.
  v_sig := 'public.hhd_inventory_add_devices(text,text,jsonb)'::regprocedure;
  select pg_get_functiondef(v_sig) into v_def;
  v_def := replace(v_def, 'v_product_row public.hhd_product_master%rowtype; v_count integer:=0;', 'v_product_row public.hhd_product_master%rowtype; v_functional text; v_count integer:=0;');
  v_def := replace(v_def, "v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));", "v_condition:=lower(trim(coalesce(v_item->>'physical_condition',''))); v_functional:=lower(trim(coalesce(v_item->>'functional_condition','')));");
  v_def := replace(v_def, "if v_condition not in ('good','fair','damaged') then raise exception 'Physical condition must be Good, Fair or Damaged'; end if;", "if v_condition not in ('good','damaged') then raise exception 'Physical condition must be Good or Bad'; end if; if v_functional not in ('working','not_working') then raise exception 'Functional condition must be Working or Non Working'; end if;");
  v_def := replace(v_def, "case when v_condition='damaged' then 'quarantined' else 'available' end", "'available'");
  v_def := replace(v_def, "v_condition,'unknown',null,null", "v_condition,v_functional,null,null");
  if position('v_functional' in v_def)=0 then raise exception 'Inventory add function could not be upgraded safely'; end if;
  execute v_def;

  -- STO receipt: no condition prompt, no condition-based movement restriction,
  -- preserve the condition already stored against the HHD.
  v_sig := 'public.hhd_sto_receive_devices(uuid,jsonb,text)'::regprocedure;
  select pg_get_functiondef(v_sig) into v_def;
  v_def := replace(v_def, "v_condition:=lower(trim(coalesce(v_item->>'physical_condition','')));", "v_condition:=null;");
  v_def := replace(v_def, "if v_scan is null or v_condition not in ('good','fair','damaged') then raise exception 'Each received device requires an IMEI/serial and physical condition'; end if;", "if v_scan is null then raise exception 'Each received device requires an IMEI or serial'; end if;");
  v_def := replace(v_def, "v_state:=case when v_condition='damaged' then 'quarantined' else 'available' end;", "v_state:='available';");
  v_def := replace(v_def, "physical_condition=v_condition,location_code=v_header.to_site_code", "location_code=v_header.to_site_code");
  v_def := replace(v_def, "v_condition,v_pos.functional_condition,p_notes,v_actor,", "v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor,");
  v_def := replace(v_def, "receipt_physical_condition=v_condition", "receipt_physical_condition=v_pos.physical_condition");
  execute v_def;

  -- Apply the same rule across HOTO, takeover, verification and custody RPCs:
  -- remove condition-based blockers and remove automatic quarantine assignment.
  for v_sig in
    select p.oid::regprocedure
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f'
      and p.proname in (
        'hhd_hoto_resolve_device','hhd_hoto_record_transfer',
        'hhd_hoto_takeover_to_operations','hhd_custodian_mid_shift_swap',
        'hhd_custodian_verify_device','hhd_record_hoto_transfer',
        'hhd_return_hoto_to_primary'
      )
  loop
    select pg_get_functiondef(v_sig) into v_def;

    -- Remove direct condition-based rejection blocks, regardless of whitespace.
    v_def := regexp_replace(v_def,
      'if\s+v_pos\.physical_condition\s*<>\s*''good''\s+or\s+v_pos\.functional_condition\s*<>\s*''working''\s+then\s+(raise exception[^;]*;|return jsonb_build_object\([^;]*;)[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s*<>\s*''good''\s+or\s+p_functional_condition\s*<>\s*''working''\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');
    v_def := regexp_replace(v_def,
      'if\s+p_physical_condition\s+not in\s*\([^)]*\)\s+or\s+p_functional_condition\s+not in\s*\([^)]*\)\s+then\s+raise exception[^;]*;[[:space:]]*end if;',
      '', 'gi');

    v_def := regexp_replace(v_def,
      'v_stock_state\s*:=\s*case\s+when\s+p_physical_condition\s*=\s*''good''\s+and\s+p_functional_condition\s*=\s*''working''\s+then\s*''available''\s+else\s*''quarantined''\s+end;',
      'v_stock_state := ''available'';', 'gi');
    v_def := regexp_replace(v_def,
      'v_state\s*:=\s*case\s+when\s+v_condition\s*=\s*''damaged''\s+then\s*''quarantined''\s+else\s*''available''\s+end;',
      'v_state := ''available'';', 'gi');

    execute v_def;
  end loop;
end
$migration$;

commit;
