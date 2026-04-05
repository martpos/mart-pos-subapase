-- Canonical RPC: get the authenticated store's own public profile and hours.
-- Owner/admin only.

drop function if exists public.get_my_store_public_profile(uuid, uuid);

create or replace function public.get_my_store_public_profile(
  p_store_id          uuid,
  p_actor_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx    jsonb;
  v_result json;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select json_build_object(
    'store_id',                 spp.store_id,
    'slug',                     spp.slug,
    'is_public',                spp.is_public,
    'description',              spp.description,
    'public_phone',             spp.public_phone,
    'public_email',             spp.public_email,
    'whatsapp_url',             spp.whatsapp_url,
    'website_url',              spp.website_url,
    'show_address',             spp.show_address,
    'business_type',            spp.business_type,
    'is_verified',              spp.is_verified,
    'verification_status',      spp.verification_status,
    'verification_method',      spp.verification_method,
    'verified_at',              spp.verified_at,
    'verification_expires_at',  spp.verification_expires_at,
    -- slug change control
    'can_change_slug',          spp.slug_changed_at is null
                                  or now() >= spp.slug_changed_at + interval '60 days',
    'slug_next_change_at',      case
                                  when spp.slug_changed_at is null
                                    or now() >= spp.slug_changed_at + interval '60 days'
                                  then null
                                  else spp.slug_changed_at + interval '60 days'
                                end,
    'created_at',               spp.created_at,
    'updated_at',               spp.updated_at,
    'hours', (
      select coalesce(json_agg(
        json_build_object(
          'day_of_week', sbh.day_of_week,
          'open_time',   sbh.open_time,
          'close_time',  sbh.close_time,
          'is_closed',   sbh.is_closed
        ) order by sbh.day_of_week
      ), '[]'::json)
      from public.store_business_hours sbh
      where sbh.store_id = p_store_id
    )
  )
  into v_result
  from public.store_public_profiles spp
  where spp.store_id = p_store_id;

  return v_result;
end;
$$;

revoke all on function public.get_my_store_public_profile(uuid, uuid) from public;
grant execute on function public.get_my_store_public_profile(uuid, uuid) to authenticated, service_role;
