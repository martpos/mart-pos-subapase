-- Corrective migration: ensure cash session PIN validation uses SHA-256 hex.
-- This is required when prior migration was already applied with crypt(...) checks.

create or replace function public.open_cash_session(
  p_cash_register_id uuid,
  p_opening_cash numeric,
  p_pin text default null,
  p_actor_employee_id uuid default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_register public.cash_registers;
  v_actor public.employees;
  v_session uuid;
begin
  if p_cash_register_id is null or p_actor_employee_id is null then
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

  begin
    insert into public.cash_sessions (
      store_id,
      cash_register_id,
      opened_by_employee_id,
      opening_cash,
      status
    )
    values (
      v_register.store_id,
      p_cash_register_id,
      v_actor.id,
      coalesce(p_opening_cash, 0),
      'open'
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

alter function public.open_cash_session(uuid, numeric, text, uuid) owner to postgres;

revoke all on function public.open_cash_session(uuid, numeric, text, uuid) from public;
grant execute on function public.open_cash_session(uuid, numeric, text, uuid) to authenticated, service_role;

create or replace function public.close_cash_session(
  p_session_id uuid,
  p_closing_cash numeric,
  p_pin text default null,
  p_actor_employee_id uuid default null
) returns void
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_session public.cash_sessions;
  v_register public.cash_registers;
  v_actor public.employees;
begin
  if p_session_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_closing_cash, 0) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_session
  from public.cash_sessions cs
  where cs.id = p_session_id
    and cs.status = 'open'
  limit 1;

  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = v_session.cash_register_id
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

  update public.cash_sessions
  set
    status = 'closed',
    closed_at = now(),
    closed_by_employee_id = v_actor.id,
    closing_cash = coalesce(p_closing_cash, 0)
  where id = p_session_id
    and status = 'open';

  if not found then
    raise exception 'SESSION_ALREADY_CLOSED';
  end if;
end;
$$;

alter function public.close_cash_session(uuid, numeric, text, uuid) owner to postgres;

revoke all on function public.close_cash_session(uuid, numeric, text, uuid) from public;
grant execute on function public.close_cash_session(uuid, numeric, text, uuid) to authenticated, service_role;
