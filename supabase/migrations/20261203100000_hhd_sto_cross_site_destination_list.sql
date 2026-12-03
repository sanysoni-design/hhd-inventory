begin;

-- A user who can create and dispatch STOs from at least one site must be able
-- to select a different destination site. Listing a site does not grant access
-- to its inventory; hhd_sto_create_transfer still validates the source role,
-- source permissions, and that the destination exists.
create or replace function public.hhd_list_sites()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_rows jsonb;
  v_can_transfer boolean;
begin
  select exists (
    select 1
    from public.user_role_assignments ura
    where ura.user_id = auth.uid()
      and ura.is_active
      and (ura.valid_until is null or ura.valid_until > now())
      and public.hhd_has_permission('sto', 'create', ura.site_code)
      and public.hhd_has_permission('sto', 'dispatch', ura.site_code)
  ) into v_can_transfer;

  select coalesce(
    jsonb_agg(jsonb_build_object('site_code', s."Site") order by s."Site"),
    '[]'::jsonb
  )
  into v_rows
  from public.sites s
  where v_can_transfer
     or public.hhd_has_permission('dashboard', 'view', s."Site");

  return v_rows;
end;
$$;

grant execute on function public.hhd_list_sites() to authenticated;

notify pgrst, 'reload schema';
commit;
