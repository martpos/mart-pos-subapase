-- Canonical RPC: update store data with actor-context validation.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.update_store(uuid, uuid, text, text, text, text, text);
drop function if exists public.update_store(uuid, uuid, text, text, text, text, text, text);
drop function if exists public.update_store(uuid, uuid, text, text, text, text, text, text, text, text, numeric, numeric);

create or replace function public.update_store(
  p_store_id uuid,
  p_employee_id uuid,
  p_name text default null,
  p_address text default null,
  p_phone text default null,
  p_logo_url text default null,
  p_city text default null,
  p_timezone text default null,
  p_locale text default null,
  p_postal_code text default null,
  p_latitude numeric default null,
  p_longitude numeric default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_updated public.stores;
begin
  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  -- Preserve legacy behavior: only owner can update store core profile.
  if coalesce(v_ctx ->> 'target_employee_role', '') <> 'owner' then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.stores s
  set
    name = coalesce(p_name, s.name),
    address = coalesce(p_address, s.address),
    phone = coalesce(p_phone, s.phone),
    logo_url = coalesce(p_logo_url, s.logo_url),
    city = coalesce(p_city, s.city),
    timezone = coalesce(nullif(btrim(p_timezone), ''), s.timezone),
    locale = coalesce(nullif(btrim(p_locale), ''), s.locale),
    postal_code = coalesce(p_postal_code, s.postal_code),
    latitude = coalesce(p_latitude, s.latitude),
    longitude = coalesce(p_longitude, s.longitude),
    updated_at = now()
  where s.id = p_store_id
  returning * into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'name', v_updated.name,
    'address', v_updated.address,
    'phone', v_updated.phone,
    'logo_url', v_updated.logo_url,
    'city', v_updated.city,
    'timezone', v_updated.timezone,
    'locale', v_updated.locale,
    'postal_code', v_updated.postal_code,
    'latitude', v_updated.latitude,
    'longitude', v_updated.longitude,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at
  );
end;
$$;

revoke all on function public.update_store(uuid, uuid, text, text, text, text, text, text, text, text, numeric, numeric) from public;
grant execute on function public.update_store(uuid, uuid, text, text, text, text, text, text, text, text, numeric, numeric) to authenticated, service_role;
