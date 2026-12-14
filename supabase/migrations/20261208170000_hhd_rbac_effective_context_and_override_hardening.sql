-- RBAC hardening: effective context, assignment-bound overrides and protected permissions
begin;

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
begin
  if v_uid is null then return null; end if;
  if not exists (
    select 1 from public.app_users au
    where au.user_id=v_uid and au.account_status='active'
  ) then return null; end if;

  select ap.permission_code into v_permission
  from public.app_permissions ap
  where ap.module_code=p_module_code and ap.action_code=p_action_code and ap.is_active
  limit 1;
  if v_permission is null then return null; end if;

  if exists (
    select 1 from public.user_permission_overrides uo
    where uo.user_id=v_uid and uo.permission_code=v_permission
      and uo.override_mode='deny' and uo.valid_from<=now()
      and (uo.valid_until is null or uo.valid_until>now())
      and (uo.site_code='*' or lower(trim(uo.site_code))=lower(trim(v_site)))
  ) then return null; end if;

  -- Normal role grant: role scope and permission data scope jointly cap access.
  select max(least(
      case when ura.site_code='*' and ar.scope_type='all_sites' then 3
           when ar.scope_type='own_records' then 1 else 2 end,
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

  -- Explicit allow can add an action omitted from role defaults, but only
  -- inside a site to which the target user has an active role assignment.
  if v_scope is null and exists (
    select 1
    from public.user_permission_overrides uo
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

  return case v_scope when 3 then 'all_sites' when 2 then 'assigned_sites'
                      when 1 then 'own' else null end;
end;
$$;

create or replace function public.hhd_get_my_context()
returns jsonb
language plpgsql stable security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_user jsonb;
  v_roles jsonb;
  v_permissions jsonb;
begin
  select to_jsonb(au) into v_user
  from public.app_users au
  where au.user_id=auth.uid() and au.account_status='active';
  if v_user is null then
    raise exception 'Application account is missing, inactive or not activated';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'role_code',ura.role_code,'role_name',ar.role_name,
    'site_code',ura.site_code,'scope_type',ar.scope_type
  )), '[]'::jsonb)
  into v_roles
  from public.user_role_assignments ura
  join public.app_roles ar on ar.role_code=ura.role_code
  where ura.user_id=auth.uid() and ura.is_active and ar.is_active
    and (ura.valid_until is null or ura.valid_until>now());

  -- Return only effective permissions, evaluated per assigned site. This keeps
  -- frontend navigation and backend RPC authorization in sync.
  with user_sites as (
    select distinct case when ura.site_code='*' then s."Site" else ura.site_code end as site_code
    from public.user_role_assignments ura
    left join public.sites s on ura.site_code='*'
    where ura.user_id=auth.uid() and ura.is_active
      and (ura.valid_until is null or ura.valid_until>now())
      and (ura.site_code<>'*' or s."Site" is not null)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'module_code',ap.module_code,'action_code',ap.action_code,
    'permission_code',ap.permission_code,'site_code',us.site_code,
    'data_scope',public.hhd_permission_scope(ap.module_code,ap.action_code,us.site_code)
  ) order by ap.sort_order,ap.module_code,ap.action_code,us.site_code),'[]'::jsonb)
  into v_permissions
  from user_sites us
  cross join public.app_permissions ap
  where ap.is_active
    and public.hhd_permission_scope(ap.module_code,ap.action_code,us.site_code) is not null;

  return jsonb_build_object('user',v_user,'role_assignments',v_roles,'permissions',v_permissions);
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
declare
  v_before jsonb;
  v_after jsonb;
  v_site text:=coalesce(nullif(trim(p_site_code),''),'*');
  v_module text;
  v_action text;
begin
  if not public.hhd_has_permission('admin_roles','manage_permissions','*') then
    raise exception 'Forbidden: permission administration required';
  end if;
  if p_override_mode not in ('inherit','allow','deny') then
    raise exception 'Invalid override mode';
  end if;
  if trim(coalesce(p_reason,''))='' then
    raise exception 'A reason is required for user-level permission changes';
  end if;
  if not exists(select 1 from public.app_users where user_id=p_user_id and account_status='active') then
    raise exception 'Active application user not found';
  end if;

  select module_code,action_code into v_module,v_action
  from public.app_permissions
  where permission_code=p_permission_code and is_active;
  if v_module is null then raise exception 'Permission not found'; end if;

  if v_site<>'*' and not exists(select 1 from public.sites where "Site"=v_site) then
    raise exception 'Unknown site';
  end if;

  -- The target must have an active role assignment covering the selected scope.
  if v_site='*' then
    if not exists(select 1 from public.user_role_assignments ura
      where ura.user_id=p_user_id and ura.is_active
        and (ura.valid_until is null or ura.valid_until>now())) then
      raise exception 'Target user has no active role assignment';
    end if;
  elsif not exists(select 1 from public.user_role_assignments ura
      where ura.user_id=p_user_id and ura.is_active
        and (ura.valid_until is null or ura.valid_until>now())
        and (ura.site_code='*' or lower(trim(ura.site_code))=lower(trim(v_site)))) then
    raise exception 'Target user has no active role assignment for this site';
  end if;

  -- User exceptions cannot create or escalate administrative privileges.
  if p_override_mode='allow' and (v_module like 'admin\_%' escape '\'
      or v_action in ('manage_permissions','manage_users','deactivate')) then
    raise exception 'Administrative permissions cannot be granted through user-level overrides';
  end if;

  if p_valid_until is not null and p_valid_until<=now() then
    raise exception 'Expiry must be in the future';
  end if;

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
    select jsonb_build_object('override_mode',override_mode,'site_code',site_code,
      'reason',reason,'valid_until',valid_until)
    into v_after from public.user_permission_overrides
    where user_id=p_user_id and permission_code=p_permission_code and site_code=v_site;
  end if;

  insert into public.admin_audit_events(actor_user_id,action_code,entity_type,entity_id,
    site_code,before_data,after_data,reason)
  values(auth.uid(),'admin_roles.user_permission_override','user_permission',
    p_user_id::text,v_site,v_before,v_after,trim(p_reason));

  return jsonb_build_object('user_id',p_user_id,'permission_code',p_permission_code,
    'site_code',v_site,'override_mode',p_override_mode);
end;
$$;

commit;
