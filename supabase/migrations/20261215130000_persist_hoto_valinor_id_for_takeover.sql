-- Persist both identifiers captured at HOTO so takeover can verify directly against
-- the holder recorded at deployment, without consulting the live HR master.
alter table public.hoto_transactions
  add column if not exists to_holder_valinor_id text;

do $migration$
declare v_def text; v_old text;
begin
  select pg_get_functiondef('public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text)'::regprocedure) into v_def;
  v_def := replace(v_def,'p_override_reason text DEFAULT NULL::text)','p_override_reason text DEFAULT NULL::text, p_valinor_id text DEFAULT NULL::text)');
  if v_def not like '%p_valinor_id text DEFAULT NULL::text%' then raise exception 'Could not extend HOTO transfer function signature'; end if;
  v_old := 'from_holder_name,to_holder_name,worker_validation_source,manual_override_reason,';
  if position(v_old in v_def)=0 then raise exception 'HOTO holder column insertion point not found'; end if;
  v_def := replace(v_def,v_old,'from_holder_name,to_holder_name,to_holder_valinor_id,worker_validation_source,manual_override_reason,');
  v_old := 'v_worker_name,v_validation_source,';
  if position(v_old in v_def)=0 then raise exception 'HOTO holder value insertion point not found'; end if;
  v_def := replace(v_def,v_old,'v_worker_name,nullif(trim(p_valinor_id),''''),v_validation_source,');
  execute v_def;
end
$migration$;

do $migration$
declare v_def text; v_old text;
begin
  select pg_get_functiondef('public.hhd_hoto_resolve_device(text,text,text)'::regprocedure) into v_def;
  v_old := $old$        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),
        'worker_type',v_worker_type) end
$old$;
  if position(v_old in v_def)=0 then raise exception 'Current holder JSON insertion point not found'; end if;
  v_def := replace(v_def,v_old,$new$        'employee_name',coalesce(v_holder_name,v_pos.current_holder_employee_id),
        'valinor_id',v_last_hoto.to_holder_valinor_id,
        'worker_type',v_worker_type) end
$new$);
  execute v_def;
end
$migration$;

grant execute on function public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text,text) to authenticated;
