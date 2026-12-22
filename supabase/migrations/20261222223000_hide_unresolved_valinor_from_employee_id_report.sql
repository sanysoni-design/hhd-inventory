-- Never display a Valinor-style value as an Employee ID when its HR master row is unavailable.
-- Keep the actual Employee ID blank rather than mislabeling the scanned/Valinor identifier.

DO $migration$
DECLARE v_def text;
BEGIN
  SELECT pg_get_functiondef('public.hhd_list_hoto_transactions(text,integer)'::regprocedure)
  INTO v_def;

  v_def := replace(
    v_def,
    'coalesce(ow.employee_id, CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END) AS resolved_gc_employee_id,',
    'coalesce(ow.employee_id, CASE WHEN (CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END) ~* ''^SFXPROD'' THEN NULL ELSE CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END END) AS resolved_gc_employee_id,'
  );

  IF position('THEN NULL ELSE CASE WHEN lower(coalesce(h.transaction_type' in v_def)=0 THEN
    RAISE EXCEPTION 'Could not prevent Valinor-style IDs from appearing in Employee ID report field';
  END IF;

  EXECUTE v_def;
END
$migration$;
