-- Fix set_cash_register_status activation check to validate against current active registers.

drop function if exists public.set_cash_register_status(
  uuid,
  boolean,
  uuid
);

create or replace function public.set_cash_register_status(
  p_cash_register_id uuid,
  p_active boolean,
  p_employee_id uuid
) returns public.cash_registers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_register public.cash_registers;
  v_max_registers int;
  v_active_registers int;
  v_business_id uuid;
begin
  if p_cash_register_id is null or p_employee_id is null or p_active is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_register.store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(v_register.store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_CASH_REGISTER';
  end if;

  v_max_registers := (v_plan_ctx #>> '{limits,max_cash_registers}')::int;
  v_business_id := (v_ctx ->> 'business_id')::uuid;

  if v_max_registers < 0 then
    raise exception 'PLAN_INVALID_MAX_CASH_REGISTERS';
  end if;

  if p_active = true and coalesce(v_register.is_active, false) = false then
    select count(*)
      into v_active_registers
    from public.cash_registers cr
    join public.stores s on s.id = cr.store_id
    where s.business_id = v_business_id
      and cr.is_active = true;

    if v_max_registers is not null and v_active_registers >= v_max_registers then
      raise exception 'PLAN_LIMIT_REACHED_CASH_REGISTERS';
    end if;
  end if;

  update public.cash_registers cr
  set is_active = p_active,
      updated_at = now()
  where cr.id = p_cash_register_id
  returning *
    into v_register;

  return v_register;
end;
$$;

alter function public.set_cash_register_status(
  uuid,
  boolean,
  uuid
) owner to postgres;

revoke all on function public.set_cash_register_status(
  uuid,
  boolean,
  uuid
) from public;

grant execute on function public.set_cash_register_status(
  uuid,
  boolean,
  uuid
) to authenticated, service_role;
