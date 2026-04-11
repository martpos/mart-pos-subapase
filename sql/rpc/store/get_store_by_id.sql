-- Canonical RPC: fetch store details for authenticated store user context.

drop function if exists public.get_store_by_id(uuid);

create or replace function public.get_store_by_id(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_store.id,
    'name', v_store.name,
    'logo_url', v_store.logo_url,
    'country', v_store.country,
    'city', v_store.city,
    'timezone', v_store.timezone,
    'locale', v_store.locale,
    'postal_code', v_store.postal_code,
    'latitude', v_store.latitude,
    'longitude', v_store.longitude,
    'currency_code', v_store.currency_code,
    'address', v_store.address,
    'phone', v_store.phone,
    'is_active', v_store.is_active,
    'created_at', v_store.created_at,
    'updated_at', v_store.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_by_id(uuid) from public;
grant execute on function public.get_store_by_id(uuid) to authenticated, service_role;
