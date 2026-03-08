-- Refactor get_pos_context to authenticated store-context helper and include session.opened_at.

drop function if exists public.get_pos_context(uuid, uuid);

create or replace function public.get_pos_context(
  p_store_id uuid,
  p_cash_register_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_employee public.employees;
  v_store public.stores;
  v_cash_register public.cash_registers;
  v_session_id uuid;
  v_session_status text;
  v_session_opened_at timestamptz;
  v_store_count integer;
  v_cash_register_count integer;
begin
  if p_store_id is null or p_cash_register_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
    and s.is_active = true
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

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

  if (v_ctx ->> 'auth_employee_id') is not null then
    select *
      into v_employee
    from public.employees e
    where e.id = (v_ctx ->> 'auth_employee_id')::uuid
      and e.store_id = p_store_id
    limit 1;
  end if;

  select
    cs.id,
    'SESSION_OPEN'::text,
    cs.opened_at
  into v_session_id, v_session_status, v_session_opened_at
  from public.cash_sessions cs
  where cs.cash_register_id = p_cash_register_id
    and cs.status = 'open'
  order by cs.opened_at desc
  limit 1;

  if not found then
    v_session_id := null;
    v_session_status := 'SESSION_NOT_FOUND';
    v_session_opened_at := null;
  end if;

  select count(distinct e.store_id)
    into v_store_count
  from public.employees e
  join public.stores s
    on s.id = e.store_id
  where e.auth_user_id = (v_ctx ->> 'auth_uid')::uuid
    and e.is_active = true
    and e.is_fired = false
    and coalesce(e.invitation_status::text, 'pending') = 'accepted'
    and s.is_active = true;

  select count(*)
    into v_cash_register_count
  from public.cash_registers cr
  where cr.store_id = p_store_id
    and cr.is_active = true;

  return json_build_object(
    'employee', json_build_object(
      'is_active', coalesce(v_employee.is_active, true),
      'full_name', v_employee.full_name,
      'role', coalesce(v_employee.role::text, v_ctx ->> 'auth_actor_role'),
      'requieres_pin_cash_register', coalesce(v_employee.requieres_pin_cash_register, false)
    ),
    'session', json_build_object(
      'session_id', v_session_id,
      'status', v_session_status,
      'opened_at', v_session_opened_at
    ),
    'store', json_build_object(
      'id', v_store.id,
      'name', v_store.name,
      'logo_url', v_store.logo_url,
      'country', v_store.country,
      'currency_code', v_store.currency_code,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'stores_count', v_store_count,
      'cash_registers_count', v_cash_register_count
    ),
    'cash_register', json_build_object(
      'id', v_cash_register.id,
      'name', v_cash_register.name
    )
  );
end;
$$;

alter function public.get_pos_context(uuid, uuid) owner to postgres;

revoke all on function public.get_pos_context(uuid, uuid) from public;
grant execute on function public.get_pos_context(uuid, uuid) to authenticated, service_role;
