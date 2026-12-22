do $migration$
declare
  v_def text;
  v_old text;
begin
  select pg_get_functiondef('public.hhd_list_hoto_transactions(text,integer)'::regprocedure)
    into v_def;

  v_old := '(select max(gm."SubCostCenter") from public.gc_master gm where upper(trim(gm."Valinor"))=upper(trim(h.scanned_id))) as sub_cost_center';
  if position(v_old in v_def)=0 then
    raise exception 'Sub Cost Center lookup expression not found';
  end if;
  v_def := replace(v_def, v_old,
    '(select max(gm."SubCostCenter") from public.gc_master gm ' ||
    'where upper(trim(gm."Valinor"))=upper(trim(coalesce(nullif(h.scanned_id,'''') ,' ||
    '(select gm_id."Valinor" from public.gc_master gm_id where upper(trim(gm_id."EmployeeID"))=upper(trim(case when lower(h.transaction_type)=''handover'' then h.to_holder_employee_id else h.from_holder_employee_id end)) limit 1))))) as sub_cost_center');

  v_old := '(select max(pm.department) from public.hhd_process_mappings pm where pm.source_tab=''Tauru Departments'' and pm.is_active=true and upper(trim(pm.valinor_id))=upper(trim(h.scanned_id))) as process';
  if position(v_old in v_def)=0 then
    raise exception 'Process lookup expression not found';
  end if;
  v_def := replace(v_def, v_old,
    '(select max(pm.department) from public.hhd_process_mappings pm ' ||
    'where pm.source_tab=''Tauru Departments'' and pm.is_active=true ' ||
    'and upper(trim(pm.valinor_id))=upper(trim(coalesce(nullif(h.scanned_id,'''') ,' ||
    '(select gm_id."Valinor" from public.gc_master gm_id where upper(trim(gm_id."EmployeeID"))=upper(trim(case when lower(h.transaction_type)=''handover'' then h.to_holder_employee_id else h.from_holder_employee_id end)) limit 1))))) as process');

  execute v_def;
end
$migration$;