-- Canonical RPC: list store cash registers for authenticated owner/admin context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_store_cash_registers(uuid);

create or replace function public.get_store_cash_registers(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx            jsonb;
  v_store_timezone text := 'UTC';
  v_result         json;
begin
  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_store_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  select json_agg(
    json_build_object(
      'id', c.id,
      'store_id', c.store_id,
      'name', c.name,
      'is_active', c.is_active,
      'created_at', c.created_at,
      'updated_at', c.updated_at,
      'store_timezone', v_store_timezone
    )
    order by c.created_at desc
  )
  into v_result
  from public.cash_registers c
  where c.store_id = p_store_id;

  return coalesce(v_result, '[]'::json);
end;
$$;

revoke all on function public.get_store_cash_registers(uuid) from public;
grant execute on function public.get_store_cash_registers(uuid) to authenticated, service_role;
