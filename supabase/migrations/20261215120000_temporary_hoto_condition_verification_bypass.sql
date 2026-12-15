-- Temporary HOTO bypass: do not block handover or mid-shift swap based on physical/functional
-- condition or missing Custodian verification. Preserve the actual recorded condition values.
do $migration$
declare v_def text; v_old text;
begin
  select pg_get_functiondef('public.hhd_hoto_resolve_device(text,text,text)'::regprocedure) into v_def;
  v_old := $old$    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be handed to a GC / TL.');
    end if;
$old$;
  if position(v_old in v_def)=0 then raise exception 'HOTO resolver condition gate not found'; end if;
  v_def:=replace(v_def,v_old,'');
  v_old := $old$    if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then
      return jsonb_build_object('valid',false,'reason','Damaged or non-working HHD cannot be transferred to another GC / TL.');
    end if;
$old$;
  if position(v_old in v_def)=0 then raise exception 'Mid-shift condition gate not found'; end if;
  v_def:=replace(v_def,v_old,'');
  execute v_def;

  select pg_get_functiondef('public.hhd_hoto_record_transfer(text,text,text,text,date,text,text,text,text,boolean,text,text,text)'::regprocedure) into v_def;
  v_old := $old$  if p_physical_condition<>'good' or p_functional_condition<>'working' then
    raise exception 'Only Good + Working HHDs can be handed to a GC/TL';
  end if;
$old$;
  if position(v_old in v_def)=0 then raise exception 'HOTO input condition gate not found'; end if;
  v_def:=replace(v_def,v_old,'');
  v_old := $old$  if v_pos.physical_condition<>'good' or v_pos.functional_condition<>'working' then raise exception 'Damaged or non-working HHD cannot be deployed'; end if;
$old$;
  if position(v_old in v_def)=0 then raise exception 'Stored condition gate not found'; end if;
  v_def:=replace(v_def,v_old,'');
  v_old := $old$  if v_pos.verification_status<>'verified' or v_pos.last_verification_id is null then
    raise exception 'Custodian physical verification is required before HOTO';
  end if;
  select * into v_verification from public.hhd_device_verifications
  where id=v_pos.last_verification_id and device_serial=v_serial and cycle_number=v_pos.verification_cycle;
  if not found then raise exception 'Current HHD operating cycle has no valid Custodian verification'; end if;
$old$;
  if position(v_old in v_def)=0 then raise exception 'Custodian verification gate not found'; end if;
  v_def:=replace(v_def,v_old,'  v_verification.id := null;'||chr(10));
  v_old := $old$'hoto',v_hoto_id::text,'good','working',
$old$;
  if position(v_old in v_def)=0 then raise exception 'Custody event condition mapping not found'; end if;
  v_def:=replace(v_def,$old$'hoto',v_hoto_id::text,'good','working',$old$,$new$'hoto',v_hoto_id::text,p_physical_condition,p_functional_condition,$new$);
  v_old := $old$'hoto',v_hoto_id::text,
    'good','working',p_notes,v_actor,$old$;
  if position(v_old in v_def)=0 then raise exception 'Movement ledger condition mapping not found'; end if;
  v_def:=replace(v_def,v_old,$new$'hoto',v_hoto_id::text,
    p_physical_condition,p_functional_condition,p_notes,v_actor,$new$);
  v_old := $old$'operations',null,'offroll',v_worker_id,v_worker_type,'good','working',
$old$;
  if position(v_old in v_def)=0 then raise exception 'HOTO transaction condition mapping not found'; end if;
  v_def:=replace(v_def,v_old,$new$'operations',null,'offroll',v_worker_id,v_worker_type,p_physical_condition,p_functional_condition,
$new$);
  execute v_def;
end
$migration$;

alter table public.hoto_transactions drop constraint if exists hoto_transactions_physical_condition_check;
alter table public.hoto_transactions add constraint hoto_transactions_physical_condition_check check (physical_condition = any (array['good','damaged','unknown']::text[]));
alter table public.hoto_transactions drop constraint if exists hoto_transactions_functional_condition_check;
alter table public.hoto_transactions add constraint hoto_transactions_functional_condition_check check (functional_condition = any (array['working','not_working','unknown']::text[]));
