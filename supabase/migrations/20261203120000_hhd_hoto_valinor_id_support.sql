-- Accept both Employee ID and Valinor ID during GC/TL HOTO scans.
-- The employee_id remains the canonical key stored in HOTO and custody records.
alter table public.offroll_worker_master
  add column if not exists valinor_id text;

create unique index if not exists offroll_worker_valinor_id_uq
  on public.offroll_worker_master (upper(trim(valinor_id)))
  where nullif(trim(valinor_id), '') is not null;

create or replace function public.hhd_hr_sync_workers(
  p_rows jsonb,
  p_snapshot_complete boolean default false,
  p_minimum_rows integer default 0,
  p_checksum text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_count integer;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_deactivated integer := 0;
  v_run uuid;
begin
  if coalesce(current_setting('request.jwt.claim.role',true),'') <> 'service_role' then
    raise exception 'Service role required';
  end if;
  if coalesce(jsonb_typeof(p_rows),'') <> 'array' then
    raise exception 'Worker payload must be a JSON array';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count = 0 then raise exception 'Empty HR worker snapshot rejected'; end if;
  if p_snapshot_complete and (p_minimum_rows is null or p_minimum_rows < 1 or v_count < p_minimum_rows) then
    raise exception 'Complete snapshot rejected: row count % is below the configured safety minimum %',v_count,coalesce(p_minimum_rows,0);
  end if;
  if exists (
    select 1 from jsonb_to_recordset(p_rows) as x(employee_id text)
    group by upper(trim(employee_id)) having count(*) > 1
  ) then raise exception 'Duplicate Employee ID in HR sheet'; end if;
  if exists (
    select 1 from jsonb_to_recordset(p_rows) as x(valinor_id text)
    where nullif(trim(valinor_id),'') is not null
    group by upper(trim(valinor_id)) having count(*) > 1
  ) then raise exception 'Duplicate Valinor ID in HR sheet'; end if;
  if exists (
    select 1
    from jsonb_to_recordset(p_rows) as x(employee_id text,valinor_id text,worker_type text,employee_name text,site_code text,employment_status text)
    where coalesce(trim(employee_id),'') = ''
      or coalesce(trim(valinor_id),'') = ''
      or coalesce(trim(employee_name),'') = ''
      or upper(trim(worker_type)) not in ('TL','GC')
      or lower(trim(employment_status)) not in ('active','inactive')
      or not exists(select 1 from public.sites s where lower(s."Site")=lower(trim(x.site_code)))
  ) then raise exception 'HR payload contains missing/invalid Employee ID, Valinor ID, name, TL/GC type/status or unknown Site'; end if;

  create temporary table _hr_incoming on commit drop as
  select
    upper(trim(x.employee_id)) employee_id,
    upper(trim(x.valinor_id)) valinor_id,
    upper(trim(x.worker_type)) worker_type,
    trim(x.employee_name) employee_name,
    s."Site" site_code,
    nullif(trim(x.process),'') process,
    lower(trim(x.employment_status)) employment_status,
    nullif(trim(x.source_updated_at),'')::timestamptz source_updated_at,
    md5(concat_ws('|',upper(trim(x.employee_id)),upper(trim(x.valinor_id)),upper(trim(x.worker_type)),
      trim(x.employee_name),s."Site",coalesce(x.process,''),lower(trim(x.employment_status)),coalesce(x.source_updated_at,''))) source_row_hash
  from jsonb_to_recordset(p_rows) as x(
    employee_id text,valinor_id text,worker_type text,employee_name text,site_code text,
    process text,employment_status text,source_updated_at text
  )
  join public.sites s on lower(s."Site")=lower(trim(x.site_code));

  insert into public.hr_sync_runs(status,received_rows,snapshot_complete,checksum,initiated_by)
  values('running',v_count,coalesce(p_snapshot_complete,false),p_checksum,'Apps Script HR sync')
  returning id into v_run;

  select count(*) into v_inserted
  from _hr_incoming i
  where not exists(select 1 from public.offroll_worker_master o where o.employee_id=i.employee_id);

  select count(*) into v_updated
  from _hr_incoming i
  where exists(
    select 1 from public.offroll_worker_master o
    where o.employee_id=i.employee_id and o.source_row_hash is distinct from i.source_row_hash
  );

  insert into public.offroll_worker_master(
    employee_id,valinor_id,worker_type,employee_name,site_code,process,employment_status,
    source,source_updated_at,last_synced_at,source_row_hash,updated_at
  )
  select employee_id,valinor_id,worker_type,employee_name,site_code,process,employment_status,
    'HR_GOOGLE_SHEET',source_updated_at,now(),source_row_hash,now()
  from _hr_incoming
  on conflict(employee_id) do update set
    valinor_id=excluded.valinor_id,
    worker_type=excluded.worker_type,
    employee_name=excluded.employee_name,
    site_code=excluded.site_code,
    process=excluded.process,
    employment_status=excluded.employment_status,
    source_updated_at=excluded.source_updated_at,
    last_synced_at=now(),
    source_row_hash=excluded.source_row_hash,
    updated_at=now();

  if p_snapshot_complete and coalesce(p_minimum_rows,0)>0 and v_count>=p_minimum_rows then
    update public.offroll_worker_master o
    set employment_status='inactive',last_synced_at=now(),updated_at=now()
    where o.source='HR_GOOGLE_SHEET' and o.employment_status='active'
      and not exists(select 1 from _hr_incoming i where i.employee_id=o.employee_id);
    get diagnostics v_deactivated = row_count;
  end if;

  update public.hr_sync_runs
  set status='success',inserted_rows=v_inserted,updated_rows=v_updated,deactivated_rows=v_deactivated,
      completed_at=now(),message='HR worker master synchronized with Employee ID and Valinor ID'
  where id=v_run;

  return jsonb_build_object(
    'run_id',v_run,'status','success','received_rows',v_count,'inserted_rows',v_inserted,
    'updated_rows',v_updated,'deactivated_rows',v_deactivated,'snapshot_complete',coalesce(p_snapshot_complete,false)
  );
end;
$$;

create or replace function public.hhd_hoto_validate_worker(
  p_employee_id text,
  p_site_code text,
  p_action text default 'handover'
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'auth', 'pg_temp'
as $function$
declare
  v_worker public.offroll_worker_master%rowtype;
  v_active record;
  v_permission text;
  v_scan_id text := upper(trim(coalesce(p_employee_id,'')));
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_action not in ('handover','mid_shift_swap') then raise exception 'Unsupported HOTO worker validation action'; end if;
  v_permission := case when p_action = 'mid_shift_swap' then 'swap' else 'create' end;
  if not public.hhd_has_permission('hoto', v_permission, p_site_code) then
    raise exception 'Forbidden: HOTO worker validation is not permitted for this site';
  end if;
  if v_scan_id = '' then
    return jsonb_build_object('valid',false,'available',false,'reason','Enter or scan a GC / TL ID.');
  end if;

  select * into v_worker
  from public.offroll_worker_master w
  where (upper(w.employee_id)=v_scan_id or upper(coalesce(w.valinor_id,''))=v_scan_id)
    and lower(w.site_code)=lower(p_site_code)
    and w.employment_status='active'
  order by w.last_synced_at desc
  limit 1;

  if not found then
    return jsonb_build_object('valid',false,'available',false,'reason','GC / TL ID is not active in the HR master for this site.');
  end if;
  if v_worker.last_synced_at is null or v_worker.last_synced_at < now() - interval '26 hours' then
    return jsonb_build_object('valid',false,'available',false,'reason','HR worker master is stale. Verify the worker manually or run HR synchronization.');
  end if;

  select p.device_serial,d.imei_number,d."Model" as model
  into v_active
  from public.device_stock_positions p
  join public.devices d on d."Serial"=p.device_serial
  where p.site_code=p_site_code
    and p.stock_state='assigned'
    and p.current_holder_type='offroll'
    and upper(p.current_holder_employee_id)=upper(v_worker.employee_id)
  order by p.updated_at desc
  limit 1;

  if found then
    return jsonb_build_object(
      'valid',true,'available',false,'reason','This GC / TL already has an HHD.',
      'worker',jsonb_build_object('employee_id',v_worker.employee_id,'valinor_id',v_worker.valinor_id,
        'employee_name',v_worker.employee_name,'worker_type',v_worker.worker_type,'site_code',v_worker.site_code,'process',v_worker.process),
      'active_device',jsonb_build_object('serial',v_active.device_serial,'imei',v_active.imei_number,'model',v_active.model)
    );
  end if;

  return jsonb_build_object(
    'valid',true,'available',true,
    'worker',jsonb_build_object('employee_id',v_worker.employee_id,'valinor_id',v_worker.valinor_id,
      'employee_name',v_worker.employee_name,'worker_type',v_worker.worker_type,'site_code',v_worker.site_code,'process',v_worker.process)
  );
end;
$function$;

revoke all on function public.hhd_hr_sync_workers(jsonb,boolean,integer,text) from public,anon,authenticated;
revoke all on function public.hhd_hoto_validate_worker(text,text,text) from public,anon;
grant execute on function public.hhd_hoto_validate_worker(text,text,text) to authenticated;
