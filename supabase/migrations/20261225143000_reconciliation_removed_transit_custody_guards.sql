
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  v_def := pg_get_functiondef('public.hhd_admin_reconcile_device_position(text,text,text,text,text,text,text)'::regprocedure);
  v_old := $old$    IF EXISTS (
      SELECT 1 FROM public.sto_lines sl
      JOIN public.sto_headers sh ON sh.id=sl.sto_id
      WHERE sl.device_serial=v_serial
        AND sl.status NOT IN ('received','cancelled','rejected')
        AND sh.status NOT IN ('received','cancelled','rejected','closed')
    ) THEN
      RAISE EXCEPTION 'Cannot remove: device is part of an open STO. Complete or cancel the STO first';
    END IF;$old$;
  v_new := $new$    IF v_before->>'owner_department'='in_transit' OR v_before->>'stock_state'='in_transit' THEN
      RAISE EXCEPTION 'Cannot remove: device is currently in transit';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.hhd_custody_events ce
      JOIN public.hhd_custody_sessions cs ON cs.id=ce.session_id
      WHERE ce.device_serial=v_serial AND ce.event_type='custodian_collected'
        AND cs.status='open'
    ) THEN
      RAISE EXCEPTION 'Cannot remove: device is part of an open Custodian verification session';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.sto_lines sl
      JOIN public.sto_headers sh ON sh.id=sl.sto_id
      WHERE sl.device_serial=v_serial
        AND sl.status NOT IN ('received','cancelled','rejected')
        AND sh.status NOT IN ('received','cancelled','rejected','closed')
    ) THEN
      RAISE EXCEPTION 'Cannot remove: device is part of an open STO. Complete or cancel the STO first';
    END IF;$new$;
  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'Could not locate expected STO dependency guard; migration aborted';
  END IF;
  EXECUTE replace(v_def,v_old,v_new);
END
$migration$;
