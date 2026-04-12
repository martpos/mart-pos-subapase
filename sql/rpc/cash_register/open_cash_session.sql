-- Canonical RPC: open cash session with mandatory actor-context validation.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.open_cash_session(uuid, public.fiscal_env, numeric, text, uuid);

create or replace function public.open_cash_session(
  p_cash_register_id uuid,
  p_environment public.fiscal_env,
  p_opening_cash numeric,
  p_pin text default null,
  p_actor_employee_id uuid default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx              jsonb;
  v_register         public.cash_registers;
  v_actor            public.employees;
  v_session          uuid;
  v_session_timezone text := 'UTC';
begin
  if p_cash_register_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_opening_cash, 0) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
    and cr.is_active = true
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_register.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_actor
  from public.employees e
  where e.id = (v_ctx ->> 'target_employee_id')::uuid
    and e.store_id = v_register.store_id
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  if v_actor.requieres_pin_cash_register and v_register.pin_hash is not null then
    if p_pin is null then
      raise exception 'PIN_REQUIRED';
    end if;

    if encode(extensions.digest(p_pin, 'sha256'), 'hex') <> v_register.pin_hash then
      raise exception 'PIN_INVALID';
    end if;
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_session_timezone
  from public.stores s
  where s.id = v_register.store_id
  limit 1;

  begin
    insert into public.cash_sessions (
      store_id,
      cash_register_id,
      environment,
      opened_by_employee_id,
      opening_cash,
      status,
      session_timezone
    )
    values (
      v_register.store_id,
      p_cash_register_id,
      p_environment,
      v_actor.id,
      coalesce(p_opening_cash, 0),
      'open',
      v_session_timezone
    )
    returning id
      into v_session;
  exception
    when unique_violation then
      raise exception 'SESSION_ALREADY_OPEN';
  end;

  return v_session;
end;
$$;

revoke all on function public.open_cash_session(uuid, public.fiscal_env, numeric, text, uuid) from public;
grant execute on function public.open_cash_session(uuid, public.fiscal_env, numeric, text, uuid) to authenticated, service_role;
