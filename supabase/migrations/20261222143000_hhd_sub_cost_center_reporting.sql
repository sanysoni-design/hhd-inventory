alter table public.gc_master add column if not exists "SubCostCenter" text;
comment on column public.gc_master."SubCostCenter" is 'Sub Cost center from the GC-TL Data source tab, matched by Valinor ID.';

do $migration$
declare v_def text; v_old text;
begin
  select pg_get_functiondef('public.hhd_list_hoto_transactions(text,integer)'::regprocedure) into v_def;
  v_old := 'to_holder_name,to_holder_valinor_id,scanned_id,effective_valinor_id,offroll_worker_type';
  if position(v_old in v_def)=0 then raise exception 'HOTO list identity select fields not found'; end if;
  v_def := replace(v_def,v_old,
    'to_holder_name,to_holder_valinor_id,scanned_id,effective_valinor_id,' ||
    '(select max(gm."SubCostCenter") from public.gc_master gm where upper(trim(gm."Valinor"))=upper(trim(h.scanned_id))) as sub_cost_center,' ||
    '(select max(pm.department) from public.hhd_process_mappings pm where pm.source_tab=''Tauru Departments'' and pm.is_active=true and upper(trim(pm.valinor_id))=upper(trim(h.scanned_id))) as process,' ||
    'offroll_worker_type');
  -- The function's inner query must alias hoto_transactions as h.
  v_def := replace(v_def,'from public.hoto_transactions','from public.hoto_transactions h');
  execute v_def;
end
$migration$;

do $migration$
declare v_def text; v_old text;
begin
  select pg_get_functiondef('public.hhd_process_wise_deployment_report(text,date,date,text,text,text)'::regprocedure) into v_def;
  v_old := 'nullif(trim(h.scanned_id),'''') as event_valinor_id,';
  if position(v_old in v_def)=0 then raise exception 'Process report scanned identity expression not found'; end if;
  v_def := replace(v_def,v_old,
    'nullif(trim(h.scanned_id),'''') as event_valinor_id,' ||
    '(select max(gm."SubCostCenter") from public.gc_master gm where upper(trim(gm."Valinor"))=upper(trim(h.scanned_id))) as event_sub_cost_center,');

  v_old := 'nullif(trim(ph.scanned_id),'''') as event_valinor_id';
  if position(v_old in v_def)=0 then raise exception 'Previous handover scan expression not found'; end if;
  v_def := replace(v_def,v_old,
    'nullif(trim(ph.scanned_id),'''') as event_valinor_id,' ||
    '(select max(gm."SubCostCenter") from public.gc_master gm where upper(trim(gm."Valinor"))=upper(trim(ph.scanned_id))) as event_sub_cost_center');

  v_old := 'case when e.is_takeover then prev.scanned_id else e.scanned_id end as report_scanned_id,';
  if position(v_old in v_def)=0 then raise exception 'Report scanned ID projection not found'; end if;
  v_def := replace(v_def,v_old,
    v_old ||
    'case when e.is_takeover then prev.event_sub_cost_center else e.event_sub_cost_center end as report_sub_cost_center,');

  v_old := 'report_valinor_id as valinor_id,report_department as department,report_central_status as central_status,';
  if position(v_old in v_def)=0 then raise exception 'Holder aggregation projection not found'; end if;
  v_def := replace(v_def,v_old,
    'report_valinor_id as valinor_id,report_sub_cost_center as sub_cost_center,report_department as department,report_central_status as central_status,');

  v_old := 'group by report_holder_name,report_holder_employee_id,report_valinor_id,report_department,report_central_status';
  if position(v_old in v_def)=0 then raise exception 'Holder aggregation group not found'; end if;
  v_def := replace(v_def,
    v_old,
    'group by report_holder_name,report_holder_employee_id,report_valinor_id,report_sub_cost_center,report_department,report_central_status');

  v_old := '''scanned_id'',e.report_scanned_id,''effective_valinor_id'',e.report_scanned_id,''valinor_id'',e.report_valinor_id,''department'',e.report_department,';
  if position(v_old in v_def)=0 then raise exception 'Transaction JSON identity output not found'; end if;
  v_def := replace(v_def,v_old,
    '''scanned_id'',e.report_scanned_id,''effective_valinor_id'',e.report_scanned_id,''valinor_id'',e.report_valinor_id,''sub_cost_center'',e.report_sub_cost_center,''department'',e.report_department,');

  execute v_def;
end
$migration$;