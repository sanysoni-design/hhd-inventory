-- Inventory reconciliation removal state and immutable history access.
CREATE OR REPLACE FUNCTION public.hhd_admin_reconcile_device_position(
  p_device_serial text, p_site_code text, p_owner_department text,
  p_stock_state text, p_physical_condition text,
  p_functional_condition text, p_reason text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'public','auth','pg_temp'
AS $function$
DECLARE
  v_before jsonb;
  v_serial text := trim(p_device_serial);
  v_after jsonb;
BEGIN
  IF public.hhd_permission_scope('inventory','reconcile',p_site_code) IS NULL
     OR public.hhd_permission_scope('inventory','reconcile',p_site_code)='own' THEN
    RAISE EXCEPTION 'Forbidden: opening stock reconciliation requires site-level Inventory access';
  END IF;
  IF trim(coalesce(p_reason,''))='' THEN RAISE EXCEPTION 'Reconciliation reason is mandatory'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.devices WHERE "Serial"=v_serial) THEN
    RAISE EXCEPTION 'Device serial not found in the existing device master';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.sites WHERE "Site"=p_site_code) THEN RAISE EXCEPTION 'Unknown site'; END IF;
  IF p_stock_state NOT IN ('available','in_transit','quarantined','maintenance','lost','retired','reconciliation_removed') THEN
    RAISE EXCEPTION 'Invalid stock state';
  END IF;
  IF p_physical_condition NOT IN ('good','damaged','unknown')
     OR p_functional_condition NOT IN ('working','not_working','unknown') THEN
    RAISE EXCEPTION 'Invalid device condition';
  END IF;

  SELECT to_jsonb(p) INTO v_before FROM public.device_stock_positions p
  WHERE device_serial=v_serial FOR UPDATE;

  IF p_stock_state='reconciliation_removed' THEN
    IF v_before IS NULL THEN RAISE EXCEPTION 'No existing stock position found; removal is only valid for a reconciled inventory position'; END IF;
    IF v_before->>'site_code' IS DISTINCT FROM p_site_code THEN RAISE EXCEPTION 'Cannot remove: device stock position belongs to another site'; END IF;
    IF coalesce(v_before->>'current_holder_employee_id','')<>'' OR coalesce(v_before->>'current_holder_type','')<>'' THEN
      RAISE EXCEPTION 'Cannot remove: device has an active holder. Complete HOTO/return first';
    END IF;
    IF EXISTS (SELECT 1 FROM public.device_assignments WHERE device_serial=v_serial AND status='active') THEN
      RAISE EXCEPTION 'Cannot remove: device has an active primary assignment. Complete return/HOTO first';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.hoto_transactions
      WHERE device_serial=v_serial AND transaction_type='handover'
        AND NOT EXISTS (
          SELECT 1 FROM public.hoto_transactions t
          WHERE t.primary_assignment_id=hoto_transactions.primary_assignment_id
            AND t.transaction_type='takeover'
        )
    ) THEN
      RAISE EXCEPTION 'Cannot remove: an open HOTO handover exists';
    END IF;
    UPDATE public.device_stock_positions
      SET stock_state='reconciliation_removed',updated_by=auth.uid(),updated_at=now(),
          last_reference_type='opening_reconciliation_removed'
      WHERE device_serial=v_serial;
    SELECT to_jsonb(p) INTO v_after FROM public.device_stock_positions p WHERE device_serial=v_serial;
    INSERT INTO public.device_movement_ledger(
      device_serial,event_type,from_department,to_department,site_code,reference_type,
      physical_condition,functional_condition,notes,performed_by,metadata,imei_number
    )
    SELECT v_serial,'inventory_reconciliation_removed',v_before->>'owner_department',
      v_before->>'owner_department',p_site_code,'opening_reconciliation',
      v_before->>'physical_condition',v_before->>'functional_condition',p_reason,auth.uid(),
      jsonb_build_object('previous_position',v_before,'new_position',v_after,'removal_reason',p_reason),
      d.imei_number
    FROM public.devices d WHERE d."Serial"=v_serial;
    INSERT INTO public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
    VALUES(auth.uid(),'inventory.reconciliation_removed','device_stock_position',v_serial,p_site_code,
      v_before,v_after,p_reason);
    RETURN jsonb_build_object('device_serial',v_serial,'site_code',p_site_code,'stock_state','reconciliation_removed');
  END IF;

  IF EXISTS (SELECT 1 FROM public.device_assignments WHERE device_serial=v_serial AND status='active') THEN
    RAISE EXCEPTION 'Device has an active primary employee assignment. Reconcile its return/HOTO before changing its stock position';
  END IF;
  IF p_owner_department NOT IN ('superstore','it','operations','in_transit','vendor') THEN RAISE EXCEPTION 'Invalid owning department'; END IF;
  IF p_stock_state IN ('available','quarantined') THEN
    p_stock_state:=CASE WHEN p_functional_condition='not_working' THEN 'quarantined' ELSE 'available' END;
  END IF;
  IF p_owner_department='it' THEN RAISE EXCEPTION 'Site IT stock must be received only against an approved STO'; END IF;
  INSERT INTO public.device_stock_positions(device_serial,site_code,owner_department,stock_state,physical_condition,functional_condition,current_holder_employee_id,current_holder_type,updated_by,updated_at,last_reference_type,last_reference_id)
  VALUES(v_serial,p_site_code,p_owner_department,p_stock_state,p_physical_condition,p_functional_condition,NULL,NULL,auth.uid(),now(),'opening_reconciliation',NULL)
  ON CONFLICT(device_serial) DO UPDATE SET site_code=excluded.site_code,owner_department=excluded.owner_department,
    stock_state=excluded.stock_state,physical_condition=excluded.physical_condition,functional_condition=excluded.functional_condition,
    current_holder_employee_id=NULL,current_holder_type=NULL,updated_by=auth.uid(),updated_at=now(),
    last_reference_type='opening_reconciliation';
  SELECT to_jsonb(p) INTO v_after FROM public.device_stock_positions p WHERE device_serial=v_serial;
  INSERT INTO public.device_movement_ledger(device_serial,event_type,from_department,to_department,site_code,reference_type,physical_condition,functional_condition,notes,performed_by,metadata,imei_number)
  SELECT v_serial,'opening_stock_reconciliation',coalesce(v_before->>'owner_department','unknown'),p_owner_department,
    p_site_code,'opening_reconciliation',p_physical_condition,p_functional_condition,p_reason,auth.uid(),
    jsonb_build_object('previous_position',v_before,'new_position',v_after),
    d.imei_number FROM public.devices d WHERE d."Serial"=v_serial;
  INSERT INTO public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  VALUES(auth.uid(),'inventory.reconcile','device_stock_position',v_serial,p_site_code,v_before,
    jsonb_build_object('owner_department',p_owner_department,'stock_state',p_stock_state,
      'physical_condition',p_physical_condition,'functional_condition',p_functional_condition),p_reason);
  RETURN jsonb_build_object('device_serial',v_serial,'site_code',p_site_code,'owner_department',p_owner_department,'stock_state',p_stock_state);
END;
$function$;

CREATE OR REPLACE FUNCTION public.hhd_list_inventory_reconciliation_history(
  p_site_code text, p_search text DEFAULT NULL, p_limit integer DEFAULT 250
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public','auth','pg_temp'
AS $function$
DECLARE v_scope text; v_rows jsonb;
BEGIN
  v_scope:=coalesce(public.hhd_permission_scope('inventory','view',p_site_code),
                    public.hhd_permission_scope('inventory','reconcile',p_site_code),
                    public.hhd_permission_scope('admin_audit','view',p_site_code));
  IF v_scope IS NULL THEN RAISE EXCEPTION 'Forbidden: inventory reconciliation history access denied'; END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.performed_at DESC,x.id DESC),'[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT l.id,l.device_serial,l.imei_number,l.site_code,l.event_type,l.from_department,l.to_department,
      l.notes AS reason,l.performed_at,l.performed_by,u.full_name AS performed_by_name,l.metadata
    FROM public.device_movement_ledger l
    LEFT JOIN public.app_users u ON u.user_id=l.performed_by
    WHERE l.site_code=p_site_code
      AND (v_scope<>'own' OR l.performed_by=auth.uid())
      AND (l.event_type ILIKE '%reconcil%' OR l.reference_type ILIKE '%reconcil%')
      AND (coalesce(trim(p_search),'')='' OR l.device_serial ILIKE '%'||trim(p_search)||'%'
        OR coalesce(l.imei_number,'') ILIKE '%'||trim(p_search)||'%'
        OR coalesce(l.notes,'') ILIKE '%'||trim(p_search)||'%')
    ORDER BY l.performed_at DESC,l.id DESC
    LIMIT greatest(1,least(coalesce(p_limit,250),1000))
  ) x;
  RETURN v_rows;
END;
$function$;

REVOKE ALL ON FUNCTION public.hhd_list_inventory_reconciliation_history(text,text,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hhd_list_inventory_reconciliation_history(text,text,integer) TO authenticated;
