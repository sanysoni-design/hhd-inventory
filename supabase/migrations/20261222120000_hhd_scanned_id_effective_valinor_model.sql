-- Capture the exact GC/TL identifier scanned at HOTO and make it the
-- effective Valinor ID. Employee ID and official HR Valinor ID remain separate.
alter table public.hoto_transactions
  add column if not exists scanned_id text,
  add column if not exists effective_valinor_id text;

comment on column public.hoto_transactions.scanned_id is
  'Exact GC/TL identifier captured by the Asset Manager during handover; retained even when no master record matches.';
comment on column public.hoto_transactions.effective_valinor_id is
  'Reporting identity; for new HOTO records this is always exactly equal to scanned_id.';

-- Extend the existing 14-argument HOTO RPC without changing the meaning of
-- Employee ID or the official HR Valinor ID.
do $migration$
declare
  v_def text;
  v_old text;
begin
  select pg_get_functiondef(
    'public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text,text)'::regprocedure
  ) into v_def;

  v_def := replace(
    v_def,
    'p_valinor_id text DEFAULT NULL::text)',
    'p_valinor_id text DEFAULT NULL::text, p_scanned_id text DEFAULT NULL::text)'
  );
  if v_def not like '%p_scanned_id text DEFAULT NULL::text%' then
    raise exception 'Could not extend HOTO RPC with p_scanned_id';
  end if;

  v_old := 'to_holder_name,to_holder_valinor_id,worker_validation_source';
  if position(v_old in v_def)=0 then
    raise exception 'HOTO insert column location not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'to_holder_name,to_holder_valinor_id,scanned_id,effective_valinor_id,worker_validation_source'
  );

  v_old := 'v_worker_name,nullif(trim(p_valinor_id),''''),v_validation_source';
  if position(v_old in v_def)=0 then
    raise exception 'HOTO insert value location not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'v_worker_name,nullif(trim(p_valinor_id),''''),nullif(trim(coalesce(p_scanned_id,p_offroll_employee_id)),''''),nullif(trim(coalesce(p_scanned_id,p_offroll_employee_id)),''''),v_validation_source'
  );

  execute v_def;
end
$migration$;

grant execute on function public.hhd_hoto_record_transfer(
  text,text,text,text,date,text,text,text,text,boolean,text,text,text,text,text
) to authenticated;

-- Ensure the HOTO history RPC returns both fields to dashboards and exports.
do $migration$
declare
  v_def text;
  v_old text;
begin
  select pg_get_functiondef('public.hhd_list_hoto_transactions(text,integer)'::regprocedure) into v_def;
  v_old := 'to_holder_name,offroll_worker_type,physical_condition';
  if position(v_old in v_def)=0 then
    raise exception 'HOTO history select insertion point not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'to_holder_name,to_holder_valinor_id,scanned_id,effective_valinor_id,offroll_worker_type,physical_condition'
  );
  execute v_def;
end
$migration$;

-- Use the scanned identifier as the key for Tauru Departments attribution.
-- Takeover inherits the original handover scan because the holder scan is a
-- verification event, not a new deployment identity.
do $migration$
declare
  v_def text;
  v_old text;
begin
  select pg_get_functiondef(
    'public.hhd_process_wise_deployment_report(text,date,date,text,text,text)'::regprocedure
  ) into v_def;

  v_old := 'coalesce(nullif(trim(h.to_holder_valinor_id),''''),wv.valinor_id) as event_valinor_id,';
  if position(v_old in v_def)=0 then
    raise exception 'Process report event identity expression not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'nullif(trim(h.scanned_id),'''') as event_valinor_id,'
  );

  v_old := 'ph.process_snapshot,ph.process_valinor_id,ph.process_mapping_source_tab,';
  if position(v_old in v_def)=0 then
    raise exception 'Process report previous handover fields not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'ph.process_snapshot,ph.process_valinor_id,ph.process_mapping_source_tab,ph.scanned_id,ph.effective_valinor_id,'
  );

  v_old := 'coalesce(nullif(trim(ph.to_holder_valinor_id),''''),pwv.valinor_id) as event_valinor_id';
  if position(v_old in v_def)=0 then
    raise exception 'Previous handover identity expression not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'nullif(trim(ph.scanned_id),'''') as event_valinor_id'
  );

  v_old := 'coalesce(nullif(e.process_valinor_id,''''),nullif(prev.process_valinor_id,''''),prev.event_valinor_id)';
  if position(v_old in v_def)=0 then
    raise exception 'Takeover effective identity expression not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'prev.event_valinor_id'
  );

  v_old := 'coalesce(nullif(e.process_valinor_id,''''),e.event_valinor_id)';
  if position(v_old in v_def)=0 then
    raise exception 'Handover effective identity expression not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    'coalesce(nullif(e.scanned_id,''''),e.event_valinor_id)'
  );

  -- Current holder stock attribution must use the scan captured at its latest
  -- handover, not a Valinor ID inferred from Employee ID.
  v_old := 'w.valinor_id,m.department,m.central_status,m.source_tab';
  if position(v_old in v_def)=0 then raise exception 'Current stock identity projection not found'; end if;
  v_def := replace(v_def,v_old,'last_scan.scanned_id as valinor_id,m.department,m.central_status,m.source_tab');

  v_old := 'left join mapped m on upper(trim(m.valinor_id))=upper(trim(w.valinor_id))';
  if position(v_old in v_def)=0 then raise exception 'Current stock mapping join not found'; end if;
  v_def := replace(v_def,v_old,
    'left join lateral (select ht.scanned_id from public.hoto_transactions ht where ht.site_code=d.site_code and ht.device_serial=d.device_serial and ht.to_holder_type=''offroll'' order by ht.performed_at desc,ht.id desc limit 1) last_scan on true left join mapped m on upper(trim(m.valinor_id))=upper(trim(last_scan.scanned_id))');

    v_old := 'end as report_valinor_id,';
  if position(v_old in v_def)=0 then raise exception 'Process report scanned ID insertion point not found'; end if;
  v_def := replace(v_def,v_old,'end as report_valinor_id, case when e.is_takeover then prev.scanned_id else e.scanned_id end as report_scanned_id,');

  v_old := '''valinor_id'',e.report_valinor_id,';
  if position(v_old in v_def)=0 then
    raise exception 'Process report output Valinor field not found';
  end if;
  v_def := replace(
    v_def,
    v_old,
    '''scanned_id'',e.report_scanned_id,''effective_valinor_id'',e.report_scanned_id,''valinor_id'',e.report_valinor_id,'
  );

  execute v_def;
end
$migration$;

comment on function public.hhd_process_wise_deployment_report(text,date,date,text,text,text) is
  'Process-wise HHD report. For new HOTO transactions, scanned_id is the authoritative identity and Tauru Departments is matched directly by that ID.';
