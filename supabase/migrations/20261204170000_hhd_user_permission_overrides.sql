-- RBAC user-level permission overrides (preview release)
begin;

create table if not exists public.user_permission_overrides (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.app_users(user_id) on delete cascade,
  permission_code text not null references public.app_permissions(permission_code) on delete cascade,
  site_code text not null default '*',
  override_mode text not null check (override_mode in ('allow','deny')),
  reason text not null,
  valid_from timestamptz not null default now(),
  valid_until timestamptz,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (site_code='*' or length(trim(site_code))>0),
  check (valid_until is null or valid_until>valid_from),
  unique(user_id, permission_code, site_code)
);
create index if not exists user_permission_overrides_lookup_idx
  on public.user_permission_overrides(user_id, permission_code, site_code, valid_until);
alter table public.user_permission_overrides enable row level security;
revoke all on public.user_permission_overrides from anon, authenticated;
grant all on public.user_permission_overrides to service_role;

create or replace function public.hhd_permission_scope(p_module_code text,p_action_code text,p_site_code text)
returns text
language plpgsql stable security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_permission text;
  v_scope integer;
  v_site text := coalesce(p_site_code,'');
  v_override text;
begin
  if v_uid is null then return null; end if;
  select ap.permission_code into v_permission
  from public.app_permissions ap
  where ap.module_code=p_module_code and ap.action_code=p_action_code and ap.is_active
  limit 1;
  if v_permission is null then return null; end if;

  -- Explicit deny wins for the matching site; global deny also applies.
  if exists (
    select 1 from public.user_permission_overrides uo
    where uo.user_id=v_uid and uo.permission_code=v_permission
      and uo.override_mode='deny'
      and uo.valid_from<=now() and (uo.valid_until is null or uo.valid_until>now())
      and (uo.site_code='*' or lower(trim(uo.site_code))=lower(trim(v_site)))
  ) then return null; end if;

  -- Role grants remain the ceiling for site scope. User-level allow may add
  -- the action only inside an active site assignment and role scope.
  select max(least(
      case
        when ura.site_code='*' and ar.scope_type='all_sites' then 3
        when ar.scope_type='own_records' then 1
        else 2
      end,
      case rp.data_scope when 'all_sites' then 3 when 'assigned_sites' then 2 else 1 end
    ))
    into v_scope
  from public.user_role_assignments ura
  join public.app_roles ar on ar.role_code=ura.role_code and ar.is_active
  join public.role_permissions rp on rp.role_code=ar.role_code
       and rp.permission_code=v_permission and rp.is_allowed
  where ura.user_id=v_uid and ura.is_active
    and (ura.valid_until is null or ura.valid_until>now())
    and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(v_site)))
    and (p_site_code is not null or ura.site_code='*');

  if v_scope is null then
    if exists (
      select 1 from public.user_permission_overrides uo
      join public.user_role_assignments ura on ura.user_id=uo.user_id and ura.is_active
      join public.app_roles ar on ar.role_code=ura.role_code and ar.is_active
      where uo.user_id=v_uid and uo.permission_code=v_permission
        and uo.override_mode='allow' and uo.valid_from<=now()
        and (uo.valid_until is null or uo.valid_until>now())
        and (uo.site_code='*' or lower(trim(uo.site_code))=lower(trim(v_site)))
        and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(v_site)))
        and (ura.valid_until is null or ura.valid_until>now())
    ) then
      select max(case when ura.site_code='*' and ar.scope_type='all_sites' then 3
                      when ar.scope_type='own_records' then 1 else 2 end)
      into v_scope
      from public.user_role_assignments ura
      join public.app_roles ar on ar.role_code=ura.role_code and ar.is_active
      where ura.user_id=v_uid and ura.is_active
        and (ura.valid_until is null or ura.valid_until>now())
        and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(v_site)));
    end if;
  end if;

  return case v_scope when 3 then 'all_sites' when 2 then 'assigned_sites'
                      when 1 then 'own' else null end;
end;
$$;

create or replace function public.hhd_admin_list_user_permission_overrides(p_user_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = public, auth, pg_temp
as $$
declare v_rows jsonb;
begin
  if not public.hhd_has_permission('admin_roles','view','*') then
    raise exception 'Forbidden: permission administration required';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',uo.id,'user_id',uo.user_id,'permission_code',uo.permission_code,
    'site_code',uo.site_code,'override_mode',uo.override_mode,'reason',uo.reason,
    'valid_from',uo.valid_from,'valid_until',uo.valid_until
  ) order by ap.sort_order,ap.module_code,ap.action_code,uo.site_code),'[]'::jsonb)
  into v_rows
  from public.user_permission_overrides uo
  join public.app_permissions ap on ap.permission_code=uo.permission_code
  where uo.user_id=p_user_id and uo.valid_from<=now()
    and (uo.valid_until is null or uo.valid_until>now());
  return v_rows;
end;
$$;

create or replace function public.hhd_admin_set_user_permission_override(
  p_user_id uuid,p_permission_code text,p_site_code text,p_override_mode text,
  p_reason text,p_valid_until timestamptz default null
)
returns jsonb
language plpgsql security definer
set search_path = public, auth, pg_temp
as $$
declare v_before jsonb; v_after jsonb; v_site text:=coalesce(nullif(trim(p_site_code),''),'*');
begin
  if not public.hhd_has_permission('admin_roles','manage_permissions','*') then
    raise exception 'Forbidden: permission administration required';
  end if;
  if p_override_mode not in ('inherit','allow','deny') then raise exception 'Invalid override mode'; end if;
  if trim(coalesce(p_reason,''))='' then raise exception 'A reason is required for user-level permission changes'; end if;
  if not exists(select 1 from public.app_users where user_id=p_user_id and account_status='active') then
    raise exception 'Active application user not found';
  end if;
  if not exists(select 1 from public.app_permissions where permission_code=p_permission_code and is_active) then
    raise exception 'Permission not found';
  end if;
  if v_site<>'*' and not exists(select 1 from public.sites where "Site"=v_site) then
    raise exception 'Unknown site';
  end if;
  if p_valid_until is not null and p_valid_until<=now() then raise exception 'Expiry must be in the future'; end if;

  select to_jsonb(u) into v_before from public.user_permission_overrides u
  where u.user_id=p_user_id and u.permission_code=p_permission_code and u.site_code=v_site;
  if p_override_mode='inherit' then
    delete from public.user_permission_overrides
    where user_id=p_user_id and permission_code=p_permission_code and site_code=v_site;
    v_after:=jsonb_build_object('override_mode','inherit','site_code',v_site);
  else
    insert into public.user_permission_overrides(
      user_id,permission_code,site_code,override_mode,reason,valid_from,valid_until,created_by,updated_at
    ) values(p_user_id,p_permission_code,v_site,p_override_mode,trim(p_reason),now(),p_valid_until,auth.uid(),now())
    on conflict(user_id,permission_code,site_code) do update set
      override_mode=excluded.override_mode,reason=excluded.reason,
      valid_from=now(),valid_until=excluded.valid_until,created_by=auth.uid(),updated_at=now();
    select jsonb_build_object('override_mode',override_mode,'site_code',site_code,'reason',reason,'valid_until',valid_until)
      into v_after from public.user_permission_overrides
      where user_id=p_user_id and permission_code=p_permission_code and site_code=v_site;
  end if;
  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,site_code,before_data,after_data,reason)
  values(auth.uid(),'admin_roles.user_permission_override','user_permission',p_user_id::text,v_site,
    v_before,v_after,trim(p_reason));
  return jsonb_build_object('user_id',p_user_id,'permission_code',p_permission_code,'site_code',v_site,'override_mode',p_override_mode);
end;
$$;

commit;
