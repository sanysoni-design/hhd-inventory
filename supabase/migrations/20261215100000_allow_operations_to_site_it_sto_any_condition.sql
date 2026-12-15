-- Allow same-site Operations stock to be transferred to Site IT in any physical condition.
-- Existing inventory availability, site scope, role, permission, duplicate, open-STO and active-assignment
-- validations remain enforced by hhd_sto_create_transfer.
do $migration$
declare
  v_definition text;
  v_restricted_rule text := $rule$    if p_from_department='operations' and p_to_department='it' and v_pos.stock_state not in ('quarantined','maintenance') then raise exception 'Operations to Site IT transfer is restricted to repair/quarantine stock'; end if;
$rule$;
begin
  select pg_get_functiondef('public.hhd_sto_create_transfer(text,text,text,text,jsonb,text)'::regprocedure)
    into v_definition;
  if position(v_restricted_rule in v_definition) = 0 then
    raise exception 'Expected Operations-to-Site-IT restriction was not found; review current function before applying this migration.';
  end if;
  v_definition := replace(v_definition, v_restricted_rule, '');
  execute v_definition;
end
$migration$;
