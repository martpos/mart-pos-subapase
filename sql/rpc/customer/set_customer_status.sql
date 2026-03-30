-- Canonical RPC: set customer active status with actor-context validation.

drop function if exists public.set_customer_status(uuid, public.fiscal_env, boolean, uuid);

create or replace function public.set_customer_status(
  p_customer_id uuid,
  p_environment public.fiscal_env,
  p_is_active boolean,
  p_actor_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.customers;
  v_updated public.customers;
begin
  if p_customer_id is null or p_environment is null or p_actor_employee_id is null or p_is_active is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_target
  from public.customers c
  where c.id = p_customer_id
    and c.environment = p_environment
  limit 1;

  if not found then
    raise exception 'CUSTOMER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_target.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.customers c
  set is_active = p_is_active,
      updated_by_employee_id = (v_ctx ->> 'target_employee_id')::uuid,
      updated_at = now()
  where c.id = p_customer_id
  returning *
    into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at
  );
end;
$$;

revoke all on function public.set_customer_status(uuid, public.fiscal_env, boolean, uuid) from public;
grant execute on function public.set_customer_status(uuid, public.fiscal_env, boolean, uuid) to authenticated, service_role;
