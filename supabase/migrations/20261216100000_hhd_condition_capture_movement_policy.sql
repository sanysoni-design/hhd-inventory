-- HHD condition and movement policy
-- Conditions are audit attributes, not movement eligibility rules.
-- HOTO does not collect condition inputs; it preserves the condition already recorded.
-- Quarantine is reserved for an explicit functional_condition = 'not_working'.

begin;

do $migration$
declare
  v_def text;
  v_prefix text;
  v_body text;
  v_start integer;
  v_old text;
begin
  -- Inventory add: capture both condition dimensions; only explicit Non Working is quarantined.
  select pg_get_functiondef('public.hhd_inventory_add_devices(text,text,jsonb)'::regprocedure) into v_def;
  v_old := 'declare v_item jsonb; v_serial text; v_imei text; v_product uuid; v_condition text;
 v_product_row public.hhd_product_master%rowtype; v_count integer:=0; v_result jsonb:=''[]''::jsonb; v_role_ok boolean;';
  if position(v_old in v_def)=0 then raise exception 'Inventory add declaration no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'declare v_item jsonb; v_serial text; v_imei text; v_product uuid; v_condition text; v_functional text;
 v_product_row public.hhd_product_master%rowtype; v_count integer:=0; v_result jsonb:=''[]''::jsonb; v_role_ok boolean;');
  v_old := 'v_product:=(v_item->>''product_id'')::uuid; v_condition:=lower(trim(coalesce(v_item->>''physical_condition'','''')));';
  if position(v_old in v_def)=0 then raise exception 'Inventory add condition parsing no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_product:=(v_item->>''product_id'')::uuid; v_condition:=lower(trim(coalesce(v_item->>''physical_condition'',''unknown''))); v_functional:=lower(trim(coalesce(v_item->>''functional_condition'',''unknown'')));');
  v_old := 'if v_condition not in (''good'',''fair'',''damaged'') then raise exception ''Physical condition must be Good, Fair or Damaged''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Inventory add physical validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'if v_condition not in (''good'',''fair'',''damaged'',''unknown'') then raise exception ''Invalid physical condition''; end if; if v_functional not in (''working'',''not_working'',''unknown'') then raise exception ''Invalid functional condition''; end if;');
  v_old := 'values(v_serial,v_product_row.brand,v_product_row.model,''Working'',';
  if position(v_old in v_def)=0 then raise exception 'Inventory add device master insert no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'values(v_serial,v_product_row.brand,v_product_row.model,case when v_functional=''not_working'' then ''Not Working'' else ''Working'' end,');
  v_old := 'values(v_serial,p_site_code,p_owner_department,case when v_condition=''damaged'' then ''quarantined'' else ''available'' end,';
  if position(v_old in v_def)=0 then raise exception 'Inventory add stock state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'values(v_serial,p_site_code,p_owner_department,case when v_functional=''not_working'' then ''quarantined'' else ''available'' end,');
  v_old := 'v_condition,''unknown'',null,null,p_site_code,';
  if position(v_old in v_def)=0 then raise exception 'Inventory add condition values no longer match live definition'; end if;
  v_def := replace(v_def,v_old,'v_condition,v_functional,null,null,p_site_code,');
  execute v_def;

  -- Legacy HOTO-to-IT RPC: retain signature for client compatibility, ignore condition inputs.
  select pg_get_functiondef('public.hhd_hoto_takeover_to_it(text,text,text,date,text,text,text)'::regprocedure) into v_def;
  v_old := '  if p_physical_condition not in (''good'',''damaged'') or p_functional_condition not in (''working'',''not_working'') then
    raise exception ''Select a valid physical and functional condition'';
  end if;
';
  if position(v_old in v_def)=0 then raise exception 'HOTO-to-IT validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'');
  v_old := 'v_stock_state := case when p_physical_condition=''good'' and p_functional_condition=''working'' then ''available'' else ''quarantined'' end;';
  if position(v_old in v_def)=0 then raise exception 'HOTO-to-IT stock-state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_stock_state := case when v_pos.functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  v_old := '      physical_condition=p_physical_condition,functional_condition=p_functional_condition,';
  if position(v_old in v_def)=0 then raise exception 'HOTO-to-IT position update no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'');
  v_def := replace(v_def,'p_physical_condition,p_functional_condition','v_pos.physical_condition,v_pos.functional_condition');
  v_def := replace(v_def,'''physical_condition'',p_physical_condition,''functional_condition'',p_functional_condition','''physical_condition'',v_pos.physical_condition,''functional_condition'',v_pos.functional_condition');
  execute v_def;

  -- Operations HOTO preserves condition values and never asks for a new assessment.
  select pg_get_functiondef('public.hhd_hoto_takeover_to_operations(text,text,text,date,text,text,text)'::regprocedure) into v_def;
  v_old := 'v_stock_state:=''available'';';
  if position(v_old in v_def)=0 then raise exception 'Operations HOTO state assignment no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_stock_state:=case when v_pos.functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  execute v_def;

  -- Custodian release: only explicit Non Working quarantines.
  select pg_get_functiondef('public.hhd_release_virtual_custodian_assignment(text,text,text,text)'::regprocedure) into v_def;
  v_old := 'v_state:=case when p_physical_condition=''good'' and p_functional_condition=''working''
                then ''available'' else ''quarantined'' end;';
  if position(v_old in v_def)=0 then raise exception 'Virtual custodian release state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_state:=case when p_functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  execute v_def;

  -- Employee return: physical damage alone does not quarantine.
  select pg_get_functiondef('public.hhd_return_assigned_device(text,text,text,text)'::regprocedure) into v_def;
  v_old := 'v_new_state := case when p_physical_condition=''good'' and p_functional_condition=''working'' then ''available'' else ''quarantined'' end;';
  if position(v_old in v_def)=0 then raise exception 'Employee return state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_new_state := case when p_functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  execute v_def;

  -- STO request: condition-independent eligibility, retaining structural and authorization checks.
  select pg_get_functiondef('public.hhd_sto_create_request(text,text,text,text[],text)'::regprocedure) into v_def;
  v_old := '       or not (
         (v_pos.stock_state=''available'' and v_pos.physical_condition=''good'' and v_pos.functional_condition=''working'')
         or (p_to_department=''it'' and v_pos.stock_state in (''quarantined'',''maintenance'')
             and (v_pos.damage_report_id is not null or v_pos.physical_condition=''damaged''
                  or v_pos.functional_condition=''not_working''))
       ) then
      raise exception ''Device % must be unheld Operations stock. Site IT repair transfer accepts quarantined/damaged HHDs only.'',v_serial;';
  if position(v_old in v_def)=0 then raise exception 'STO request eligibility block no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'       or v_pos.stock_state not in (''available'',''quarantined'',''maintenance'') then
      raise exception ''Device % must be unheld Operations stock in an active inventory state.'',v_serial;');
  execute v_def;

  -- STO dispatch repeats eligibility checks.
  select pg_get_functiondef('public.hhd_sto_dispatch(uuid,text)'::regprocedure) into v_def;
  v_old := '       or not (
         (v_pos.stock_state=''available'' and v_pos.physical_condition=''good'' and v_pos.functional_condition=''working'')
         or (v_header.to_department=''it'' and v_pos.stock_state in (''quarantined'',''maintenance'')
             and (v_pos.damage_report_id is not null or v_pos.physical_condition=''damaged''
                  or v_pos.functional_condition=''not_working''))
       ) then
      raise exception ''Device % is no longer eligible for this Operations STO. Dispatch cancelled.'',v_line.device_serial;';
  if position(v_old in v_def)=0 then raise exception 'STO dispatch eligibility block no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'       or v_pos.stock_state not in (''available'',''quarantined'',''maintenance'') then
      raise exception ''Device % is no longer in an active Operations inventory state. Dispatch cancelled.'',v_line.device_serial;');
  execute v_def;

  -- Single STO receipt retains condition values and quarantines only explicit Non Working.
  select pg_get_functiondef('public.hhd_sto_receive_device(uuid,text,text,text)'::regprocedure) into v_def;
  v_old := 'v_stock_state:=case when v_pos.physical_condition=''good'' and v_pos.functional_condition=''working''
                      then ''available'' else ''quarantined'' end;';
  if position(v_old in v_def)=0 then raise exception 'Single STO receipt state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'v_stock_state:=case when v_pos.functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  execute v_def;

  -- Bulk STO receipt does not request or overwrite condition; it preserves the recorded values.
  select pg_get_functiondef('public.hhd_sto_receive_devices(uuid,jsonb,text)'::regprocedure) into v_def;
  v_old := '   v_condition:=lower(trim(coalesce(v_item->>''physical_condition'','''')));
   if v_scan is null or v_condition not in (''good'',''fair'',''damaged'') then raise exception ''Each received device requires an IMEI/serial and physical condition''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Bulk STO receipt input validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'   if v_scan is null then raise exception ''Each received device requires an IMEI or serial''; end if;');
  v_old := '   v_state:=case when v_condition=''damaged'' then ''quarantined'' else ''available'' end;';
  if position(v_old in v_def)=0 then raise exception 'Bulk STO receipt state expression no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'   v_state:=case when v_pos.functional_condition=''not_working'' then ''quarantined'' else ''available'' end;');
  v_old := '     physical_condition=v_condition,location_code=v_header.to_site_code,';
  if position(v_old in v_def)=0 then raise exception 'Bulk STO receipt condition update no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'     location_code=v_header.to_site_code,');
  v_old := '     v_condition,v_pos.functional_condition,p_notes,v_actor,';
  if position(v_old in v_def)=0 then raise exception 'Bulk STO receipt ledger condition values no longer match live definition'; end if;
  v_def := replace(v_def,v_old,'     v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor,');
  v_old := '     received_notes=nullif(trim(p_notes),''''),receipt_physical_condition=v_condition where id=v_line.id;';
  if position(v_old in v_def)=0 then raise exception 'Bulk STO receipt line condition snapshot no longer matches live definition'; end if;
  v_def := replace(v_def,'     received_notes=nullif(trim(p_notes),''''),receipt_physical_condition=v_condition where id=v_line.id;','     received_notes=nullif(trim(p_notes),''''),receipt_physical_condition=v_pos.physical_condition where id=v_line.id;');
  v_def := replace(v_def,'''receipt_condition'',v_condition','''receipt_condition'',v_pos.physical_condition');
  v_def := replace(v_def,'''condition_mismatch'',v_line.dispatch_physical_condition is distinct from v_condition','''condition_mismatch'',v_line.dispatch_physical_condition is distinct from v_pos.physical_condition');
  v_old := '     "Status"=''Working'' where "Serial"=v_serial;';
  if position(v_old in v_def)=0 then raise exception 'Bulk receipt device status update no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'     "Status"=case when v_pos.functional_condition=''not_working'' then ''Not Working'' else "Status" end where "Serial"=v_serial;');
  v_def := replace(v_def,'v_condition,v_pos.functional_condition,p_notes,v_actor','v_pos.physical_condition,v_pos.functional_condition,p_notes,v_actor');
  execute v_def;

  -- Damage reporting/quarantine is reserved for explicit Non Working.
  select pg_get_functiondef('public.hhd_custodian_report_damage(text,text,text,text,text,text)'::regprocedure) into v_def;
  v_old := '  if p_physical_condition=''good'' and p_functional_condition=''working'' then
    raise exception ''Select damaged or non-working condition before moving an HHD to Damage Inventory'';
  end if;';
  if position(v_old in v_def)=0 then raise exception 'Damage report condition guard no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,'  if p_functional_condition is distinct from ''not_working'' then
    raise exception ''Quarantine is permitted only when functional condition is explicitly Non Working'';
  end if;');
  execute v_def;

  -- Central guard for any direct insert/update of stock position.
  create or replace function public.hhd_enforce_functional_quarantine_policy()
  returns trigger
  language plpgsql
  security definer
  set search_path to 'public','auth','pg_temp'
  as $function$
  begin
    if new.stock_state in ('available','quarantined') then
      if new.functional_condition='not_working' then
        new.stock_state:='quarantined';
      elsif new.stock_state='quarantined' then
        new.stock_state:='available';
      end if;
    end if;
    return new;
  end;
  $function$;

  drop trigger if exists hhd_enforce_functional_quarantine_policy on public.device_stock_positions;
  create trigger hhd_enforce_functional_quarantine_policy
    before insert or update of stock_state,functional_condition,owner_department
    on public.device_stock_positions
    for each row execute function public.hhd_enforce_functional_quarantine_policy();

  -- Admin reconciliation must follow the same policy.
  select pg_get_functiondef('public.hhd_admin_reconcile_device_position(text,text,text,text,text,text,text)'::regprocedure) into v_def;
  v_old := '  if p_physical_condition not in (''good'',''damaged'',''unknown'') or p_functional_condition not in (''working'',''not_working'',''unknown'') then raise exception ''Invalid device condition''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Admin single reconciliation validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,v_old || E'\n  if p_stock_state in (''available'',''quarantined'') then p_stock_state:=case when p_functional_condition=''not_working'' then ''quarantined'' else ''available'' end; end if;');
  execute v_def;

  select pg_get_functiondef('public.hhd_admin_reconcile_device_positions(jsonb,text)'::regprocedure) into v_def;
  v_old := '    if v_physical not in (''good'',''damaged'',''unknown'') or v_functional not in (''working'',''not_working'',''unknown'') then raise exception ''Invalid condition for %'',v_serial; end if;';
  if position(v_old in v_def)=0 then raise exception 'Admin batch reconciliation validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,v_old || E'\n    if v_state in (''available'',''quarantined'') then v_state:=case when v_functional=''not_working'' then ''quarantined'' else ''available'' end; end if;');
  execute v_def;

  select pg_get_functiondef('public.hhd_admin_reconcile_device_positions_with_results(jsonb,text)'::regprocedure) into v_def;
  v_old := '      if v_physical not in (''good'',''damaged'',''unknown'') or v_functional not in (''working'',''not_working'',''unknown'') then
        raise exception ''Invalid physical or functional condition'';
      end if;';
  if position(v_old in v_def)=0 then raise exception 'Admin batch-with-results validation no longer matches live definition'; end if;
  v_def := replace(v_def,v_old,v_old || E'\n      if v_state in (''available'',''quarantined'') then v_state:=case when v_functional=''not_working'' then ''quarantined'' else ''available'' end; end if;');
  execute v_def;
end
$migration$;

  -- The current frontend uses hhd_hoto_record_transfer for initial GC/TL handover.
  -- Keep its legacy condition parameters for RPC compatibility, but ignore them and
  -- persist the device's already-recorded condition values throughout HOTO.
  select pg_get_functiondef(
    'public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text,text)'::regprocedure
  ) into v_def;
  v_old := 'p_physical_condition';
  if position(v_old in v_def)=0 then raise exception 'HOTO record-transfer physical condition parameter not found'; end if;
  v_old := 'p_functional_condition';
  if position(v_old in v_def)=0 then raise exception 'HOTO record-transfer functional condition parameter not found'; end if;
  v_start := strpos(v_def, 'AS $function
);
  if v_start=0 then raise exception 'HOTO record-transfer function body not found'; end if;
  v_prefix := left(v_def, v_start + length('AS $function
) - 1);
  v_body := substr(v_def, v_start + length('AS $function
));
  if position('p_physical_condition' in v_body)=0 or position('p_functional_condition' in v_body)=0 then
    raise exception 'HOTO record-transfer condition writes no longer match expected live definition';
  end if;
  v_body := replace(v_body, 'p_physical_condition', 'v_pos.physical_condition');
  v_body := replace(v_body, 'p_functional_condition', 'v_pos.functional_condition');
  execute v_prefix || v_body;

commit;
