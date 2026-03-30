-- Canonical RPC: get POS context with authenticated store-context validation.
-- No role gate: any authenticated user in store context can access.

drop function if exists public.get_pos_context(uuid, uuid, public.fiscal_env);

create or replace function public.get_pos_context(
  p_store_id uuid,
  p_cash_register_id uuid,
  p_environment public.fiscal_env
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_cash_register public.cash_registers;
  v_session_id uuid;
  v_session_status text;
  v_session_opened_at timestamptz;
begin
  if p_store_id is null or p_cash_register_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  select *
    into v_cash_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
    and cr.store_id = p_store_id
    and cr.is_active = true
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  select
    cs.id,
    'SESSION_OPEN'::text,
    cs.opened_at
  into v_session_id, v_session_status, v_session_opened_at
  from public.cash_sessions cs
  where cs.cash_register_id = p_cash_register_id
    and cs.environment = p_environment
    and cs.status = 'open'
  order by cs.opened_at desc
  limit 1;

  if not found then
    v_session_id := null;
    v_session_status := 'SESSION_NOT_FOUND';
    v_session_opened_at := null;
  end if;

  return json_build_object(
    'session', json_build_object(
      'session_id', v_session_id,
      'status', v_session_status,
      'opened_at', v_session_opened_at
    ),
    'cash_register', json_build_object(
      'id', v_cash_register.id,
      'name', v_cash_register.name
    )
  );
end;
$$;

revoke all on function public.get_pos_context(uuid, uuid, public.fiscal_env) from public;
grant execute on function public.get_pos_context(uuid, uuid, public.fiscal_env) to authenticated, service_role;
