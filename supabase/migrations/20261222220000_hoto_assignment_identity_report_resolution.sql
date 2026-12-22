-- Resolve HOTO identity using assignment lifecycle and preserve exact scan evidence.
-- Historical scans are not inferred from Employee ID or official Valinor ID.

DO $migration$
DECLARE
  v_def text;
BEGIN
  SELECT pg_get_functiondef('public.hhd_list_hoto_transactions(text,integer)'::regprocedure)
  INTO v_def;

  IF position('resolved_gc_employee_id' in v_def)=0 THEN
    v_def := replace(
      v_def,
      'h.report_effective_valinor_id AS effective_valinor_id_resolved,',
      'h.report_effective_valinor_id AS effective_valinor_id_resolved,' || E'\n      coalesce(ow.employee_id, CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END) AS resolved_gc_employee_id,'
    );
  END IF;

  -- Pair takeover with the exact originating assignment, not merely device + worker.
  v_def := replace(
    v_def,
    'AND ph.device_serial=h.device_serial' || E'\n' ||
    '        AND ph.to_holder_type=''offroll''' || E'\n' ||
    '        AND ph.to_holder_employee_id=h.from_holder_employee_id',
    'AND ph.primary_assignment_id=h.primary_assignment_id' || E'\n' ||
    '        AND ph.device_serial=h.device_serial' || E'\n' ||
    '        AND ph.to_holder_type=''offroll''' || E'\n' ||
    '        AND ph.to_holder_employee_id=h.from_holder_employee_id'
  );

  -- Recover true Employee ID for legacy rows that stored Valinor ID in holder ID.
  v_def := replace(
    v_def,
    'ON upper(trim(ow.valinor_id))=upper(trim(h.report_effective_valinor_id))',
    'ON upper(trim(ow.valinor_id))=upper(trim(coalesce(h.report_effective_valinor_id, CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END)))'
  );

  -- Resolve Sub Cost Center and Process for those same legacy records.
  v_def := replace(
    v_def,
    'ON upper(trim(gm."Valinor"))=upper(trim(h.report_effective_valinor_id))',
    'ON upper(trim(gm."Valinor"))=upper(trim(coalesce(h.report_effective_valinor_id, CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END)))'
  );
  v_def := replace(
    v_def,
    'AND upper(trim(pm.valinor_id))=upper(trim(h.report_effective_valinor_id))',
    'AND upper(trim(pm.valinor_id))=upper(trim(coalesce(h.report_effective_valinor_id, CASE WHEN lower(coalesce(h.transaction_type, '''')) IN (''takeover'',''return'') THEN h.from_holder_employee_id ELSE h.to_holder_employee_id END)))'
  );

  IF position('resolved_gc_employee_id' in v_def)=0
     OR position('ph.primary_assignment_id=h.primary_assignment_id' in v_def)=0
     OR position('coalesce(h.report_effective_valinor_id' in v_def)=0 THEN
    RAISE EXCEPTION 'HOTO report identity migration could not apply all required changes';
  END IF;

  EXECUTE v_def;
END
$migration$;
