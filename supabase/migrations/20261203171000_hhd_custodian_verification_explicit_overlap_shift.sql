do $migration$
declare
  v_def text;
  v_old text := $old$    -- For an Asset Manager return, inherit the previous deployment shift when it is
    -- still active. For a new STO receipt (no previous shift), the Custodian must choose.
    if coalesce(v_pos.previous_deployment_shift_code,'')<>'' and exists(
      select 1 from jsonb_array_elements(v_active) x
      where x->>'code'=v_pos.previous_deployment_shift_code
    ) then
      v_shift_code:=v_pos.previous_deployment_shift_code;
    else
      v_shift_code:=upper(trim(coalesce(p_shift_code,'')));
      if v_shift_code='' then raise exception 'Multiple shifts are active. Select the verification context shift.'; end if;
    end if;$old$;
  v_new text := $new$    -- Custodian selects the verification context explicitly whenever shifts overlap.
    v_shift_code:=upper(trim(coalesce(p_shift_code,'')));
    if v_shift_code='' then raise exception 'Multiple shifts are active. Select the verification context shift.'; end if;$new$;
begin
  select pg_get_functiondef('public.hhd_custodian_verify_device(text,text,text,text)'::regprocedure) into v_def;
  if position(v_old in v_def)=0 then raise exception 'Expected overlapping-shift block not found; migration aborted.'; end if;
  execute replace(v_def,v_old,v_new);
end;
$migration$;
