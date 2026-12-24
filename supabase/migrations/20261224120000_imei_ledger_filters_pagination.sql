-- Filtered, cursor-paginated IMEI movement ledger and filtered full export.
CREATE OR REPLACE FUNCTION public.hhd_list_device_movement_ledger_page(
  p_site_code text,
  p_from_date date,
  p_to_date date,
  p_event_filter text DEFAULT 'all',
  p_search text DEFAULT NULL,
  p_limit integer DEFAULT 100,
  p_before_at timestamptz DEFAULT NULL,
  p_before_id bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public','auth','pg_temp'
AS $function$
DECLARE
  v_scope text;
  v_rows jsonb;
  v_has_more boolean;
  v_next_at timestamptz;
  v_next_id bigint;
  v_query text := lower(trim(coalesce(p_search,'')));
  v_event text := lower(coalesce(p_event_filter,'all'));
BEGIN
  v_scope := coalesce(
    public.hhd_permission_scope('inventory','view',p_site_code),
    public.hhd_permission_scope('admin_audit','view',p_site_code)
  );
  IF v_scope IS NULL THEN RAISE EXCEPTION 'Forbidden: device movement history access denied'; END IF;

  WITH filtered AS (
    SELECT l.id,l.device_serial,l.imei_number,l.event_type,
      l.from_department,l.to_department,l.from_holder_type,l.from_holder_id,
      l.to_holder_type,l.to_holder_id,l.site_code,l.reference_type,l.reference_id,
      l.physical_condition,l.functional_condition,l.notes,l.performed_by,
      l.performed_at,l.metadata,u.full_name AS performed_by_name
    FROM public.device_movement_ledger l
    LEFT JOIN public.app_users u ON u.user_id=l.performed_by
    WHERE l.site_code=p_site_code
      AND (v_scope <> 'own' OR l.performed_by=auth.uid())
      AND l.performed_at >= (p_from_date::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND l.performed_at < ((p_to_date + 1)::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND (
        v_event='all'
        OR (v_event='hoto' AND l.event_type IN ('hoto_handover','hoto_takeover'))
        OR (v_event='custodian_verification' AND l.event_type='custodian_verified')
        OR (v_event='sto' AND l.event_type LIKE 'sto_%')
        OR (v_event='condition_change' AND l.event_type='device_status_condition_changed')
        OR (v_event='reconciliation' AND (l.event_type LIKE '%reconcil%' OR l.event_type LIKE '%stock_state_corrected%' OR l.reference_type ILIKE '%reconcil%'))
      )
      AND (
        v_query=''
        OR l.device_serial ILIKE '%'||v_query||'%'
        OR coalesce(l.imei_number,'') ILIKE '%'||v_query||'%'
        OR coalesce(l.event_type,'') ILIKE '%'||v_query||'%'
        OR coalesce(l.reference_id,'') ILIKE '%'||v_query||'%'
        OR coalesce(l.reference_type,'') ILIKE '%'||v_query||'%'
        OR coalesce(l.notes,'') ILIKE '%'||v_query||'%'
        OR coalesce(l.metadata::text,'') ILIKE '%'||v_query||'%'
      )
      AND (
        p_before_at IS NULL OR l.performed_at < p_before_at
        OR (l.performed_at=p_before_at AND l.id<p_before_id)
      )
    ORDER BY l.performed_at DESC,l.id DESC
    LIMIT greatest(1,least(coalesce(p_limit,100),250))+1
  ),
  numbered AS (
    SELECT *,row_number() OVER (ORDER BY performed_at DESC,id DESC) AS rn FROM filtered
  )
  SELECT
    coalesce(jsonb_agg(to_jsonb(x)-'rn' ORDER BY x.performed_at DESC,x.id DESC) FILTER (WHERE x.rn<=greatest(1,least(coalesce(p_limit,100),250))),'[]'::jsonb),
    count(*)>greatest(1,least(coalesce(p_limit,100),250)),
    (array_agg(x.performed_at ORDER BY x.performed_at DESC,x.id DESC) FILTER (WHERE x.rn=greatest(1,least(coalesce(p_limit,100),250))))[1],
    (array_agg(x.id ORDER BY x.performed_at DESC,x.id DESC) FILTER (WHERE x.rn=greatest(1,least(coalesce(p_limit,100),250))))[1]
  INTO v_rows,v_has_more,v_next_at,v_next_id
  FROM numbered x;

  RETURN jsonb_build_object('rows',v_rows,'has_more',coalesce(v_has_more,false),'next_cursor_at',v_next_at,'next_cursor_id',v_next_id);
END
$function$;

CREATE OR REPLACE FUNCTION public.hhd_export_device_movement_ledger(
  p_site_code text,p_from_date date,p_to_date date,
  p_event_filter text DEFAULT 'all',p_search text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public','auth','pg_temp'
AS $function$
DECLARE
  v_scope text;
  v_rows jsonb;
  v_query text := lower(trim(coalesce(p_search,'')));
  v_event text := lower(coalesce(p_event_filter,'all'));
BEGIN
  v_scope := coalesce(
    public.hhd_permission_scope('inventory','view',p_site_code),
    public.hhd_permission_scope('admin_audit','view',p_site_code)
  );
  IF v_scope IS NULL THEN RAISE EXCEPTION 'Forbidden: device movement history access denied'; END IF;

  WITH ledger_rows AS (
    SELECT 'movement'::text AS record_type,l.id AS ledger_id,l.performed_at,l.site_code,l.device_serial,l.imei_number,l.event_type,
      l.from_department,l.to_department,l.from_holder_type,l.from_holder_id,l.to_holder_type,l.to_holder_id,
      p.owner_department AS current_owner_department,p.stock_state AS current_stock_status,p.verification_status,
      p.current_holder_type,p.current_holder_employee_id,l.physical_condition,l.functional_condition,
      p.physical_condition AS current_physical_condition,p.functional_condition AS current_functional_condition,
      da.status AS assignment_status,sh.status AS sto_status,l.reference_type,l.reference_id,l.notes,l.metadata,
      l.performed_by,actor.full_name AS performed_by_name,p.updated_at AS current_position_updated_at
    FROM public.device_movement_ledger l
    LEFT JOIN public.device_stock_positions p ON p.device_serial=l.device_serial
    LEFT JOIN public.device_assignments da ON da.device_serial=l.device_serial AND da.status='active'
    LEFT JOIN public.sto_headers sh ON l.reference_type='sto' AND sh.id::text=l.reference_id
    LEFT JOIN public.app_users actor ON actor.user_id=l.performed_by
    WHERE l.site_code=p_site_code AND (v_scope<>'own' OR l.performed_by=auth.uid())
      AND l.performed_at >= (p_from_date::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND l.performed_at < ((p_to_date+1)::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND (
        v_event='all'
        OR (v_event='hoto' AND l.event_type IN ('hoto_handover','hoto_takeover'))
        OR (v_event='custodian_verification' AND l.event_type='custodian_verified')
        OR (v_event='sto' AND l.event_type LIKE 'sto_%')
        OR (v_event='condition_change' AND l.event_type='device_status_condition_changed')
        OR (v_event='reconciliation' AND (l.event_type LIKE '%reconcil%' OR l.event_type LIKE '%stock_state_corrected%' OR l.reference_type ILIKE '%reconcil%'))
      )
      AND (v_query='' OR l.device_serial ILIKE '%'||v_query||'%' OR coalesce(l.imei_number,'') ILIKE '%'||v_query||'%' OR coalesce(l.event_type,'') ILIKE '%'||v_query||'%' OR coalesce(l.reference_id,'') ILIKE '%'||v_query||'%' OR coalesce(l.reference_type,'') ILIKE '%'||v_query||'%' OR coalesce(l.notes,'') ILIKE '%'||v_query||'%' OR coalesce(l.metadata::text,'') ILIKE '%'||v_query||'%')
  ),
  snapshot_rows AS (
    SELECT 'current_status_snapshot'::text AS record_type,NULL::bigint AS ledger_id,p.updated_at AS performed_at,p.site_code,
      p.device_serial,d.imei_number,'current_status_snapshot'::text AS event_type,NULL::text AS from_department,NULL::text AS to_department,
      NULL::text AS from_holder_type,NULL::text AS from_holder_id,NULL::text AS to_holder_type,NULL::text AS to_holder_id,
      p.owner_department AS current_owner_department,p.stock_state AS current_stock_status,p.verification_status,
      p.current_holder_type,p.current_holder_employee_id,NULL::text AS physical_condition,NULL::text AS functional_condition,
      p.physical_condition AS current_physical_condition,p.functional_condition AS current_functional_condition,
      da.status AS assignment_status,NULL::text AS sto_status,p.last_reference_type AS reference_type,p.last_reference_id AS reference_id,
      NULL::text AS notes,jsonb_build_object('snapshot_reason','Device has no movement-ledger event') AS metadata,
      p.updated_by AS performed_by,actor.full_name AS performed_by_name,p.updated_at AS current_position_updated_at
    FROM public.device_stock_positions p
    LEFT JOIN public.devices d ON d."Serial"=p.device_serial
    LEFT JOIN public.device_assignments da ON da.device_serial=p.device_serial AND da.status='active'
    LEFT JOIN public.app_users actor ON actor.user_id=p.updated_by
    WHERE p.site_code=p_site_code AND (v_scope<>'own' OR p.updated_by=auth.uid())
      AND v_event='all'
      AND p.updated_at >= (p_from_date::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND p.updated_at < ((p_to_date+1)::timestamp AT TIME ZONE 'Asia/Kolkata')
      AND NOT EXISTS(SELECT 1 FROM public.device_movement_ledger l WHERE l.device_serial=p.device_serial AND l.site_code=p.site_code)
      AND (v_query='' OR p.device_serial ILIKE '%'||v_query||'%' OR coalesce(d.imei_number,'') ILIKE '%'||v_query||'%')
  )
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.performed_at DESC NULLS LAST,x.device_serial),'[]'::jsonb)
  INTO v_rows FROM (SELECT * FROM ledger_rows UNION ALL SELECT * FROM snapshot_rows) x;

  RETURN v_rows;
END
$function$;

CREATE INDEX IF NOT EXISTS device_movement_ledger_site_time_id_idx
ON public.device_movement_ledger (site_code,performed_at DESC,id DESC);

GRANT EXECUTE ON FUNCTION public.hhd_list_device_movement_ledger_page(text,date,date,text,text,integer,timestamptz,bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.hhd_export_device_movement_ledger(text,date,date,text,text) TO authenticated;
