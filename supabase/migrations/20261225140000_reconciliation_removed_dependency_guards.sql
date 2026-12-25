
-- Add the reconciliation terminal state without changing existing rows.
ALTER TABLE public.device_stock_positions
  DROP CONSTRAINT IF EXISTS device_stock_positions_stock_state_check;
ALTER TABLE public.device_stock_positions
  ADD CONSTRAINT device_stock_positions_stock_state_check
  CHECK (stock_state = ANY (ARRAY[
    'available','assigned','in_transit','quarantined','maintenance','lost','retired','reconciliation_removed'
  ]::text[]));

-- Ensure reconciliation removal is blocked while any operational workflow still owns the device.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  v_def := pg_get_functiondef('public.hhd_admin_reconcile_device_position(text,text,text,text,text,text,text)'::regprocedure);
  v_old := $old$    IF coalesce(v_before->>'current_holder_employee_id','')<>'' OR coalesce(v_before->>'current_holder_type','')<>'' THEN RAISE EXCEPTION 'Cannot remove: device has an active holder. Complete HOTO/return first'; END IF;$old$;
  v_new := $new$    IF coalesce(v_before->>'current_holder_employee_id','')<>'' OR coalesce(v_before->>'current_holder_type','')<>'' OR v_before->>'stock_state'='assigned' THEN
      RAISE EXCEPTION 'Cannot remove: device is assigned or has an active holder. Complete HOTO/return first';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.sto_lines sl
      JOIN public.sto_headers sh ON sh.id=sl.sto_id
      WHERE sl.device_serial=v_serial
        AND sl.status NOT IN ('received','cancelled','rejected')
        AND sh.status NOT IN ('received','cancelled','rejected','closed')
    ) THEN
      RAISE EXCEPTION 'Cannot remove: device is part of an open STO. Complete or cancel the STO first';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.hhd_damage_reports dr
      WHERE dr.device_serial=v_serial
        AND dr.repair_status NOT IN ('closed','returned_to_operations')
    ) THEN
      RAISE EXCEPTION 'Cannot remove: device has an open damage/repair case. Close the repair workflow first';
    END IF;$new$;
  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'Could not locate the expected active-holder guard in reconciliation RPC; migration aborted';
  END IF;
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END
$migration$;

-- Remove reconciliation-removed devices from current operational inventory views.
-- Historical HOTO, custody-session and movement-ledger records are intentionally retained.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  -- Main site workspace stock summary and device list.
  v_def := pg_get_functiondef('public.hhd_get_site_workspace(text)'::regprocedure);
  v_old := 'from public.device_stock_positions p where p.site_code=p_site_code;';
  v_new := 'from public.device_stock_positions p where p.site_code=p_site_code and p.stock_state<>''reconciliation_removed'';';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Workspace summary filter signature changed'; END IF;
  v_def := replace(v_def,v_old,v_new);
  v_old := 'where p.site_code=p_site_code and v_inventory_scope is not null';
  v_new := 'where p.site_code=p_site_code and p.stock_state<>''reconciliation_removed'' and v_inventory_scope is not null';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Workspace device-list filter signature changed'; END IF;
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;

  -- Stock control register.
  v_def := pg_get_functiondef('public.hhd_inventory_list(text,text)'::regprocedure);
  v_old := 'where dsp.site_code=p_site_code and dsp.owner_department=p_owner_department';
  v_new := 'where dsp.site_code=p_site_code and dsp.owner_department=p_owner_department and dsp.stock_state<>''reconciliation_removed''';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Inventory register filter signature changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);

  -- Custodian inventory tiles.
  v_def := pg_get_functiondef('public.hhd_custody_inventory_summary(text)'::regprocedure);
  v_old := 'from public.device_stock_positions p where p.site_code=p_site_code;';
  v_new := 'from public.device_stock_positions p where p.site_code=p_site_code and p.stock_state<>''reconciliation_removed'';';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Custody summary filter signature changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);

  -- Shift-wise inventory list.
  v_def := pg_get_functiondef('public.hhd_list_shift_custody_inventory(text)'::regprocedure);
  v_old := 'where p.site_code=p_site_code and p.owner_department in (''operations'',''it'',''in_transit'');';
  v_new := 'where p.site_code=p_site_code and p.stock_state<>''reconciliation_removed'' and p.owner_department in (''operations'',''it'',''in_transit'');';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Shift custody inventory filter signature changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);

  -- Current holder overview (not historical HOTO report).
  v_def := pg_get_functiondef('public.hhd_overview_current_holders(text)'::regprocedure);
  v_old := 'where p.site_code = p_site_code';
  v_new := 'where p.site_code = p_site_code and p.stock_state<>''reconciliation_removed''';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Current-holder overview filter signature changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);

  -- Daily inventory master is a current inventory extract.
  v_def := pg_get_functiondef('public.hhd_daily_report_inventory_master(text)'::regprocedure);
  v_old := 'where p.site_code=p_site_code or d."Location"=p_site_code;';
  v_new := 'where (p.site_code=p_site_code or d."Location"=p_site_code) and (p.stock_state is null or p.stock_state<>''reconciliation_removed'');';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Daily inventory master filter signature changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);
END
$migration$;
